import Foundation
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
