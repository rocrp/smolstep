import AppKit

/// Shapr3D-inspired minimal floating HUD overlaid on the full-bleed 3D canvas:
/// - Ultra-clean icon-only left vertical tool rail (no cluttered labels)
/// - Airy frosted-glass popout submenu with grouped rows and hairline dividers
/// - Compact top-left Undo/Redo + pane toggle pill
/// - Compact top-right View Preset pill (Iso / Top / Front / Right + Fit / Grid / Edges)
/// - Calm bottom contextual action dock adapting to 0 / 1 / 2 selected parts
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
            case .add: "plus.square"
            case .transform: "move.3d"
            case .tools: "cube"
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
        var isSeparatorBefore: Bool = false
    }

    var onAction: ((String) -> Void)?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0) // #0071E3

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
    private let historyBox = NSVisualEffectView()
    private let historyStack = NSStackView()

    private var gridButton: NSButton?
    private var edgesButton: NSButton?
    private var fxButton: NSButton?
    private var submenuTopConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupRail()
        setupSubmenu()
        setupTopLeft()
        setupTopRight()
        setupContextBar()
        setupHistoryBar()
        updateState(selectionCount: 0, canUndo: false, canRedo: false, showGrid: true, showEdges: true)
        showMenu(for: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Pass-through hit testing so empty areas never block 3D orbit/pan/pick.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for panel in [railBox, submenuBox, topLeftBox, topRightBox, contextBox, historyBox] where !panel.isHidden {
            if panel.frame.contains(local) {
                return super.hitTest(point)
            }
        }
        return nil
    }

    private func stylePanel(_ v: NSVisualEffectView, cornerRadius: CGFloat = 12) {
        v.material = .menu
        v.blendingMode = .withinWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.borderWidth = 0.5
        v.layer?.borderColor = NSColor.black.withAlphaComponent(0.085).cgColor
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.86).cgColor
        v.shadow = NSShadow()
        v.layer?.shadowColor = NSColor.black.cgColor
        v.layer?.shadowOpacity = 0.09
        v.layer?.shadowRadius = 14
        v.layer?.shadowOffset = CGSize(width: 0, height: -4)
        v.translatesAutoresizingMaskIntoConstraints = false
    }

    private func hairline(vertical: Bool) -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.09).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        if vertical {
            line.widthAnchor.constraint(equalToConstant: 1).isActive = true
            line.heightAnchor.constraint(equalToConstant: 16).isActive = true
        } else {
            line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        }
        return line
    }

    private func makeIconSymbol(_ name: String, size: CGFloat = 14.5, weight: NSFont.Weight = .regular) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }

    private func makePillButton(_ title: String, symbol: String? = nil, actionID: String,
                                width: CGFloat? = nil, paddingH: CGFloat = 8) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(hudButtonClicked(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(actionID)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 7
        b.font = .systemFont(ofSize: 12, weight: .medium)
        b.contentTintColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1)
        if let symbol, let img = makeIconSymbol(symbol, size: 13, weight: .regular) {
            b.image = img
            b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            b.imageHugsTitle = true
        }
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        if let width {
            b.widthAnchor.constraint(equalToConstant: width).isActive = true
        } else if !title.isEmpty {
            let textW = (title as NSString).size(withAttributes: [.font: b.font!]).width
            let iconW: CGFloat = symbol != nil ? 20 : 0
            b.widthAnchor.constraint(equalToConstant: ceil(textW + iconW + paddingH * 2)).isActive = true
        }
        return b
    }

    private func setupRail() {
        stylePanel(railBox, cornerRadius: 14)
        railStack.orientation = .vertical
        railStack.spacing = 4
        railStack.alignment = .centerX
        railStack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        railStack.translatesAutoresizingMaskIntoConstraints = false

        for (i, cat) in ToolCategory.allCases.enumerated() {
            if i == ToolCategory.allCases.count - 1 {
                let sep = hairline(vertical: false)
                railStack.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalToConstant: 24).isActive = true
            }
            let b = NSButton(title: "", target: self, action: #selector(railClicked(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(cat.rawValue)
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 9
            b.image = makeIconSymbol(cat.symbol, size: 15.5, weight: .regular)
            b.imagePosition = .imageOnly
            b.contentTintColor = NSColor(srgbRed: 0.22, green: 0.22, blue: 0.25, alpha: 1)
            b.toolTip = cat.rawValue
            b.widthAnchor.constraint(equalToConstant: 38).isActive = true
            b.heightAnchor.constraint(equalToConstant: 38).isActive = true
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
            railBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            railBox.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func setupSubmenu() {
        stylePanel(submenuBox, cornerRadius: 14)
        submenuBox.isHidden = true

        submenuTitle.font = .systemFont(ofSize: 10.5, weight: .semibold)
        submenuTitle.textColor = NSColor(srgbRed: 0.50, green: 0.50, blue: 0.54, alpha: 1)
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
            submenuBox.leadingAnchor.constraint(equalTo: railBox.trailingAnchor, constant: 10),
            submenuBox.widthAnchor.constraint(equalToConstant: 218),
            submenuTitle.topAnchor.constraint(equalTo: submenuBox.topAnchor, constant: 12),
            submenuTitle.leadingAnchor.constraint(equalTo: submenuBox.leadingAnchor, constant: 14),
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
        undoButton.image = makeIconSymbol("arrow.uturn.backward", size: 13.5, weight: .medium)
        undoButton.toolTip = "Undo (⌘Z)"
        undoButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        undoButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        redoButton.isBordered = false
        redoButton.target = self
        redoButton.action = #selector(hudButtonClicked(_:))
        redoButton.identifier = NSUserInterfaceItemIdentifier("redo")
        redoButton.image = makeIconSymbol("arrow.uturn.forward", size: 13.5, weight: .medium)
        redoButton.toolTip = "Redo (⇧⌘Z)"
        redoButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        redoButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        modeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        modeLabel.textColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1)

        let searchBtn = makePillButton("", symbol: "magnifyingglass", actionID: "open_palette", width: 26)
        searchBtn.toolTip = "Search Commands (S)"
        let fx = makePillButton("fx", actionID: "toggle_parameters", width: 28, paddingH: 4)
        fx.font = .systemFont(ofSize: 12, weight: .bold)
        fx.toolTip = "User Parameters (fx)"
        fxButton = fx

        let stack = NSStackView(views: [undoButton, redoButton, hairline(vertical: true), modeLabel,
                                        hairline(vertical: true), searchBtn, fx])
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        topLeftBox.addSubview(stack)
        addSubview(topLeftBox)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: topLeftBox.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: topLeftBox.trailingAnchor),
            stack.topAnchor.constraint(equalTo: topLeftBox.topAnchor),
            stack.bottomAnchor.constraint(equalTo: topLeftBox.bottomAnchor),
            topLeftBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            topLeftBox.topAnchor.constraint(equalTo: topAnchor, constant: 16),
        ])
    }

    private func setupTopRight() {
        stylePanel(topRightBox, cornerRadius: 10)
        let iso = makePillButton("Iso", actionID: "view_iso", paddingH: 8)
        let top = makePillButton("Top", actionID: "view_top", paddingH: 8)
        let front = makePillButton("Front", actionID: "view_front", paddingH: 8)
        let right = makePillButton("Right", actionID: "view_right", paddingH: 8)
        let fit = makePillButton("", symbol: "viewfinder", actionID: "view_fit", width: 28)
        fit.toolTip = "Fit Model (⌘0)"
        let g = makePillButton("", symbol: "grid", actionID: "toggle_grid", width: 28)
        g.toolTip = "Toggle Ground Grid"
        gridButton = g
        let e = makePillButton("", symbol: "cube.transparent", actionID: "toggle_edges", width: 28)
        e.toolTip = "Toggle Edges"
        edgesButton = e

        let stack = NSStackView(views: [iso, top, front, right, hairline(vertical: true), fit, g, e])
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        topRightBox.addSubview(stack)
        addSubview(topRightBox)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: topRightBox.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: topRightBox.trailingAnchor),
            stack.topAnchor.constraint(equalTo: topRightBox.topAnchor),
            stack.bottomAnchor.constraint(equalTo: topRightBox.bottomAnchor),
            topRightBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            topRightBox.topAnchor.constraint(equalTo: topAnchor, constant: 16),
        ])
    }

    private func setupContextBar() {
        stylePanel(contextBox, cornerRadius: 12)
        contextStack.orientation = .horizontal
        contextStack.spacing = 4
        contextStack.alignment = .centerY
        contextStack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        contextStack.translatesAutoresizingMaskIntoConstraints = false
        contextBox.addSubview(contextStack)
        addSubview(contextBox)
        NSLayoutConstraint.activate([
            contextStack.leadingAnchor.constraint(equalTo: contextBox.leadingAnchor),
            contextStack.trailingAnchor.constraint(equalTo: contextBox.trailingAnchor),
            contextStack.topAnchor.constraint(equalTo: contextBox.topAnchor),
            contextStack.bottomAnchor.constraint(equalTo: contextBox.bottomAnchor),
            contextBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            contextBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
        ])
    }

    private func setupHistoryBar() {
        stylePanel(historyBox, cornerRadius: 10)
        historyBox.isHidden = true
        historyStack.orientation = .horizontal
        historyStack.spacing = 4
        historyStack.alignment = .centerY
        historyStack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        historyStack.translatesAutoresizingMaskIntoConstraints = false
        historyBox.addSubview(historyStack)
        addSubview(historyBox)
        NSLayoutConstraint.activate([
            historyStack.leadingAnchor.constraint(equalTo: historyBox.leadingAnchor),
            historyStack.trailingAnchor.constraint(equalTo: historyBox.trailingAnchor),
            historyStack.topAnchor.constraint(equalTo: historyBox.topAnchor),
            historyStack.bottomAnchor.constraint(equalTo: historyBox.bottomAnchor),
            historyBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            historyBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
        ])
    }

    func updateHistory(_ labels: [String]) {
        historyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !labels.isEmpty else {
            historyBox.isHidden = true
            return
        }
        historyBox.isHidden = false
        let icon = NSImageView()
        icon.image = makeIconSymbol("clock.arrow.circlepath", size: 11.5, weight: .medium)
        icon.contentTintColor = NSColor(srgbRed: 0.45, green: 0.45, blue: 0.50, alpha: 1)
        icon.translatesAutoresizingMaskIntoConstraints = false
        historyStack.addArrangedSubview(icon)

        let shown = labels.suffix(5)
        for (i, step) in shown.enumerated() {
            if i > 0 {
                let arrow = NSTextField(labelWithString: "›")
                arrow.font = .systemFont(ofSize: 11, weight: .medium)
                arrow.textColor = NSColor(srgbRed: 0.62, green: 0.62, blue: 0.66, alpha: 1)
                historyStack.addArrangedSubview(arrow)
            }
            let isLast = (i == shown.count - 1)
            let chip = NSTextField(labelWithString: step)
            chip.font = .systemFont(ofSize: 11, weight: isLast ? .semibold : .regular)
            chip.textColor = isLast ? accent : NSColor(srgbRed: 0.34, green: 0.34, blue: 0.38, alpha: 1)
            if isLast {
                chip.wantsLayer = true
                chip.layer?.cornerRadius = 5
                chip.layer?.backgroundColor = accent.withAlphaComponent(0.11).cgColor
            }
            historyStack.addArrangedSubview(chip)
        }
    }

    func updateState(selectionCount: Int, canUndo: Bool, canRedo: Bool, showGrid: Bool, showEdges: Bool,
                     parametersOpen: Bool = false) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        let enabledColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1)
        let disabledColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.28)
        undoButton.contentTintColor = canUndo ? enabledColor : disabledColor
        redoButton.contentTintColor = canRedo ? enabledColor : disabledColor

        gridButton?.contentTintColor = showGrid ? accent : NSColor(srgbRed: 0.45, green: 0.45, blue: 0.48, alpha: 1)
        edgesButton?.contentTintColor = showEdges ? accent : NSColor(srgbRed: 0.45, green: 0.45, blue: 0.48, alpha: 1)
        fxButton?.contentTintColor = parametersOpen ? accent : enabledColor
        fxButton?.layer?.backgroundColor = parametersOpen ? accent.withAlphaComponent(0.12).cgColor : NSColor.clear.cgColor

        contextStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if selectionCount == 0 {
            contextBox.isHidden = true
        } else if selectionCount == 1 {
            contextBox.isHidden = false
            contextStack.addArrangedSubview(makePillButton("Extrude", symbol: "arrow.up.to.line", actionID: "extrude_face"))
            contextStack.addArrangedSubview(makePillButton("Hole", symbol: "circle.circle.fill", actionID: "add_hole"))
            contextStack.addArrangedSubview(makePillButton("Fillet", symbol: "circle.bottomhalf.filled", actionID: "fillet"))
            contextStack.addArrangedSubview(makePillButton("Chamfer", symbol: "diamond", actionID: "chamfer"))
            contextStack.addArrangedSubview(makePillButton("Shell", symbol: "cube.transparent", actionID: "shell"))
            contextStack.addArrangedSubview(makePillButton("Split", symbol: "scissors", actionID: "split_z"))
            contextStack.addArrangedSubview(hairline(vertical: true))
            contextStack.addArrangedSubview(makePillButton("Duplicate", symbol: "plus.square.on.square", actionID: "duplicate"))
            contextStack.addArrangedSubview(makePillButton("Measure", symbol: "ruler", actionID: "measure"))
            contextStack.addArrangedSubview(hairline(vertical: true))
            let del = makePillButton("", symbol: "trash", actionID: "delete", width: 30)
            del.contentTintColor = NSColor(srgbRed: 0.85, green: 0.22, blue: 0.20, alpha: 0.9)
            del.toolTip = "Delete"
            contextStack.addArrangedSubview(del)
        } else {
            contextBox.isHidden = false
            let badge = NSTextField(labelWithString: "\(selectionCount) selected")
            badge.font = .systemFont(ofSize: 11.5, weight: .semibold)
            badge.textColor = NSColor(srgbRed: 0.42, green: 0.42, blue: 0.46, alpha: 1)
            contextStack.addArrangedSubview(badge)
            contextStack.addArrangedSubview(hairline(vertical: true))
            contextStack.addArrangedSubview(makePillButton("Union", symbol: "square.on.square.intersection.dashed", actionID: "bool_union"))
            contextStack.addArrangedSubview(makePillButton("Subtract", symbol: "minus.square", actionID: "bool_subtract"))
            contextStack.addArrangedSubview(makePillButton("Intersect", symbol: "square.on.square", actionID: "bool_intersect"))
            contextStack.addArrangedSubview(hairline(vertical: true))
            contextStack.addArrangedSubview(makePillButton("Group", symbol: "folder", actionID: "group"))
            let del = makePillButton("", symbol: "trash", actionID: "delete", width: 30)
            del.contentTintColor = NSColor(srgbRed: 0.85, green: 0.22, blue: 0.20, alpha: 0.9)
            del.toolTip = "Delete"
            contextStack.addArrangedSubview(del)
        }
    }

    func showMenu(for category: ToolCategory?) {
        openCategory = category
        let idle = NSColor(srgbRed: 0.24, green: 0.24, blue: 0.27, alpha: 1)
        for (cat, btn) in railButtons {
            let active = (cat == category) || (category == nil && cat == .select)
            btn.layer?.backgroundColor = active ? accent.withAlphaComponent(0.13).cgColor : NSColor.clear.cgColor
            btn.contentTintColor = active ? accent : idle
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
            if item.isSeparatorBefore {
                let sepWrap = NSView()
                sepWrap.translatesAutoresizingMaskIntoConstraints = false
                let sep = hairline(vertical: false)
                sepWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 8),
                    sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -8),
                    sep.centerYAnchor.constraint(equalTo: sepWrap.centerYAnchor),
                    sepWrap.heightAnchor.constraint(equalToConstant: 8),
                ])
                submenuStack.addArrangedSubview(sepWrap)
                sepWrap.widthAnchor.constraint(equalTo: submenuStack.widthAnchor).isActive = true
            }
            let row = makeSubmenuRow(item)
            submenuStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: submenuStack.widthAnchor).isActive = true
        }
        if let idx = ToolCategory.allCases.firstIndex(of: category) {
            submenuTopConstraint?.constant = CGFloat(idx) * 38.0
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
        b.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let icon = NSImageView()
        icon.image = makeIconSymbol(item.symbol, size: 13.5, weight: .regular)
        icon.contentTintColor = NSColor(srgbRed: 0.28, green: 0.28, blue: 0.32, alpha: 1)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let label = NSTextField(labelWithString: item.title)
        label.font = .systemFont(ofSize: 12.5, weight: .regular)
        label.textColor = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        label.translatesAutoresizingMaskIntoConstraints = false

        let key = NSTextField(labelWithString: item.shortcut)
        key.font = .systemFont(ofSize: 10.5, weight: .medium)
        key.textColor = NSColor(srgbRed: 0.56, green: 0.56, blue: 0.60, alpha: 1)
        key.translatesAutoresizingMaskIntoConstraints = false

        b.addSubview(icon)
        b.addSubview(label)
        b.addSubview(key)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            key.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -10),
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
                ActionItem(title: "Revolve Profile", symbol: "arrow.triangle.2.circlepath", shortcut: "", id: "sketch_revolve", isSeparatorBefore: true),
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
                ActionItem(title: "Align to Ground (Z=0)", symbol: "arrow.down.to.line", shortcut: "", id: "align_ground", isSeparatorBefore: true),
                ActionItem(title: "Center on Origin", symbol: "scope", shortcut: "", id: "center_origin"),
            ]
        case .tools:
            return [
                ActionItem(title: "Extrude Face (Push/Pull)", symbol: "arrow.up.to.line", shortcut: "", id: "extrude_face"),
                ActionItem(title: "Hole / Counterbore", symbol: "circle.circle.fill", shortcut: "", id: "add_hole"),
                ActionItem(title: "Fillet Edges", symbol: "circle.bottomhalf.filled", shortcut: "", id: "fillet"),
                ActionItem(title: "Chamfer Edges", symbol: "diamond", shortcut: "", id: "chamfer"),
                ActionItem(title: "Shell / Hollow", symbol: "cube.transparent", shortcut: "", id: "shell"),
                ActionItem(title: "Split by X Plane", symbol: "scissors", shortcut: "", id: "split_x", isSeparatorBefore: true),
                ActionItem(title: "Split by Y Plane", symbol: "scissors", shortcut: "", id: "split_y"),
                ActionItem(title: "Split by Z Plane", symbol: "scissors", shortcut: "", id: "split_z"),
                ActionItem(title: "Boolean Union", symbol: "square.on.square.intersection.dashed", shortcut: "", id: "bool_union", isSeparatorBefore: true),
                ActionItem(title: "Boolean Subtract", symbol: "minus.square", shortcut: "", id: "bool_subtract"),
                ActionItem(title: "Boolean Intersect", symbol: "square.on.square", shortcut: "", id: "bool_intersect"),
            ]
        case .pattern:
            return [
                ActionItem(title: "Duplicate", symbol: "plus.square.on.square", shortcut: "⌘D", id: "duplicate"),
                ActionItem(title: "Linear Pattern", symbol: "rectangle.split.3x1", shortcut: "", id: "linear_pattern", isSeparatorBefore: true),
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
