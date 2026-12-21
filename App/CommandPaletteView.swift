import AppKit

/// Fusion 360-inspired `S`-key Command Palette overlay (pure AppKit frosted glass).
/// Provides instant fuzzy search across modeling, sketch, hole, transform, pattern, view, and export actions.
@MainActor
final class CommandPaletteView: NSVisualEffectView, NSTextFieldDelegate {
    struct Command {
        let id: String
        let title: String
        let category: String
        let symbol: String
        let shortcut: String
    }

    var onSelect: ((String) -> Void)?
    var onDismiss: (() -> Void)?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0)
    private let searchField = NSTextField()
    private let keyBadge = NSTextField(labelWithString: "S")
    private let listStack = NSStackView()
    private var filtered: [Command] = []
    private var selectedIndex = 0
    private var rowViews: [NSView] = []

    static let allCommands: [Command] = [
        // Module 5 & Shapr3D Roadmap Tools
        Command(id: "add_hole", title: "Hole / Counterbore", category: "Modify", symbol: "circle.circle.fill", shortcut: ""),
        Command(id: "toggle_parameters", title: "Parameters (fx)", category: "Design", symbol: "function", shortcut: ""),
        Command(id: "toggle_sketch", title: "2D Sketch Mode", category: "Sketch", symbol: "pencil.and.outline", shortcut: "Space"),
        Command(id: "toggle_ortho", title: "Toggle Orthographic / Perspective", category: "View", symbol: "cube.transparent", shortcut: ""),
        Command(id: "mode_overhang", title: "Overhang Analysis (3D Print)", category: "Analysis", symbol: "exclamationmark.triangle", shortcut: ""),
        Command(id: "mode_draft", title: "Draft Angle Analysis", category: "Analysis", symbol: "angle", shortcut: ""),
        Command(id: "mode_wireframe", title: "Wireframe Display Mode", category: "View", symbol: "grid", shortcut: ""),
        Command(id: "mode_shaded", title: "Shaded With Edges", category: "View", symbol: "cube.fill", shortcut: ""),
        Command(id: "toggle_nav_settings", title: "Navigation Presets & Shortcuts", category: "Prefs", symbol: "slider.horizontal.3", shortcut: ""),
        Command(id: "export_obj", title: "Export OBJ Mesh…", category: "Export", symbol: "square.and.arrow.up", shortcut: ""),
        // Direct Solid Modeling
        Command(id: "extrude_face", title: "Extrude Face (Push/Pull)", category: "Modify", symbol: "arrow.up.to.line", shortcut: ""),
        Command(id: "fillet", title: "Fillet Edges", category: "Modify", symbol: "circle.bottomhalf.filled", shortcut: ""),
        Command(id: "chamfer", title: "Chamfer Edges", category: "Modify", symbol: "diamond", shortcut: ""),
        Command(id: "shell", title: "Shell / Hollow", category: "Modify", symbol: "cube.transparent", shortcut: ""),
        Command(id: "split_x", title: "Split by X Plane", category: "Modify", symbol: "scissors", shortcut: ""),
        Command(id: "split_y", title: "Split by Y Plane", category: "Modify", symbol: "scissors", shortcut: ""),
        Command(id: "split_z", title: "Split by Z Plane", category: "Modify", symbol: "scissors", shortcut: ""),
        // Booleans
        Command(id: "bool_union", title: "Boolean Union (Fuse)", category: "Boolean", symbol: "square.on.square.intersection.dashed", shortcut: ""),
        Command(id: "bool_subtract", title: "Boolean Subtract (Cut)", category: "Boolean", symbol: "minus.square", shortcut: ""),
        Command(id: "bool_intersect", title: "Boolean Intersect", category: "Boolean", symbol: "square.on.square", shortcut: ""),
        // Primitives
        Command(id: "add_box", title: "Add Box", category: "Create", symbol: "cube", shortcut: ""),
        Command(id: "add_cylinder", title: "Add Cylinder", category: "Create", symbol: "capsule.portrait", shortcut: ""),
        Command(id: "add_sphere", title: "Add Sphere", category: "Create", symbol: "circle.fill", shortcut: ""),
        Command(id: "add_cone", title: "Add Cone", category: "Create", symbol: "triangle", shortcut: ""),
        Command(id: "add_torus", title: "Add Torus", category: "Create", symbol: "circle.circle", shortcut: ""),
        // Sketch -> Solid
        Command(id: "sketch_rrect", title: "Extrude Rounded Rectangle", category: "Sketch", symbol: "rectangle.roundedtop", shortcut: ""),
        Command(id: "sketch_polygon", title: "Extrude Regular Polygon", category: "Sketch", symbol: "hexagon", shortcut: ""),
        Command(id: "sketch_slot", title: "Extrude Slot Profile", category: "Sketch", symbol: "capsule", shortcut: ""),
        Command(id: "sketch_revolve", title: "Revolve Profile", category: "Sketch", symbol: "arrow.triangle.2.circlepath", shortcut: ""),
        Command(id: "sketch_loft", title: "Loft Circle → Rectangle", category: "Sketch", symbol: "square.stack.3d.down.forward", shortcut: ""),
        Command(id: "sketch_sweep", title: "Sweep Curved Pipe", category: "Sketch", symbol: "scribble.variable", shortcut: ""),
        // Transform & Pattern
        Command(id: "duplicate", title: "Duplicate", category: "Pattern", symbol: "plus.square.on.square", shortcut: "⌘D"),
        Command(id: "linear_pattern", title: "Linear Pattern", category: "Pattern", symbol: "rectangle.split.3x1", shortcut: ""),
        Command(id: "circular_pattern", title: "Circular Pattern", category: "Pattern", symbol: "rays", shortcut: ""),
        Command(id: "mirror_x", title: "Mirror Across X", category: "Transform", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", shortcut: ""),
        Command(id: "mirror_y", title: "Mirror Across Y", category: "Transform", symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", shortcut: ""),
        Command(id: "mirror_z", title: "Mirror Across Z", category: "Transform", symbol: "square.split.1x2", shortcut: ""),
        Command(id: "align_ground", title: "Align to Ground (Z=0)", category: "Transform", symbol: "arrow.down.to.line", shortcut: ""),
        Command(id: "center_origin", title: "Center on Origin", category: "Transform", symbol: "scope", shortcut: ""),
        // Inspect & View
        Command(id: "measure", title: "Measure Exact Volume & Area", category: "Inspect", symbol: "ruler", shortcut: "⇧⌘M"),
        Command(id: "toggle_grid", title: "Toggle Ground Grid", category: "View", symbol: "grid", shortcut: "^⌘G"),
        Command(id: "toggle_edges", title: "Toggle Edges", category: "View", symbol: "cube.transparent", shortcut: "⌥⌘E"),
        Command(id: "view_iso", title: "View Isometric", category: "View", symbol: "view.3d", shortcut: "⌘4"),
        Command(id: "view_top", title: "View Top", category: "View", symbol: "square.tophalf.filled", shortcut: "⌘1"),
        Command(id: "view_front", title: "View Front", category: "View", symbol: "square.fill", shortcut: "⌘2"),
        Command(id: "view_right", title: "View Right", category: "View", symbol: "square.righthalf.filled", shortcut: "⌘3"),
        Command(id: "view_fit", title: "Fit Model", category: "View", symbol: "viewfinder", shortcut: "⌘0"),
        Command(id: "undo", title: "Undo", category: "Edit", symbol: "arrow.uturn.backward", shortcut: "⌘Z"),
        Command(id: "redo", title: "Redo", category: "Edit", symbol: "arrow.uturn.forward", shortcut: "⇧⌘Z"),
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        material = .menu
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.11).cgColor
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 28
        layer?.shadowOffset = CGSize(width: 0, height: -10)
        translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?.withSymbolConfiguration(cfg)
        searchIcon.contentTintColor = NSColor(srgbRed: 0.42, green: 0.42, blue: 0.46, alpha: 1)
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 16, weight: .regular)
        searchField.placeholderString = "Search commands… (Hole, Fillet, Loft, fx)"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        keyBadge.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        keyBadge.textColor = NSColor(srgbRed: 0.45, green: 0.45, blue: 0.50, alpha: 1)
        keyBadge.alignment = .center
        keyBadge.wantsLayer = true
        keyBadge.layer?.cornerRadius = 5
        keyBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.06).cgColor
        keyBadge.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSTextField(labelWithString: "↵ Run    ↑↓ Navigate    Esc Close")
        footer.font = .systemFont(ofSize: 10.5, weight: .medium)
        footer.textColor = NSColor(srgbRed: 0.55, green: 0.55, blue: 0.60, alpha: 1)
        footer.translatesAutoresizingMaskIntoConstraints = false

        addSubview(searchIcon)
        addSubview(searchField)
        addSubview(keyBadge)
        addSubview(divider)
        addSubview(listStack)
        addSubview(footer)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 460),
            searchIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            searchIcon.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            searchIcon.widthAnchor.constraint(equalToConstant: 20),
            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: keyBadge.leadingAnchor, constant: -10),
            searchField.centerYAnchor.constraint(equalTo: searchIcon.centerYAnchor),
            keyBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            keyBadge.centerYAnchor.constraint(equalTo: searchIcon.centerYAnchor),
            keyBadge.widthAnchor.constraint(equalToConstant: 22),
            keyBadge.heightAnchor.constraint(equalToConstant: 20),
            divider.topAnchor.constraint(equalTo: searchIcon.bottomAnchor, constant: 14),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            listStack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 8),
            listStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            listStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            footer.topAnchor.constraint(equalTo: listStack.bottomAnchor, constant: 8),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])

        setQuery("")
    }

    func focusInput() {
        window?.makeFirstResponder(searchField)
    }

    func setQuery(_ query: String) {
        searchField.stringValue = query
        applyFilter(query)
    }

    private func applyFilter(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filtered = Array(Self.allCommands.prefix(8))
        } else {
            filtered = Array(Self.allCommands.filter {
                $0.title.lowercased().contains(q) || $0.category.lowercased().contains(q) || $0.id.lowercased().contains(q)
            }.prefix(8))
        }
        selectedIndex = 0
        rebuildRows()
    }

    private func rebuildRows() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rowViews = []
        if filtered.isEmpty {
            let empty = NSTextField(labelWithString: "No matching commands")
            empty.font = .systemFont(ofSize: 13)
            empty.textColor = .secondaryLabelColor
            empty.translatesAutoresizingMaskIntoConstraints = false
            let wrap = NSView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(empty)
            NSLayoutConstraint.activate([
                wrap.heightAnchor.constraint(equalToConstant: 44),
                empty.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                empty.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 12),
            ])
            listStack.addArrangedSubview(wrap)
            wrap.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            return
        }
        for (idx, cmd) in filtered.enumerated() {
            let row = makeRow(cmd, index: idx, selected: idx == selectedIndex)
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            rowViews.append(row)
        }
    }

    private func makeRow(_ cmd: Command, index: Int, selected: Bool) -> NSButton {
        let b = NSButton(title: "", target: self, action: #selector(rowClicked(_:)))
        b.tag = index
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 9
        b.layer?.backgroundColor = selected ? accent.withAlphaComponent(0.11).cgColor : NSColor.clear.cgColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: selected ? .medium : .regular)
        icon.image = NSImage(systemSymbolName: cmd.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        icon.contentTintColor = selected ? accent : NSColor(srgbRed: 0.30, green: 0.30, blue: 0.34, alpha: 1)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: cmd.title)
        title.font = .systemFont(ofSize: 13, weight: selected ? .medium : .regular)
        title.textColor = selected ? accent : NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        title.translatesAutoresizingMaskIntoConstraints = false

        let cat = NSTextField(labelWithString: cmd.category)
        cat.font = .systemFont(ofSize: 11, weight: .regular)
        cat.textColor = NSColor(srgbRed: 0.54, green: 0.54, blue: 0.58, alpha: 1)
        cat.translatesAutoresizingMaskIntoConstraints = false

        b.addSubview(icon)
        b.addSubview(title)
        b.addSubview(cat)
        var constraints: [NSLayoutConstraint] = [
            icon.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            cat.centerYAnchor.constraint(equalTo: b.centerYAnchor),
        ]
        if !cmd.shortcut.isEmpty {
            let key = NSTextField(labelWithString: cmd.shortcut)
            key.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
            key.textColor = NSColor(srgbRed: 0.42, green: 0.42, blue: 0.48, alpha: 1)
            key.alignment = .center
            key.wantsLayer = true
            key.layer?.cornerRadius = 4
            key.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.06).cgColor
            key.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(key)
            constraints += [
                key.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -10),
                key.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                key.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
                key.heightAnchor.constraint(equalToConstant: 17),
                cat.trailingAnchor.constraint(equalTo: key.leadingAnchor, constant: -8),
            ]
        } else {
            constraints.append(cat.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -12))
        }
        NSLayoutConstraint.activate(constraints)
        return b
    }

    @objc private func rowClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < filtered.count else { return }
        let id = filtered[sender.tag].id
        onDismiss?()
        onSelect?(id)
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter(searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onDismiss?()
            return true
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex + 1) % filtered.count
                rebuildRows()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex - 1 + filtered.count) % filtered.count
                rebuildRows()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if selectedIndex < filtered.count {
                let id = filtered[selectedIndex].id
                onDismiss?()
                onSelect?(id)
            }
            return true
        }
        return false
    }
}
