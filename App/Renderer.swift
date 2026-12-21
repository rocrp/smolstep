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
struct SceneState: Equatable {
    var offsets: [SIMD3<Float>] = []   // world-space explode displacement per node
    var hidden: [Bool] = []            // per node, subtree flags already applied
    var highlighted: [Bool] = []       // per node, subtree flags already applied
    var xray = false                   // non-highlighted parts drawn transparent
    var showEdges = true
    var showGrid = false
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

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid  // depth is our own memoryless MSAA target
        view.sampleCount = 1
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0.93, green: 0.93, blue: 0.94, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = true

        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = Self.sampleCount
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        func depthState(write: Bool) -> MTLDepthStencilState? {
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = .lessEqual
            depth.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: depth)
        }
        guard let mesh = pipeline("meshVertex", "meshFragment"), let edge = pipeline("edgeVertex", "edgeFragment"),
              let color = pipeline("colorVertex", "colorFragment"),
              let opaque = depthState(write: true), let transparent = depthState(write: false) else { return nil }
        meshPipeline = mesh
        edgePipeline = edge
        colorPipeline = color
        opaqueDepth = opaque
        transparentDepth = transparent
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

    private func renderPass(for drawable: CAMetalDrawable, pixelFormat: MTLPixelFormat, clearColor: MTLClearColor)
        -> MTLRenderPassDescriptor? {
        let width = drawable.texture.width, height = drawable.texture.height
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
        pass.colorAttachments[0].resolveTexture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = msaaDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        return pass
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = renderPass(for: drawable, pixelFormat: view.colorPixelFormat, clearColor: view.clearColor),
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        let size = view.drawableSize
        let aspect = Float(size.width / max(size.height, 1))
        let light = simd_normalize(-camera.forward + camera.upVector * 0.4 + camera.rightVector * 0.2)
        var frame = FrameUniforms(
            viewProjection: camera.projectionMatrix(aspect: aspect) * camera.viewMatrix(),
            lightDirection: SIMD4(light, 0),
            defaultColor: SIMD4(0.72, 0.74, 0.77, 1),
            edgeColor: SIMD4(0.12, 0.12, 0.14, 1),
            sectionPlane: scene.sectionPlane ?? .zero,
            sectionColor: SIMD4(0.85, 0.45, 0.25, 1))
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
            let tint = SIMD4<Float>(0.15, 0.45, 1.0, 0.45)
            let ghost: Float = 0.18

            // Opaque parts first, then X-ray ghosts over them without writing depth.
            var opaque: [Int] = [], ghosts: [Int] = []
            for i in model.nodes.indices where model.nodes[i].part != nil && isVisible(i) {
                let isHighlighted = i < scene.highlighted.count && scene.highlighted[i]
                if scene.xray && !isHighlighted { ghosts.append(i) } else { opaque.append(i) }
            }

            func drawMeshes(_ nodes: [Int], alpha: Float) {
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
                guard scene.showEdges, let edgeBuffer else { return }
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

        // RGB axis gizmo at the selection center (drawn on top with depth test disabled via transparentDepth or always).
        if let center = scene.gizmoCenter {
            let len = max(camera.distance * 0.14, 1.0)
            let gizmo: [ColorVertex] = [
                ColorVertex(position: center, color: SIMD4(0.92, 0.22, 0.22, 1)),
                ColorVertex(position: center + SIMD3(len, 0, 0), color: SIMD4(0.92, 0.22, 0.22, 1)),
                ColorVertex(position: center, color: SIMD4(0.18, 0.78, 0.28, 1)),
                ColorVertex(position: center + SIMD3(0, len, 0), color: SIMD4(0.18, 0.78, 0.28, 1)),
                ColorVertex(position: center, color: SIMD4(0.20, 0.48, 0.96, 1)),
                ColorVertex(position: center + SIMD3(0, 0, len), color: SIMD4(0.20, 0.48, 0.96, 1)),
            ]
            encoder.setRenderPipelineState(colorPipeline)
            encoder.setDepthStencilState(transparentDepth)
            encoder.setVertexBytes(gizmo, length: gizmo.count * MemoryLayout<ColorVertex>.stride, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gizmo.count)
        }

        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}
