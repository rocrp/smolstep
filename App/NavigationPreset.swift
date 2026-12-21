import AppKit

/// Mouse/trackpad navigation presets matching popular CAD tools (Shapr3D, Fusion 360, SolidWorks).
enum NavigationPreset: String, CaseIterable {
    case shapr3d = "Shapr3D"
    case fusion360 = "Fusion 360"
    case solidworks = "SolidWorks"

    var orbitHint: String {
        switch self {
        case .shapr3d: "Right-drag / Two-finger scroll"
        case .fusion360: "Shift + Middle-drag / Trackpad scroll"
        case .solidworks: "Middle-drag / Option-drag"
        }
    }

    var panHint: String {
        switch self {
        case .shapr3d: "Middle-drag / Shift + Two-finger"
        case .fusion360: "Middle-drag / Shift + Scroll"
        case .solidworks: "Ctrl + Middle-drag / Shift + Scroll"
        }
    }

    var zoomHint: String {
        switch self {
        case .shapr3d, .fusion360, .solidworks: "Scroll wheel / Two-finger pinch"
        }
    }

    static var current: NavigationPreset {
        get {
            NavigationPreset(rawValue: UserDefaults.standard.string(forKey: "navigationPreset") ?? "") ?? .shapr3d
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "navigationPreset")
        }
    }
}

/// Compact frosted-glass Navigation Presets & Single-Key Shortcuts card.
@MainActor
final class NavigationSettingsView: NSVisualEffectView {
    var onClose: (() -> Void)?
    var onPresetChanged: ((NavigationPreset) -> Void)?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0)
    private let seg = NSSegmentedControl()
    private let orbitLbl = NSTextField(labelWithString: "")
    private let panLbl = NSTextField(labelWithString: "")
    private let zoomLbl = NSTextField(labelWithString: "")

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
        layer?.cornerRadius = 14
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.14
        layer?.shadowRadius = 20
        layer?.shadowOffset = CGSize(width: 0, height: -6)
        translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "NAVIGATION & SHORTCUTS")
        title.font = .systemFont(ofSize: 10.5, weight: .semibold)
        title.textColor = NSColor(srgbRed: 0.45, green: 0.45, blue: 0.50, alpha: 1)
        title.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(title: "", target: self, action: #selector(closeClicked))
        closeBtn.isBordered = false
        closeBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        seg.segmentCount = NavigationPreset.allCases.count
        for (i, p) in NavigationPreset.allCases.enumerated() {
            seg.setLabel(p.rawValue, forSegment: i)
        }
        seg.selectedSegment = NavigationPreset.allCases.firstIndex(of: NavigationPreset.current) ?? 0
        seg.target = self
        seg.action = #selector(presetChanged)
        seg.controlSize = .small
        seg.translatesAutoresizingMaskIntoConstraints = false

        func infoRow(_ name: String, value: NSTextField) -> NSView {
            let v = NSView()
            v.translatesAutoresizingMaskIntoConstraints = false
            let k = NSTextField(labelWithString: name)
            k.font = .systemFont(ofSize: 11, weight: .semibold)
            k.textColor = NSColor(srgbRed: 0.25, green: 0.25, blue: 0.29, alpha: 1)
            k.translatesAutoresizingMaskIntoConstraints = false
            value.font = .systemFont(ofSize: 11, weight: .regular)
            value.textColor = NSColor(srgbRed: 0.45, green: 0.45, blue: 0.50, alpha: 1)
            value.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(k)
            v.addSubview(value)
            NSLayoutConstraint.activate([
                v.heightAnchor.constraint(equalToConstant: 20),
                k.leadingAnchor.constraint(equalTo: v.leadingAnchor),
                k.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                k.widthAnchor.constraint(equalToConstant: 56),
                value.leadingAnchor.constraint(equalTo: k.trailingAnchor, constant: 4),
                value.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                value.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            ])
            return v
        }

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        let shortcutsStack = NSStackView()
        shortcutsStack.orientation = .vertical
        shortcutsStack.alignment = .leading
        shortcutsStack.spacing = 4
        shortcutsStack.translatesAutoresizingMaskIntoConstraints = false
        for (key, desc) in [
            ("S", "Command Palette (Fuzzy Search)"),
            ("Space", "Enter 2D Sketch / Look At Face"),
            ("⌘1–4", "Top / Front / Right / Isometric"),
            ("⌘0", "Fit Model in View"),
            ("⌘D", "Duplicate Selected Part"),
            ("⌘Z / ⇧⌘Z", "Undo / Redo"),
        ] {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let k = NSTextField(labelWithString: key)
            k.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
            k.textColor = accent
            k.alignment = .center
            k.wantsLayer = true
            k.layer?.cornerRadius = 4
            k.layer?.backgroundColor = accent.withAlphaComponent(0.10).cgColor
            k.translatesAutoresizingMaskIntoConstraints = false
            let d = NSTextField(labelWithString: desc)
            d.font = .systemFont(ofSize: 11, weight: .regular)
            d.textColor = NSColor(srgbRed: 0.22, green: 0.22, blue: 0.26, alpha: 1)
            d.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(k)
            row.addSubview(d)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 20),
                k.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                k.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                k.widthAnchor.constraint(equalToConstant: 68),
                k.heightAnchor.constraint(equalToConstant: 17),
                d.leadingAnchor.constraint(equalTo: k.trailingAnchor, constant: 8),
                d.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
            shortcutsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: shortcutsStack.widthAnchor).isActive = true
        }

        let r1 = infoRow("Orbit", value: orbitLbl)
        let r2 = infoRow("Pan", value: panLbl)
        let r3 = infoRow("Zoom", value: zoomLbl)

        addSubview(title)
        addSubview(closeBtn)
        addSubview(seg)
        addSubview(r1)
        addSubview(r2)
        addSubview(r3)
        addSubview(divider)
        addSubview(shortcutsStack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 312),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            closeBtn.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            seg.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            seg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            seg.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            r1.topAnchor.constraint(equalTo: seg.bottomAnchor, constant: 10),
            r1.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            r1.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            r2.topAnchor.constraint(equalTo: r1.bottomAnchor, constant: 2),
            r2.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            r2.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            r3.topAnchor.constraint(equalTo: r2.bottomAnchor, constant: 2),
            r3.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            r3.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            divider.topAnchor.constraint(equalTo: r3.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            shortcutsStack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 10),
            shortcutsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            shortcutsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            shortcutsStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        refreshHints(NavigationPreset.current)
    }

    private func refreshHints(_ preset: NavigationPreset) {
        orbitLbl.stringValue = preset.orbitHint
        panLbl.stringValue = preset.panHint
        zoomLbl.stringValue = preset.zoomHint
    }

    @objc private func presetChanged() {
        let idx = max(0, min(seg.selectedSegment, NavigationPreset.allCases.count - 1))
        let preset = NavigationPreset.allCases[idx]
        NavigationPreset.current = preset
        refreshHints(preset)
        onPresetChanged?(preset)
    }

    @objc private func closeClicked() { onClose?() }
}
