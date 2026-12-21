import AppKit

/// Compact frosted-glass floating Parameters (`fx`) card modeled after Fusion 360 & Shapr3D Variables.
@MainActor
final class ParametersPanelView: NSVisualEffectView {
    var onAddParameter: (() -> Void)?
    var onClose: (() -> Void)?
    var onEditParameter: ((String, String) -> Void)?
    var onDeleteParameter: ((String) -> Void)?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0)
    private let rowsStack = NSStackView()
    private weak var store: ParametersStore?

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
        layer?.borderColor = NSColor.black.withAlphaComponent(0.09).cgColor
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.90).cgColor
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -6)
        translatesAutoresizingMaskIntoConstraints = false

        let fxBadge = NSTextField(labelWithString: "fx")
        fxBadge.font = .systemFont(ofSize: 12, weight: .bold)
        fxBadge.textColor = accent
        fxBadge.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "PARAMETERS")
        title.font = .systemFont(ofSize: 10.5, weight: .semibold)
        title.textColor = NSColor(srgbRed: 0.45, green: 0.45, blue: 0.50, alpha: 1)
        title.translatesAutoresizingMaskIntoConstraints = false

        let addBtn = NSButton(title: "", target: self, action: #selector(addClicked))
        addBtn.isBordered = false
        addBtn.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add parameter")
        addBtn.contentTintColor = accent
        addBtn.toolTip = "Add Parameter"
        addBtn.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(title: "", target: self, action: #selector(closeClicked))
        closeBtn.isBordered = false
        closeBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeBtn.contentTintColor = NSColor(srgbRed: 0.50, green: 0.50, blue: 0.55, alpha: 1)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 4
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(labelWithString: "Use names in any dimension prompt (e.g. width / 2)")
        hint.font = .systemFont(ofSize: 10, weight: .regular)
        hint.textColor = NSColor(srgbRed: 0.55, green: 0.55, blue: 0.60, alpha: 1)
        hint.translatesAutoresizingMaskIntoConstraints = false

        addSubview(fxBadge)
        addSubview(title)
        addSubview(addBtn)
        addSubview(closeBtn)
        addSubview(divider)
        addSubview(rowsStack)
        addSubview(hint)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 320),
            fxBadge.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            fxBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            title.centerYAnchor.constraint(equalTo: fxBadge.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: fxBadge.trailingAnchor, constant: 6),
            closeBtn.centerYAnchor.constraint(equalTo: fxBadge.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            closeBtn.widthAnchor.constraint(equalToConstant: 18),
            addBtn.centerYAnchor.constraint(equalTo: fxBadge.centerYAnchor),
            addBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -6),
            addBtn.widthAnchor.constraint(equalToConstant: 18),
            divider.topAnchor.constraint(equalTo: fxBadge.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            rowsStack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 8),
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            hint.topAnchor.constraint(equalTo: rowsStack.bottomAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    func bind(to store: ParametersStore) {
        self.store = store
        reload()
    }

    func reload() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let store else { return }

        // Column headers
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        let hName = makeColLabel("NAME", color: .tertiaryLabelColor, size: 9.5, weight: .semibold)
        let hExpr = makeColLabel("EXPRESSION", color: .tertiaryLabelColor, size: 9.5, weight: .semibold)
        let hVal = makeColLabel("VALUE", color: .tertiaryLabelColor, size: 9.5, weight: .semibold)
        hVal.alignment = .right
        header.addSubview(hName)
        header.addSubview(hExpr)
        header.addSubview(hVal)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 16),
            hName.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 4),
            hName.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            hName.widthAnchor.constraint(equalToConstant: 78),
            hExpr.leadingAnchor.constraint(equalTo: hName.trailingAnchor, constant: 6),
            hExpr.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            hVal.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -4),
            hVal.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        rowsStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true

        for p in store.parameters {
            let row = NSView()
            row.wantsLayer = true
            row.layer?.cornerRadius = 7
            row.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.03).cgColor
            row.translatesAutoresizingMaskIntoConstraints = false

            let name = makeColLabel(p.name, color: accent, size: 11.5, weight: .semibold, mono: true)
            let expr = makeColLabel(p.expression, color: NSColor(srgbRed: 0.20, green: 0.20, blue: 0.24, alpha: 1),
                                    size: 11.5, weight: .regular, mono: true)
            let evaluated = store.evaluate(p.expression)
            let valText = evaluated.map { String(format: "%.1f %@", $0, p.unit) } ?? "err"
            let val = makeColLabel(valText, color: evaluated != nil
                                   ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)
                                   : .systemRed,
                                   size: 11.5, weight: .medium, mono: true)
            val.alignment = .right

            let del = NSButton(title: "", target: self, action: #selector(deleteRowClicked(_:)))
            del.identifier = NSUserInterfaceItemIdentifier(p.name)
            del.isBordered = false
            del.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Delete parameter")?
                .withSymbolConfiguration(.init(pointSize: 10.5, weight: .regular))
            del.contentTintColor = .tertiaryLabelColor
            del.toolTip = "Delete \(p.name)"
            del.translatesAutoresizingMaskIntoConstraints = false

            row.addSubview(name)
            row.addSubview(expr)
            row.addSubview(val)
            row.addSubview(del)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 26),
                name.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
                name.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                name.widthAnchor.constraint(equalToConstant: 72),
                expr.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6),
                expr.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                del.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -6),
                del.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                del.widthAnchor.constraint(equalToConstant: 16),
                val.trailingAnchor.constraint(equalTo: del.leadingAnchor, constant: -6),
                val.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
    }

    private func makeColLabel(_ text: String, color: NSColor, size: CGFloat, weight: NSFont.Weight,
                              mono: Bool = false) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        lbl.textColor = color
        lbl.translatesAutoresizingMaskIntoConstraints = false
        return lbl
    }

    @objc private func addClicked() { onAddParameter?() }
    @objc private func closeClicked() { onClose?() }
    @objc private func deleteRowClicked(_ sender: NSButton) {
        if let name = sender.identifier?.rawValue { onDeleteParameter?(name) }
    }
}
