import Foundation
import Testing
import simd
@testable import SmolStep

/// End to end for mesh formats: fixture -> importer XPC service -> blob -> model. The fixtures
/// come from Tests/Fixtures/make_mesh_fixtures.py.
@MainActor
struct MeshImportTests {
    private final class Marker {}

    static func load(_ name: String) async throws -> MeshModel {
        let url = try #require(Bundle(for: Marker.self).url(forResource: name, withExtension: nil))
        return try await ImportClient.load(url).0
    }

    /// The distinct RGBA colors of the part shown by `node`.
    static func colors(_ model: MeshModel, node: Int) -> Set<[UInt8]> {
        guard let part = model.nodes[node].part.map({ model.parts[$0] }) else { return [] }
        var result = Set<[UInt8]>()
        model.bytes(of: model.header.vertices, stride: MemoryLayout<SmolVertex>.stride) { raw in
            for i in Int(part.vertexStart)..<Int(part.vertexStart + part.vertexCount) {
                let v = raw.loadUnaligned(fromByteOffset: i * MemoryLayout<SmolVertex>.stride, as: SmolVertex.self)
                result.insert([v.color.0, v.color.1, v.color.2, v.color.3])
            }
        }
        return result
    }

    static func node(_ model: MeshModel, _ name: String) throws -> Int {
        try #require(model.nodes.firstIndex { $0.name == name })
    }

    private static let red: [UInt8] = [255, 0, 0, 255]
    private static let green: [UInt8] = [0, 255, 0, 255]
    private static let blue: [UInt8] = [0, 0, 255, 255]

    @Test func plain3mfHasComponentsColorsAndUnits() async throws {
        let model = try await Self.load("plain.3mf")
        #expect(model.nodes.map(\.name) == ["Pair", "Cube", "Cube", "Ramp"])  // the support object is left out
        // Centimetres: each cube is 10 mm; the second is mirrored 30 mm along X.
        let pair = try Self.node(model, "Pair")
        #expect(simd_distance(model.nodes[pair].size, [30, 10, 10]) < 0.01)
        #expect(model.children[pair].allSatisfy { simd_distance(model.nodes[$0].size, [10, 10, 10]) < 0.01 })
        #expect(model.children[pair].allSatisfy { Self.colors(model, node: $0) == [Self.red] })
        // The build item scales the ramp by 2 along Z; the scale is baked into its mesh.
        let ramp = try Self.node(model, "Ramp")
        #expect(simd_distance(model.nodes[ramp].size, [10, 10, 20]) < 0.01)
        #expect(Self.colors(model, node: ramp) == [[0, 0, 0, 0], Self.blue])
    }

    @Test func bambuProjectUsesItsNamesPartsAndFilaments() async throws {
        let model = try await Self.load("bambu.3mf")
        #expect(model.nodes.map(\.name) == ["Lid", "Base & Insert", "Body", "Insert"])  // no modifier
        let lid = try Self.node(model, "Lid")
        #expect(simd_distance(model.nodes[lid].size, [20, 40, 2]) < 0.01)  // rotated a quarter turn
        #expect(Self.colors(model, node: lid) == [Self.green])  // filament 2
        #expect(Self.colors(model, node: try Self.node(model, "Body")) == [Self.red])
        #expect(Self.colors(model, node: try Self.node(model, "Insert")) == [Self.green])
    }

    @Test func prusaProjectSplitsVolumes() async throws {
        let model = try await Self.load("prusa.3mf")
        #expect(model.nodes.map(\.name) == ["Twin", "Left", "Right"])  // no modifier
        #expect(Self.colors(model, node: try Self.node(model, "Left")) == [Self.red])  // extruder colour
        #expect(Self.colors(model, node: try Self.node(model, "Right")) == [Self.blue])  // filament colour
        #expect(simd_distance(model.nodes[0].size, [30, 10, 10]) < 0.01)
    }

    @Test func binaryAndAsciiStl() async throws {
        let cube = try await Self.load("cube.stl")  // binary, though its header starts with "solid"
        #expect(cube.nodes.count == 1)
        #expect(simd_distance(cube.nodes[0].size, [10, 20, 30]) < 0.01)
        #expect(Self.colors(cube, node: 0) == [[0, 0, 0, 0]])
        #expect(cube.parts[0].edgeVertexCount == 24)

        let two = try await Self.load("two_solids.stl")
        #expect(two.nodes.map(\.name) == ["Left", "Right"])
        #expect(simd_distance(two.nodes[1].size, [5, 5, 5]) < 0.01)
        #expect(two.parts[1].indexCount == 36)  // the quad facet became two triangles
        let state = DocumentState(model: two)
        state.explode = 1
        #expect(state.offsets[0] != state.offsets[1])
    }

    @Test func meshPartsExplodeAndHaveEdges() async throws {
        let model = try await Self.load("plain.3mf")
        let state = DocumentState(model: model)
        state.explode = 1
        let cubes = model.children[try Self.node(model, "Pair")]
        #expect(state.offsets[cubes[0]] != state.offsets[cubes[1]])
        // A cube's 12 sharp edges, and none across the diagonals of its faces.
        let cube = model.parts[try #require(model.nodes[cubes[0]].part)]
        #expect(cube.edgeVertexCount == 24)
        #expect(cube.vertexCount == 24)  // 4 per face: flat normals
    }
}
