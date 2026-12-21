import AppKit

/// Right pane: explode, section plane, display settings, and CAD editing tools.
@MainActor
final class InspectorViewController: NSViewController {
    var document: DocumentState? {
        didSet {
            refresh()
            document?.observe { [weak self] _ in self?.refresh() }
        }
    }

    /// Delegate callbacks wired by DocumentWindowController to run XPC edit operations.
    var onTranslate: ((Double, Double, Double) -> Void)?
    var onRotate: ((Int, Double) -> Void)?  // axis 0=X,1=Y,2=Z, degrees
    var onScale: ((Double) -> Void)?
    var onRename: ((String) -> Void)?
    var onColor: ((Double, Double, Double, Double) -> Void)?
    var onFillet: ((Double) -> Void)?
    var onChamfer: ((Double) -> Void)?
    var onShell: ((Double) -> Void)?
    var onMeasure: (() -> Void)?

    private let explodeSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let explodeAxis = NSSegmentedControl(labels: ["Auto", "X", "Y", "Z"], trackingMode: .selectOne,
                                                 target: nil, action: nil)
    private let sectionEnabled = NSButton(checkboxWithTitle: "Enable", target: nil, action: nil)
    private let sectionAxis = NSSegmentedControl(labels: ["X", "Y", "Z"], trackingMode: .selectOne, target: nil, action: nil)
    private let sectionSlider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let sectionValue = NSTextField(labelWithString: "")
    private let sectionRange = NSTextField(labelWithString: "")
    private let sectionFlip = NSButton(checkboxWithTitle: "Flip direction", target: nil, action: nil)
    private let edges = NSButton(checkboxWithTitle: "Edges", target: nil, action: nil)
    private let grid = NSButton(checkboxWithTitle: "Grid", target: nil, action: nil)
    private let xray = NSButton(checkboxWithTitle: "X-ray other parts", target: nil, action: nil)

    // Edit controls
    private let nameField = NSTextField()
    private let colorWell = NSColorWell()
    private let dxField = NSTextField(string: "0")
    private let dyField = NSTextField(string: "0")
    private let dzField = NSTextField(string: "0")
    private let rotAxis = NSSegmentedControl(labels: ["X", "Y", "Z"], trackingMode: .selectOne, target: nil, action: nil)
    private let rotAngle = NSTextField(string: "90")
    private let scaleField = NSTextField(string: "1.0")
    private let radiusField = NSTextField(string: "1.0")
    private let measureLabel = NSTextField(wrappingLabelWithString: "Select a part and click Measure.")

