import AppKit

/// Sidebar: the assembly tree, with groups, lock and visibility state.
@MainActor
final class PartTreeViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    var document: DocumentState? {
        didSet {
            reload(expand: true)
            document?.observe { [weak self] change in
                switch change {
                case .tree: self?.reload(expand: false)
                case .selection: self?.syncSelection()
                case .scene: break
                }
            }
        }
    }

    private let outline = NSOutlineView()
    private var syncing = false
    private static let dragType = NSPasteboard.PasteboardType("dev.rocry.smolstep.tree-item")
    private var draggedNodes = Set<Int>()

    override func loadView() {
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.allowsMultipleSelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.autosaveExpandedItems = false
        outline.registerForDraggedTypes([Self.dragType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
    }

    private func reload(expand: Bool) {
        let expanded = expandedKeys()
        outline.reloadData()
        guard let document else { return }
        if expand {
            for root in document.tree { outline.expandItem(root) }
        } else {
            restore(expanded, in: document.tree)
        }
        syncSelection()
    }

    private func expandedKeys() -> Set<ExplodeKey> {
        var keys = Set<ExplodeKey>()
        for row in 0..<outline.numberOfRows {
            if let item = outline.item(atRow: row) as? TreeItem, outline.isItemExpanded(item) { keys.insert(item.id) }
        }
        return keys
    }

    private func restore(_ keys: Set<ExplodeKey>, in items: [TreeItem]) {
        for item in items where keys.contains(item.id) {
            outline.expandItem(item)
            restore(keys, in: item.children)
        }
    }

    private func syncSelection() {
        guard let document else { return }
        syncing = true
        defer { syncing = false }
        // Reveal selected items (for picks in the 3D view) by expanding their ancestors.
        var rows = IndexSet()
        func visit(_ items: [TreeItem], ancestors: [TreeItem]) {
            for item in items {
                if document.selection.contains(item.id) {
                    for a in ancestors { outline.expandItem(a) }
                }
                visit(item.children, ancestors: ancestors + [item])
            }
        }
        visit(document.tree, ancestors: [])
        for row in 0..<outline.numberOfRows {
            if let item = outline.item(atRow: row) as? TreeItem, document.selection.contains(item.id) { rows.insert(row) }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first { outline.scrollRowToVisible(first) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? TreeItem)?.children.count ?? document?.tree.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? TreeItem)?.children[index] ?? document!.tree[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? TreeItem)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? TreeItem, let document else { return nil }
        let cell = outlineView.makeView(withIdentifier: .init("cell"), owner: self) as? TreeCell ?? TreeCell()
        cell.identifier = .init("cell")
        cell.configure(item, locked: document.isLocked(item.id), hidden: document.isHidden(item.id))
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, let document else { return }
        document.selection = Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? TreeItem)?.id })
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        // The pasteboard only identifies the drag type. Node indices are local to this document.
        let writer = NSPasteboardItem()
        writer.setData(Data(), forType: Self.dragType)
        return writer
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        guard let document, let items = draggedItems as? [TreeItem] else { return }
        draggedNodes = Set(items.flatMap { document.nodes(for: $0.id) })
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggedNodes.removeAll()
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard info.draggingSource as? NSOutlineView === outline, let document else { return [] }
        // A part row stands for its container. Highlight that container even over a gap,
        // so the drop never promises to reorder siblings.
        var target = item as? TreeItem
        if let row = target, row.kind == .part { target = outline.parent(forItem: row) as? TreeItem }
        guard document.canMove(draggedNodes, to: target?.id) else { return [] }
        outline.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        guard info.draggingSource as? NSOutlineView === outline, let document else { return false }
        return document.move(draggedNodes, to: (item as? TreeItem)?.id)
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let document else { return }
        // Right-click on an unselected row acts on that row only.
        let clicked = outline.clickedRow
        if clicked >= 0, !outline.selectedRowIndexes.contains(clicked),
           let item = outline.item(atRow: clicked) as? TreeItem {
            document.selection = [item.id]
        }
        guard !document.selection.isEmpty else { return }
        let hidden = document.selection.allSatisfy { document.isHidden($0) }
        menu.addItem(NSMenuItem(title: hidden ? "Show" : "Hide", action: #selector(toggleHidden(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Isolate", action: #selector(DocumentWindowController.isolateSelection(_:)),
                                keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Select Similar Parts",
                                action: #selector(DocumentWindowController.selectSimilar(_:)), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Group", action: #selector(DocumentWindowController.groupSelection(_:)),
                                keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Ungroup", action: #selector(DocumentWindowController.ungroupSelection(_:)),
                                keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Lock (Explode as One)", action: #selector(DocumentWindowController.toggleLock(_:)),
                                keyEquivalent: ""))
        for item in menu.items where item.action == #selector(toggleHidden(_:)) { item.target = self }
    }

    @objc private func toggleHidden(_ sender: Any?) {
        guard let document else { return }
        let hidden = document.selection.allSatisfy { document.isHidden($0) }
        document.setHidden(document.selection, !hidden)
    }
}

/// Tree row: icon, name, lock and hidden badges.
private final class TreeCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badges = NSImageView()

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        badges.contentTintColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, label, badges])
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = label
        imageView = icon
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: TreeItem, locked: Bool, hidden: Bool) {
        let symbol = switch item.kind {
        case .assembly: "square.stack.3d.up"
        case .part: "cube"
        case .group: "square.on.square.dashed"
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        label.stringValue = item.name
        label.textColor = hidden ? .tertiaryLabelColor : .labelColor
        let badge = hidden ? "eye.slash" : locked ? "lock.fill" : nil
        badges.image = badge.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        badges.isHidden = badge == nil
        badges.toolTip = hidden ? "Hidden" : locked ? "Moves as one block when exploding" : nil
    }
}
