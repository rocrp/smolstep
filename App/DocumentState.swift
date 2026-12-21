import Foundation
import simd

/// One row of the part tree: a model node or a user group.
final class TreeItem {
    let id: ExplodeKey
    let name: String
    let kind: Kind
    let children: [TreeItem]

    enum Kind { case assembly, part, group }

    init(id: ExplodeKey, name: String, kind: Kind, children: [TreeItem]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.children = children
    }
}

struct SectionSettings: Equatable {
    var enabled = false
    var axis = 2            // 0 x, 1 y, 2 z
    var position: Float = 0.5  // fraction of the displayed extent along the axis
    var flipped = false
}

/// View state of one open STEP file. Views register for changes with `observe`.
@MainActor
final class DocumentState {
    enum Change { case tree, scene, selection, model }

    private(set) var model: MeshModel
    private(set) var tree: [TreeItem] = []
    private(set) var groups: [PartGroup] = []
    private(set) var rigid: Set<ExplodeKey> = []
    private(set) var hidden: Set<ExplodeKey> = []
    var selection: Set<ExplodeKey> = [] {
        didSet {
            if selection != oldValue {
                selectionOrder.removeAll { !selection.contains($0) }
                let added = selection.filter { !selectionOrder.contains($0) }
                let sortedAdded = added.sorted { a, b in
                    switch (a, b) {
                    case (.node(let x), .node(let y)): return x < y
                    case (.node, .group): return true
                    case (.group, .node): return false
                    case (.group(let x), .group(let y)): return x.uuidString < y.uuidString
                    }
                }
                selectionOrder.append(contentsOf: sortedAdded)
                notify(.selection)
            }
        }
    }
    private(set) var selectionOrder: [ExplodeKey] = []
    var explode: Float = 0 { didSet { if explode != oldValue { notify(.scene) } } }
    var explodeAxis = ExplodeAxis.auto { didSet { if explodeAxis != oldValue { notify(.scene) } } }
    enum SelectionMode: String, CaseIterable {
        case body = "Body"
        case face = "Face"
        case edge = "Edge"
    }

    var showEdges = true { didSet { notify(.scene) } }
    var showGrid = true { didSet { notify(.scene) } }
    var displayMode: DisplayMode = .shadedWithEdges { didSet { notify(.scene) } }
    var selectionMode: SelectionMode = .body { didSet { notify(.selection) } }
    var selectedFaceIndex: Int? { didSet { notify(.selection) } }
    var keepBooleanTool: Bool = false { didSet { notify(.scene) } }
    var xray = false { didSet { notify(.scene) } }
    var section = SectionSettings() { didSet { if section != oldValue { notify(.scene) } } }

    // CAD editing session state (populated when an edit session is active)
    var canUndo = false { didSet { notify(.scene) } }
    var canRedo = false { didSet { notify(.scene) } }
    var isDirty = false { didSet { notify(.scene) } }
    var historyLabels: [String] = [] { didSet { notify(.scene) } }
    let featureHistory = FeatureHistory()
    var lastMeasurement: PartMeasurement? { didSet { notify(.selection) } }