    override func loadView() {
        for control: NSControl in [explodeSlider, explodeAxis, sectionEnabled, sectionAxis, sectionSlider, sectionFlip,
                                   edges, grid, xray, colorWell] {
            control.target = self
            control.action = #selector(changed(_:))
        }
        explodeSlider.isContinuous = true
        sectionSlider.isContinuous = true
        rotAxis.selectedSegment = 2
        explodeAxis.toolTip = "Auto spreads parts away from their assembly's center; X/Y/Z only along that axis."
        xray.toolTip = "Selected parts stay solid; everything else turns see-through."
        sectionValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sectionRange.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        sectionRange.textColor = .secondaryLabelColor
        measureLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        measureLabel.textColor = .secondaryLabelColor

        func header(_ title: String) -> NSTextField {
            let label = NSTextField(labelWithString: title)
            label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            return label
        }
        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.spacing = 6
            return stack
        }
        func numField(_ field: NSTextField, width: CGFloat = 52) -> NSTextField {
            field.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            return field
        }
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.controlSize = .small
            return b
        }

        colorWell.widthAnchor.constraint(equalToConstant: 36).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 22).isActive = true
        nameField.placeholderString = "Part name"
        nameField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let stack = NSStackView(views: [
            header("Explode"),
            explodeSlider,
            row([NSTextField(labelWithString: "Direction"), explodeAxis]),
            header("Section Plane"),
            sectionEnabled,
            row([NSTextField(labelWithString: "Axis"), sectionAxis]),
            sectionSlider,
            sectionValue,
            sectionRange,
            sectionFlip,
            header("Display"),
            row([edges, grid]),
            xray,
            header("Appearance"),
            row([nameField, button("Rename", #selector(applyRename(_:)))]),
            row([NSTextField(labelWithString: "Color"), colorWell]),
            header("Transform"),
            row([numField(dxField), numField(dyField), numField(dzField)]),
            button("Move (dX, dY, dZ mm)", #selector(applyMove(_:))),
            row([rotAxis, numField(rotAngle, width: 46), button("Rotate°", #selector(applyRotate(_:)))]),
            row([numField(scaleField, width: 56), button("Scale", #selector(applyScale(_:)))]),
            header("Direct Modeling"),
            row([NSTextField(labelWithString: "Value mm"), numField(radiusField, width: 56)]),
            row([button("Fillet", #selector(applyFillet(_:))),
                 button("Chamfer", #selector(applyChamfer(_:))),
                 button("Shell", #selector(applyShell(_:)))]),
            header("Exact Properties"),
            button("Measure Selected Part", #selector(applyMeasure(_:))),
            measureLabel,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 16, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        explodeSlider.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        sectionSlider.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        nameField.widthAnchor.constraint(equalToConstant: 120).isActive = true
        measureLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let clip = NSView()
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(stack)
        let scroll = NSScrollView()
        scroll.documentView = clip
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            stack.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            clip.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        view = scroll
        refresh()
    }

    @objc private func changed(_ sender: NSControl) {
        guard let document else { return }
        switch sender {
        case explodeSlider: document.explode = explodeSlider.floatValue
        case explodeAxis: document.explodeAxis = ExplodeAxis.allCases[explodeAxis.selectedSegment]
        case sectionEnabled: document.section.enabled = sectionEnabled.state == .on
        case sectionAxis: document.section.axis = sectionAxis.selectedSegment
        case sectionSlider: document.section.position = sectionSlider.floatValue
        case sectionFlip: document.section.flipped = sectionFlip.state == .on
        case edges: document.showEdges = edges.state == .on
        case grid: document.showGrid = grid.state == .on
        case xray: document.xray = xray.state == .on
        case colorWell:
            let c = colorWell.color.usingColorSpace(.sRGB) ?? colorWell.color
            onColor?(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(c.alphaComponent))
        default: break
        }
    }

    @objc private func applyRename(_ sender: Any?) {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { onRename?(name) }
    }

    @objc private func applyMove(_ sender: Any?) {
        onTranslate?(dxField.doubleValue, dyField.doubleValue, dzField.doubleValue)
    }

    @objc private func applyRotate(_ sender: Any?) {
        onRotate?(rotAxis.selectedSegment, rotAngle.doubleValue)
    }

    @objc private func applyScale(_ sender: Any?) {
        let s = scaleField.doubleValue
        if s > 0 { onScale?(s) }
    }

    @objc private func applyFillet(_ sender: Any?) {
        let r = radiusField.doubleValue
        if r > 0 { onFillet?(r) }
    }

    @objc private func applyChamfer(_ sender: Any?) {
        let d = radiusField.doubleValue
        if d > 0 { onChamfer?(d) }
    }

    @objc private func applyShell(_ sender: Any?) {
        let t = radiusField.doubleValue
        if abs(t) > 1e-4 { onShell?(t) }
    }

    @objc private func applyMeasure(_ sender: Any?) { onMeasure?() }

    private func refresh() {
        guard isViewLoaded else { return }
        let enabled = document != nil
        for control: NSControl in [explodeSlider, explodeAxis, sectionEnabled, edges, grid, xray] {
            control.isEnabled = enabled
        }
        guard let document else { return }
        explodeSlider.floatValue = document.explode
        explodeAxis.selectedSegment = ExplodeAxis.allCases.firstIndex(of: document.explodeAxis) ?? 0
        let section = document.section
        sectionEnabled.state = section.enabled ? .on : .off
        for control: NSControl in [sectionAxis, sectionSlider, sectionFlip] { control.isEnabled = section.enabled }
        sectionAxis.selectedSegment = section.axis
        sectionSlider.floatValue = section.position
        sectionFlip.state = section.flipped ? .on : .off
        let (value, low, high) = document.sectionCoordinate(offsets: document.offsets)
        let axisName = ["X", "Y", "Z"][section.axis]
        func mm(_ v: Float) -> String { v.formatted(.number.precision(.fractionLength(2))) }
        sectionValue.stringValue = "\(axisName): \(mm(value)) mm"
        sectionRange.stringValue = "(\(mm(low)) … \(mm(high)))"
        sectionValue.textColor = section.enabled ? .labelColor : .disabledControlTextColor
        edges.state = document.showEdges ? .on : .off
        grid.state = document.showGrid ? .on : .off
        xray.state = document.xray ? .on : .off

        if document.selection.count == 1, let key = document.selection.first {
            nameField.stringValue = document.name(of: key)
        }
        if let m = document.lastMeasurement {
            func f(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }
            measureLabel.stringValue = """
            Volume: \(f(m.volumeMm3)) mm³ (\(f(m.volumeCm3)) cm³)
            Area: \(f(m.surfaceAreaMm2)) mm²
            Faces: \(m.faceCount)  Edges: \(m.edgeCount)  Solids: \(m.solidCount)
            """
        }
    }
}
