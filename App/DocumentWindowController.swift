import AppKit

/// One window per model file: part tree | 3D view | inspector.
@MainActor
final class DocumentWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation {
    private let fileURL: URL?
    private let splitController = NSSplitViewController()
    private let treeController = PartTreeViewController()
    private let viewerController = ViewerViewController()
    private let inspectorController = InspectorViewController()
    private var document_: DocumentState?
    private let explodeSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)

    init(fileURL: URL?) {
        self.fileURL = fileURL
        let window = NSWindow(contentRect: Self.defaultFrame(),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 720, height: 440)
        super.init(window: window)

        let sidebar = NSSplitViewItem(sidebarWithViewController: treeController)
        sidebar.minimumThickness = 180
        sidebar.preferredThicknessFraction = 0.2
        let content = NSSplitViewItem(viewController: viewerController)
        let inspector = NSSplitViewItem(inspectorWithViewController: inspectorController)
        inspector.minimumThickness = 240
        inspector.maximumThickness = 320
        splitController.splitViewItems = [sidebar, content, inspector]
        let frame = window.frame
        window.contentViewController = splitController
        window.setFrame(frame, display: false)  // the split view would shrink it to its minimum

        let toolbar = NSToolbar(identifier: "SmolStepToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        explodeSlider.target = self
        explodeSlider.action = #selector(explodeChanged(_:))
        explodeSlider.isContinuous = true
        explodeSlider.isEnabled = false

        Task { await load() }
    }

    /// Most of the screen, so the model gets room: 85% of the visible area, at most
    /// 2000 × 1300 points, centered. Further windows cascade from the front one.
    private static func defaultFrame() -> NSRect {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: min(screen.width * 0.85, 2000), height: min(screen.height * 0.85, 1300))
        var frame = NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                           width: size.width, height: size.height)
        if let front = NSApp.keyWindow, front.windowController is DocumentWindowController {
            frame.origin = NSPoint(x: front.frame.minX + 28, y: front.frame.maxY - 28 - size.height)
        }
        return frame
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func load() async {
        guard let fileURL else {
            viewerController.showError("The file has no location on disk.")
            return
        }
        viewerController.showProgress("Opening \(fileURL.lastPathComponent)…")
        do {
            let (model, contentKey) = try await ImportClient.load(fileURL)
            let state = DocumentState(model: model)
            if !Self.debugOverrides, let saved = SavedState.load(fileURL: fileURL, contentKey: contentKey) {
                state.apply(saved)
            } else {
                state.smartGroup()  // first open: boards in flat assemblies explode as one
                state.selection = []
            }
            state.observe { [weak self] _ in self?.scheduleSave(fileURL: fileURL, contentKey: contentKey) }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.saveTask != nil else { return }
                    self.saveTask?.cancel()
                    state.savedState().save(fileURL: fileURL, contentKey: contentKey)
                }
            }
            document_ = state
            treeController.document = state
            inspectorController.document = state
            viewerController.document = state
            explodeSlider.isEnabled = true
            #if DEBUG
            // Demo recording: `-debugPlay YES [-debugPlayLoop YES] [-debugWindowSize 1280x800]`.
            if let size = UserDefaults.standard.string(forKey: "debugWindowSize")?.split(separator: "x")
                .compactMap({ Double($0) }), size.count == 2, let window {
                window.setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
                viewerController.fit()
            }
            if UserDefaults.standard.bool(forKey: "debugPlay") {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    self?.playExplode(nil)
                }
            }
            #endif
            explodeSlider.floatValue = state.explode
            state.observe { [weak self] change in
                if change == .scene, let self { self.explodeSlider.floatValue = state.explode }
            }
        } catch {
            viewerController.showError(error.localizedDescription)
        }
    }

    private var saveTask: Task<Void, Never>?

    /// Saves view state a moment after the last change, so slider drags write once.
    private func scheduleSave(fileURL: URL, contentKey: String) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let state = self?.document_ else { return }
            state.savedState().save(fileURL: fileURL, contentKey: contentKey)
        }
    }

    #if DEBUG
    private static var debugOverrides: Bool { UserDefaults.standard.object(forKey: "debugExplode") != nil
        || UserDefaults.standard.object(forKey: "debugSection") != nil
        || UserDefaults.standard.object(forKey: "debugXray") != nil }
    #else
    private static let debugOverrides = false
    #endif

    // MARK: Toolbar

    private static let explodeItem = NSToolbarItem.Identifier("explode")
    private static let fitItem = NSToolbarItem.Identifier("fit")
    private static let playItem = NSToolbarItem.Identifier("play")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.playItem, Self.explodeItem, Self.fitItem,
         .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.explodeItem:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Explode"
            item.toolTip = "Explode"
            let icon = NSImageView(image: NSImage(systemSymbolName: "rectangle.expand.vertical",
                                                  accessibilityDescription: nil)!)
            icon.contentTintColor = .secondaryLabelColor
            explodeSlider.widthAnchor.constraint(equalToConstant: 180).isActive = true
            let stack = NSStackView(views: [icon, explodeSlider])
            stack.spacing = 6
            item.view = stack
            return item
        case Self.playItem:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Play"
            item.toolTip = "Explode or assemble, animated (⌘E)"
            item.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play explode")
            item.action = #selector(playExplode(_:))
            item.target = self
            return item
        case Self.fitItem:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Fit"
            item.toolTip = "Fit model in window (⌘0, or double-click)"
            item.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "Fit")
            item.action = #selector(fitModel(_:))
            item.target = self
            return item
        default:
            return nil
        }
    }

    // MARK: Actions

    @objc private func explodeChanged(_ sender: NSSlider) {
        stopAnimation()
        document_?.explode = sender.floatValue
    }

    // MARK: Explode animation

    private var displayLink: CADisplayLink?
    private var animation: (from: Float, to: Float, start: CFTimeInterval, camera: (Camera, Camera)?)?
    private var lastAnimatedValue: Float?
    private static let animationDuration: CFTimeInterval = 1.2

    /// Animates to fully exploded, or back to assembled when more than half exploded.
    /// Pressing it again while running reverses from where the parts are.
    @objc func playExplode(_ sender: Any?) {
        guard let d = document_ else { return }
        let target: Float
        if let running = animation { target = running.to > 0.5 ? 0 : 1 } else { target = d.explode > 0.5 ? 0 : 1 }
        // Frame the end state on the way: zoom out while exploding, back in while assembling.
        let cameras = viewerController.currentCamera.flatMap { from in
            viewerController.fittedCamera(explode: target).map { (from, $0) }
        }
        animation = (d.explode, target, CACurrentMediaTime(), cameras)
        lastAnimatedValue = d.explode
        if displayLink == nil {
            let link = viewerController.view.displayLink(target: self, selector: #selector(animationFrame(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func animationFrame(_ link: CADisplayLink) {
        guard let d = document_, let a = animation else { return stopAnimation() }
        // Someone moved a slider meanwhile: they win.
        if let last = lastAnimatedValue, last != d.explode { return stopAnimation() }
        let distance = abs(a.to - a.from)
        let duration = max(Self.animationDuration * CFTimeInterval(distance), 0.15)
        let p = Float(min((link.targetTimestamp - a.start) / duration, 1))
        let eased = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2  // ease in-out cubic
        d.explode = a.from + (a.to - a.from) * eased
        if let (from, to) = a.camera { viewerController.moveCamera(from: from, to: to, progress: eased) }
        lastAnimatedValue = d.explode
        if p >= 1 {
            stopAnimation()
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "debugPlayLoop") {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1.2))
                    self?.playExplode(nil)
                }
            }
            #endif
        }
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        animation = nil
        lastAnimatedValue = nil
    }

    @objc func fitModel(_ sender: Any?) { viewerController.fit() }
    @objc func toggleEdges(_ sender: Any?) { document_?.showEdges.toggle() }
    @objc func toggleXray(_ sender: Any?) { document_?.xray.toggle() }
    @objc func toggleSection(_ sender: Any?) { document_?.section.enabled.toggle() }
    @objc func hideSelection(_ sender: Any?) {
        guard let d = document_ else { return }
        d.setHidden(d.selection, true)
    }
    @objc func isolateSelection(_ sender: Any?) {
        guard let d = document_ else { return }
        d.isolate(d.selection)
    }
    @objc func showAllParts(_ sender: Any?) { document_?.showAll() }
    @objc func groupSelection(_ sender: Any?) { document_?.groupSelection() }
    @objc func smartGroup(_ sender: Any?) {
        guard let d = document_ else { return }
        if d.smartGroup() == 0 { NSSound.beep() }
    }
    @objc func selectSimilar(_ sender: Any?) { document_?.selectSimilar() }
    @objc func ungroupSelection(_ sender: Any?) {
        guard let d = document_, d.selection.count == 1, case .group(let id) = d.selection.first else { return }
        d.ungroup(id)
    }
    @objc func toggleLock(_ sender: Any?) {
        guard let d = document_, d.selection.count == 1, let key = d.selection.first, d.canLock(key) else { return }
        d.toggleLock(key)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let d = document_ else { return false }
        let single = d.selection.count == 1 ? d.selection.first : nil
        switch item.action {
        case #selector(toggleEdges(_:)): item.state = d.showEdges ? .on : .off
        case #selector(toggleXray(_:)): item.state = d.xray ? .on : .off
        case #selector(toggleSection(_:)): item.state = d.section.enabled ? .on : .off
        case #selector(hideSelection(_:)), #selector(isolateSelection(_:)): return !d.selection.isEmpty
        case #selector(showAllParts(_:)): return d.hasHiddenParts
        case #selector(groupSelection(_:)): return !d.groupableSelection.isEmpty
        case #selector(selectSimilar(_:)): return !d.selection.isEmpty
        case #selector(ungroupSelection(_:)):
            if case .group = single { return true }
            return false
        case #selector(toggleLock(_:)):
            guard let single, d.canLock(single) else { return false }
            item.title = d.isLocked(single) ? "Unlock" : "Lock (Explode as One)"
        default: break
        }
        return true
    }
}
