import Foundation
import simd

/// Finds circuit boards in flat assemblies and groups each board with the parts mounted on it,
/// so the board explodes as one block (docs/decisions.md 25).
///
/// A board is a thin plate (0.2–2 mm thick, at least 4 mm wide). A sibling is mounted on it
/// when it touches the plate's slab, lies within the plate's outline (plus a small margin), is
/// much smaller than the plate in plan and short along its normal. A part that fits several
/// boards goes to the one whose outline contains it best, then to the smallest board.
enum SmartGroup {
    struct Suggestion: Equatable {
        var name: String
        var members: [Int]  // siblings, sorted
    }

    static let minThickness: Float = 0.2
    static let maxThickness: Float = 2.0
    static let minWidth: Float = 4
    static let contactGap: Float = 0.5
    static let minComponents = 2

    static func suggest(nodes: [MeshModel.Node], children: [[Int]], roots: [Int],
                        excluding taken: Set<Int> = []) -> [Suggestion] {
        var result: [Suggestion] = []
        for siblings in [roots] + children {
            let free = siblings.filter { !taken.contains($0) }
            guard free.count >= 3 else { continue }
            result += suggest(siblings: free, nodes: nodes)
        }
        return result
    }

    private struct Plate {
        var node: Int
        var normal: Int  // axis index
        var lo: SIMD3<Float>
        var hi: SIMD3<Float>
        var area: Float
    }

    private static func suggest(siblings: [Int], nodes: [MeshModel.Node]) -> [Suggestion] {
        let plates = siblings.compactMap { plate(nodes[$0], $0) }
        guard !plates.isEmpty else { return [] }
        // Each part goes to its best-fitting plate.
        var mounted = [Int: [Int]]()  // plate node -> members
        var layer = [Int: Set<Int>]()
        for part in siblings {
            var best: (plate: Int, contained: Float, area: Float, isLayer: Bool)?
            for p in plates where p.node != part {
                guard let (contained, isLayer) = fit(nodes[part], on: p) else { continue }
                if best == nil || contained > best!.contained + 1e-3
                    || (abs(contained - best!.contained) <= 1e-3 && p.area < best!.area) {
                    best = (p.node, contained, p.area, isLayer)
                }
            }
            if let best {
                mounted[best.plate, default: []].append(part)
                if best.isLayer { layer[best.plate, default: []].insert(part) }
            }
        }
        var result: [Suggestion] = []
        var used = Set<Int>()
        // Larger boards first; a plate mounted on another board goes with that board.
        for p in plates.sorted(by: { $0.area > $1.area }) where !used.contains(p.node) {
            let own = mounted[p.node] ?? []
            guard own.filter({ !(layer[p.node]?.contains($0) ?? false) }).count >= minComponents else { continue }
            // Smaller boards mounted on this one bring their own parts along.
            var group = Set([p.node]), queue = own
            while let m = queue.popLast() {
                if !used.contains(m), group.insert(m).inserted { queue += mounted[m] ?? [] }
            }
            let all = group.sorted()
            guard all.count < siblings.count else { continue }  // the parent already is the board
            used.formUnion(all)
            result.append(Suggestion(name: displayName(nodes[p.node].name), members: all))
        }
        return result
    }

    private static func plate(_ node: MeshModel.Node, _ index: Int) -> Plate? {
        guard node.part != nil else { return nil }
        let size = node.size
        let normal = size.z <= size.x && size.z <= size.y ? 2 : (size.y <= size.x ? 1 : 0)
        let sides = (0..<3).filter { $0 != normal }.map { size[$0] }
        let thickness = size[normal]
        guard thickness >= minThickness, thickness <= maxThickness, sides.min()! >= minWidth,
              thickness < 0.15 * sides.min()! else { return nil }
        return Plate(node: index, normal: normal, lo: node.boundsMin, hi: node.boundsMax, area: sides[0] * sides[1])
    }

    /// How well `part` sits on `plate`: the fraction of its outline inside the plate's outline,
    /// and whether it is a layer of the board (copper, mask, pads) rather than a component.
    private static func fit(_ part: MeshModel.Node, on plate: Plate) -> (Float, Bool)? {
        let n = plate.normal
        let axes = (0..<3).filter { $0 != n }
        let plateThickness = plate.hi[n] - plate.lo[n]
        let plateShort = min(plate.hi[axes[0]] - plate.lo[axes[0]], plate.hi[axes[1]] - plate.lo[axes[1]])
        // Touches the slab.
        let gap = max(part.boundsMin[n] - plate.hi[n], plate.lo[n] - part.boundsMax[n], 0)
        guard gap <= contactGap else { return nil }
        // Lies within the outline, allowing a margin for edge connectors.
        let margin = max(1, 0.05 * plateShort)
        var area: Float = 1, insideExpanded: Float = 1, inside: Float = 1
        for a in axes {
            let length = part.boundsMax[a] - part.boundsMin[a]
            func overlap(_ lo: Float, _ hi: Float) -> Float {
                length <= 0 ? (part.boundsMin[a] >= lo && part.boundsMax[a] <= hi ? 1 : 0)
                    : max(0, min(part.boundsMax[a], hi) - max(part.boundsMin[a], lo)) / length
            }
            insideExpanded *= overlap(plate.lo[a] - margin, plate.hi[a] + margin)
            inside *= overlap(plate.lo[a], plate.hi[a])
            area *= length
        }
        guard insideExpanded >= 0.8 else { return nil }
        let height = part.boundsMax[n] - part.boundsMin[n]
        let plateArea = plate.area
        let isLayer = height <= 1.1 * plateThickness && area >= 0.5 * plateArea && area <= 1.2 * plateArea
        if !isLayer {
            guard area <= 0.6 * plateArea, height <= 0.5 * plateShort else { return nil }
        }
        return (inside, isLayer)
    }

    private static func displayName(_ name: String) -> String {
        name.isEmpty ? "Board assembly" : "\(name) assembly"
    }
}