    private var layout: ExplodeLayout
    private var observers: [(Change) -> Void] = []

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
        xray = UserDefaults.standard.bool(forKey: "debugXray")
        if UserDefaults.standard.object(forKey: "debugSection") != nil {
            section = SectionSettings(enabled: true, axis: UserDefaults.standard.integer(forKey: "debugSectionAxis"),
                                      position: UserDefaults.standard.float(forKey: "debugSection"),
                                      flipped: UserDefaults.standard.bool(forKey: "debugSectionFlip"))
        }
        #endif
    }

    /// Replaces the geometry after a CAD edit operation, preserving view settings.
    func applyEdit(_ result: EditResult, selectNodeId: Int? = nil) {
        canUndo = result.canUndo
        canRedo = result.canRedo
        isDirty = result.isDirty
        if let newModel = result.model {
            let oldCount = model.nodes.count
            let newCount = newModel.nodes.count
            let sameTopology = (oldCount == newCount)
            model = newModel
            if !sameTopology {
                groups = []
                rigid = []
                hidden = []
            }
            layout = ExplodeLayout(model: newModel, groups: groups)
            rebuildTree()
            if let target = selectNodeId, target >= 0, target < newCount {
                selection = [.node(target)]
            } else if newCount < oldCount {
                // Node indices were compacted after deletion/boolean; clear stale selection instead of jumping to wrong parts.
                selection = []
            } else {
                selection = selection.filter {
                    if case .node(let n) = $0 { return n < newCount }
                    if case .group = $0 { return sameTopology }
                    return false
                }
            }
            notify(.model)
            notify(.tree)
            notify(.scene)
            notify(.selection)
        }
    }

    // MARK: Saved state

    func savedState() -> SavedState {
        let paths = model.namePaths()
        func path(_ key: ExplodeKey) -> String? {
            switch key {
            case .node(let n): paths[n]
            case .group(let id): groups.first { $0.id == id }.map { "group:\($0.name)" }
            }
        }
        return SavedState(
            groups: groups.map { g in
                SavedState.Group(name: g.name, members: g.members.map { paths[$0] }, locked: rigid.contains(.group(g.id)))
            },
            locked: rigid.compactMap { key in if case .node(let n) = key { paths[n] } else { nil } }.sorted(),
            hidden: hidden.compactMap(path).sorted(),
            explode: explode, explodeAxis: explodeAxis.rawValue,
            section: .init(enabled: section.enabled, axis: section.axis, position: section.position,
                           flipped: section.flipped),
            showEdges: showEdges, xray: xray)
    }

    /// Applies saved state; entries whose paths no longer exist are dropped.
    func apply(_ saved: SavedState) {
        let paths = model.namePaths()
        let nodeOf = Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        groups = []
        var groupKeys = [String: ExplodeKey]()
        var locked = Set<ExplodeKey>()
        for g in saved.groups {
            let members = g.members.compactMap { nodeOf[$0] }
            guard members.count >= 2, Set(members.map { model.nodes[$0].parent }).count == 1 else { continue }
            let group = PartGroup(id: UUID(), name: g.name, members: members)
            groups.append(group)
            groupKeys["group:\(g.name)"] = .group(group.id)
            if g.locked { locked.insert(.group(group.id)) }
        }
        locked.formUnion(saved.locked.compactMap { nodeOf[$0] }.map { .node($0) })
        rigid = locked
        hidden = Set(saved.hidden.compactMap { groupKeys[$0] ?? nodeOf[$0].map { .node($0) } })
        layout = ExplodeLayout(model: model, groups: groups)
        rebuildTree()
        explode = min(max(saved.explode, 0), 1)
        explodeAxis = ExplodeAxis(rawValue: saved.explodeAxis) ?? .auto
        section = SectionSettings(enabled: saved.section.enabled, axis: min(max(saved.section.axis, 0), 2),
                                  position: min(max(saved.section.position, 0), 1), flipped: saved.section.flipped)
        showEdges = saved.showEdges
        xray = saved.xray
        notify(.tree)
        notify(.scene)
    }

    func observe(_ observer: @escaping (Change) -> Void) { observers.append(observer) }

    private func notify(_ change: Change) { for observer in observers { observer(change) } }

    // MARK: Derived scene

    var offsets: [SIMD3<Float>] { offsets(at: explode) }

    func offsets(at t: Float) -> [SIMD3<Float>] { layout.offsets(t: t, axis: explodeAxis, rigid: rigid) }

    /// Model nodes a tree key stands for (groups expand to their members).
    func nodes(for key: ExplodeKey) -> [Int] {
        switch key {
        case .node(let n): [n]
        case .group(let id): groups.first { $0.id == id }?.members ?? []
        }
    }

    /// The innermost group containing `node` or one of its ancestors.
    func groupKey(containing node: Int) -> ExplodeKey? {
        var current: Int? = node
        while let n = current {
            if let g = groups.first(where: { $0.members.contains(n) }) { return .group(g.id) }
            current = model.nodes[n].parent
        }
        return nil
    }

    var selectedNodes: Set<Int> { Set(selection.flatMap { nodes(for: $0) }) }

    /// Per-node flags with subtree propagation (nodes are in pre-order, parents first).
    private func subtreeFlags(_ roots: Set<Int>) -> [Bool] {
        var flags = Array(repeating: false, count: model.nodes.count)
        for i in model.nodes.indices {
            flags[i] = roots.contains(i) || (model.nodes[i].parent.map { flags[$0] } ?? false)
        }
        return flags
    }

    func sceneState(offsets: [SIMD3<Float>]) -> SceneState {
        let hiddenFlags = subtreeFlags(Set(hidden.flatMap { nodes(for: $0) }))
        let sel = selectedNodes
        var gizmoCenter: SIMD3<Float>?
        if !sel.isEmpty {
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            for n in sel where n < offsets.count {
                lo = simd_min(lo, model.nodes[n].boundsMin + offsets[n])
                hi = simd_max(hi, model.nodes[n].boundsMax + offsets[n])
            }
            if lo.x.isFinite { gizmoCenter = (lo + hi) * 0.5 }
        }
        return SceneState(offsets: offsets, hidden: hiddenFlags, highlighted: subtreeFlags(sel), xray: xray,
                          showEdges: showEdges, showGrid: showGrid, displayMode: displayMode,
                          gizmoCenter: gizmoCenter,
                          sectionPlane: sectionPlane(offsets: offsets, hidden: hiddenFlags))
    }

    /// World bounds of visible parts as currently displayed (exploded).
    func displayedBounds(offsets: [SIMD3<Float>], hidden: [Bool]? = nil) -> (SIMD3<Float>, SIMD3<Float>) {
        let hidden = hidden ?? subtreeFlags(Set(self.hidden.flatMap { nodes(for: $0) }))
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for (i, node) in model.nodes.enumerated() where node.part != nil && !hidden[i] {
            lo = simd_min(lo, node.boundsMin + offsets[i])
            hi = simd_max(hi, node.boundsMax + offsets[i])
        }
        return lo.x.isFinite ? (lo, hi) : (model.boundsMin, model.boundsMax)
    }

    /// Section plane position in millimetres and the range it can take.
    func sectionCoordinate(offsets: [SIMD3<Float>]) -> (value: Float, low: Float, high: Float) {
        let (lo, hi) = displayedBounds(offsets: offsets)
        let low = lo[section.axis], high = hi[section.axis]
        return (low + section.position * (high - low), low, high)
    }

    private func sectionPlane(offsets: [SIMD3<Float>], hidden: [Bool]) -> SIMD4<Float>? {
        guard section.enabled else { return nil }
        let (lo, hi) = displayedBounds(offsets: offsets, hidden: hidden)
        let at = lo[section.axis] + section.position * (hi[section.axis] - lo[section.axis])
        var normal = SIMD3<Float>(repeating: 0)
        normal[section.axis] = section.flipped ? 1 : -1  // default keeps the low side
        return SIMD4(normal, -normal[section.axis] * at)
    }

    /// Size of the selection, or of the whole model.
    var selectionSize: (title: String, size: SIMD3<Float>) {
        let nodes = selectedNodes
        guard !nodes.isEmpty else { return ("Overall", model.boundsMax - model.boundsMin) }
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for n in nodes {
            lo = simd_min(lo, model.nodes[n].boundsMin)
            hi = simd_max(hi, model.nodes[n].boundsMax)
        }
        let title = selection.count == 1 ? name(of: selection.first!) : "\(selection.count) items"
        return (title, hi - lo)
    }

    func name(of key: ExplodeKey) -> String {
        switch key {
        case .node(let n):
            let node = model.nodes[n]
            return node.name.isEmpty ? (node.part == nil ? "Assembly" : "Part") : node.name
        case .group(let id):
            return groups.first { $0.id == id }?.name ?? "Group"
        }
    }

    // MARK: Visibility

    func isHidden(_ key: ExplodeKey) -> Bool { hidden.contains(key) }
    var hasHiddenParts: Bool { !hidden.isEmpty }

    func setHidden(_ keys: Set<ExplodeKey>, _ hide: Bool) {
        if hide { hidden.formUnion(keys) } else { hidden.subtract(keys) }
        notify(.tree)
        notify(.scene)
    }

    /// Hides everything except the given keys (and their subtrees and ancestors).
    func isolate(_ keys: Set<ExplodeKey>) {
        let keep = Set(keys.flatMap { nodes(for: $0) })
        var keepWithAncestors = keep
        for n in keep {
            var p = model.nodes[n].parent
            while let q = p { keepWithAncestors.insert(q); p = model.nodes[q].parent }
        }
        let keptSubtree = subtreeFlags(keep)
        hidden = Set(model.nodes.indices.filter { i in
            !keptSubtree[i] && !keepWithAncestors.contains(i)
                && (model.nodes[i].parent.map { keepWithAncestors.contains($0) } ?? true)
        }.map { ExplodeKey.node($0) })
        notify(.tree)
        notify(.scene)
    }

    func showAll() {
        hidden = []
        notify(.tree)
        notify(.scene)
    }

    // MARK: Groups and locks

    /// Selected nodes bucketed by parent, for buckets that can form a group (two or more
    /// ungrouped siblings). Empty when the selection holds a group or an already grouped node.
    var groupableSelection: [[Int]] {
        let nodes = selection.compactMap { key -> Int? in if case .node(let n) = key { n } else { nil } }
        guard nodes.count == selection.count,
              !nodes.contains(where: { n in groups.contains { $0.members.contains(n) } }) else { return [] }
        return Dictionary(grouping: nodes) { model.nodes[$0].parent ?? -1 }.values
            .filter { $0.count >= 2 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// Groups the selection; a selection spanning several assemblies makes one group in each.
    func groupSelection() {
        let buckets = groupableSelection
        guard !buckets.isEmpty else { return }
        let keys = buckets.map { addGroup(name: "Group \(groups.count + 1)", members: $0) }
        groupsChanged()
        selection = Set(keys)
    }

    /// Groups every circuit board with the parts mounted on it (see SmartGroup). Returns the
    /// number of groups made.
    @discardableResult
    func smartGroup() -> Int {
        let taken = Set(groups.flatMap(\.members))
        // Assemblies that already are a board explode as one without help.
        let boardParents = Set(layout.boards)
        let children = model.children.enumerated().map { boardParents.contains($0) ? [] : $1 }
        let suggestions = SmartGroup.suggest(nodes: model.nodes, children: children, roots: model.roots,
                                             excluding: taken)
        guard !suggestions.isEmpty else { return 0 }
        let keys = suggestions.map { addGroup(name: $0.name, members: $0.members) }
        groupsChanged()
        selection = Set(keys)
        return keys.count
    }

    private func addGroup(name: String, members: [Int]) -> ExplodeKey {
        let group = PartGroup(id: UUID(), name: name, members: members)
        groups.append(group)
        rigid.insert(.group(group.id))  // new groups are locked
        return .group(group.id)
    }

    /// Selects every part that is an instance of, or named like, a selected part
    /// ("Screw 1" … "Screw 8", "CapC1" … "CapC20").
    func selectSimilar() {
        let selected = selectedNodes.filter { model.nodes[$0].part != nil }
        let parts = Set(selected.compactMap { model.nodes[$0].part })
        let stems = Set(selected.map { Self.nameStem(model.nodes[$0].name) }.filter { !$0.isEmpty })
        let matches = model.nodes.indices.filter { i in
            let node = model.nodes[i]
            guard let part = node.part else { return false }
            return parts.contains(part) || stems.contains(Self.nameStem(node.name))
        }
        selection = Set(matches.map { .node($0) })
    }

    /// A part name without its trailing number and separators: "Screw M3 (2)" -> "Screw M3".
    static func nameStem(_ name: String) -> String {
        var s = Substring(name)
        while let last = s.last, last.isNumber || " _-#.()[]:".contains(last) { s = s.dropLast() }
        return String(s)
    }

    func ungroup(_ id: UUID) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        groups.removeAll { $0.id == id }
        rigid.remove(.group(id))
        hidden.remove(.group(id))
        groupsChanged()
        selection = Set(group.members.map { .node($0) })
    }

    func canLock(_ key: ExplodeKey) -> Bool {
        switch key {
        case .group: true
        case .node(let n): !model.children[n].isEmpty
        }
    }

    func isLocked(_ key: ExplodeKey) -> Bool { rigid.contains(key) }

    func toggleLock(_ key: ExplodeKey) {
        if rigid.contains(key) { rigid.remove(key) } else { rigid.insert(key) }
        notify(.tree)
        notify(.scene)
    }

    private func groupsChanged() {
        layout = ExplodeLayout(model: model, groups: groups)
        rebuildTree()
        notify(.tree)
        notify(.scene)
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
            TreeItem(id: .node(n), name: name(of: .node(n)), kind: model.nodes[n].part == nil ? .assembly : .part,
                     children: items(for: model.children[n]))
        }
        tree = items(for: model.roots)
    }
}
