import Foundation
import Testing
import simd
@testable import SmolStep

/// Builds a node with world bounds `center ± size/2`.
private func node(_ parent: Int?, part: Bool = true, center: SIMD3<Float>, size: SIMD3<Float>) -> MeshModel.Node {
    MeshModel.Node(parent: parent, part: part ? 0 : nil, depth: 0, name: "", localTransform: matrix_identity_float4x4,
                   boundsMin: center - size / 2, boundsMax: center + size / 2)
}

/// A box (assembly 0) with a lid on top (1), a base below (2) and a sub-assembly (3) on the
/// right holding two screws (4, 5) side by side.
private let box: [MeshModel.Node] = [
    node(nil, part: false, center: [0, 0, 0], size: [20, 20, 20]),
    node(0, center: [0, 0, 8], size: [20, 20, 4]),
    node(0, center: [0, 0, -8], size: [20, 20, 4]),
    node(0, part: false, center: [8, 0, 0], size: [4, 8, 4]),
    node(3, center: [8, -2, 0], size: [2, 2, 4]),
    node(3, center: [8, 2, 0], size: [2, 2, 4]),
]

struct ExplodeTests {
    @Test func nothingMovesAtZero() {
        let offsets = ExplodeLayout(nodes: box, groups: []).offsets(t: 0, axis: .auto, rigid: [])
        #expect(offsets.allSatisfy { $0 == .zero })
    }

    @Test func childrenMoveAwayFromTheirParentCenter() {
        let offsets = ExplodeLayout(nodes: box, groups: []).offsets(t: 1, axis: .auto, rigid: [])
        #expect(offsets[1].z > 0 && offsets[2].z < 0)
        #expect(offsets[3].x > 0)
        // Screws spread around the sub-assembly's center on top of the sub-assembly's own move.
        #expect(offsets[4].y < offsets[3].y && offsets[5].y > offsets[3].y)
        #expect(offsets[4].x == offsets[3].x)
    }

    @Test func lockedSubassemblyMovesAsOneBlock() {
        let offsets = ExplodeLayout(nodes: box, groups: []).offsets(t: 1, axis: .auto, rigid: [.node(3)])
        #expect(offsets[4] == offsets[3] && offsets[5] == offsets[3])
        #expect(offsets[3].x > 0)
    }

    @Test func lockedGroupMovesItsMembersTogether() {
        let group = PartGroup(id: UUID(), name: "Shell", members: [1, 2])
        let layout = ExplodeLayout(nodes: box, groups: [group])
        let locked = layout.offsets(t: 1, axis: .auto, rigid: [.group(group.id)])
        #expect(locked[1] == locked[2])
        let unlocked = layout.offsets(t: 1, axis: .auto, rigid: [])
        #expect(unlocked[1].z > unlocked[2].z)
    }

    @Test func axisModeMovesOnlyAlongTheAxis() {
        let offsets = ExplodeLayout(nodes: box, groups: []).offsets(t: 1, axis: .z, rigid: [])
        for offset in offsets { #expect(offset.x == 0 && offset.y == 0) }
        #expect(offsets[1].z > 0 && offsets[2].z < 0)
    }

    @Test func caseAroundACenteredBoardOpensAlongItsThinAxis() {
        // A thin board centered inside a case: the board stays, the case moves until clear of it.
        let nodes = [
            node(nil, part: false, center: .zero, size: [30, 30, 20]),
            node(0, center: .zero, size: [30, 30, 20]),
            node(0, center: .zero, size: [20, 20, 1.6]),
        ]
        let offsets = ExplodeLayout(nodes: nodes, groups: []).offsets(t: 1, axis: .auto, rigid: [])
        #expect(offsets[2] == .zero)
        #expect(offsets[1].x == 0 && offsets[1].y == 0 && abs(offsets[1].z) >= 10 + 0.8)
    }

    @Test func enclosureHalvesClearEverythingInsideThem() {
        // The real 49-part enclosure after smart grouping: back shell, front shell, boards inside.
        let (nodes, children) = flatModel()
        let suggestions = SmartGroup.suggest(nodes: nodes, children: children, roots: [0])
        let groups = suggestions.map { PartGroup(id: UUID(), name: $0.name, members: $0.members) }
        let layout = ExplodeLayout(nodes: nodes, groups: groups)
        let offsets = layout.offsets(t: 1, axis: .auto, rigid: Set(groups.map { .group($0.id) }))
        func index(_ name: String) -> Int { nodes.firstIndex { $0.name == name }! }
        func top(_ i: Int) -> Float { nodes[i].boundsMax.z + offsets[i].z }
        func bottom(_ i: Int) -> Float { nodes[i].boundsMin.z + offsets[i].z }
        let back = index("Back"), front = index("Front")
        // The main board stays at the center, visible between the halves.
        #expect(offsets[index("Board")] == .zero)
        let inside = ["Board", "USB", "Cell", "Tray", "Coax", "Button"].map(index)
        #expect(top(back) < inside.map(bottom).min()!)
        #expect(bottom(front) > inside.filter { nodes[$0].boundsMin.z >= 9.5 || $0 == index("Button") }.map(top).max()!)
        // Board parts stay on the board; the side board moves away as one piece.
        #expect(offsets[index("USB")] == offsets[index("Board")])
        #expect(offsets[index("NAND")] == offsets[index("Stereo")] && offsets[index("Stereo")].x > 5)
    }

    @Test func boardComponentsLiftOffTheirSide() {
        // Board (1) with a copper layer (2), two parts on top (3, 4) and one below (5).
        let nodes = [
            node(nil, part: false, center: [0, 0, 0], size: [40, 20, 4]),
            node(0, center: [0, 0, 0], size: [40, 20, 1.6]),
            node(0, center: [0, 0, 0.8], size: [40, 20, 0.05]),
            node(0, center: [-15, 5, 1.5], size: [2, 1, 1]),
            node(0, center: [15, -5, 1.5], size: [2, 1, 1]),
            node(0, center: [0, 0, -1.5], size: [2, 1, 1]),
        ]
        let layout = ExplodeLayout(nodes: nodes, groups: [])
        #expect(layout.boards == [0])
        let offsets = layout.offsets(t: 1, axis: .auto, rigid: [])
        #expect(offsets[1] == .zero && offsets[2] == .zero)
        #expect(offsets[3].z > 0 && offsets[4].z > 0 && offsets[5].z < 0)
        #expect(offsets[3].x == 0 && offsets[3].y == 0)
        #expect(offsets[3].z == offsets[4].z)
    }
}
