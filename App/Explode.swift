import Foundation
import simd

/// A node of the explode hierarchy: a model node, or a user group of sibling model nodes.
enum ExplodeKey: Hashable, Sendable {
    case node(Int)
    case group(UUID)
}

/// User grouping: sibling nodes that explode as one block (unless unlocked).
struct PartGroup: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var members: [Int]  // model node indices, all children of the same parent
}

enum ExplodeAxis: String, CaseIterable, Identifiable, Sendable {
    case auto, x, y, z
    var id: Self { self }
    var vector: SIMD3<Float>? {
        switch self {
        case .auto: nil
        case .x: SIMD3(1, 0, 0)
        case .y: SIMD3(0, 1, 0)
        case .z: SIMD3(0, 0, 1)
        }
    }
}

/// Hierarchy-aware explode (docs/decisions.md 5 and 14).
///
/// Each node moves away from its parent's center by `t * k * (center - parentCenter)`, and
/// offsets accumulate down the tree, so every level separates at once and sub-assemblies spread
/// around their own centers. Locked (rigid) nodes keep their descendants in place relative to
/// themselves. A child sitting at its parent's center moves along its thinnest axis instead.
struct ExplodeLayout {
    static let spread: Float = 1.5  // k
    static let concentricTolerance: Float = 0.05  // fraction of the parent's diagonal

    private struct Item {
        var key: ExplodeKey
        var center: SIMD3<Float>
        var size: SIMD3<Float>
        var children: [Int]  // indices into items
        var modelNodes: [Int]  // model nodes this item stands for directly (one, or none for a group)
        var board: Board?
    }

    /// A populated circuit board: an assembly whose children are a thin plate (plus its copper,
    /// pad and via layers) and small components on either side of it.
    private struct Board {
        var layers: Set<Int>  // child items that form the board itself and stay put
        var normal: SIMD3<Float>
        var center: SIMD3<Float>
        var lift: Float  // base distance components travel along the normal
    }

    private var items: [Item] = []
    private var roots: [Int] = []
    private let nodeCount: Int

    /// Model nodes detected as populated boards. Nested boards are locked by default.
    private(set) var boards: [Int] = []

    init(model: MeshModel, groups: [PartGroup]) {
        self.init(nodes: model.nodes, groups: groups)
    }

    init(nodes: [MeshModel.Node], groups: [PartGroup]) {
        nodeCount = nodes.count
        var itemOfNode = [Int: Int]()
        for (index, node) in nodes.enumerated() {
            itemOfNode[index] = items.count
            items.append(Item(key: .node(index), center: node.center, size: node.size, children: [], modelNodes: [index]))
        }
        for (index, node) in nodes.enumerated() {
            if let parent = node.parent { items[parent].children.append(index) } else { roots.append(index) }
        }
        for group in groups where !group.members.isEmpty {
            let parents = Set(group.members.map { nodes[$0].parent })
            guard parents.count == 1, let parentNode = parents.first else { continue }  // siblings only
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            for m in group.members {
                lo = simd_min(lo, nodes[m].boundsMin)
                hi = simd_max(hi, nodes[m].boundsMax)
            }
            let groupItem = items.count
            let memberItems = group.members.compactMap { itemOfNode[$0] }
            items.append(Item(key: .group(group.id), center: (lo + hi) / 2, size: hi - lo, children: memberItems,
                              modelNodes: []))
            let members = Set(memberItems)
            if let parentNode {
                items[parentNode].children.removeAll { members.contains($0) }
                items[parentNode].children.append(groupItem)
            } else {
                roots.removeAll { members.contains($0) }
                roots.append(groupItem)
            }
        }
        for index in items.indices {
            items[index].board = Self.detectBoard(items, index)
            if items[index].board != nil, case .node(let n) = items[index].key { boards.append(n) }
        }
    }

