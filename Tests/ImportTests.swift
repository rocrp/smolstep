import Foundation
import MetalKit
import Testing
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
