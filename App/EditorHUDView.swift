import AppKit

/// Shapr3D-inspired floating frosted-glass HUD overlaid directly on the 3D viewport:
/// - Left vertical tool rail (Select, Sketch, Add, Transform, Tools, Pattern, Measure)
/// - Popout contextual submenu right next to the active rail category
/// - Top-left compact Undo / Redo / Active Tool pill
/// - Top-right compact View Preset pill (Iso, Top, Front, Right, Fit, Grid, Edges)
/// - Bottom contextual action bar that adapts to 0 / 1 / 2 selected parts
@MainActor
final class EditorHUDView: NSView {
    enum ToolCategory: String, CaseIterable {
        case select = "Select"
        case sketch = "Sketch"
        case add = "Add"
        case transform = "Transform"
        case tools = "Tools"
        case pattern = "Pattern"
        case measure = "Measure"

        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .sketch: "pencil.and.outline"
            case .add: "plus.square.on.square"
            case .transform: "arrow.up.and.down.and.arrow.left.and.right"
            case .tools: "wrench.and.screwdriver"
            case .pattern: "square.grid.2x2"
            case .measure: "ruler"
            }
        }
    }

    struct ActionItem {
        let title: String
        let symbol: String
        let shortcut: String
        let id: String
    }

    var onAction: ((String) -> Void)?

    private let railBox = NSVisualEffectView()
    private let railStack = NSStackView()
    private var railButtons: [ToolCategory: NSButton] = [:]

    private let submenuBox = NSVisualEffectView()
    private let submenuTitle = NSTextField(labelWithString: "")
    private let submenuStack = NSStackView()
    private var openCategory: ToolCategory?

    private let topLeftBox = NSVisualEffectView()
    private let undoButton = NSButton()
    private let redoButton = NSButton()
    private let modeLabel = NSTextField(labelWithString: "Select")

    private let topRightBox = NSVisualEffectView()
    private let contextBox = NSVisualEffectView()
    private let contextStack = NSStackView()

    private var selectedCount = 0
    private var canUndo = false
    private var canRedo = false
    private var showGrid = true
    private var showEdges = true
    private var gridButton: NSButton?
    private var edgesButton: NSButton?

    private var submenuTopConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupRail()
        setupSubmenu()
        setupTopLeft()
        setupTopRight()
        setupContextBar()
        updateState(selectionCount: 0, canUndo: false, canRedo: false, showGrid: true, showEdges: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Pass-through hit testing so empty areas of the HUD never block 3D orbit/pan/pick.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for panel in [railBox, submenuBox, topLeftBox, topRightBox, contextBox] where !panel.isHidden {
            if panel.frame.contains(local) {
                return super.hitTest(point)
            }
        }
        return nil
    }

    private func stylePanel(_ v: NSVisualEffectView, cornerRadius: CGFloat = 12) {
        v.material = .popover
        v.blendingMode = .withinWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.borderWidth = 0.75
        v.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        v.shadow = NSShadow()
        v.layer?.shadowColor = NSColor.black.cgColor
        v.layer?.shadowOpacity = 0.14
        v.layer?.shadowRadius = 8
        v.layer?.shadowOffset = CGSize(width: 0, height: -2)
        v.translatesAutoresizingMaskIntoConstraints = false
    }

    private func makePillButton(_ title: String, symbol: String? = nil, actionID: String, compact: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(hudButtonClicked(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(actionID)
        b.bezelStyle = .rounded
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 7
        b.font = .systemFont(ofSize: compact ? 11.5 : 12, weight: .medium)
        b.contentTintColor = .labelColor
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            b.image = img
            b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            b.imageScaling = .scaleProportionallyDown
        }
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.heightAnchor.constraint(equalToConstant: compact ? 26 : 28).isActive = true
        return b
    }

    private func setupRail() {
        stylePanel(railBox, cornerRadius: 14)
        railStack.orientation = .vertical
        railStack.spacing = 4
        railStack.alignment = .centerX
        railStack.edgeInsets = NSEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        railStack.translatesAutoresizingMaskIntoConstraints = false

        for cat in ToolCategory.allCases {
            let b = NSButton(title: cat.rawValue, target: self, action: #selector(railClicked(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(cat.rawValue)
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 9
            b.image = NSImage(systemSymbolName: cat.symbol, accessibilityDescription: cat.rawValue)
            b.imagePosition = .imageAbove
            b.font = .systemFont(ofSize: 9.5, weight: .medium)
            b.contentTintColor = .labelColor
            b.toolTip = cat.rawValue
            b.widthAnchor.constraint(equalToConstant: 56).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            railButtons[cat] = b
            railStack.addArrangedSubview(b)
        }

        railBox.addSubview(railStack)
        addSubview(railBox)
        NSLayoutConstraint.activate([
            railStack.leadingAnchor.constraint(equalTo: railBox.leadingAnchor),
            railStack.trailingAnchor.constraint(equalTo: railBox.trailingAnchor),
            railStack.topAnchor.constraint(equalTo: railBox.topAnchor),
            railStack.bottomAnchor.constraint(equalTo: railBox.bottomAnchor),
            railBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            railBox.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func setupSubmenu() {
        stylePanel(submenuBox, cornerRadius: 12)
        submenuBox.isHidden = true

        submenuTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        submenuTitle.textColor = .secondaryLabelColor
        submenuTitle.translatesAutoresizingMaskIntoConstraints = false

        submenuStack.orientation = .vertical
        submenuStack.alignment = .leading
        submenuStack.spacing = 2
        submenuStack.translatesAutoresizingMaskIntoConstraints = false

        submenuBox.addSubview(submenuTitle)
        submenuBox.addSubview(submenuStack)
        addSubview(submenuBox)

        let top = submenuBox.topAnchor.constraint(equalTo: railBox.topAnchor, constant: 0)
        submenuTopConstraint = top
        NSLayoutConstraint.activate([
            top,
            submenuBox.leadingAnchor.constraint(equalTo: railBox.trailingAnchor, constant: 8),
            submenuBox.widthAnchor.constraint(equalToConstant: 210),
            submenuTitle.topAnchor.constraint(equalTo: submenuBox.topAnchor, constant: 10),
            submenuTitle.leadingAnchor.constraint(equalTo: submenuBox.leadingAnchor, constant: 12),
            submenuStack.topAnchor.constraint(equalTo: submenuTitle.bottomAnchor, constant: 6),
            submenuStack.leadingAnchor.constraint(equalTo: submenuBox.leadingAnchor, constant: 6),
            submenuStack.trailingAnchor.constraint(equalTo: submenuBox.trailingAnchor, constant: -6),
            submenuStack.bottomAnchor.constraint(equalTo: submenuBox.bottomAnchor, constant: -8),
        ])
    }

    private func setupTopLeft() {
        stylePanel(topLeftBox, cornerRadius: 10)
        undoButton.isBordered = false
        undoButton.target = self
        undoButton.action = #selector(hudButtonClicked(_:))
        undoButton.identifier = NSUserInterfaceItemIdentifier("undo")
        undoButton.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo")
        undoButton.toolTip = "Undo (⌘Z)"

        redoButton.isBordered = false
        redoButton.target = self
        redoButton.action = #selector(hudButtonClicked(_:))
        redoButton.identifier = NSUserInterfaceItemIdentifier("redo")
        redoButton.image = NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "Redo")
        redoButton.toolTip = "Redo (⇧⌘Z)"

        let sep = NSBox()
        sep.boxType = .separator
        sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
        sep.heightAnchor.constraint(equalToConstant: 16).isActive = true

        modeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        modeLabel.textColor = .labelColor

        let stack = NSStackView(views: [undoButton, redoButton, sep, modeLabel])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        topLeftBox.addSubview(stack)
        addSubview(topLeftBox)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: topLeftBox.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: topLeftBox.trailingAnchor),
            stack.topAnchor.constraint(equalTo: topLeftBox.topAnchor),
            stack.bottomAnchor.constraint(equalTo: topLeftBox.bottomAnchor),
            topLeftBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            topLeftBox.topAnchor.constraint(equalTo: topAnchor, constant: 12),
        ])
    }

    private func setupTopRight() {
        stylePanel(topRightBox, cornerRadius: 10)
        let iso = makePillButton("Iso", actionID: "view_iso", compact: true)
        let top = makePillButton("Top", actionID: "view_top", compact: true)
        let front = makePillButton("Front", actionID: "view_front", compact: true)
        let right = makePillButton("Right", actionID: "view_right", compact: true)
        let fit = makePillButton("", symbol: "viewfinder", actionID: "view_fit", compact: true)
        fit.toolTip = "Fit Model (⌘0)"
        let g = makePillButton("", symbol: "grid", actionID: "toggle_grid", compact: true)
        g.toolTip = "Toggle Ground Grid"
        gridButton = g
        let e = makePillButton("", symbol: "cube.transparent", actionID: "toggle_edges", compact: true)
        e.toolTip = "Toggle Edges"
        edgesButton = e

        let stack = NSStackView(views: [iso, top, front, right, fit, g, e])
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        topRightBox.addSubview(stack)
        addSubview(topRightBox)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: topRightBox.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: topRightBox.trailingAnchor),
            stack.topAnchor.constraint(equalTo: topRightBox.topAnchor),
            stack.bottomAnchor.constraint(equalTo: topRightBox.bottomAnchor),
            topRightBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            topRightBox.topAnchor.constraint(equalTo: topAnchor, constant: 12),
        ])
    }

    private func setupContextBar() {
        stylePanel(contextBox, cornerRadius: 12)
        contextStack.orientation = .horizontal
        contextStack.spacing = 4
        contextStack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        contextStack.translatesAutoresizingMaskIntoConstraints = false
        contextBox.addSubview(contextStack)
        addSubview(contextBox)
        NSLayoutConstraint.activate([
            contextStack.leadingAnchor.constraint(equalTo: contextBox.leadingAnchor),
            contextStack.trailingAnchor.constraint(equalTo: contextBox.trailingAnchor),
            contextStack.topAnchor.constraint(equalTo: contextBox.topAnchor),
            contextStack.bottomAnchor.constraint(equalTo: contextBox.bottomAnchor),
            contextBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            contextBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    func updateState(selectionCount: Int, canUndo: Bool, canRedo: Bool, showGrid: Bool, showEdges: Bool) {
        self.selectedCount = selectionCount
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.showGrid = showGrid
        self.showEdges = showEdges

        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        gridButton?.contentTintColor = showGrid ? .controlAccentColor : .secondaryLabelColor
        edgesButton?.contentTintColor = showEdges ? .controlAccentColor : .secondaryLabelColor

        contextStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if selectionCount == 0 {
            contextBox.isHidden = true
        } else if selectionCount == 1 {
            contextBox.isHidden = false
            let actions: [(String, String, String)] = [
                ("Extrude", "arrow.up.to.line", "extrude_face"),
                ("Fillet", "circle.bottomhalf.filled", "fillet"),
                ("Chamfer", "diamond", "chamfer"),
                ("Shell", "cube.transparent", "shell"),
                ("Split Z", "scissors", "split_z"),
                ("Duplicate", "plus.square.on.square", "duplicate"),
                ("Measure", "ruler", "measure"),
                ("Delete", "trash", "delete"),
            ]
            for (title, sym, id) in actions {
                let b = makePillButton(title, symbol: sym, actionID: id, compact: true)
                if id == "delete" { b.contentTintColor = .systemRed }
                contextStack.addArrangedSubview(b)
            }
        } else {
            contextBox.isHidden = false
            let badge = NSTextField(labelWithString: "\(selectionCount) selected")
            badge.font = .systemFont(ofSize: 11.5, weight: .semibold)
            badge.textColor = .secondaryLabelColor
            contextStack.addArrangedSubview(badge)
            let actions: [(String, String, String)] = [
                ("Union", "square.on.square.intersection.dashed", "bool_union"),
                ("Subtract", "minus.square", "bool_subtract"),
                ("Intersect", "square.on.square", "bool_intersect"),
                ("Group", "folder", "group"),
                ("Delete", "trash", "delete"),
            ]
            for (title, sym, id) in actions {
                let b = makePillButton(title, symbol: sym, actionID: id, compact: true)
                if id == "delete" { b.contentTintColor = .systemRed }
                contextStack.addArrangedSubview(b)
            }
        }
    }

    func showMenu(for category: ToolCategory?) {
        openCategory = category
        for (cat, btn) in railButtons {
            let active = (cat == category) || (category == nil && cat == .select)
            btn.layer?.backgroundColor = active
                ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                : NSColor.clear.cgColor
            btn.contentTintColor = active ? .controlAccentColor : .labelColor
        }
        guard let category, category != .select, category != .measure else {
            submenuBox.isHidden = true
            modeLabel.stringValue = "Select"
            return
        }
        modeLabel.stringValue = category.rawValue
        let items = Self.items(for: category)
        submenuTitle.stringValue = category.rawValue.uppercased()
        submenuStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let row = makeSubmenuRow(item)
            submenuStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: submenuStack.widthAnchor).isActive = true
        }
        if let btn = railButtons[category], let idx = ToolCategory.allCases.firstIndex(of: category) {
            _ = btn
            submenuTopConstraint?.constant = CGFloat(idx) * 44.0
        }
        submenuBox.isHidden = false
    }

    private func makeSubmenuRow(_ item: ActionItem) -> NSButton {
        let b = NSButton(title: "", target: self, action: #selector(hudButtonClicked(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(item.id)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 7
        b.alignment = .left
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title)
        icon.contentTintColor = .labelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let label = NSTextField(labelWithString: item.title)
        label.font = .systemFont(ofSize: 12.5, weight: .regular)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let key = NSTextField(labelWithString: item.shortcut)
        key.font = .systemFont(ofSize: 10.5, weight: .medium)
        key.textColor = .tertiaryLabelColor
        key.translatesAutoresizingMaskIntoConstraints = false

        b.addSubview(icon)
        b.addSubview(label)
        b.addSubview(key)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            key.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -8),
            key.centerYAnchor.constraint(equalTo: b.centerYAnchor),
        ])
        return b
    }

    static func items(for category: ToolCategory) -> [ActionItem] {
        switch category {
        case .select, .measure:
            return []
        case .sketch:
            return [
                ActionItem(title: "Rounded Rectangle", symbol: "rectangle.roundedtop", shortcut: "", id: "sketch_rrect"),
                ActionItem(title: "Regular Polygon", symbol: "hexagon", shortcut: "", id: "sketch_polygon"),
                ActionItem(title: "Slot Profile", symbol: "capsule", shortcut: "", id: "sketch_slot"),
                ActionItem(title: "Revolve Profile", symbol: "arrow.triangle.2.circlepath", shortcut: "", id: "sketch_revolve"),
                ActionItem(title: "Loft Circle → Rect", symbol: "square.stack.3d.down.forward", shortcut: "", id: "sketch_loft"),
                ActionItem(title: "Sweep Curved Pipe", symbol: "scribble.variable", shortcut: "", id: "sketch_sweep"),
            ]
        case .add:
            return [
                ActionItem(title: "Box", symbol: "cube", shortcut: "", id: "add_box"),
                ActionItem(title: "Cylinder", symbol: "capsule.portrait", shortcut: "", id: "add_cylinder"),
                ActionItem(title: "Sphere", symbol: "circle.fill", shortcut: "", id: "add_sphere"),
                ActionItem(title: "Cone", symbol: "triangle", shortcut: "", id: "add_cone"),
                ActionItem(title: "Torus", symbol: "circle.circle", shortcut: "", id: "add_torus"),
            ]
        case .transform:
            return [
                ActionItem(title: "Mirror Across X", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", shortcut: "", id: "mirror_x"),
                ActionItem(title: "Mirror Across Y", symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", shortcut: "", id: "mirror_y"),
                ActionItem(title: "Mirror Across Z", symbol: "square.split.1x2", shortcut: "", id: "mirror_z"),
                ActionItem(title: "Align to Ground (Z=0)", symbol: "arrow.down.to.line", shortcut: "", id: "align_ground"),
                ActionItem(title: "Center on Origin", symbol: "scope", shortcut: "", id: "center_origin"),
            ]
        case .tools:
            return [
                ActionItem(title: "Extrude Face (Push/Pull)", symbol: "arrow.up.to.line", shortcut: "", id: "extrude_face"),
                ActionItem(title: "Fillet Edges", symbol: "circle.bottomhalf.filled", shortcut: "", id: "fillet"),
                ActionItem(title: "Chamfer Edges", symbol: "diamond", shortcut: "", id: "chamfer"),
                ActionItem(title: "Shell / Hollow", symbol: "cube.transparent", shortcut: "", id: "shell"),
                ActionItem(title: "Split by X Plane", symbol: "scissors", shortcut: "", id: "split_x"),
                ActionItem(title: "Split by Y Plane", symbol: "scissors", shortcut: "", id: "split_y"),
                ActionItem(title: "Split by Z Plane", symbol: "scissors", shortcut: "", id: "split_z"),
                ActionItem(title: "Boolean Union", symbol: "square.on.square.intersection.dashed", shortcut: "", id: "bool_union"),
                ActionItem(title: "Boolean Subtract", symbol: "minus.square", shortcut: "", id: "bool_subtract"),
                ActionItem(title: "Boolean Intersect", symbol: "square.on.square", shortcut: "", id: "bool_intersect"),
            ]
        case .pattern:
            return [
                ActionItem(title: "Duplicate", symbol: "plus.square.on.square", shortcut: "⌘D", id: "duplicate"),
                ActionItem(title: "Linear Pattern", symbol: "rectangle.split.3x1", shortcut: "", id: "linear_pattern"),
                ActionItem(title: "Circular Pattern", symbol: "rays", shortcut: "", id: "circular_pattern"),
            ]
        }
    }

    @objc private func railClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let cat = ToolCategory(rawValue: raw) else { return }
        if cat == .measure {
            showMenu(for: nil)
            onAction?("measure")
            return
        }
        if cat == .select {
            showMenu(for: nil)
            return
        }
        showMenu(for: openCategory == cat ? nil : cat)
    }

    @objc private func hudButtonClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        submenuBox.isHidden = true
        if openCategory != nil { showMenu(for: nil) }
        onAction?(id)
    }
}
