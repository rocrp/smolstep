import AppKit
import UniformTypeIdentifiers
import simd

/// One window per model file: part tree | 3D view | inspector.
@MainActor
final class DocumentWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation, NSWindowDelegate {
    private var fileURL: URL?
    private let splitController = NSSplitViewController()
    private let treeController = PartTreeViewController()
    private let viewerController = ViewerViewController()
    private let inspectorController = InspectorViewController()
    private var document_: DocumentState?
    private var editor: EditorClient?
    private var editorOpened = false
    private var editorOpenTask: Task<EditorClient, Error>?
    private var pendingEditTask: Task<Void, Never>?
    private var editGeneration: UInt64 = 0
    private var pendingSaveTask: Task<Void, Never>?
    private var saveGeneration: UInt64 = 0
    private var closeAfterSave = false
    private let parameters = ParametersStore()
    private var isRestoringParameters = false
    private var parametersDirty = false
    private var parameterEditGeneration: UInt64 = 0
    private var contentKey: String?
    private var keyMonitor: Any?
    private let explodeSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)

    var isDirty: Bool { document_?.isDirty ?? false }

    init(fileURL: URL?) {
        self.fileURL = fileURL
        let window = NSWindow(contentRect: Self.defaultFrame(),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 720, height: 440)
        super.init(window: window)
        window.delegate = self

        let sidebar = NSSplitViewItem(sidebarWithViewController: treeController)
        sidebar.minimumThickness = 180
        sidebar.preferredThicknessFraction = 0.2
        sidebar.isCollapsed = true
        let content = NSSplitViewItem(viewController: viewerController)
        let inspector = NSSplitViewItem(inspectorWithViewController: inspectorController)
        inspector.minimumThickness = 240
        inspector.maximumThickness = 320
        inspector.isCollapsed = true
        splitController.splitViewItems = [sidebar, content, inspector]
        let frame = window.frame
        window.contentViewController = splitController
        window.setFrame(frame, display: false)

        let toolbar = NSToolbar(identifier: "SmolStepToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        explodeSlider.target = self
        explodeSlider.action = #selector(explodeChanged(_:))
        explodeSlider.isContinuous = true
        explodeSlider.isEnabled = false

        viewerController.parametersPanel.bind(to: parameters)
        viewerController.onAddParameter = { [weak self] in self?.promptAddParameter() }
        viewerController.onDeleteParameter = { [weak self] name in self?.parameters.remove(name: name) }
        viewerController.onSketchExtrude = { [weak self] tool, size in
            guard let self else { return }
            let w = Double(size.width), h = Double(size.height)
            let (kind, params): (SketchKind, [Double]) = switch tool {
            case .circle: (.circle, [w, 0, 0, 0])
            case .slot: (.slot, [max(w, h), min(w, h), 0, 0])
            case .polygon: (.polygon, [6, w, 0, 0])
            default: (.roundedRect, [w, h, min(4.0, min(w, h) * 0.25), 0])
            }
            self.runEdit(label: "Sketch") {
                try await $0.extrudeSketch(kind, params: params, distance: 12)
            }
        }
        parameters.onChange = { [weak self] in
            guard let self else { return }
            self.viewerController.parametersPanel.reload()
            if !self.isRestoringParameters, let d = self.document_ {
                self.parameterEditGeneration &+= 1
                self.parametersDirty = true
                d.isDirty = true
                self.window?.isDocumentEdited = true
            }
        }

        // Single-key shortcuts: `S` opens Command Palette, `Space` toggles 2D Sketch Mode.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if mods.isEmpty {
                if self.window?.firstResponder is NSTextView { return event }
                if event.charactersIgnoringModifiers?.lowercased() == "s" {
                    self.viewerController.toggleCommandPalette()
                    return nil
                }
                if event.keyCode == 49 { // Space
                    self.viewerController.toggleSketchMode()
                    return nil
                }
            }
            return event
        }

        wireInspector()
        Task { await load() }
    }

    private func wireInspector() {
        inspectorController.onTranslate = { [weak self] dx, dy, dz in
            self?.runOnSingleNode { client, id in try await client.translate(nodeId: id, delta: SIMD3(dx, dy, dz)) }
        }
        inspectorController.onRotate = { [weak self] axisIdx, deg in
            guard let self else { return }
            var axis = SIMD3<Double>(0, 0, 0)
            axis[max(0, min(axisIdx, 2))] = 1
            let pivot = self.selectedNodeCenter()
            self.runOnSingleNode { client, id in
                try await client.rotate(nodeId: id, origin: pivot, axis: axis, angleDeg: deg)
            }
        }
        inspectorController.onScale = { [weak self] factor in
            guard let self else { return }
            let pivot = self.selectedNodeCenter()
            self.runOnSingleNode { client, id in
                try await client.scale(nodeId: id, center: pivot, factors: SIMD3(repeating: factor))
            }
        }
        inspectorController.onRename = { [weak self] name in
            self?.runOnSingleNode { client, id in try await client.rename(nodeId: id, name: name) }
        }
        inspectorController.onColor = { [weak self] r, g, b, a in
            self?.runOnSingleNode { client, id in try await client.setColor(nodeId: id, r: r, g: g, b: b, a: a) }
        }
        inspectorController.onFillet = { [weak self] radius in
            self?.runOnSingleNode { client, id in try await client.fillet(nodeId: id, radius: radius) }
        }
        inspectorController.onChamfer = { [weak self] distance in
            self?.runOnSingleNode { client, id in try await client.chamfer(nodeId: id, distance: distance) }
        }
        inspectorController.onShell = { [weak self] thickness in
            self?.runOnSingleNode { client, id in try await client.shell(nodeId: id, thickness: thickness) }
        }
        inspectorController.onMeasure = { [weak self] in self?.measureSelection(nil) }
        viewerController.onHUDAction = { [weak self] id in self?.handleHUDAction(id) }
    }

    private func handleHUDAction(_ id: String) {
        switch id {
        case "open_palette": openCommandPalette(nil)
        case "toggle_parameters": toggleParameters(nil)
        case "toggle_sketch": viewerController.toggleSketchMode()
        case "toggle_ortho": viewerController.toggleOrthographic()
        case "mode_overhang": document_?.displayMode = .overhangAnalysis
        case "mode_draft": document_?.displayMode = .draftAnalysis
        case "mode_wireframe": document_?.displayMode = .wireframe
        case "mode_shaded": document_?.displayMode = .shadedWithEdges
        case "toggle_nav_settings": viewerController.toggleNavigationSettings()
        case "export_obj": exportOBJ(nil)
        case "add_hole": addHoleSelection(nil)
        case "undo": undoEdit(nil)
        case "redo": redoEdit(nil)
        case "view_iso": viewIsometric(nil)
        case "view_top": viewTop(nil)
        case "view_front": viewFront(nil)
        case "view_right": viewRight(nil)
        case "view_fit": fitModel(nil)
        case "toggle_grid": toggleGrid(nil)
        case "toggle_edges": toggleEdges(nil)
        case "add_box": addBox(nil)
        case "add_cylinder": addCylinder(nil)
        case "add_sphere": addSphere(nil)
        case "add_cone": addCone(nil)
        case "add_torus": addTorus(nil)
        case "sketch_rrect": sketchRoundedRect(nil)
        case "sketch_polygon": sketchPolygon(nil)
        case "sketch_slot": sketchSlot(nil)
        case "sketch_revolve": sketchRevolve(nil)
        case "sketch_loft": sketchLoft(nil)
        case "sketch_sweep": sketchSweepPipe(nil)
        case "extrude_face": extrudeFaceSelection(nil)
        case "fillet": filletSelection(nil)
        case "chamfer": chamferSelection(nil)
        case "shell": shellSelection(nil)
        case "split_x": splitSelectionX(nil)
        case "split_y": splitSelectionY(nil)
        case "split_z": splitSelectionZ(nil)
        case "bool_union": booleanUnion(nil)
        case "bool_subtract": booleanSubtract(nil)
        case "bool_intersect": booleanIntersect(nil)
        case "duplicate": duplicateSelection(nil)
        case "linear_pattern": linearPatternSelection(nil)
        case "circular_pattern": circularPatternSelection(nil)
        case "mirror_x": mirrorSelectionX(nil)
        case "mirror_y": mirrorSelectionY(nil)
        case "mirror_z": mirrorSelectionZ(nil)
        case "align_ground": alignToGroundSelection(nil)
        case "center_origin": centerOnOriginSelection(nil)
        case "group": groupSelection(nil)
        case "measure": measureSelection(nil)
        case "delete": deleteSelection(nil)
        default: break
        }
    }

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

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to this document?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        alert.alertStyle = .warning
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            closeAfterSave = true
            saveDocument(nil)
            return false
        case .alertThirdButtonReturn:
            editor?.close()
            editor = nil
            return true
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        editor?.close()
        editor = nil
    }

    private func load() async {
        guard let fileURL else {
            // New blank CAD document
            let state = DocumentState(model: MeshModel.empty())
            state.showGrid = true
            document_ = state
            treeController.document = state
            inspectorController.document = state
            viewerController.document = state
            explodeSlider.isEnabled = true
            return
        }
        viewerController.showProgress("Opening \(fileURL.lastPathComponent)…")
        do {
            let (model, contentKey) = try await ImportClient.load(fileURL)
            let state = DocumentState(model: model)
            if !Self.debugOverrides, let saved = SavedState.load(fileURL: fileURL, contentKey: contentKey) {
                state.apply(saved)
            } else {
                state.smartGroup()
                state.selection = []
            }
            self.contentKey = contentKey
            for historyURL in SavedState.historyURLs(forPath: fileURL, contentKey: contentKey) {
                if let savedParams = state.featureHistory.loadJSON(from: historyURL) {
                    isRestoringParameters = true
                    defer { isRestoringParameters = false }
                    parameters.parameters = savedParams
                    state.historyLabels = state.featureHistory.labels
                    break
                }
            }
            state.observe { [weak self] _ in
                guard let self else { return }
                self.window?.isDocumentEdited = state.isDirty
                if let url = self.fileURL { self.scheduleSave(fileURL: url, contentKey: self.contentKey ?? contentKey) }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.saveTask != nil, let url = self.fileURL else { return }
                    self.saveTask?.cancel()
                    state.savedState().save(fileURL: url, contentKey: self.contentKey ?? contentKey)
                }
            }
            document_ = state
            treeController.document = state
            inspectorController.document = state
            viewerController.document = state
            explodeSlider.isEnabled = true
            #if DEBUG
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

    /// Lazily spins up the SmolStepEditor XPC session on first edit, keeping read-only viewing ultra-lightweight.
    /// Deduplicates concurrent callers so the session is never opened or reset twice.
    private func ensureEditor() async throws -> EditorClient {
        if let editor, editorOpened { return editor }
        if let task = editorOpenTask { return try await task.value }
        let url = fileURL
        let client = editor ?? EditorClient()
        editor = client
        let task = Task<EditorClient, Error> { @MainActor in
            if let url {
                let ext = url.pathExtension.lowercased()
                guard ext == "step" || ext == "stp" || ext == "igs" || ext == "iges" else {
                    throw EditorClient.EditorError.failed("Direct CAD editing supports STEP and IGES files. Use File → New CAD Document to model from scratch.")
                }
                _ = try await client.open(fileURL: url)
            } else {
                _ = try await client.newDocument()
            }
            self.editorOpened = true
            return client
        }
        editorOpenTask = task
        do {
            let ready = try await task.value
            editorOpenTask = nil
            return ready
        } catch {
            editorOpenTask = nil
            throw error
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private func saveSidecar(for modelURL: URL,
                             parameters snapshotParams: [UserParameter],
                             steps snapshotSteps: [FeatureStep],
                             savedParamGen: UInt64) throws {
        guard let d = document_ else { return }
        for url in SavedState.historyURLs(forPath: modelURL, contentKey: contentKey) {
            try d.featureHistory.saveJSON(to: url, parameters: snapshotParams, steps: snapshotSteps)
        }
        if parameterEditGeneration == savedParamGen {
            parametersDirty = false
        }
    }

    private func runEdit(label: String? = nil,
                         preflight: (@MainActor (DocumentState) -> Bool)? = nil,
                         onSuccess: (@MainActor (DocumentState) -> Void)? = nil,
                         _ op: @escaping (EditorClient) async throws -> EditResult) {
        let prev = pendingEditTask
        editGeneration &+= 1
        let gen = editGeneration
        pendingEditTask = Task { @MainActor [weak self] in
            if let prev { await prev.value }
            defer {
                if let self, self.editGeneration == gen {
                    self.pendingEditTask = nil
                }
            }
            guard let self, let d = self.document_ else { return }
            if let preflight, !preflight(d) {
                NSSound.beep()
                return
            }
            do {
                let client = try await self.ensureEditor()
                let result = try await op(client)
                if let label {
                    d.featureHistory.record(label: label, opKind: label.lowercased(), targetNodeId: result.outNodeId)
                    d.historyLabels = d.featureHistory.labels
                }
                onSuccess?(d)
                d.applyEdit(result, selectNodeId: result.outNodeId)
                let dirty = result.isDirty || self.parametersDirty
                d.isDirty = dirty
                self.window?.isDocumentEdited = dirty
            } catch {
                self.showError(error)
            }
        }
    }

    /// Selected node indices in user click order (first selected = Boolean target, second = tool).
    private var selectedNodeIds: [Int] {
        guard let d = document_ else { return [] }
        let ordered = d.selectionOrder.flatMap { d.nodes(for: $0) }
        var seen = Set<Int>()
        var result: [Int] = []
        for id in ordered where seen.insert(id).inserted { result.append(id) }
        for id in d.selectedNodes.sorted() where seen.insert(id).inserted { result.append(id) }
        return result
    }

    private func selectedNodeCenter() -> SIMD3<Double> {
        guard let d = document_, let id = selectedNodeIds.first, id < d.model.nodes.count else { return .zero }
        let c = d.model.nodes[id].center
        return SIMD3(Double(c.x), Double(c.y), Double(c.z))
    }

    private func runOnSingleNode(label: String? = nil, _ op: @escaping (EditorClient, Int) async throws -> EditResult) {
        guard let id = selectedNodeIds.first else {
            NSSound.beep()
            return
        }
        let hadPending = pendingEditTask != nil
        runEdit(label: label, preflight: { [weak self] d in
            guard let self, d.model.nodes.indices.contains(id) else { return false }
            return !hadPending || self.selectedNodeIds.first == id
        }) { client in try await op(client, id) }
    }

    private var saveTask: Task<Void, Never>?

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
    private static let addBoxItem = NSToolbarItem.Identifier("addBox")
    private static let undoItem = NSToolbarItem.Identifier("undo")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.undoItem, Self.addBoxItem, .flexibleSpace,
         Self.playItem, Self.explodeItem, Self.fitItem,
         .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.undoItem:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Undo"
            item.toolTip = "Undo last edit (⌘Z)"
            item.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo")
            item.action = #selector(undoEdit(_:))
            item.target = self
            return item
        case Self.addBoxItem:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Add Box"
            item.toolTip = "Add a Box primitive"
            item.image = NSImage(systemSymbolName: "cube.fill", accessibilityDescription: "Add Box")
            item.action = #selector(addBox(_:))
            item.target = self
            return item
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

    // MARK: Save & Export

    @objc func saveDocument(_ sender: Any?) {
        guard fileURL != nil else { return saveDocumentAs(sender) }
        let prevSave = pendingSaveTask
        saveGeneration &+= 1
        let mySaveGen = saveGeneration
        pendingSaveTask = Task { @MainActor [weak self] in
            if let prevSave { await prevSave.value }
            guard let self, let url = self.fileURL else { return }
            do {
                let ext = url.pathExtension.lowercased()
                let isEditableCAD = (ext == "step" || ext == "stp" || ext == "igs" || ext == "iges")
                let client = isEditableCAD ? try await self.ensureEditor() : nil
                while let edit = self.pendingEditTask { await edit.value }
                let savedEditGen = self.editGeneration
                let savedParamGen = self.parameterEditGeneration
                let snapshotParams = self.parameters.parameters
                let snapshotSteps = self.document_?.featureHistory.steps ?? []
                if let client {
                    let format: ExportFormat = (ext == "igs" || ext == "iges") ? .iges : .step
                    try await client.export(to: url, format: format)
                    try await client.markSaved()
                    self.contentKey = try await Task.detached(priority: .utility) {
                        try ImportClient.contentKey(of: url)
                    }.value
                }
                try self.saveSidecar(for: url, parameters: snapshotParams, steps: snapshotSteps, savedParamGen: savedParamGen)
                let hasNewerEdits = (self.pendingEditTask != nil
                    || self.editGeneration != savedEditGen
                    || self.parameterEditGeneration != savedParamGen)
                if !hasNewerEdits {
                    self.document_?.isDirty = false
                    self.window?.isDocumentEdited = false
                    if self.saveGeneration == mySaveGen && self.closeAfterSave {
                        self.closeAfterSave = false
                        self.window?.close()
                    }
                } else if self.saveGeneration == mySaveGen {
                    self.closeAfterSave = false
                }
            } catch {
                if self.saveGeneration == mySaveGen {
                    self.closeAfterSave = false
                }
                self.showError(error)
            }
        }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        let base = fileURL?.deletingPathExtension().lastPathComponent ?? "model"
        exportWithPanel(format: .step, defaultName: "\(base).step", updateURL: true)
    }
    @objc func exportSTEP(_ sender: Any?) { exportWithPanel(format: .step, defaultName: "model.step", updateURL: false) }
    @objc func exportIGES(_ sender: Any?) { exportWithPanel(format: .iges, defaultName: "model.igs", updateURL: false) }
    @objc func exportSTLBinary(_ sender: Any?) { exportWithPanel(format: .stlBinary, defaultName: "model.stl", updateURL: false) }
    @objc func exportSTLASCII(_ sender: Any?) { exportWithPanel(format: .stlASCII, defaultName: "model.stl", updateURL: false) }

    @objc func exportOBJ(_ sender: Any?) {
        guard let model = document_?.model, let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "model") + ".obj"
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let dest = panel.url else { return }
            Task { @MainActor in
                do {
                    var out = "# Exported by SmolStep\n"
                    var vOffset = 1
                    try model.data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { throw CocoaError(.fileReadUnknown) }
                        let vPtr = base.advanced(by: Int(model.header.vertices.offset))
                            .assumingMemoryBound(to: SmolVertex.self)
                        let iPtr = base.advanced(by: Int(model.header.indices.offset))
                            .assumingMemoryBound(to: UInt32.self)
                        let world = model.worldTransforms()
                        for (nodeIndex, node) in model.nodes.enumerated() {
                            guard let partIdx = node.part else { continue }
                            let part = model.parts[partIdx]
                            let m = nodeIndex < world.count ? world[nodeIndex] : matrix_identity_float4x4
                            out += "o \(node.name.replacingOccurrences(of: " ", with: "_"))\n"
                            let vStart = Int(part.vertexStart)
                            let vCount = Int(part.vertexCount)
                            for i in 0..<vCount {
                                let v = vPtr[vStart + i]
                                let wp = m * SIMD4<Float>(v.position.0, v.position.1, v.position.2, 1)
                                out += String(format: "v %.4f %.4f %.4f\n", wp.x, wp.y, wp.z)
                            }
                            let iStart = Int(part.indexStart)
                            let iCount = Int(part.indexCount)
                            var t = 0
                            while t + 2 < iCount {
                                let a = Int(iPtr[iStart + t]) + vOffset
                                let b = Int(iPtr[iStart + t + 1]) + vOffset
                                let c = Int(iPtr[iStart + t + 2]) + vOffset
                                out += "f \(a) \(b) \(c)\n"
                                t += 3
                            }
                            vOffset += vCount
                        }
                    }
                    try out.write(to: dest, atomically: true, encoding: .utf8)
                } catch {
                    self?.showError(error)
                }
            }
        }
    }

    private func exportWithPanel(format: ExportFormat, defaultName: String, updateURL: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = updateURL ? defaultName : (fileURL?.lastPathComponent ?? defaultName)
        panel.canCreateDirectories = true
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .OK, let dest = panel.url else {
                if updateURL { self.closeAfterSave = false }
                return
            }
            let prevSave = self.pendingSaveTask
            let mySaveGen: UInt64
            if updateURL {
                self.saveGeneration &+= 1
                mySaveGen = self.saveGeneration
            } else {
                mySaveGen = 0
            }
            let task = Task { @MainActor in
                if let prevSave { await prevSave.value }
                do {
                    let client = try await self.ensureEditor()
                    while let edit = self.pendingEditTask { await edit.value }
                    let savedEditGen = self.editGeneration
                    let savedParamGen = self.parameterEditGeneration
                    let snapshotParams = self.parameters.parameters
                    let snapshotSteps = self.document_?.featureHistory.steps ?? []
                    try await client.export(to: dest, format: format)
                    if updateURL {
                        self.fileURL = dest
                        self.window?.representedURL = dest
                        self.window?.title = dest.lastPathComponent
                        try await client.markSaved()
                        self.contentKey = try await Task.detached(priority: .utility) {
                            try ImportClient.contentKey(of: dest)
                        }.value
                        try self.saveSidecar(for: dest, parameters: snapshotParams, steps: snapshotSteps, savedParamGen: savedParamGen)
                        let hasNewerEdits = (self.pendingEditTask != nil
                            || self.editGeneration != savedEditGen
                            || self.parameterEditGeneration != savedParamGen)
                        if !hasNewerEdits {
                            self.document_?.isDirty = false
                            self.window?.isDocumentEdited = false
                            if self.saveGeneration == mySaveGen && self.closeAfterSave {
                                self.closeAfterSave = false
                                self.window?.close()
                            }
                        } else if self.saveGeneration == mySaveGen {
                            self.closeAfterSave = false
                        }
                    }
                } catch {
                    if updateURL && self.saveGeneration == mySaveGen { self.closeAfterSave = false }
                    self.showError(error)
                }
            }
            if updateURL { self.pendingSaveTask = task }
        }
    }

    // MARK: Edit / Undo / Redo

    @objc func undoEdit(_ sender: Any?) {
        runEdit(onSuccess: { d in
            d.featureHistory.didUndo()
            d.historyLabels = d.featureHistory.labels
        }) { try await $0.undo() }
    }
    @objc func redoEdit(_ sender: Any?) {
        runEdit(onSuccess: { d in
            d.featureHistory.didRedo()
            d.historyLabels = d.featureHistory.labels
        }) { try await $0.redo() }
    }
    @objc func deleteSelection(_ sender: Any?) {
        let ids = selectedNodeIds.sorted(by: >)
        guard !ids.isEmpty else { NSSound.beep(); return }
        let prev = pendingEditTask
        editGeneration &+= 1
        let gen = editGeneration
        pendingEditTask = Task { @MainActor [weak self] in
            if let prev { await prev.value }
            defer {
                if let self, self.editGeneration == gen {
                    self.pendingEditTask = nil
                }
            }
            guard let self, let d = self.document_ else { return }
            let validIds = ids.allSatisfy { d.model.nodes.indices.contains($0) }
            if !validIds || (prev != nil && self.selectedNodeIds.sorted(by: >) != ids) {
                NSSound.beep()
                return
            }
            var last: EditResult?
            do {
                let client = try await self.ensureEditor()
                for id in ids { last = try await client.delete(nodeId: id) }
                if let last {
                    d.featureHistory.record(label: "Delete", opKind: "delete", targetNodeId: last.outNodeId)
                    d.historyLabels = d.featureHistory.labels
                    d.applyEdit(last, selectNodeId: nil)
                    let dirty = last.isDirty || self.parametersDirty
                    d.isDirty = dirty
                    self.window?.isDocumentEdited = dirty
                }
            } catch {
                // Reload the last successful partial delete so the viewport and history stay in sync.
                if let last {
                    d.featureHistory.record(label: "Delete", opKind: "delete", targetNodeId: last.outNodeId)
                    d.historyLabels = d.featureHistory.labels
                    d.applyEdit(last, selectNodeId: nil)
                    let dirty = last.isDirty || self.parametersDirty
                    d.isDirty = dirty
                    self.window?.isDocumentEdited = dirty
                }
                self.showError(error)
            }
        }
    }

    // MARK: Primitives

    private func promptValues(title: String, fields: [(String, String)]) -> [Double]? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        var inputs: [NSTextField] = []
        for (label, def) in fields {
            let row = NSStackView()
            row.spacing = 8
            let lbl = NSTextField(labelWithString: label)
            lbl.widthAnchor.constraint(equalToConstant: 110).isActive = true
            let tf = NSTextField(string: def)
            tf.widthAnchor.constraint(equalToConstant: 90).isActive = true
            row.addArrangedSubview(lbl)
            row.addArrangedSubview(tf)
            stack.addArrangedSubview(row)
            inputs.append(tf)
        }
        alert.accessoryView = stack
        stack.layoutSubtreeIfNeeded()
        alert.accessoryView?.setFrameSize(stack.fittingSize)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return inputs.map { parameters.evaluate($0.stringValue) ?? $0.doubleValue }
    }

    @objc func addBox(_ sender: Any?) {
        guard let v = promptValues(title: "Add Box (mm)", fields: [("Width (X)", "20"), ("Depth (Y)", "20"), ("Height (Z)", "20")]) else { return }
        runEdit { try await $0.addPrimitive(.box, params: [v[0], v[1], v[2], 1]) }
    }

    @objc func addCylinder(_ sender: Any?) {
        guard let v = promptValues(title: "Add Cylinder (mm)", fields: [("Radius", "10"), ("Height", "25")]) else { return }
        runEdit { try await $0.addPrimitive(.cylinder, params: [v[0], v[1], 0, 0]) }
    }

    @objc func addSphere(_ sender: Any?) {
        guard let v = promptValues(title: "Add Sphere (mm)", fields: [("Radius", "10")]) else { return }
        runEdit { try await $0.addPrimitive(.sphere, params: [v[0], 0, 0, 0]) }
    }

    @objc func addCone(_ sender: Any?) {
        guard let v = promptValues(title: "Add Cone (mm)", fields: [("Bottom Radius", "10"), ("Top Radius", "0"), ("Height", "20")]) else { return }
        runEdit { try await $0.addPrimitive(.cone, params: [v[0], v[1], v[2], 0]) }
    }

    @objc func addTorus(_ sender: Any?) {
        guard let v = promptValues(title: "Add Torus (mm)", fields: [("Major Radius", "15"), ("Minor Radius", "4")]) else { return }
        runEdit { try await $0.addPrimitive(.torus, params: [v[0], v[1], 0, 0]) }
    }

    // MARK: Booleans & Direct Modeling

    private func runBoolean(_ op: BooleanOp) {
        let ids = selectedNodeIds
        guard ids.count == 2 else { return }
        let hadPending = pendingEditTask != nil
        runEdit(preflight: { [weak self] d in
            guard let self,
                  d.model.nodes.indices.contains(ids[0]),
                  d.model.nodes.indices.contains(ids[1]) else { return false }
            return !hadPending || self.selectedNodeIds == ids
        }) { try await $0.boolean(op, target: ids[0], tool: ids[1], keepTool: false) }
    }

    @objc func booleanUnion(_ sender: Any?) { runBoolean(.union) }
    @objc func booleanSubtract(_ sender: Any?) { runBoolean(.subtract) }
    @objc func booleanIntersect(_ sender: Any?) { runBoolean(.intersect) }

    @objc func filletSelection(_ sender: Any?) {
        guard let v = promptValues(title: "Fillet All Edges (mm)", fields: [("Radius", "1.0")]) else { return }
        runOnSingleNode { client, id in try await client.fillet(nodeId: id, radius: v[0]) }
    }

    @objc func chamferSelection(_ sender: Any?) {
        guard let v = promptValues(title: "Chamfer All Edges (mm)", fields: [("Distance", "1.0")]) else { return }
        runOnSingleNode { client, id in try await client.chamfer(nodeId: id, distance: v[0]) }
    }

    @objc func shellSelection(_ sender: Any?) {
        guard let v = promptValues(title: "Shell / Hollow (mm)", fields: [("Thickness", "-1.0")]) else { return }
        runOnSingleNode { client, id in try await client.shell(nodeId: id, thickness: v[0]) }
    }

    @objc func splitSelectionX(_ sender: Any?) { splitSelection(normal: SIMD3(1, 0, 0)) }
    @objc func splitSelectionY(_ sender: Any?) { splitSelection(normal: SIMD3(0, 1, 0)) }
    @objc func splitSelectionZ(_ sender: Any?) { splitSelection(normal: SIMD3(0, 0, 1)) }

    private func splitSelection(normal: SIMD3<Double>) {
        let center = selectedNodeCenter()
        runOnSingleNode { client, id in try await client.splitByPlane(nodeId: id, origin: center, normal: normal) }
    }

    @objc func duplicateSelection(_ sender: Any?) {
        runOnSingleNode { client, id in try await client.duplicate(nodeId: id, offset: SIMD3(10, 0, 0)) }
    }

    @objc func alignToGroundSelection(_ sender: Any?) {
        runOnSingleNode { client, id in try await client.alignToGround(nodeId: id) }
    }

    @objc func centerOnOriginSelection(_ sender: Any?) {
        runOnSingleNode { client, id in try await client.centerOnOrigin(nodeId: id) }
    }

    @objc func mirrorSelectionX(_ sender: Any?) { mirrorSelection(normal: SIMD3(1, 0, 0)) }
    @objc func mirrorSelectionY(_ sender: Any?) { mirrorSelection(normal: SIMD3(0, 1, 0)) }
    @objc func mirrorSelectionZ(_ sender: Any?) { mirrorSelection(normal: SIMD3(0, 0, 1)) }

    private func mirrorSelection(normal: SIMD3<Double>) {
        runOnSingleNode { client, id in
            try await client.mirror(nodeId: id, origin: .zero, normal: normal, copy: true)
        }
    }

    @objc func linearPatternSelection(_ sender: Any?) {
        guard let v = promptValues(title: "Linear Pattern",
                                   fields: [("Count", "3"), ("Step X (mm)", "25"), ("Step Y (mm)", "0"), ("Step Z (mm)", "0")]) else { return }
        let count = max(2, Int(v[0].rounded()))
        runOnSingleNode { client, id in
            try await client.linearPattern(nodeId: id, count: count, step: SIMD3(v[1], v[2], v[3]))
        }
    }

    @objc func circularPatternSelection(_ sender: Any?) {
        guard let v = promptValues(title: "Circular Pattern (around Z)",
                                   fields: [("Count", "6"), ("Total Angle (°)", "360")]) else { return }
        let count = max(2, Int(v[0].rounded()))
        runOnSingleNode { client, id in
            try await client.circularPattern(nodeId: id, count: count, origin: .zero, axis: SIMD3(0, 0, 1),
                                             totalAngleDeg: v[1])
        }
    }

    @objc func extrudeFaceSelection(_ sender: Any?) {
        guard let v = promptValues(title: "Extrude Face (Push/Pull)",
                                   fields: [("Face Index (0…)", "0"), ("Distance (mm)", "5.0")]) else { return }
        let faceIdx = max(0, Int(v[0].rounded()))
        let dist = v[1]
        let mode: ExtrudeMode = dist >= 0 ? .union : .subtract
        runOnSingleNode { client, id in
            try await client.extrudeFace(nodeId: id, faceIndex: faceIdx, distance: dist, mode: mode)
        }
    }

    // MARK: Module 4: Sketch -> Solid

    @objc func sketchRoundedRect(_ sender: Any?) {
        guard let v = promptValues(title: "Extrude Rounded Rectangle (mm)",
                                   fields: [("Width", "36"), ("Depth", "24"), ("Corner Radius", "5"), ("Height", "12")]) else { return }
        runEdit { try await $0.extrudeSketch(.roundedRect, params: [v[0], v[1], v[2], 0], distance: v[3]) }
    }

    @objc func sketchPolygon(_ sender: Any?) {
        guard let v = promptValues(title: "Extrude Regular Polygon (mm)",
                                   fields: [("Sides", "6"), ("Radius", "14"), ("Height", "16")]) else { return }
        runEdit { try await $0.extrudeSketch(.polygon, params: [v[0], v[1], 0, 0], distance: v[2]) }
    }

    @objc func sketchSlot(_ sender: Any?) {
        guard let v = promptValues(title: "Extrude Slot (mm)",
                                   fields: [("Length", "30"), ("Width", "12"), ("Height", "10")]) else { return }
        runEdit { try await $0.extrudeSketch(.slot, params: [v[0], v[1], 0, 0], distance: v[2]) }
    }

    @objc func sketchRevolve(_ sender: Any?) {
        guard let v = promptValues(title: "Revolve Circle Profile",
                                   fields: [("Profile Radius (mm)", "6"), ("Axis Offset X (mm)", "18"), ("Angle (°)", "360")]) else { return }
        runEdit { try await $0.revolveSketch(.circle, params: [v[0], 0, 0, 0], offsetX: v[1], angleDeg: v[2]) }
    }

    @objc func sketchLoft(_ sender: Any?) {
        guard let v = promptValues(title: "Loft Circle → Rectangle (mm)",
                                   fields: [("Bottom Radius", "14"), ("Top Width", "30"), ("Top Depth", "18"), ("Height", "28")]) else { return }
        runEdit { try await $0.loftCircleToRect(radius: v[0], width: v[1], depth: v[2], height: v[3]) }
    }

    @objc func sketchSweepPipe(_ sender: Any?) {
        guard let v = promptValues(title: "Sweep Curved Pipe (mm)",
                                   fields: [("Tube Radius", "4")]) else { return }
        let path: [SIMD3<Double>] = [
            SIMD3(0, 0, 0),
            SIMD3(0, 0, 22),
            SIMD3(22, 14, 34),
            SIMD3(44, 0, 26),
        ]
        runEdit(label: "Sweep") { try await $0.sweepPipe(radius: v[0], points: path) }
    }

    // MARK: Module 5: Fusion 360 Power-User Workflow

    @objc func openCommandPalette(_ sender: Any?) {
        viewerController.toggleCommandPalette()
    }

    @objc func toggleParameters(_ sender: Any?) {
        viewerController.toggleParametersPanel()
    }

    private func promptAddParameter() {
        let alert = NSAlert()
        alert.messageText = "Add Parameter (fx)"
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        let nameField = NSTextField(string: "rib_t")
        let exprField = NSTextField(string: "wall * 0.8")
        for (label, tf) in [("Name", nameField), ("Expression (mm)", exprField)] {
            let row = NSStackView()
            row.spacing = 8
            let lbl = NSTextField(labelWithString: label)
            lbl.widthAnchor.constraint(equalToConstant: 110).isActive = true
            tf.widthAnchor.constraint(equalToConstant: 140).isActive = true
            row.addArrangedSubview(lbl)
            row.addArrangedSubview(tf)
            stack.addArrangedSubview(row)
        }
        alert.accessoryView = stack
        stack.layoutSubtreeIfNeeded()
        alert.accessoryView?.setFrameSize(stack.fittingSize)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        parameters.set(name: nameField.stringValue, expression: exprField.stringValue)
    }

    @objc func addHoleSelection(_ sender: Any?) {
        guard let d = document_, let id = selectedNodeIds.first, id < d.model.nodes.count else {
            NSSound.beep()
            return
        }
        let node = d.model.nodes[id]
        // node.center / node.boundsMax are already in assembled world coordinates.
        let defaultDepth = max(Double(node.size.z), 1.0)
        guard let v = promptValues(title: "Hole / Counterbore (mm or fx)",
                                   fields: [("Diameter", "bore_d"),
                                            ("Depth", String(format: "%.1f", defaultDepth)),
                                            ("Counterbore Ø (0=off)", "cbore_d"),
                                            ("Counterbore Depth", "6")]) else { return }
        let top = SIMD3<Double>(Double(node.center.x), Double(node.center.y), Double(node.boundsMax.z))
        runOnSingleNode(label: "Hole") { client, id in
            try await client.addHole(nodeId: id, center: top, direction: SIMD3(0, 0, -1),
                                     diameter: v[0], depth: v[1],
                                     cboreDiameter: v[2], cboreDepth: v[3])
        }
    }

    @objc func measureSelection(_ sender: Any?) {
        guard let requestedId = selectedNodeIds.first else { NSSound.beep(); return }
        let editToWait = pendingEditTask
        Task { @MainActor [weak self] in
            guard let self, let d = self.document_ else { return }
            await editToWait?.value
            guard d.model.nodes.indices.contains(requestedId),
                  editToWait == nil || self.selectedNodeIds.first == requestedId else {
                NSSound.beep()
                return
            }
            do {
                let client = try await self.ensureEditor()
                d.lastMeasurement = try await client.measure(nodeId: requestedId)
            } catch {
                self.showError(error)
            }
        }
    }

    // MARK: Explode animation

    private var displayLink: CADisplayLink?
    private var animation: (from: Float, to: Float, start: CFTimeInterval, camera: (Camera, Camera)?)?
    private var lastAnimatedValue: Float?
    private static let animationDuration: CFTimeInterval = 1.2

    @objc func playExplode(_ sender: Any?) {
        guard let d = document_ else { return }
        let target: Float
        if let running = animation { target = running.to > 0.5 ? 0 : 1 } else { target = d.explode > 0.5 ? 0 : 1 }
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
        if let last = lastAnimatedValue, last != d.explode { return stopAnimation() }
        let distance = abs(a.to - a.from)
        let duration = max(Self.animationDuration * CFTimeInterval(distance), 0.15)
        let p = Float(min((link.targetTimestamp - a.start) / duration, 1))
        let eased = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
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
    @objc func viewTop(_ sender: Any?) { viewerController.setViewPreset(.top) }
    @objc func viewFront(_ sender: Any?) { viewerController.setViewPreset(.front) }
    @objc func viewRight(_ sender: Any?) { viewerController.setViewPreset(.right) }
    @objc func viewIsometric(_ sender: Any?) { viewerController.setViewPreset(.isometric) }
    @objc func toggleEdges(_ sender: Any?) { document_?.showEdges.toggle() }
    @objc func toggleGrid(_ sender: Any?) { document_?.showGrid.toggle() }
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
        let selCount = selectedNodeIds.count
        switch item.action {
        case #selector(toggleEdges(_:)): item.state = d.showEdges ? .on : .off
        case #selector(toggleGrid(_:)): item.state = d.showGrid ? .on : .off
        case #selector(toggleXray(_:)): item.state = d.xray ? .on : .off
        case #selector(toggleSection(_:)): item.state = d.section.enabled ? .on : .off
        case #selector(undoEdit(_:)): return d.canUndo
        case #selector(redoEdit(_:)): return d.canRedo
        case #selector(deleteSelection(_:)), #selector(filletSelection(_:)), #selector(chamferSelection(_:)),
             #selector(shellSelection(_:)), #selector(addHoleSelection(_:)), #selector(splitSelectionX(_:)), #selector(splitSelectionY(_:)),
             #selector(splitSelectionZ(_:)), #selector(duplicateSelection(_:)),
             #selector(mirrorSelectionX(_:)), #selector(mirrorSelectionY(_:)), #selector(mirrorSelectionZ(_:)),
             #selector(linearPatternSelection(_:)), #selector(circularPatternSelection(_:)),
             #selector(extrudeFaceSelection(_:)), #selector(alignToGroundSelection(_:)),
             #selector(centerOnOriginSelection(_:)), #selector(measureSelection(_:)):
            return selCount >= 1
        case #selector(booleanUnion(_:)), #selector(booleanSubtract(_:)), #selector(booleanIntersect(_:)):
            return selCount == 2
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
