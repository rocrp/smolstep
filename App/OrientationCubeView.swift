import AppKit
import simd

/// Shapr3D-style interactive 3D Orientation Cube (pure AppKit / CoreGraphics).
/// Renders live camera orientation, supports clicking faces to snap standard views,
/// double-clicking to reset to Isometric, dragging to orbit, and toggling Ortho/Persp projection.
@MainActor
final class OrientationCubeView: NSView {
    var yaw: Float = -.pi / 4 { didSet { needsDisplay = true } }
    var pitch: Float = .pi / 6 { didSet { needsDisplay = true } }
    var isOrthographic: Bool = false { didSet { updateProjectionButton() } }

    var onSelectPreset: ((Camera.ViewPreset) -> Void)?
    var onOrbitDelta: ((Float, Float) -> Void)?
    var onToggleOrthographic: (() -> Void)?

    private let accent = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1.0)
    private let projButton = NSButton()
    private var facePaths: [(Camera.ViewPreset, NSBezierPath, Float)] = []
    private var dragOrigin: NSPoint?
    private var didDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        projButton.isBordered = false
        projButton.wantsLayer = true
        projButton.layer?.cornerRadius = 6
        projButton.font = .systemFont(ofSize: 9.5, weight: .semibold)
        projButton.target = self
        projButton.action = #selector(projClicked)
        projButton.toolTip = "Toggle Perspective / Orthographic"
        projButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(projButton)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 86),
            heightAnchor.constraint(equalToConstant: 102),
            projButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            projButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            projButton.widthAnchor.constraint(equalToConstant: 50),
            projButton.heightAnchor.constraint(equalToConstant: 18),
        ])
        updateProjectionButton()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateProjectionButton() {
        projButton.title = isOrthographic ? "ORTHO" : "PERSP"
        projButton.contentTintColor = isOrthographic ? accent : NSColor(srgbRed: 0.36, green: 0.36, blue: 0.40, alpha: 1)
        projButton.layer?.backgroundColor = (isOrthographic ? accent.withAlphaComponent(0.14) : NSColor.white.withAlphaComponent(0.84)).cgColor
        projButton.layer?.borderWidth = 0.5
        projButton.layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
    }

    @objc private func projClicked() {
        isOrthographic.toggle()
        onToggleOrthographic?()
    }

    func sync(with camera: Camera) {
        yaw = camera.yaw
        pitch = camera.pitch
        if isOrthographic != camera.isOrthographic {
            isOrthographic = camera.isOrthographic
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let center = CGPoint(x: bounds.midX, y: bounds.midY + 8)
        let half: Float = 20.5

        // Compute camera basis matching Camera.swift (Z up)
        let forward = -SIMD3<Float>(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 0, 1)))
        let up = simd_cross(right, forward)

        func project(_ p: SIMD3<Float>) -> (CGPoint, Float) {
            let x = simd_dot(p, right)
            let y = simd_dot(p, up)
            let z = simd_dot(p, -forward) // positive towards viewer
            return (CGPoint(x: center.x + CGFloat(x), y: center.y + CGFloat(y)), z)
        }

        // Draw subtle backdrop circle
        let halo = NSBezierPath(ovalIn: NSRect(x: center.x - 36, y: center.y - 36, width: 72, height: 72))
        NSColor.white.withAlphaComponent(0.72).setFill()
        halo.fill()
        NSColor.black.withAlphaComponent(0.07).setStroke()
        halo.lineWidth = 0.75
        halo.stroke()

        // Draw RGB orientation triad axes from cube origin
        let axisOrigin = SIMD3<Float>(-half, -half, -half)
        let axes: [(SIMD3<Float>, NSColor, String)] = [
            (SIMD3(1, 0, 0), NSColor(srgbRed: 0.90, green: 0.24, blue: 0.22, alpha: 1), "X"),
            (SIMD3(0, 1, 0), NSColor(srgbRed: 0.16, green: 0.68, blue: 0.32, alpha: 1), "Y"),
            (SIMD3(0, 0, 1), NSColor(srgbRed: 0.12, green: 0.44, blue: 0.92, alpha: 1), "Z"),
        ]
        for (dir, color, lbl) in axes {
            let (p0, _) = project(axisOrigin)
            let (p1, _) = project(axisOrigin + dir * 32)
            let line = NSBezierPath()
            line.move(to: p0)
            line.line(to: p1)
            line.lineWidth = 1.6
            color.setStroke()
            line.stroke()
            let (pt, _) = project(axisOrigin + dir * 38)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                .foregroundColor: color,
            ]
            let sz = (lbl as NSString).size(withAttributes: attrs)
            (lbl as NSString).draw(at: CGPoint(x: pt.x - sz.width / 2, y: pt.y - sz.height / 2), withAttributes: attrs)
        }

        // Cube faces
        let faces: [(Camera.ViewPreset, String, SIMD3<Float>, [SIMD3<Float>])] = [
            (.top, "TOP", SIMD3(0, 0, 1), [SIMD3(-half, -half, half), SIMD3(half, -half, half), SIMD3(half, half, half), SIMD3(-half, half, half)]),
            (.bottom, "BOT", SIMD3(0, 0, -1), [SIMD3(-half, half, -half), SIMD3(half, half, -half), SIMD3(half, -half, -half), SIMD3(-half, -half, -half)]),
            (.front, "FRONT", SIMD3(0, -1, 0), [SIMD3(-half, -half, -half), SIMD3(half, -half, -half), SIMD3(half, -half, half), SIMD3(-half, -half, half)]),
            (.back, "BACK", SIMD3(0, 1, 0), [SIMD3(half, half, -half), SIMD3(-half, half, -half), SIMD3(-half, half, half), SIMD3(half, half, half)]),
            (.right, "RIGHT", SIMD3(1, 0, 0), [SIMD3(half, -half, -half), SIMD3(half, half, -half), SIMD3(half, half, half), SIMD3(half, -half, half)]),
            (.left, "LEFT", SIMD3(-1, 0, 0), [SIMD3(-half, half, -half), SIMD3(-half, -half, -half), SIMD3(-half, -half, half), SIMD3(-half, half, half)]),
        ]

        var visible: [(Camera.ViewPreset, String, NSBezierPath, Float, CGPoint)] = []
        for (preset, title, normal, corners) in faces {
            let facing = simd_dot(normal, -forward)
            guard facing > 0.02 else { continue }
            let projected = corners.map(project)
            let path = NSBezierPath()
            path.move(to: projected[0].0)
            for i in 1..<4 { path.line(to: projected[i].0) }
            path.close()
            let avgZ = projected.map(\.1).reduce(0, +) / 4.0
            let fc = CGPoint(x: projected.map(\.0.x).reduce(0, +) / 4.0,
                             y: projected.map(\.0.y).reduce(0, +) / 4.0)
            visible.append((preset, title, path, avgZ, fc))
        }
        visible.sort { $0.3 < $1.3 }
        facePaths = visible.map { ($0.0, $0.2, $0.3) }

        for (_, title, path, z, fc) in visible {
            let brightness = CGFloat(min(max(0.86 + (z / 40.0) * 0.12, 0.78), 0.99))
            NSColor(srgbRed: brightness, green: brightness + 0.005, blue: brightness + 0.012, alpha: 0.96).setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.22).setStroke()
            path.lineWidth = 0.8
            path.stroke()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 7.5, weight: .semibold),
                .foregroundColor: NSColor(srgbRed: 0.22, green: 0.22, blue: 0.26, alpha: 0.9),
            ]
            let sz = (title as NSString).size(withAttributes: attrs)
            (title as NSString).draw(at: CGPoint(x: fc.x - sz.width / 2, y: fc.y - sz.height / 2), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragOrigin = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let dx = Float(pt.x - origin.x)
        let dy = Float(pt.y - origin.y)
        if hypot(dx, dy) > 2 {
            didDrag = true
            dragOrigin = pt
            onOrbitDelta?(dx, dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragOrigin = nil }
        guard !didDrag else { return }
        if event.clickCount >= 2 {
            onSelectPreset?(.isometric)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        for (preset, path, _) in facePaths.reversed() {
            if path.contains(pt) {
                onSelectPreset?(preset)
                return
            }
        }
        onSelectPreset?(.isometric)
    }
}
