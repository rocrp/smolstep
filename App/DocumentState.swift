import Foundation
import Observation
import simd

/// One row of the part tree: a model node or a user group.
struct TreeItem: Identifiable, Hashable {
    let id: ExplodeKey
    let name: String
    let kind: Kind
    let children: [TreeItem]?

    enum Kind { case assembly, part, group }
}

/// View state of one open STEP file.
@MainActor
@Observable
final class DocumentState {
    let model: MeshModel
    private(set) var tree: [TreeItem] = []
    private(set) var groups: [PartGroup] = []
    var rigid: Set<ExplodeKey> = []
    var selection: Set<ExplodeKey> = []
    var explode: Float = 0
    var explodeAxis = ExplodeAxis.auto
    var showEdges = true
    private var layout: ExplodeLayout

    init(model: MeshModel) {
        self.model = model
        layout = ExplodeLayout(model: model, groups: [])
        // A board inside a larger assembly moves as one block by default.
        rigid = Set(layout.boards.filter { model.nodes[$0].parent != nil }.map { .node($0) })
        rebuildTree()
        #if DEBUG
        // Screenshot hook: `open SmolStep.app --args -debugExplode 0.6 -debugExplodeAxis z`
        explode = UserDefaults.standard.float(forKey: "debugExplode")
        explodeAxis = ExplodeAxis(rawValue: UserDefaults.standard.string(forKey: "debugExplodeAxis") ?? "") ?? .auto
        #endif
    }

    var offsets: [SIMD3<Float>] { layout.offsets(t: explode, axis: explodeAxis, rigid: rigid) }

    /// Model nodes covered by the selection (groups expand to their members).
    var selectedNodes: Set<Int> {
        var nodes = Set<Int>()
        for key in selection {
            switch key {
            case .node(let n): nodes.insert(n)
            case .group(let id): nodes.formUnion(groups.first { $0.id == id }?.members ?? [])
            }
        }
        return nodes
    }

    /// World bounds of the selection, or of the whole model.
    var selectionBounds: (title: String, size: SIMD3<Float>) {
        let nodes = selectedNodes
        guard !nodes.isEmpty else { return ("Overall", model.boundsMax - model.boundsMin) }
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for n in nodes {
            lo = simd_min(lo, model.nodes[n].boundsMin)
            hi = simd_max(hi, model.nodes[n].boundsMax)
        }
        let title = nodes.count == 1 ? displayName(nodes.first!) : "\(nodes.count) items"
        return (title, hi - lo)
    }

    func displayName(_ node: Int) -> String {
        let n = model.nodes[node]
        return n.name.isEmpty ? (n.part == nil ? "Assembly" : "Part") : n.name
    }

    // MARK: Groups and locks

    /// Siblings that can form a group: at least two selected nodes with the same parent.
    var groupableSelection: [Int]? {
        let nodes = selection.compactMap { key -> Int? in if case .node(let n) = key { n } else { nil } }
        guard nodes.count >= 2, nodes.count == selection.count,
              Set(nodes.map { model.nodes[$0].parent }).count == 1,
              !nodes.contains(where: { n in groups.contains { $0.members.contains(n) } }) else { return nil }
        return nodes.sorted()
    }

    func groupSelection() {
        guard let members = groupableSelection else { return }
        let group = PartGroup(id: UUID(), name: "Group \(groups.count + 1)", members: members)
        groups.append(group)
        rigid.insert(.group(group.id))  // new groups are locked
        selection = [.group(group.id)]
        groupsChanged()
    }

    func ungroup(_ id: UUID) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        groups.removeAll { $0.id == id }
        rigid.remove(.group(id))
        selection = Set(group.members.map { .node($0) })
        groupsChanged()
    }

    func canLock(_ key: ExplodeKey) -> Bool {
        switch key {
        case .group: true
        case .node(let n): !model.children[n].isEmpty
        }
    }

    func toggleLock(_ key: ExplodeKey) {
        if rigid.contains(key) { rigid.remove(key) } else { rigid.insert(key) }
        rebuildTree()
    }

    private func groupsChanged() {
        layout = ExplodeLayout(model: model, groups: groups)
        rebuildTree()
    }

    private func rebuildTree() {
        var groupOf = [Int: PartGroup]()
        for g in groups { for m in g.members { groupOf[m] = g } }
        func items(for nodes: [Int]) -> [TreeItem] {
            var result: [TreeItem] = []
            var emitted = Set<UUID>()
            for n in nodes {
                if let g = groupOf[n] {
                    guard emitted.insert(g.id).inserted else { continue }
                    result.append(TreeItem(id: .group(g.id), name: g.name, kind: .group,
                                           children: g.members.map { item(for: $0) }))
                } else {
                    result.append(item(for: n))
                }
            }
            return result
        }
        func item(for n: Int) -> TreeItem {
            let kids = items(for: model.children[n])
            return TreeItem(id: .node(n), name: displayName(n), kind: model.nodes[n].part == nil ? .assembly : .part,
                            children: kids.isEmpty ? nil : kids)
        }
        tree = items(for: model.roots)
    }
}
