import AppKit

/// Shapr3D-style floating inline numeric input card (non-modal replacement for NSAlert).
/// Supports live `fx` parameter expression evaluation with instant evaluated value preview.
@MainActor
final class InlineDimensionPopover: NSVisualEffectView, NSTextFieldDelegate {
    struct Field {
        let label: String
        let defaultValue: String
    }

    var onApply: (([Double]) -> Void)?
    var onCancel: (() -> Void)?
    private weak var parameters: ParametersStore?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0)
    private let titleLabel = NSTextField(labelWithString: "")
    private let fieldsStack = NSStackView()
    private var textFields: [NSTextField] = []
    private var previewLabels: [NSTextField] = []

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

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(title: "", target: self, action: #selector(cancelClicked))
        closeBtn.isBordered = false
        closeBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel")
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        fieldsStack.orientation = .vertical
        fieldsStack.alignment = .leading
        fieldsStack.spacing = 7
        fieldsStack.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.controlSize = .small
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false

        let applyBtn = NSButton(title: "Apply", target: self, action: #selector(applyClicked))
        applyBtn.bezelStyle = .rounded
        applyBtn.bezelColor = accent
        applyBtn.controlSize = .small
        applyBtn.keyEquivalent = "\r"
        applyBtn.translatesAutoresizingMaskIntoConstraints = false

        let btnRow = NSStackView(views: [NSView(), cancelBtn, applyBtn])
        btnRow.spacing = 6
        btnRow.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(closeBtn)
        addSubview(fieldsStack)
        addSubview(btnRow)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 268),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            fieldsStack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            fieldsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            fieldsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            btnRow.topAnchor.constraint(equalTo: fieldsStack.bottomAnchor, constant: 12),
            btnRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            btnRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            btnRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    func present(title: String, fields: [Field], parameters: ParametersStore,
                 onApply: @escaping ([Double]) -> Void, onCancel: (() -> Void)? = nil) {
        self.parameters = parameters
        self.onApply = onApply
        self.onCancel = onCancel
        titleLabel.stringValue = title

        fieldsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        textFields = []
        previewLabels = []

        for field in fields {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let lbl = NSTextField(labelWithString: field.label)
            lbl.font = .systemFont(ofSize: 11.5, weight: .medium)
            lbl.textColor = NSColor(srgbRed: 0.34, green: 0.34, blue: 0.38, alpha: 1)
            lbl.translatesAutoresizingMaskIntoConstraints = false

            let tf = NSTextField(string: field.defaultValue)
            tf.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            tf.alignment = .right
            tf.bezelStyle = .roundedBezel
            tf.delegate = self
            tf.translatesAutoresizingMaskIntoConstraints = false

            let eval = NSTextField(labelWithString: "")
            eval.font = .monospacedSystemFont(ofSize: 9.5, weight: .medium)
            eval.textColor = accent
            eval.alignment = .right
            eval.translatesAutoresizingMaskIntoConstraints = false

            row.addSubview(lbl)
            row.addSubview(tf)
            row.addSubview(eval)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 24),
                lbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                lbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                lbl.widthAnchor.constraint(equalToConstant: 96),
                tf.leadingAnchor.constraint(equalTo: lbl.trailingAnchor, constant: 6),
                tf.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                tf.widthAnchor.constraint(equalToConstant: 86),
                eval.leadingAnchor.constraint(equalTo: tf.trailingAnchor, constant: 6),
                eval.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                eval.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            ])
            fieldsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fieldsStack.widthAnchor).isActive = true
            textFields.append(tf)
            previewLabels.append(eval)
        }
        refreshPreviews()
        isHidden = false
        if let first = textFields.first {
            window?.makeFirstResponder(first)
        }
    }

    private func refreshPreviews() {
        for (i, tf) in textFields.enumerated() {
            let raw = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if Double(raw) != nil {
                previewLabels[i].stringValue = "mm"
                previewLabels[i].textColor = .tertiaryLabelColor
            } else if let val = parameters?.evaluate(raw) {
                previewLabels[i].stringValue = String(format: "=%.1f", val)
                previewLabels[i].textColor = accent
            } else {
                previewLabels[i].stringValue = "err"
                previewLabels[i].textColor = .systemRed
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        refreshPreviews()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelClicked()
            return true
        }
        return false
    }

    @objc private func applyClicked() {
        let values = textFields.map { parameters?.evaluate($0.stringValue) ?? $0.doubleValue }
        isHidden = true
        onApply?(values)
    }

    @objc private func cancelClicked() {
        isHidden = true
        onCancel?()
    }
}
