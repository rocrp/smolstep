import AppKit
import MetalKit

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

    var onHUDAction: ((String) -> Void)? {
        didSet { hud.onAction = onHUDAction }
    }

    let hud = EditorHUDView(frame: .zero)
    let commandPalette = CommandPaletteView(frame: .zero)
    let parametersPanel = ParametersPanelView(frame: .zero)
    let orientationCube = OrientationCubeView(frame: .zero)
    let inlinePopover = InlineDimensionPopover(frame: .zero)
    let navSettings = NavigationSettingsView(frame: .zero)
    let sketchOverlay = SketchOverlayView(frame: .zero)
    var onAddParameter: (() -> Void)?
    var onDeleteParameter: ((String) -> Void)?
    var onSketchExtrude: ((SketchOverlayView.SketchTool, CGSize) -> Void)?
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
        metalView.onFit = { [weak self] in self?.fit() }
        metalView.onCameraChanged = { [weak self] in
            guard let self, let renderer = self.renderer else { return }
            self.orientationCube.sync(with: renderer.camera)
        }
        metalView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(metalView)

        hud.onAction = onHUDAction
        root.addSubview(hud)

        orientationCube.onSelectPreset = { [weak self] preset in self?.setViewPreset(preset) }
        orientationCube.onOrbitDelta = { [weak self] dx, dy in
            guard let self, let renderer = self.renderer else { return }
            renderer.camera.orbit(dx: dx, dy: -dy)
            self.orientationCube.sync(with: renderer.camera)
            self.metalView.needsDisplay = true
        }
        orientationCube.onToggleOrthographic = { [weak self] in self?.toggleOrthographic() }
        root.addSubview(orientationCube)

        sketchOverlay.isHidden = true
        sketchOverlay.onFinishExtrude = { [weak self] tool, size in self?.onSketchExtrude?(tool, size) }
        sketchOverlay.onExit = { [weak self] in self?.sketchOverlay.isHidden = true }
        root.addSubview(sketchOverlay)

        commandPalette.isHidden = true
        commandPalette.onSelect = { [weak self] id in self?.onHUDAction?(id) }
        commandPalette.onDismiss = { [weak self] in self?.commandPalette.isHidden = true }
        root.addSubview(commandPalette)

        parametersPanel.isHidden = true
        parametersPanel.onAddParameter = { [weak self] in self?.onAddParameter?() }
        parametersPanel.onDeleteParameter = { [weak self] name in self?.onDeleteParameter?(name) }
        parametersPanel.onClose = { [weak self] in
            self?.parametersPanel.isHidden = true
            self?.refreshHUDState()
        }
        root.addSubview(parametersPanel)

        inlinePopover.isHidden = true
        root.addSubview(inlinePopover)

        navSettings.isHidden = true
        navSettings.onClose = { [weak self] in self?.navSettings.isHidden = true }
        root.addSubview(navSettings)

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
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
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
            hud.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hud.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hud.topAnchor.constraint(equalTo: root.topAnchor),
            hud.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sketchOverlay.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sketchOverlay.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sketchOverlay.topAnchor.constraint(equalTo: root.topAnchor),
            sketchOverlay.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            orientationCube.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            orientationCube.topAnchor.constraint(equalTo: root.topAnchor, constant: 60),
            commandPalette.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            commandPalette.topAnchor.constraint(equalTo: root.topAnchor, constant: 120),
            parametersPanel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 76),
            parametersPanel.topAnchor.constraint(equalTo: root.topAnchor, constant: 62),
            inlinePopover.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            inlinePopover.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -72),
            navSettings.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            navSettings.topAnchor.constraint(equalTo: root.topAnchor, constant: 96),
            status.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            sizeLabel.leadingAnchor.constraint(equalTo: sizeBox.leadingAnchor, constant: 8),
            sizeLabel.trailingAnchor.constraint(equalTo: sizeBox.trailingAnchor, constant: -8),
            sizeLabel.topAnchor.constraint(equalTo: sizeBox.topAnchor, constant: 4),
            sizeLabel.bottomAnchor.constraint(equalTo: sizeBox.bottomAnchor, constant: -4),
            sizeBox.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            sizeBox.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        view = root
    }

    func toggleCommandPalette() {
        let show = commandPalette.isHidden
        commandPalette.isHidden = !show
        if show {
            commandPalette.setQuery("")
            commandPalette.focusInput()
        }
    }

    func toggleParametersPanel() {
        parametersPanel.isHidden.toggle()
        if !parametersPanel.isHidden { parametersPanel.reload() }
        refreshHUDState()
    }

    func toggleSketchMode() {
        sketchOverlay.isHidden.toggle()
        if !sketchOverlay.isHidden { sketchOverlay.loadSampleSketchIfEmpty() }
    }

    func toggleNavigationSettings() {
        navSettings.isHidden.toggle()
    }

    func toggleOrthographic() {
        guard let renderer else { return }
        renderer.camera.isOrthographic.toggle()
        orientationCube.sync(with: renderer.camera)
        metalView.needsDisplay = true
    }

    private func refreshHUDState() {
        guard let document else { return }
        if let renderer { orientationCube.sync(with: renderer.camera) }
        hud.updateState(selectionCount: document.selectedNodes.count,
                        canUndo: document.canUndo,
                        canRedo: document.canRedo,
                        showGrid: document.showGrid,
                        showEdges: document.showEdges,
                        parametersOpen: !parametersPanel.isHidden)
        hud.updateHistory(document.historyLabels)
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

    /// Frames the visible parts as they are displayed now (exploded or not).
    func fit() {
        guard let renderer, let target = fittedCamera(explode: nil) else { return }
        renderer.camera = target
        metalView.needsDisplay = true
    }

    /// The current camera moved to frame the visible parts at `explode` (nil: as displayed).
    func fittedCamera(explode: Float?) -> Camera? {
        guard let document, var camera = renderer?.camera else { return nil }
        let (lo, hi) = document.displayedBounds(offsets: document.offsets(at: explode ?? document.explode))
        let radius = max(simd_length(hi - lo) / 2, 1e-3)
        camera.fit(center: (lo + hi) / 2, radius: radius)
        camera.sceneRadius = max(camera.sceneRadius, radius)
        return camera
    }

    var currentCamera: Camera? { renderer?.camera }

    /// Moves the camera part of the way from `from` to `to` (for animations).
    func moveCamera(from: Camera, to: Camera, progress p: Float) {
        guard let renderer else { return }
        renderer.camera.target = from.target + (to.target - from.target) * p
        renderer.camera.distance = from.distance * pow(to.distance / from.distance, p)
        metalView.needsDisplay = true
    }

    /// Moves the camera to a standard CAD orientation (Top, Front, Right, Isometric).
    func setViewPreset(_ preset: Camera.ViewPreset) {
        guard let renderer else { return }
        renderer.camera.setPreset(preset)
        orientationCube.sync(with: renderer.camera)
        metalView.needsDisplay = true
    }

    private func update(_ change: DocumentState.Change) {
        guard let document, let renderer else { return }
        if change == .model {
            renderer.load(document.model, preserveCamera: true)
        }
        if change != .tree {
            let offsets = document.offsets
            renderer.scene = document.sceneState(offsets: offsets)
            let (lo, hi) = document.displayedBounds(offsets: offsets)
            renderer.camera.sceneRadius = max(document.model.radius, simd_length(hi - lo) / 2, 10)
            metalView.needsDisplay = true
        }
        refreshHUDState()
        if document.model.nodes.isEmpty {
            sizeLabel.stringValue = "Empty document — add from left rail or press S"
        } else {
            let (title, size) = document.selectionSize
            let text = [size.x, size.y, size.z].map { $0.formatted(.number.precision(.fractionLength(2))) }
                .joined(separator: " × ")
            sizeLabel.stringValue = "\(title): \(text) mm"
        }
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
