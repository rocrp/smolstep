import Foundation
import Testing
import simd
@testable import SmolStep

struct SmartGroupTests {
    @Test func groupsEachBoardWithThePartsMountedOnIt() {
        let (nodes, children) = flatModel()
        let groups = SmartGroup.suggest(nodes: nodes, children: children, roots: [0])
        let named = groups.map { g in (g.name, Set(g.members.map { nodes[$0].name })) }
        #expect(named.map(\.0) == ["Board assembly", "Stereo assembly"])
        let main = named[0].1, side = named[1].1
        #expect(main.isSuperset(of: ["Board", "Pads", "Parts", "U8", "USB", "LED", "Keys", "Socket"]))
        #expect(side.isSuperset(of: ["Stereo", "NAND", "MEMS0", "MEMS1", "Switch", "Contact0", "CapExtR7"]))
        // The case, the printed tray, the battery and the antenna stay out of both groups.
        for part in ["Back", "Front", "Button", "Tray", "Cell", "A04", "Coax"] {
            #expect(!main.contains(part) && !side.contains(part), "\(part)")
        }
        #expect(main.isDisjoint(with: side))
    }
}

extension SmartGroupTests {
    @Test func leavesAssembliesWithoutBoardsAlone() {
        // The box test assembly: lid, base and a screw sub-assembly; no thin plate with parts on it.
        let nodes: [MeshModel.Node] = [
            .init(parent: nil, part: nil, depth: 0, name: "", localTransform: matrix_identity_float4x4,
                  boundsMin: [-10, -10, -10], boundsMax: [10, 10, 10]),
            .init(parent: 0, part: 0, depth: 1, name: "Lid", localTransform: matrix_identity_float4x4,
                  boundsMin: [-10, -10, 6], boundsMax: [10, 10, 10]),
            .init(parent: 0, part: 0, depth: 1, name: "Base", localTransform: matrix_identity_float4x4,
                  boundsMin: [-10, -10, -10], boundsMax: [10, 10, -6]),
            .init(parent: 0, part: 0, depth: 1, name: "Pin", localTransform: matrix_identity_float4x4,
                  boundsMin: [-1, -1, -6], boundsMax: [1, 1, 6]),
        ]
        #expect(SmartGroup.suggest(nodes: nodes, children: [[1, 2, 3], [], [], []], roots: [0]).isEmpty)
    }
}
