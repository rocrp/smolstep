import MetalKit
import simd

/// Matches FrameUniforms in Shaders.metal.
private struct FrameUniforms {
    var viewProjection: simd_float4x4
    var lightDirection: SIMD4<Float>
    var defaultColor: SIMD4<Float>
    var edgeColor: SIMD4<Float>
}

/// Matches NodeUniforms in Shaders.metal.
private struct NodeUniforms {
    var model: simd_float4x4
    var tint: SIMD4<Float>
}

/// Draws a MeshModel on demand: the view is paused and redraws only when something changes.
@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let meshPipeline: MTLRenderPipelineState
    private let edgePipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

    private(set) var model: MeshModel?
    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var edgeBuffer: MTLBuffer?
    private var worldTransforms: [simd_float4x4] = []

    var camera = Camera()
    var selection: Set<Int> = [] { didSet { updateHighlight() } }
    var showEdges = true
    /// World-space explode displacement per node.
    var offsets: [SIMD3<Float>] = []
    private var highlighted: [Bool] = []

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
            descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = Self.sampleCount
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let mesh = pipeline("meshVertex", "meshFragment"), let edge = pipeline("edgeVertex", "edgeFragment")
        else { return nil }
        meshPipeline = mesh
        edgePipeline = edge
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .lessEqual
        depth.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depth) else { return nil }
        self.depthState = depthState
        super.init()
    }

    func load(_ model: MeshModel) {
        guard model !== self.model else { return }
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
        worldTransforms = Array(repeating: matrix_identity_float4x4, count: model.nodes.count)
        for (i, node) in model.nodes.enumerated() {
            let parent = node.parent.map { worldTransforms[$0] } ?? matrix_identity_float4x4
            worldTransforms[i] = parent * node.localTransform
        }
        updateHighlight()
        camera.fit(center: model.center, radius: model.radius)
    }

    /// Fits the model, including the space an explode currently takes (camera.sceneRadius).
    func fitCamera() {
        guard let model else { return }
        camera.fit(center: model.center, radius: max(model.radius, camera.sceneRadius))
    }

    private func updateHighlight() {
        guard let model else { return }
        highlighted = model.nodes.map { _ in false }
        for i in model.nodes.indices {
            highlighted[i] = selection.contains(i) || (model.nodes[i].parent.map { highlighted[$0] } ?? false)
        }
    }

    private func placement(_ node: Int) -> simd_float4x4 {
        guard node < offsets.count else { return worldTransforms[node] }
        var m = worldTransforms[node]
        m.columns.3 += SIMD4(offsets[node], 0)
        return m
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
        guard let model, let vertexBuffer, let indexBuffer,
              let drawable = view.currentDrawable,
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
            edgeColor: SIMD4(0.12, 0.12, 0.14, 1))
        let tint = SIMD4<Float>(0.15, 0.45, 1.0, 0.45)

        encoder.setDepthStencilState(depthState)
        encoder.setRenderPipelineState(meshPipeline)
        encoder.setDepthBias(1, slopeScale: 1.5, clamp: 0)  // push faces behind their edges
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        for (i, node) in model.nodes.enumerated() {
            guard let partIndex = node.part else { continue }
            let part = model.parts[partIndex]
            guard part.indexCount > 0 else { continue }
            var uniforms = NodeUniforms(model: placement(i), tint: highlighted[i] ? tint : .zero)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<NodeUniforms>.stride, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: Int(part.indexCount), indexType: .uint32,
                                          indexBuffer: indexBuffer, indexBufferOffset: Int(part.indexStart) * 4,
                                          instanceCount: 1, baseVertex: Int(part.vertexStart), baseInstance: 0)
        }

        if showEdges, let edgeBuffer {
            encoder.setRenderPipelineState(edgePipeline)
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            encoder.setVertexBuffer(edgeBuffer, offset: 0, index: 0)
            for (i, node) in model.nodes.enumerated() {
                guard let partIndex = node.part else { continue }
                let part = model.parts[partIndex]
                guard part.edgeVertexCount > 0 else { continue }
                var uniforms = NodeUniforms(model: placement(i), tint: .zero)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<NodeUniforms>.stride, index: 2)
                encoder.drawPrimitives(type: .line, vertexStart: Int(part.edgeVertexStart),
                                       vertexCount: Int(part.edgeVertexCount))
            }
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}
