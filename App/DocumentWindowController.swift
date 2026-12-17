import AppKit

/// One window per STEP file: part tree | 3D view | inspector.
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 720, height: 440)
        window.setFrameAutosaveName("SmolStepDocument")
        super.init(window: window)

        let sidebar = NSSplitViewItem(sidebarWithViewController: treeController)
        sidebar.minimumThickness = 180
        sidebar.preferredThicknessFraction = 0.2
        let content = NSSplitViewItem(viewController: viewerController)
        let inspector = NSSplitViewItem(inspectorWithViewController: inspectorController)
        inspector.minimumThickness = 240
        inspector.maximumThickness = 320
        splitController.splitViewItems = [sidebar, content, inspector]
        window.contentViewController = splitController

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

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.explodeItem, Self.fitItem,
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

    @objc private func explodeChanged(_ sender: NSSlider) { document_?.explode = sender.floatValue }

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
        case #selector(groupSelection(_:)): return d.groupableSelection != nil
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
