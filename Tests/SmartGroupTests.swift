import Foundation
import Testing
import simd
@testable import SmolStep

/// Part bounds of a real flat 49-part enclosure (case, main board, side board, battery),
/// as `smolstep-import` printed them: name, size, minimum corner (mm).
private let flatEnclosure: [(String, SIMD3<Float>, SIMD3<Float>)] = [
    ("Back", [26.3, 27.9, 13.4], [-13.6, -14.9, -0.0]),
    ("Front", [26.3, 27.9, 6.1], [-13.6, -14.9, 9.5]),
    ("Button", [3.1, 3.1, 6.2], [5.1, 7.9, 10.1]),
    ("Tray", [18.1, 24.8, 2.4], [-10.2, -13.1, 6.8]),
    ("A04", [23.7, 8.7, 13.2], [-12.4, -12.6, 1.2]),
    ("Coax", [15.7, 16.5, 3.9], [-6.9, -9.0, 10.0]),
    ("Feed", [1.4, 8.7, 1.0], [-7.1, -12.6, 12.9]),
    ("MHF4", [2.1, 2.1, 0.6], [-1.6, -10.0, 10.3]),
    ("Contact0", [0.0, 0.9, 3.1], [9.0, -8.1, 7.3]),
    ("Contact1", [0.0, 0.9, 3.1], [9.0, -5.5, 7.3]),
    ("Contact2", [0.0, 0.9, 3.1], [9.0, -3.0, 7.3]),
    ("Contact3", [0.0, 0.9, 3.1], [9.0, -0.4, 7.3]),
    ("Contact4", [0.0, 1.6, 3.7], [9.0, 1.8, 6.7]),
    ("Contact5", [0.0, 1.6, 3.7], [9.0, 4.3, 6.7]),
    ("ContactD26", [0.0, 0.8, 2.4], [9.0, -4.2, 7.8]),
    ("ContactCLK", [0.0, 0.9, 0.8], [9.0, -4.2, 6.6]),
    ("ClockBridge", [3.9, 0.4, 0.8], [5.0, -4.0, 6.8]),
    ("Stereo", [0.8, 22.0, 11.6], [9.0, -11.0, 1.2]),
    ("NAND", [1.2, 8.0, 6.0], [9.8, -4.0, 4.0]),
    ("MEMS0", [1.2, 3.5, 2.6], [7.8, -10.4, 1.9]),
    ("MEMS1", [1.2, 3.5, 2.6], [7.8, 6.9, 9.9]),
    ("ContactBatIn", [0.0, 1.6, 1.9], [9.0, -0.8, 2.3]),
    ("ContactBatOut", [0.0, 1.6, 1.9], [9.0, 2.2, 2.3]),
    ("Switch", [1.9, 3.5, 7.7], [9.4, 7.1, 1.6]),
    ("Slider", [1.1, 1.5, 1.3], [10.1, 10.6, 5.6]),
    ("CapExtC1", [1.0, 1.6, 0.8], [8.0, -6.3, 3.3]),
    ("CapExtC3", [1.0, 1.6, 0.8], [8.0, 4.4, 10.9]),
    ("CapExtC20", [1.0, 1.6, 0.8], [9.8, 4.8, 9.2]),
    ("CapExtC21", [1.0, 1.6, 0.8], [9.8, 4.1, 11.0]),
    ("CapExtR1", [0.6, 1.6, 0.8], [9.8, -7.0, 9.0]),
    ("CapExtR2", [0.6, 1.6, 0.8], [9.8, -7.0, 7.3]),
    ("CapExtR5", [0.6, 1.6, 0.8], [9.8, 1.7, 2.3]),
    ("CapExtR6", [0.6, 0.8, 1.6], [9.8, 5.1, 3.7]),
    ("CapExtR7", [0.6, 0.8, 1.6], [9.8, 5.1, 6.5]),
    ("CapExtR3", [0.6, 1.6, 0.8], [9.8, -7.7, 11.1]),
    ("Seal0", [0.6, 3.0, 3.0], [9.8, -10.9, 1.8]),
    ("Seal1", [0.6, 3.0, 3.0], [9.8, 7.9, 9.7]),
    ("Ground", [0.6, 8.6, 3.8], [0.7, -13.2, 3.9]),
    ("PowerIn", [11.0, 13.5, 5.9], [-2.0, -13.2, 3.0]),
    ("PowerOut", [10.2, 15.1, 5.7], [-1.3, -11.8, 3.0]),
    ("Cell", [18.5, 22.8, 5.3], [-11.2, -12.0, 1.2]),
    ("U8", [3.9, 3.7, 0.6], [-3.9, -2.3, 9.3]),
    ("Parts", [12.5, 17.5, 0.7], [-6.1, -9.5, 9.3]),
    ("Keys", [16.4, 1.7, 0.5], [-8.2, 8.4, 9.3]),
    ("LED", [12.9, 1.0, 0.9], [-6.4, 7.1, 9.3]),
    ("USB", [11.3, 8.0, 4.4], [-5.6, 4.9, 8.2]),
    ("Socket", [2.0, 2.0, 0.9], [-1.5, -9.9, 9.4]),
    ("Pads", [18.2, 21.3, 1.6], [-9.3, -10.3, 7.7]),
    ("Board", [17.8, 21.0, 1.5], [-8.9, -10.5, 7.7]),
]

private func flatModel() -> (nodes: [MeshModel.Node], children: [[Int]]) {
    var nodes = [MeshModel.Node(parent: nil, part: nil, depth: 0, name: "Enclosure", localTransform: matrix_identity_float4x4,
                                boundsMin: [-13.6, -14.9, 0], boundsMax: [12.8, 13.1, 16.3])]
    for (name, size, lo) in flatEnclosure {
        nodes.append(MeshModel.Node(parent: 0, part: 0, depth: 1, name: name, localTransform: matrix_identity_float4x4,
                                    boundsMin: lo, boundsMax: lo + size))
    }
    return (nodes, [Array(1..<nodes.count)] + Array(repeating: [], count: flatEnclosure.count))
}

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
