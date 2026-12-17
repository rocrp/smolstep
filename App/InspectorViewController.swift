import AppKit

/// Right pane: explode, section plane and display settings.
@MainActor
final class InspectorViewController: NSViewController {
    var document: DocumentState? {
        didSet {
            refresh()
            document?.observe { [weak self] _ in self?.refresh() }
        }
    }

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
    private let xray = NSButton(checkboxWithTitle: "X-ray other parts", target: nil, action: nil)

    override func loadView() {
        for control: NSControl in [explodeSlider, explodeAxis, sectionEnabled, sectionAxis, sectionSlider, sectionFlip,
                                   edges, xray] {
            control.target = self
            control.action = #selector(changed(_:))
        }
        explodeSlider.isContinuous = true
        sectionSlider.isContinuous = true
        explodeAxis.toolTip = "Auto spreads parts away from their assembly's center; X/Y/Z only along that axis."
        xray.toolTip = "Selected parts stay solid; everything else turns see-through."
        sectionValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sectionRange.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        sectionRange.textColor = .secondaryLabelColor

        func header(_ title: String) -> NSTextField {
            let label = NSTextField(labelWithString: title)
            label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            return label
        }
        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.spacing = 8
            return stack
        }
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
            edges,
            xray,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for v in [stack.views[0], stack.views[3], stack.views[10]] { stack.setCustomSpacing(4, after: v) }
        stack.setCustomSpacing(18, after: stack.views[2])
        stack.setCustomSpacing(18, after: stack.views[9])
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        explodeSlider.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        sectionSlider.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
        ])
        view = root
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
        case xray: document.xray = xray.state == .on
        default: break
        }
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let enabled = document != nil
        for control: NSControl in [explodeSlider, explodeAxis, sectionEnabled, edges, xray] { control.isEnabled = enabled }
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
        xray.state = document.xray ? .on : .off
    }
}
