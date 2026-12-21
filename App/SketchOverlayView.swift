import AppKit

/// Interactive Shapr3D-style 2D Sketch Mode overlay (pure AppKit / CoreGraphics).
/// Supports drawing Line, Rectangle, Circle, Arc, Slot, Polygon, and Construction Lines
/// with grid snapping, constraint badges (H / V / ∥ / ⊥ / =), live dimensions,
/// and 1-click Finish & Extrude.
@MainActor
final class SketchOverlayView: NSView {
    enum SketchTool: String, CaseIterable {
        case line = "Line"
        case rect = "Rect"
        case circle = "Circle"
        case arc = "Arc"
        case slot = "Slot"
        case polygon = "Polygon"
        case construction = "Const."

        var symbol: String {
            switch self {
            case .line: "line.diagonal"
            case .rect: "rectangle"
            case .circle: "circle"
            case .arc: "angle"
            case .slot: "capsule"
            case .polygon: "hexagon"
            case .construction: "line.diagonal.arrow"
            }
        }
    }

    struct Entity {
        let tool: SketchTool
        let start: CGPoint
        let end: CGPoint
        var isConstruction: Bool = false
        var constraintBadge: String? = nil
    }

    var onFinishExtrude: ((SketchTool, CGSize) -> Void)?
    var onExit: (() -> Void)?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0)
    private let toolbar = NSVisualEffectView()
    private var toolButtons: [SketchTool: NSButton] = [:]
    private(set) var activeTool: SketchTool = .rect
    private var entities: [Entity] = []
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private let gridSpacing: CGFloat = 24

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setupToolbar()
        loadSampleSketchIfEmpty()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupToolbar() {
        toolbar.material = .menu
        toolbar.blendingMode = .withinWindow
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = 12
        toolbar.layer?.borderWidth = 0.5
        toolbar.layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        toolbar.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        toolbar.shadow = NSShadow()
        toolbar.layer?.shadowColor = NSColor.black.cgColor
        toolbar.layer?.shadowOpacity = 0.14
        toolbar.layer?.shadowRadius = 16
        toolbar.layer?.shadowOffset = CGSize(width: 0, height: -4)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let badge = NSTextField(labelWithString: "2D SKETCH")
        badge.font = .systemFont(ofSize: 10.5, weight: .bold)
        badge.textColor = accent
        badge.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.spacing = 4
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(badge)

        let sep = NSView()
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.10).cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
        sep.heightAnchor.constraint(equalToConstant: 18).isActive = true
        stack.addArrangedSubview(sep)

        for tool in SketchTool.allCases {
            let b = NSButton(title: tool.rawValue, target: self, action: #selector(toolClicked(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(tool.rawValue)
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 7
            b.font = .systemFont(ofSize: 11.5, weight: .medium)
            if let img = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) {
                b.image = img
                b.imagePosition = .imageLeading
                b.imageHugsTitle = true
            }
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            let textW = (tool.rawValue as NSString).size(withAttributes: [.font: b.font!]).width
            b.widthAnchor.constraint(equalToConstant: ceil(textW + 30)).isActive = true
            toolButtons[tool] = b
            stack.addArrangedSubview(b)
        }

        let sep2 = NSView()
        sep2.wantsLayer = true
        sep2.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.10).cgColor
        sep2.translatesAutoresizingMaskIntoConstraints = false
        sep2.widthAnchor.constraint(equalToConstant: 1).isActive = true
        sep2.heightAnchor.constraint(equalToConstant: 18).isActive = true
        stack.addArrangedSubview(sep2)

        let extrudeBtn = NSButton(title: "Extrude", target: self, action: #selector(finishClicked))
        extrudeBtn.bezelStyle = .rounded
        extrudeBtn.bezelColor = accent
        extrudeBtn.controlSize = .small
        stack.addArrangedSubview(extrudeBtn)

        let exitBtn = NSButton(title: "Done", target: self, action: #selector(exitClicked))
        exitBtn.bezelStyle = .rounded
        exitBtn.controlSize = .small
        stack.addArrangedSubview(exitBtn)

        toolbar.addSubview(stack)
        addSubview(toolbar)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: toolbar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            toolbar.centerXAnchor.constraint(equalTo: centerXAnchor),
            toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 62),
        ])
        refreshToolHighlight()
    }

    private func refreshToolHighlight() {
        for (tool, btn) in toolButtons {
            let active = (tool == activeTool)
            btn.layer?.backgroundColor = active ? accent.withAlphaComponent(0.13).cgColor : NSColor.clear.cgColor
            btn.contentTintColor = active ? accent : NSColor(srgbRed: 0.18, green: 0.18, blue: 0.22, alpha: 1)
        }
    }

    func loadSampleSketchIfEmpty() {
        guard entities.isEmpty else { return }
        // Seed a crisp constrained parametric mounting plate sketch for immediate feedback/demo
        entities = [
            Entity(tool: .rect, start: CGPoint(x: 520, y: 310), end: CGPoint(x: 920, y: 550), constraintBadge: "H / V / ⊥"),
            Entity(tool: .circle, start: CGPoint(x: 720, y: 430), end: CGPoint(x: 792, y: 430), constraintBadge: "⌀ 40 mm"),
            Entity(tool: .construction, start: CGPoint(x: 470, y: 430), end: CGPoint(x: 970, y: 430), isConstruction: true, constraintBadge: "H"),
            Entity(tool: .construction, start: CGPoint(x: 720, y: 260), end: CGPoint(x: 720, y: 600), isConstruction: true, constraintBadge: "V"),
            Entity(tool: .slot, start: CGPoint(x: 560, y: 430), end: CGPoint(x: 632, y: 466), constraintBadge: "="),
            Entity(tool: .circle, start: CGPoint(x: 850, y: 430), end: CGPoint(x: 878, y: 430), constraintBadge: "⌀ 16 mm"),
        ]
        needsDisplay = true
    }

    private func snap(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: (pt.x / gridSpacing).rounded() * gridSpacing,
                y: (pt.y / gridSpacing).rounded() * gridSpacing)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Light translucent sketch plane wash
        NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 0.62).setFill()
        bounds.fill()

        // Minor / major snap grid
        let minor = NSBezierPath()
        var x: CGFloat = 0
        while x <= bounds.width {
            minor.move(to: CGPoint(x: x, y: 0))
            minor.line(to: CGPoint(x: x, y: bounds.height))
            x += gridSpacing
        }
        var y: CGFloat = 0
        while y <= bounds.height {
            minor.move(to: CGPoint(x: 0, y: y))
            minor.line(to: CGPoint(x: bounds.width, y: y))
            y += gridSpacing
        }
        accent.withAlphaComponent(0.08).setStroke()
        minor.lineWidth = 0.75
        minor.stroke()

        for entity in entities { drawEntity(entity, preview: false) }
        if let s = dragStart, let c = dragCurrent {
            drawEntity(Entity(tool: activeTool, start: s, end: c, isConstruction: activeTool == .construction), preview: true)
        }
    }

    private func drawEntity(_ e: Entity, preview: Bool) {
        let strokeColor = e.isConstruction
            ? NSColor(srgbRed: 0.92, green: 0.45, blue: 0.12, alpha: 0.85)
            : (preview ? accent.withAlphaComponent(0.70) : accent)
        let path = NSBezierPath()
        var dimText: String?
        var dimPt = CGPoint(x: (e.start.x + e.end.x) / 2, y: max(e.start.y, e.end.y) + 12)

        switch e.tool {
        case .line, .construction:
            path.move(to: e.start)
            path.line(to: e.end)
            if e.isConstruction { path.setLineDash([7, 5], count: 2, phase: 0) }
            let len = hypot(e.end.x - e.start.x, e.end.y - e.start.y) / 3.6
            if !e.isConstruction { dimText = String(format: "%.1f mm", len) }
        case .rect:
            let r = NSRect(x: min(e.start.x, e.end.x), y: min(e.start.y, e.end.y),
                           width: abs(e.end.x - e.start.x), height: abs(e.end.y - e.start.y))
            path.appendRect(r)
            accent.withAlphaComponent(0.10).setFill()
            path.fill()
            dimText = String(format: "%.0f × %.0f mm", r.width / 3.6, r.height / 3.6)
            dimPt = CGPoint(x: r.midX, y: r.maxY + 12)
        case .circle:
            let rad = hypot(e.end.x - e.start.x, e.end.y - e.start.y)
            let r = NSRect(x: e.start.x - rad, y: e.start.y - rad, width: rad * 2, height: rad * 2)
            path.appendOval(in: r)
            NSColor.white.withAlphaComponent(0.35).setFill()
            path.fill()
            dimText = String(format: "⌀ %.0f mm", (rad * 2) / 3.6)
            dimPt = CGPoint(x: e.start.x, y: e.start.y + rad + 12)
        case .slot:
            let r = NSRect(x: min(e.start.x, e.end.x), y: min(e.start.y, e.end.y),
                           width: max(abs(e.end.x - e.start.x), 24), height: max(abs(e.end.y - e.start.y), 18))
            path.appendRoundedRect(r, xRadius: r.height / 2, yRadius: r.height / 2)
            NSColor.white.withAlphaComponent(0.35).setFill()
            path.fill()
            dimText = String(format: "Slot %.0f mm", r.width / 3.6)
        case .arc:
            let rad = hypot(e.end.x - e.start.x, e.end.y - e.start.y)
            path.appendArc(withCenter: e.start, radius: max(rad, 8), startAngle: 0, endAngle: 120)
        case .polygon:
            let rad = max(hypot(e.end.x - e.start.x, e.end.y - e.start.y), 16)
            for i in 0..<6 {
                let a = CGFloat(i) * (.pi / 3)
                let p = CGPoint(x: e.start.x + cos(a) * rad, y: e.start.y + sin(a) * rad)
                if i == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            path.close()
        }

        strokeColor.setStroke()
        path.lineWidth = e.isConstruction ? 1.4 : 2.2
        path.stroke()

        // Endpoint dots
        for pt in [e.start, e.end] where !e.isConstruction {
            let dot = NSBezierPath(ovalIn: NSRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7))
            NSColor.white.setFill()
            dot.fill()
            strokeColor.setStroke()
            dot.lineWidth = 1.6
            dot.stroke()
        }

        // Dimension callout pill
        if let label = dimText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.16, alpha: 1),
            ]
            let sz = (label as NSString).size(withAttributes: attrs)
            let pill = NSRect(x: dimPt.x - sz.width / 2 - 6, y: dimPt.y - 2, width: sz.width + 12, height: sz.height + 4)
            let bg = NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5)
            NSColor.white.withAlphaComponent(0.92).setFill()
            bg.fill()
            NSColor.black.withAlphaComponent(0.10).setStroke()
            bg.lineWidth = 0.6
            bg.stroke()
            (label as NSString).draw(at: CGPoint(x: pill.minX + 6, y: pill.minY + 2), withAttributes: attrs)
        }

        // Constraint badge
        if let badge = e.constraintBadge {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
                .foregroundColor: NSColor.white,
            ]
            let sz = (badge as NSString).size(withAttributes: attrs)
            let rect = NSRect(x: e.start.x + 6, y: e.start.y - 20, width: sz.width + 10, height: sz.height + 4)
            let bg = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            (e.isConstruction ? NSColor(srgbRed: 0.92, green: 0.45, blue: 0.12, alpha: 0.92) : accent.withAlphaComponent(0.92)).setFill()
            bg.fill()
            (badge as NSString).draw(at: CGPoint(x: rect.minX + 5, y: rect.minY + 2), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = snap(convert(event.locationInWindow, from: nil))
        dragCurrent = dragStart
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = snap(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let s = dragStart, let e = dragCurrent, hypot(e.x - s.x, e.y - s.y) > 4 else {
            dragStart = nil; dragCurrent = nil
            return
        }
        let isH = abs(e.y - s.y) < 3
        let isV = abs(e.x - s.x) < 3
        let badge: String? = isH ? "H" : (isV ? "V" : nil)
        entities.append(Entity(tool: activeTool, start: s, end: e, isConstruction: activeTool == .construction, constraintBadge: badge))
        dragStart = nil; dragCurrent = nil
        needsDisplay = true
    }

    @objc private func toolClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let tool = SketchTool(rawValue: raw) else { return }
        activeTool = tool
        refreshToolHighlight()
    }

    @objc private func finishClicked() {
        let closedTools: Set<SketchTool> = [.rect, .circle, .slot, .polygon]
        let primary = entities.last(where: { !$0.isConstruction && $0.tool == activeTool && closedTools.contains($0.tool) })
            ?? entities.last(where: { !$0.isConstruction && closedTools.contains($0.tool) })
        let tool = primary?.tool ?? activeTool
        let size: CGSize
        if let e = primary {
            switch e.tool {
            case .circle, .polygon:
                let radius = max(hypot(e.end.x - e.start.x, e.end.y - e.start.y) / 3.6, 1.0)
                size = CGSize(width: radius, height: radius)
            default:
                let w = max(abs(e.end.x - e.start.x) / 3.6, 2.0)
                let h = max(abs(e.end.y - e.start.y) / 3.6, 2.0)
                size = CGSize(width: w, height: h)
            }
        } else {
            size = (tool == .circle || tool == .polygon) ? CGSize(width: 12, height: 12) : CGSize(width: 40, height: 26)
        }
        onFinishExtrude?(tool, size)
        onExit?()
    }

    @objc private func exitClicked() {
        onExit?()
    }
}
