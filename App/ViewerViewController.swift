import AppKit
import MetalKit

/// MTKView that turns mouse and trackpad input into camera moves and picks.
/// Drag: orbit. Right-drag or Option-drag: pan. Scroll wheel or pinch: zoom.
/// Trackpad two-finger scroll: orbit (Shift: pan). Click: select (Command: add). Double-click: fit.
final class ViewerMTKView: MTKView {
    var renderer: Renderer?
    var onPick: ((Int?, _ extend: Bool) -> Void)?
    private var dragged = false

    override var acceptsFirstResponder: Bool { true }

    private func changed() { needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        dragged = false
        if event.clickCount == 2 { renderer?.fitCamera(); changed() }
    }

    override func mouseUp(with event: NSEvent) {
        guard !dragged, event.clickCount == 1, let renderer else { return }
        let point = convert(event.locationInWindow, from: nil)
        onPick?(renderer.pick(at: point, in: bounds.size), event.modifierFlags.contains(.command))
    }

    override func mouseDragged(with event: NSEvent) {
        dragged = true
        if event.modifierFlags.contains(.option) {
            renderer?.camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY), viewHeight: Float(bounds.height))
        } else {
            renderer?.camera.orbit(dx: Float(event.deltaX), dy: Float(event.deltaY))
        }
        changed()
    }

    override func rightMouseDragged(with event: NSEvent) {
        renderer?.camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY), viewHeight: Float(bounds.height))
        changed()
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            let (dx, dy) = (Float(event.scrollingDeltaX), Float(event.scrollingDeltaY))
            if event.modifierFlags.contains(.shift) {
                renderer?.camera.pan(dx: -dx, dy: -dy, viewHeight: Float(bounds.height))
            } else {
                renderer?.camera.orbit(dx: -dx, dy: -dy)
            }
        } else {
            renderer?.camera.zoom(factor: pow(1.1, Float(-event.scrollingDeltaY)))
        }
        changed()
    }

    override func magnify(with event: NSEvent) {
        renderer?.camera.zoom(factor: Float(1 / (1 + event.magnification)))
        changed()
    }
}

/// Center pane: the 3D view with a size readout, or progress / error while loading.
@MainActor
final class ViewerViewController: NSViewController {
    var document: DocumentState? {
        didSet {
            guard let document else { return }
            renderer?.load(document.model)
            status.isHidden = true
            sizeBox.isHidden = false
            update(.scene)
            document.observe { [weak self] change in self?.update(change) }
        }
    }

    private let metalView = ViewerMTKView(frame: .zero, device: nil)
    private var renderer: Renderer?
    private let status = NSStackView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let sizeBox = NSVisualEffectView()
    private let sizeLabel = NSTextField(labelWithString: "")

    override func loadView() {
        let root = NSView()
        renderer = Renderer(view: metalView)
        metalView.renderer = renderer
        metalView.delegate = renderer
        metalView.onPick = { [weak self] node, extend in self?.picked(node, extend: extend) }
        metalView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(metalView)

        spinner.style = .spinning
        statusLabel.alignment = .center
        statusLabel.textColor = .secondaryLabelColor
        status.orientation = .vertical
        status.addArrangedSubview(spinner)
        status.addArrangedSubview(statusLabel)
        status.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(status)

        sizeBox.material = .popover
        sizeBox.state = .active
        sizeBox.wantsLayer = true
        sizeBox.layer?.cornerRadius = 6
        sizeBox.isHidden = true
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        sizeLabel.isSelectable = true
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeBox.addSubview(sizeLabel)
        sizeBox.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sizeBox)

        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: root.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            status.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            sizeLabel.leadingAnchor.constraint(equalTo: sizeBox.leadingAnchor, constant: 8),
            sizeLabel.trailingAnchor.constraint(equalTo: sizeBox.trailingAnchor, constant: -8),
            sizeLabel.topAnchor.constraint(equalTo: sizeBox.topAnchor, constant: 4),
            sizeLabel.bottomAnchor.constraint(equalTo: sizeBox.bottomAnchor, constant: -4),
            sizeBox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            sizeBox.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        view = root
    }

    func showProgress(_ message: String) {
        statusLabel.stringValue = message
        spinner.isHidden = false
        spinner.startAnimation(nil)
        status.isHidden = false
    }

    func showError(_ message: String) {
        statusLabel.stringValue = "Can’t open this file.\n\(message)"
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        status.isHidden = false
    }

    func fit() {
        renderer?.fitCamera()
        metalView.needsDisplay = true
    }

    private func update(_ change: DocumentState.Change) {
        guard let document, let renderer else { return }
        if change != .tree {
            let offsets = document.offsets
            renderer.scene = document.sceneState(offsets: offsets)
            let (lo, hi) = document.displayedBounds(offsets: offsets)
            renderer.camera.sceneRadius = max(document.model.radius, simd_length(hi - lo) / 2)
            metalView.needsDisplay = true
        }
        let (title, size) = document.selectionSize
        let text = [size.x, size.y, size.z].map { $0.formatted(.number.precision(.fractionLength(2))) }
            .joined(separator: " × ")
        sizeLabel.stringValue = "\(title): \(text) mm"
    }

    private func picked(_ node: Int?, extend: Bool) {
        guard let document else { return }
        guard let node else {
            if !extend { document.selection = [] }
            return
        }
        // Select the part, or the group it belongs to.
        let key = document.groupKey(containing: node) ?? .node(node)
        if extend {
            if document.selection.contains(key) { document.selection.remove(key) } else { document.selection.insert(key) }
        } else {
            document.selection = [key]
        }
    }
}
