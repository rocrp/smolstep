import Foundation
import MetalKit
import Testing
import simd
@testable import SmolStep

/// End to end: fixture STEP -> importer XPC service -> blob cache -> model -> saved state.
@MainActor
struct ImportTests {
    private static let fixture = Bundle(for: Marker.self).url(forResource: "as1_pe_203", withExtension: "stp")!
    private final class Marker {}

    @Test func importsTreeInMillimetres() async throws {
        let (model, _) = try await ImportClient.load(Self.fixture)
        let names = model.nodes.map(\.name)
        #expect(names.first == "AS1_PE_ASM")
        #expect(names.filter { $0 == "NUT_BOLT_ASSEMBLY" }.count == 6)  // 3 per bracket, 2 brackets
        // The file is in inches; the plate is 180 in = 4572 mm wide.
        let plate = try #require(model.nodes.first { $0.name == "PLATE" })
        #expect(abs(plate.size.x - 4572) < 1)
    }

    @Test func selectSimilarThenGroupMakesOneGroupPerAssembly() async throws {
        let (model, _) = try await ImportClient.load(Self.fixture)
        let state = DocumentState(model: model)
        let bolts = model.nodes.indices.filter { model.nodes[$0].name == "NUT_BOLT_ASSEMBLY" }
        // Instances of the same bolt part, inside the first bolt assembly and the others.
        let boltPart = try #require(model.children[bolts[0]].first { model.nodes[$0].part != nil })
        state.selection = [.node(boltPart)]
        state.selectSimilar()
        let similar = state.selectedNodes
        #expect(similar.count == 6)
        #expect(Set(similar.map { model.nodes[$0].parent! }) == Set(bolts))

        // Selecting the six bolt assemblies (three in each bracket) and grouping makes two groups.
        state.selection = Set(bolts.map { .node($0) })
        state.groupSelection()
        #expect(state.groups.count == 2)
        #expect(state.groups.allSatisfy { $0.members.count == 3 })
        #expect(state.groups.allSatisfy { state.isLocked(.group($0.id)) })
    }

    @Test func regroupLockedMembersWithALooseSibling() async throws {
        let model = try await MeshImportTests.load("inch_assembly.igs")
        let state = DocumentState(model: model)
        let bracket = try MeshImportTests.node(model, "BRACKET")
        let solids = model.children[bracket]
        state.selection = Set(solids.dropFirst().map { .node($0) })
        state.groupSelection()
        let original = try #require(state.selection.first)
        #expect(state.isLocked(original))

        state.selection = Set(solids.map { .node($0) })
        #expect(state.groupableSelection == [solids])
        state.groupSelection()
        #expect(state.groups.map(\.members) == [solids])
        let group = try #require(state.groups.first)
        #expect(state.selection == [.group(group.id)])
        #expect(state.isLocked(.group(group.id)))
    }

    @Test func moveSiblingsIntoAndOutOfALockedGroup() async throws {
        let (model, _) = try await ImportClient.load(Self.fixture)
        let state = DocumentState(model: model)
        let brackets = model.nodes.indices.filter { model.nodes[$0].name == "L_BRACKET_ASSEMBLY" }
        let parts = model.children[brackets[0]]
        let pair = Set(parts.suffix(2))
        state.selection = Set(parts.dropLast(2).map { .node($0) })
        state.groupSelection()
        let group = try #require(state.selection.first)

        let mixed = pair.union(model.children[brackets[1]])
        #expect(!state.canMove(mixed, to: group))
        #expect(!state.move(mixed, to: group))
        #expect(state.move(pair, to: group))
        #expect(state.nodes(for: group) == parts)
        #expect(state.isLocked(group))
        #expect(!state.canMove(pair, to: group))

        let restored = DocumentState(model: model)
        restored.apply(state.savedState())
        let target = try #require(restored.groupKey(containing: parts[0]))
        #expect(restored.nodes(for: target) == parts)
        #expect(!restored.canMove(pair, to: .node(brackets[1])))
        #expect(restored.move(pair, to: .node(brackets[0])))
        #expect(restored.nodes(for: target) == Array(parts.dropLast(2)))
        #expect(restored.isLocked(target))
        #expect(restored.move([parts[0]], to: .node(brackets[0])))
        #expect(restored.groups.isEmpty)
        #expect(!restored.isLocked(target))
    }

