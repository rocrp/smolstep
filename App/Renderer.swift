import MetalKit
import simd

/// Matches FrameUniforms in Shaders.metal.
private struct FrameUniforms {
    var viewProjection: simd_float4x4
    var lightDirection: SIMD4<Float>
    var defaultColor: SIMD4<Float>
    var edgeColor: SIMD4<Float>
    var sectionPlane: SIMD4<Float>
    var sectionColor: SIMD4<Float>
}

/// Matches NodeUniforms in Shaders.metal.
private struct NodeUniforms {
    var model: simd_float4x4
    var tint: SIMD4<Float>
    var alpha: Float
}

/// Matches ColorVertexIn in Shaders.metal (32-byte stride).
private struct ColorVertex {
    var position: SIMD3<Float>
    var color: SIMD4<Float>
}

/// What to draw, derived from DocumentState.
enum DisplayMode: Int, Equatable, CaseIterable {
    case shadedWithEdges = 0
    case shaded = 1
    case wireframe = 2
    case overhangAnalysis = 3
    case draftAnalysis = 4
}

struct SceneState: Equatable {
    var offsets: [SIMD3<Float>] = []   // world-space explode displacement per node
    var hidden: [Bool] = []            // per node, subtree flags already applied
    var highlighted: [Bool] = []       // per node, subtree flags already applied
    var xray = false                   // non-highlighted parts drawn transparent
    var showEdges = true
    var showGrid = false
    var displayMode: DisplayMode = .shadedWithEdges
    var gizmoCenter: SIMD3<Float>?
    var sectionPlane: SIMD4<Float>?    // keep dot(xyz, p) + w >= 0
}