    private static func detectBoard(_ items: [Item], _ index: Int) -> Board? {
        let parent = items[index]
        guard parent.children.count >= 3 else { return nil }
        // The board is the child with the largest footprint that is a thin plate.
        var best: (child: Int, normal: SIMD3<Float>, area: Float)?
        for child in parent.children {
            let size = items[child].size
            let normal = thinnestAxis(size)
            let thickness = simd_dot(size, normal)
            let inPlane = size - normal * thickness
            let sides = [inPlane.x, inPlane.y, inPlane.z].filter { $0 > 0 }.sorted()
            guard sides.count == 2, thickness < 0.15 * sides[0] else { continue }
            let area = sides[0] * sides[1]
            if area > best?.area ?? 0 { best = (child, normal, area) }
        }
        guard let (boardChild, normal, area) = best else { return nil }
        // The whole assembly must be flat relative to the board, and the board must dominate it.
        let parentThickness = simd_dot(parent.size, normal)
        let parentInPlane = parent.size - normal * parentThickness
        let parentSides = [parentInPlane.x, parentInPlane.y, parentInPlane.z].filter { $0 > 0 }.sorted()
        guard parentSides.count == 2, area >= 0.5 * parentSides[0] * parentSides[1],
              parentThickness < 0.5 * parentSides[0] else { return nil }
        let board = items[boardChild]
        let boardThickness = simd_dot(board.size, normal)
        var layers: Set<Int> = [boardChild]
        for child in parent.children where child != boardChild {
            let size = items[child].size
            let along = simd_dot(size, normal)
            let footprint = size - normal * along
            let sides = [footprint.x, footprint.y, footprint.z].filter { $0 > 0 }
            let childArea = sides.count == 2 ? sides[0] * sides[1] : 0
            if along <= boardThickness * 1.5, childArea >= 0.5 * area { layers.insert(child) }
        }
        guard parent.children.count - layers.count >= 2 else { return nil }
        let diagonal = simd_length(board.size - normal * boardThickness)
        return Board(layers: layers, normal: normal, center: board.center, lift: 0.25 * diagonal)
    }

    /// World-space displacement for every model node.
    func offsets(t: Float, axis: ExplodeAxis, rigid: Set<ExplodeKey>) -> [SIMD3<Float>] {
        var result = Array(repeating: SIMD3<Float>(repeating: 0), count: nodeCount)
        guard t > 0 else { return result }
        // Several roots explode around their common center, like children of an implicit root.
        let rootCenter: SIMD3<Float>
        let rootSize: SIMD3<Float>
        do {
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            for r in roots {
                lo = simd_min(lo, items[r].center - items[r].size / 2)
                hi = simd_max(hi, items[r].center + items[r].size / 2)
            }
            rootCenter = (lo + hi) / 2
            rootSize = hi - lo
        }
        var stack: [(item: Int, offset: SIMD3<Float>)] = []
        for r in roots {
            let own = roots.count > 1
                ? direction(of: items[r], parentCenter: rootCenter, parentSize: rootSize, axis: axis) * (t * Self.spread)
                : .zero
            stack.append((r, own))
        }
        while let (index, offset) = stack.popLast() {
            let item = items[index]
            for node in item.modelNodes { result[node] = offset }
            let locked = rigid.contains(item.key)
            for child in item.children {
                let own: SIMD3<Float>
                if locked {
                    own = .zero
                } else if axis == .auto, let board = item.board {
                    own = boardDirection(of: items[child], child: child, board: board) * (t * Self.spread)
                } else {
                    own = direction(of: items[child], parentCenter: item.center, parentSize: item.size, axis: axis)
                        * (t * Self.spread)
                }
                stack.append((child, offset + own))
            }
        }
        return result
    }

    private func direction(of item: Item, parentCenter: SIMD3<Float>, parentSize: SIMD3<Float>,
                           axis: ExplodeAxis) -> SIMD3<Float> {
        var v = item.center - parentCenter
        if let a = axis.vector { v = a * simd_dot(v, a) }
        let parentDiagonal = simd_length(parentSize)
        guard simd_length(v) < Self.concentricTolerance * parentDiagonal else { return v }
        // Concentric (a board inside a case, a pin in its hole): push along the thin direction.
        let fallback = axis.vector ?? Self.thinnestAxis(item.size)
        let sign: Float = simd_dot(v, fallback) < 0 ? -1 : 1
        return fallback * sign * 0.25 * parentDiagonal
    }

    /// Board layers stay; components lift off their side of the board, all by the same base
    /// distance plus their height, so top parts go up and bottom parts go down without
    /// sliding sideways.
    private func boardDirection(of item: Item, child: Int, board: Board) -> SIMD3<Float> {
        guard !board.layers.contains(child) else { return .zero }
        let height = simd_dot(item.center - board.center, board.normal)
        let side: Float = height < 0 ? -1 : 1
        return board.normal * side * (board.lift + abs(height))
    }

    static func thinnestAxis(_ size: SIMD3<Float>) -> SIMD3<Float> {
        if size.z <= size.x && size.z <= size.y { return SIMD3(0, 0, 1) }
        return size.y <= size.x ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
    }
}