    @Test func savedStateSurvivesReload() async throws {
        let (model, _) = try await ImportClient.load(Self.fixture)
        let paths = model.namePaths()
        #expect(Set(paths).count == paths.count)

        let state = DocumentState(model: model)
        let bolts = model.nodes.indices.filter { model.nodes[$0].name == "NUT_BOLT_ASSEMBLY" }
        state.selection = Set(bolts.prefix(2).map { .node($0) })
        state.groupSelection()
        let third = ExplodeKey.node(bolts[2])
        state.toggleLock(third)
        state.setHidden([.node(model.nodes.firstIndex { $0.name == "PLATE" }!)], true)
        state.explode = 0.4

        let data = try JSONEncoder().encode(state.savedState())
        let restored = DocumentState(model: model)
        restored.apply(try JSONDecoder().decode(SavedState.self, from: data))
        #expect(restored.groups.count == 1 && restored.groups[0].members == Array(bolts.prefix(2)))
        #expect(restored.isLocked(.group(restored.groups[0].id)))
        #expect(restored.isLocked(third))
        #expect(restored.hasHiddenParts)
        #expect(restored.explode == 0.4)
        #expect(restored.offsets == state.offsets)
    }
}

@MainActor
struct PickTests {
    @Test func clickingTheCenterHitsAPartAndHiddenPartsAreSkipped() async throws {
        let url = try #require(Bundle(for: Marker.self).url(forResource: "as1_pe_203", withExtension: "stp"))
        let (model, _) = try await ImportClient.load(url)
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let renderer = try #require(Renderer(view: view))
        renderer.load(model)
        let size = CGSize(width: 400, height: 300)
        let center = CGPoint(x: 200, y: 150)
        let hit = try #require(renderer.pick(at: center, in: size))
        #expect(model.nodes[hit].part != nil)
        #expect(renderer.pick(at: CGPoint(x: 2, y: 2), in: size) == nil)  // empty corner

        let state = DocumentState(model: model)
        state.setHidden([.node(hit)], true)
        renderer.scene = state.sceneState(offsets: state.offsets)
        #expect(renderer.pick(at: center, in: size) != hit)
    }

    private final class Marker {}
}

/// IGES through the same XCAF path as STEP; the fixtures come from tools/make_iges_fixtures.cpp.
@MainActor
struct IgesImportTests {
    private final class Marker {}

    @Test func readsInchesNamesColorsAndSplitsSolids() async throws {
        let model = try await MeshImportTests.load("inch_assembly.igs")
        #expect(model.nodes.map(\.name) == ["BRACKET", "Solid 1", "Solid 2", "Solid 3", "SHIM"])
        // 4 x 2 x 0.25 in plate, 1 in pins standing on it.
        let bracket = try MeshImportTests.node(model, "BRACKET")
        #expect(simd_distance(model.nodes[bracket].size, [101.6, 50.8, 31.75]) < 0.01)
        let plate = model.children[bracket][0]
        #expect(MeshImportTests.colors(model, node: plate) == [[255, 0, 0, 255]])
        #expect(MeshImportTests.colors(model, node: model.children[bracket][1]) == [[0, 0, 255, 255]])
        #expect(MeshImportTests.colors(model, node: try MeshImportTests.node(model, "SHIM")) == [[0, 255, 0, 255]])
        #expect(model.parts[try #require(model.nodes[plate].part)].edgeVertexCount > 0)
        let state = DocumentState(model: model)
        state.explode = 1
        #expect(state.offsets[model.children[bracket][1]] != state.offsets[model.children[bracket][2]])
    }

    @Test func readsSurfacesWithoutSolids() async throws {
        let model = try await MeshImportTests.load("surfaces.igs")
        #expect(model.nodes.map(\.name) == ["SURFACES"])
        #expect(simd_distance(model.nodes[0].size, [55, 20, 10]) < 0.01)
    }
}
