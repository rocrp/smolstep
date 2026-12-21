import Foundation
import simd

/// A memory-mapped mesh cache blob (Core/include/smolstep/blob.h), read-only.
final class MeshModel: Sendable {
    struct Node: Sendable {
        let parent: Int?
        let part: Int?
        let depth: Int
        let name: String
        let localTransform: simd_float4x4
        let boundsMin: SIMD3<Float>
        let boundsMax: SIMD3<Float>
        var size: SIMD3<Float> { boundsMax - boundsMin }
        var center: SIMD3<Float> { (boundsMin + boundsMax) / 2 }
    }

    let data: Data  // mapped file; the GPU buffers are copied out of it
    let nodes: [Node]
    let children: [[Int]]
    let parts: [SmolPart]
    let boundsMin: SIMD3<Float>
    let boundsMax: SIMD3<Float>
    let header: SmolBlobHeader

    enum LoadError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let reason): "The mesh cache is invalid: \(reason)." }
        }
    }

    init(contentsOf url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= MemoryLayout<SmolBlobHeader>.size else { throw LoadError.invalid("too short") }
        let header = data.withUnsafeBytes { $0.loadUnaligned(as: SmolBlobHeader.self) }
        let magic = withUnsafeBytes(of: header.magic) { Array($0) }
        guard magic == Array("SMOLSTP\0".utf8), header.version == SMOL_BLOB_VERSION else {
            throw LoadError.invalid("unknown format")
        }
        self.header = header
        for (section, stride) in [(header.nodes, MemoryLayout<SmolNode>.stride),
                                  (header.parts, MemoryLayout<SmolPart>.stride),
                                  (header.vertices, MemoryLayout<SmolVertex>.stride),
                                  (header.indices, 4), (header.edgeVertices, 12), (header.strings, 1)] {
            guard section.offset + section.count * UInt64(stride) <= UInt64(data.count) else {
                throw LoadError.invalid("section out of range")
            }
        }

        let rawNodes: [SmolNode] = Self.array(data, header.nodes)
        parts = Self.array(data, header.parts)
        let strings = data.subdata(in: Int(header.strings.offset)..<Int(header.strings.offset + header.strings.count))
        var nodes: [Node] = []
        var children = Array(repeating: [Int](), count: rawNodes.count)
        nodes.reserveCapacity(rawNodes.count)
        for (index, raw) in rawNodes.enumerated() {
            let parent = raw.parent == SMOL_NONE ? nil : Int(raw.parent)
            if let parent { children[parent].append(index) }
            let nameRange = Int(raw.nameOffset)..<Int(raw.nameOffset + raw.nameLength)
            let name = String(decoding: strings[nameRange], as: UTF8.self)
            let m = withUnsafeBytes(of: raw.transform) { Array($0.bindMemory(to: Float.self)) }
            let transform = simd_float4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                                    SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
            nodes.append(Node(parent: parent, part: raw.part == SMOL_NONE ? nil : Int(raw.part), depth: Int(raw.depth),
                              name: name, localTransform: transform,
                              boundsMin: SIMD3(raw.boundsMin.0, raw.boundsMin.1, raw.boundsMin.2),
                              boundsMax: SIMD3(raw.boundsMax.0, raw.boundsMax.1, raw.boundsMax.2)))
        }
        self.nodes = nodes
        self.children = children
        boundsMin = SIMD3(header.boundsMin.0, header.boundsMin.1, header.boundsMin.2)
        boundsMax = SIMD3(header.boundsMax.0, header.boundsMax.1, header.boundsMax.2)
    }

    /// Node-to-world transforms (assembled, without explode).
    func worldTransforms() -> [simd_float4x4] {
        var result = Array(repeating: matrix_identity_float4x4, count: nodes.count)
        for (i, node) in nodes.enumerated() {
            result[i] = (node.parent.map { result[$0] } ?? matrix_identity_float4x4) * node.localTransform
        }
        return result
    }

    var roots: [Int] { nodes.indices.filter { nodes[$0].parent == nil } }
    var center: SIMD3<Float> { (boundsMin + boundsMax) / 2 }
    var radius: Float { max(simd_length(boundsMax - boundsMin) / 2, 1e-3) }

    /// Raw bytes of a section, for copying into GPU buffers.
    func bytes(of section: SmolSection, stride: Int, _ body: (UnsafeRawBufferPointer) -> Void) {
        data.withUnsafeBytes { raw in
            let start = Int(section.offset)
            body(UnsafeRawBufferPointer(rebasing: raw[start..<start + Int(section.count) * stride]))
        }
    }

    private static func array<T>(_ data: Data, _ section: SmolSection) -> [T] {
        data.withUnsafeBytes { raw in
            (0..<Int(section.count)).map { i in
                raw.loadUnaligned(fromByteOffset: Int(section.offset) + i * MemoryLayout<T>.stride, as: T.self)
            }
        }
    }

    /// Creates an empty in-memory model for a brand-new blank CAD document.
    static func empty() -> MeshModel {
        let temp = FileManager.default.temporaryDirectory.appending(path: "empty-\(UUID().uuidString).smolblob")
        defer { try? FileManager.default.removeItem(at: temp) }
        var header = SmolBlobHeader()
        withUnsafeMutableBytes(of: &header.magic) { dst in
            let bytes = Array("SMOLSTP\0".utf8)
            for i in 0..<bytes.count { dst[i] = bytes[i] }
        }
        header.version = SMOL_BLOB_VERSION
        let offset = UInt64((MemoryLayout<SmolBlobHeader>.size + 15) & ~15)
        header.nodes = SmolSection(offset: offset, count: 0)
        header.parts = SmolSection(offset: offset, count: 0)
        header.vertices = SmolSection(offset: offset, count: 0)
        header.indices = SmolSection(offset: offset, count: 0)
        header.edgeVertices = SmolSection(offset: offset, count: 0)
        header.strings = SmolSection(offset: offset, count: 0)
        var data = Data(count: Int(offset))
        withUnsafeBytes(of: &header) { src in
            data.replaceSubrange(0..<src.count, with: src)
        }
        try! data.write(to: temp)
        return try! MeshModel(contentsOf: temp)
    }
}