/// Draws a MeshModel on demand: the view is paused and redraws only when something changes.
@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let meshPipeline: MTLRenderPipelineState
    private let edgePipeline: MTLRenderPipelineState
    private let colorPipeline: MTLRenderPipelineState
    private let opaqueDepth: MTLDepthStencilState
    private let transparentDepth: MTLDepthStencilState
    private let alwaysDepth: MTLDepthStencilState

    private(set) var model: MeshModel?
    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var edgeBuffer: MTLBuffer?
    private var gridBuffer: MTLBuffer?
    private var gridVertexCount = 0
    private(set) var worldTransforms: [simd_float4x4] = []

    var camera = Camera()
    var scene = SceneState()

    static let sampleCount = 4
    /// Multisampled color and depth targets. Memoryless: on Apple GPUs they live only in tile
    /// memory and are resolved into the drawable, so 4x MSAA costs no RAM.
    private var msaaColor: MTLTexture?
    private var msaaDepth: MTLTexture?

    convenience init?(view: MTKView) {
        self.init(pixelFormat: .bgra8Unorm)
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid  // depth is our own memoryless MSAA target
        view.sampleCount = 1
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0.94, green: 0.95, blue: 0.96, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
    }

    /// Headless initializer for offscreen Metal screenshot and video rendering.
    init?(pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue

        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = pixelFormat
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = Self.sampleCount
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        func depthState(write: Bool, compare: MTLCompareFunction = .lessEqual) -> MTLDepthStencilState? {
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = compare
            depth.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: depth)
        }
        guard let mesh = pipeline("meshVertex", "meshFragment"), let edge = pipeline("edgeVertex", "edgeFragment"),
              let color = pipeline("colorVertex", "colorFragment"),
              let opaque = depthState(write: true), let transparent = depthState(write: false),
              let always = depthState(write: false, compare: .always) else { return nil }
        meshPipeline = mesh
        edgePipeline = edge
        colorPipeline = color
        opaqueDepth = opaque
        transparentDepth = transparent
        alwaysDepth = always
        super.init()
        buildGridBuffer(extent: 100, step: 10)
    }

    private func buildGridBuffer(extent: Float, step: Float) {
        var verts: [ColorVertex] = []
        let minor = SIMD4<Float>(0.72, 0.73, 0.76, 0.45)
        let major = SIMD4<Float>(0.55, 0.57, 0.62, 0.65)
        let xAxis = SIMD4<Float>(0.88, 0.25, 0.25, 0.85)
        let yAxis = SIMD4<Float>(0.20, 0.70, 0.30, 0.85)
        let count = Int(extent / step)
        for i in -count...count {
            let v = Float(i) * step
            let isMajor = i % 5 == 0
            let colY = i == 0 ? yAxis : (isMajor ? major : minor)
            let colX = i == 0 ? xAxis : (isMajor ? major : minor)
            verts.append(ColorVertex(position: SIMD3(v, -extent, 0), color: colY))
            verts.append(ColorVertex(position: SIMD3(v, extent, 0), color: colY))
            verts.append(ColorVertex(position: SIMD3(-extent, v, 0), color: colX))
            verts.append(ColorVertex(position: SIMD3(extent, v, 0), color: colX))
        }
        gridVertexCount = verts.count
        gridBuffer = verts.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    func load(_ model: MeshModel, preserveCamera: Bool = false) {
        guard model !== self.model else { return }
        let wasEmpty = self.model?.nodes.isEmpty ?? true
        self.model = model
        func buffer(_ section: SmolSection, stride: Int) -> MTLBuffer? {
            guard section.count > 0 else { return nil }
            var result: MTLBuffer?
            model.bytes(of: section, stride: stride) { bytes in
                result = device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            }
            return result
        }
        vertexBuffer = buffer(model.header.vertices, stride: MemoryLayout<SmolVertex>.stride)
        indexBuffer = buffer(model.header.indices, stride: 4)
        edgeBuffer = buffer(model.header.edgeVertices, stride: 12)
        worldTransforms = model.worldTransforms()
        if !preserveCamera || wasEmpty {
            if model.nodes.isEmpty {
                camera.fit(center: .zero, radius: 50)
            } else {
                camera.fit(center: model.center, radius: model.radius)
            }
        }
    }

    /// Fits the model, including the space an explode currently takes (camera.sceneRadius).

    /// Node placement including its explode offset.
    func placement(_ node: Int) -> simd_float4x4 {
        var m = worldTransforms[node]
        if node < scene.offsets.count { m.columns.3 += SIMD4(scene.offsets[node], 0) }
        return m
    }

    func isVisible(_ node: Int) -> Bool { !(node < scene.hidden.count && scene.hidden[node]) }

    /// The visible part node under a view point (bottom-left origin), by ray casting the
    /// triangles on the CPU. Ignores geometry removed by the section plane.
    func pick(at point: CGPoint, in viewSize: CGSize) -> Int? {
        guard let model, viewSize.width > 0, viewSize.height > 0 else { return nil }
        let aspect = Float(viewSize.width / viewSize.height)
        let inverse = (camera.projectionMatrix(aspect: aspect) * camera.viewMatrix()).inverse
        let x = Float(point.x / viewSize.width) * 2 - 1, y = Float(point.y / viewSize.height) * 2 - 1
        func unproject(_ z: Float) -> SIMD3<Float> {
            let p = inverse * SIMD4(x, y, z, 1)
            return SIMD3(p.x, p.y, p.z) / p.w
        }
        let origin = unproject(0), direction = simd_normalize(unproject(1) - origin)
        var best: (node: Int, distance: Float)?

        model.data.withUnsafeBytes { raw in
            let vertices = raw.baseAddress!.advanced(by: Int(model.header.vertices.offset))
                .assumingMemoryBound(to: SmolVertex.self)
            let indices = raw.baseAddress!.advanced(by: Int(model.header.indices.offset))
                .assumingMemoryBound(to: UInt32.self)
            for (i, node) in model.nodes.enumerated() where isVisible(i) {
                guard let partIndex = node.part else { continue }
                let part = model.parts[partIndex]
                let toLocal = placement(i).inverse
                let o4 = toLocal * SIMD4(origin, 1), d4 = toLocal * SIMD4(direction, 0)
                let o = SIMD3(o4.x, o4.y, o4.z), d = SIMD3(d4.x, d4.y, d4.z)
                let lo = SIMD3(part.boundsMin.0, part.boundsMin.1, part.boundsMin.2)
                let hi = SIMD3(part.boundsMax.0, part.boundsMax.1, part.boundsMax.2)
                guard let entry = Self.rayBox(o, d, lo, hi), entry < (best?.distance ?? .infinity) else { continue }
                let base = Int(part.vertexStart)
                var t = Int(part.indexStart)
                let end = t + Int(part.indexCount)
                while t < end {
                    func p(_ k: Int) -> SIMD3<Float> {
                        let v = vertices[base + Int(indices[k])].position
                        return SIMD3(v.0, v.1, v.2)
                    }
                    if let hit = Self.rayTriangle(o, d, p(t), p(t + 1), p(t + 2)), hit < (best?.distance ?? .infinity) {
                        let world = origin + direction * hit
                        if let plane = scene.sectionPlane,
                           simd_dot(SIMD3(plane.x, plane.y, plane.z), world) + plane.w < 0 {
                            // Clipped away: keep looking behind it.
                        } else {
                            best = (i, hit)
                        }
                    }
                    t += 3
                }
            }
        }
        return best?.node
    }

    private static func rayBox(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> Float? {
        let inv = 1 / d
        let t0 = (lo - o) * inv, t1 = (hi - o) * inv
        let near = simd_reduce_max(simd_min(t0, t1)), far = simd_reduce_min(simd_max(t0, t1))
        return far >= max(near, 0) ? max(near, 0) : nil
    }

    /// Möller–Trumbore; returns the ray parameter of a two-sided hit.
    private static func rayTriangle(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>,
                                    _ c: SIMD3<Float>) -> Float? {
        let e1 = b - a, e2 = c - a
        let p = simd_cross(d, e2)
        let det = simd_dot(e1, p)
        guard abs(det) > 1e-12 else { return nil }
        let invDet = 1 / det
        let s = o - a
        let u = simd_dot(s, p) * invDet
        guard u >= 0, u <= 1 else { return nil }
        let q = simd_cross(s, e1)
        let v = simd_dot(d, q) * invDet
        guard v >= 0, u + v <= 1 else { return nil }
        let t = simd_dot(e2, q) * invDet
        return t > 0 ? t : nil
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        msaaColor = nil
        msaaDepth = nil
    }

    private func renderPass(for resolveTexture: MTLTexture, pixelFormat: MTLPixelFormat,
                            clearColor: MTLClearColor) -> MTLRenderPassDescriptor? {
        let width = resolveTexture.width, height = resolveTexture.height
        if msaaColor?.width != width || msaaColor?.height != height {
            func target(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                 mipmapped: false)
                d.textureType = .type2DMultisample
                d.sampleCount = Self.sampleCount
                d.storageMode = .memoryless
                d.usage = .renderTarget
                return device.makeTexture(descriptor: d)
            }
            msaaColor = target(pixelFormat)
            msaaDepth = target(.depth32Float)
        }
        guard let msaaColor, let msaaDepth else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaaColor
        pass.colorAttachments[0].resolveTexture = resolveTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = msaaDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        return pass
    }

    private func encodeScene(into encoder: MTLRenderCommandEncoder, width: Int, height: Int) {
        let aspect = Float(width) / Float(max(height, 1))
        let light = simd_normalize(-camera.forward + camera.upVector * 0.4 + camera.rightVector * 0.25)
        let analysisMode: Float = switch scene.displayMode {
        case .overhangAnalysis: 1
        case .draftAnalysis: 2
        default: 0
        }
        var frame = FrameUniforms(
            viewProjection: camera.projectionMatrix(aspect: aspect) * camera.viewMatrix(),
            lightDirection: SIMD4(light, 0),
            defaultColor: SIMD4(0.74, 0.77, 0.81, 1),
            edgeColor: SIMD4(0.14, 0.16, 0.19, 1),
            sectionPlane: scene.sectionPlane ?? .zero,
            sectionColor: SIMD4(0.88, 0.44, 0.24, analysisMode))
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)

        // Subtle studio ground grid on Z=0
        if scene.showGrid, let gridBuffer, gridVertexCount > 0 {
            encoder.setRenderPipelineState(colorPipeline)
            encoder.setDepthStencilState(opaqueDepth)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(gridBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gridVertexCount)
        }

        if let model, let vertexBuffer, let indexBuffer {
            let tint = SIMD4<Float>(0.15, 0.48, 1.0, 0.38)
            let ghost: Float = 0.18

            // Opaque parts first, then X-ray ghosts over them without writing depth.
            var opaque: [Int] = [], ghosts: [Int] = []
            for i in model.nodes.indices where model.nodes[i].part != nil && isVisible(i) {
                let isHighlighted = i < scene.highlighted.count && scene.highlighted[i]
                if scene.xray && !isHighlighted { ghosts.append(i) } else { opaque.append(i) }
            }

            func drawMeshes(_ nodes: [Int], alpha: Float) {
                guard scene.displayMode != .wireframe else { return }
                encoder.setRenderPipelineState(meshPipeline)
                encoder.setDepthBias(1, slopeScale: 1.5, clamp: 0)  // push faces behind their edges
                encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
                for i in nodes {
                    let part = model.parts[model.nodes[i].part!]
                    guard part.indexCount > 0 else { continue }
                    let isHighlighted = i < scene.highlighted.count && scene.highlighted[i]
                    var uniforms = NodeUniforms(model: placement(i), tint: isHighlighted ? tint : .zero, alpha: alpha)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<NodeUniforms>.stride, index: 2)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: Int(part.indexCount), indexType: .uint32,
                                                  indexBuffer: indexBuffer, indexBufferOffset: Int(part.indexStart) * 4,
                                                  instanceCount: 1, baseVertex: Int(part.vertexStart), baseInstance: 0)
                }
            }
            func drawEdges(_ nodes: [Int], alpha: Float) {
                let shouldShowEdges = (scene.displayMode == .wireframe) || (scene.showEdges && scene.displayMode != .shaded)
                guard shouldShowEdges, let edgeBuffer else { return }
                encoder.setRenderPipelineState(edgePipeline)
                encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
                encoder.setVertexBuffer(edgeBuffer, offset: 0, index: 0)
                for i in nodes {
                    let part = model.parts[model.nodes[i].part!]
                    guard part.edgeVertexCount > 0 else { continue }
                    var uniforms = NodeUniforms(model: placement(i), tint: .zero, alpha: alpha)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<NodeUniforms>.stride, index: 2)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<NodeUniforms>.stride, index: 2)
                    encoder.drawPrimitives(type: .line, vertexStart: Int(part.edgeVertexStart),
                                           vertexCount: Int(part.edgeVertexCount))
                }
            }

            encoder.setDepthStencilState(opaqueDepth)
            drawMeshes(opaque, alpha: 1)
            drawEdges(opaque, alpha: 1)
            if !ghosts.isEmpty {
                encoder.setDepthStencilState(transparentDepth)
                drawMeshes(ghosts, alpha: ghost)
                drawEdges(ghosts, alpha: 0.35)
            }
        }

        // RGB axis gizmo at the selection center, with crisp arrowheads drawn cleanly on top of geometry.
        if let center = scene.gizmoCenter {
            let len = max(camera.distance * 0.14, 1.0)
            let head = len * 0.16
            let side = len * 0.06
            let xCol = SIMD4<Float>(0.96, 0.22, 0.22, 1)
            let yCol = SIMD4<Float>(0.16, 0.80, 0.28, 1)
            let zCol = SIMD4<Float>(0.18, 0.56, 1.00, 1)
            let xTip = center + SIMD3(len, 0, 0)
            let yTip = center + SIMD3(0, len, 0)
            let zTip = center + SIMD3(0, 0, len)
            let gizmo: [ColorVertex] = [
                // X axis + arrowhead
                ColorVertex(position: center, color: xCol), ColorVertex(position: xTip, color: xCol),
                ColorVertex(position: xTip, color: xCol), ColorVertex(position: xTip + SIMD3(-head, side, 0), color: xCol),
                ColorVertex(position: xTip, color: xCol), ColorVertex(position: xTip + SIMD3(-head, -side, 0), color: xCol),
                ColorVertex(position: xTip, color: xCol), ColorVertex(position: xTip + SIMD3(-head, 0, side), color: xCol),
                ColorVertex(position: xTip, color: xCol), ColorVertex(position: xTip + SIMD3(-head, 0, -side), color: xCol),
                // Y axis + arrowhead
                ColorVertex(position: center, color: yCol), ColorVertex(position: yTip, color: yCol),
                ColorVertex(position: yTip, color: yCol), ColorVertex(position: yTip + SIMD3(side, -head, 0), color: yCol),
                ColorVertex(position: yTip, color: yCol), ColorVertex(position: yTip + SIMD3(-side, -head, 0), color: yCol),
                ColorVertex(position: yTip, color: yCol), ColorVertex(position: yTip + SIMD3(0, -head, side), color: yCol),
                ColorVertex(position: yTip, color: yCol), ColorVertex(position: yTip + SIMD3(0, -head, -side), color: yCol),
                // Z axis + arrowhead
                ColorVertex(position: center, color: zCol), ColorVertex(position: zTip, color: zCol),
                ColorVertex(position: zTip, color: zCol), ColorVertex(position: zTip + SIMD3(side, 0, -head), color: zCol),
                ColorVertex(position: zTip, color: zCol), ColorVertex(position: zTip + SIMD3(-side, 0, -head), color: zCol),
                ColorVertex(position: zTip, color: zCol), ColorVertex(position: zTip + SIMD3(0, side, -head), color: zCol),
                ColorVertex(position: zTip, color: zCol), ColorVertex(position: zTip + SIMD3(0, -side, -head), color: zCol),
            ]
            encoder.setRenderPipelineState(colorPipeline)
            encoder.setDepthStencilState(alwaysDepth)
            encoder.setVertexBytes(gizmo, length: gizmo.count * MemoryLayout<ColorVertex>.stride, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gizmo.count)
        }
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = renderPass(for: drawable.texture, pixelFormat: view.colorPixelFormat, clearColor: view.clearColor),
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encodeScene(into: encoder, width: drawable.texture.width, height: drawable.texture.height)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// Renders the current scene offscreen into a PNG file using the exact same Metal pipeline.
    func renderToPNG(width: Int, height: Int, to url: URL,
                     clearColor: MTLClearColor = MTLClearColor(red: 0.94, green: 0.95, blue: 0.96, alpha: 1)) throws {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                            mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let target = device.makeTexture(descriptor: desc),
              let pass = renderPass(for: target, pixelFormat: .bgra8Unorm, clearColor: clearColor),
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw NSError(domain: "SmolStepRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create offscreen target"])
        }
        encodeScene(into: encoder, width: width, height: height)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()

        let bytesPerRow = width * 4
        var bgra = [UInt8](repeating: 0, count: bytesPerRow * height)
        target.getBytes(&bgra, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // Swap BGRA -> RGBA for NSBitmapImageRep
        var rgba = bgra
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgba[i] = bgra[i + 2]
            rgba[i + 2] = bgra[i]
            rgba[i + 3] = 255
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: bytesPerRow, bitsPerPixel: 32),
              let dest = rep.bitmapData else {
            throw NSError(domain: "SmolStepRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create bitmap"])
        }
        rgba.withUnsafeBytes { src in
            UnsafeMutableRawPointer(dest).copyMemory(from: src.baseAddress!, byteCount: src.count)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SmolStepRenderer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try png.write(to: url)
    }
}
