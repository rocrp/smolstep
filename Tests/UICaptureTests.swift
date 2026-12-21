import AppKit
import XCTest
@testable import SmolStep

/// Captures full-window AppKit UI screenshots showing the real left Items tree, center 3D
/// Metal render with the floating Shapr3D-style EditorHUDView (left tool rail, popout submenus,
/// top-left Undo/Redo pill, top-right view presets, bottom contextual action bar), and right
/// Inspector panel.
@MainActor
final class UICaptureTests: XCTestCase {
    func testCaptureFullAppUIScreenshots() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["SMOLSTEP_DEMO_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("Set SMOLSTEP_DEMO_DIR to capture full UI screenshots.")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let uiDir = dir.appending(path: "ui", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: uiDir, withIntermediateDirectories: true)

        func snapshot(_ view: NSView, to url: URL) throws {
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw NSError(domain: "UICapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "No bitmap rep"])
            }
            view.cacheDisplay(in: bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "UICapture", code: 2, userInfo: [NSLocalizedDescriptionKey: "No PNG data"])
            }
            try png.write(to: url)
        }

        func capture(blob: String, bgPNG: String, out: String, selectionCount: Int = 0,
                     openMenu: EditorHUDView.ToolCategory? = nil, canUndo: Bool = true,
                     canRedo: Bool = false) throws {
            let rootSize = NSSize(width: 1440, height: 860)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: rootSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)

            let root = NSView(frame: NSRect(origin: .zero, size: rootSize))
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

            // Left sidebar: Items / Part Tree (220 pt)
            let sidebar = NSVisualEffectView()
            sidebar.material = .sidebar
            sidebar.state = .active
            sidebar.translatesAutoresizingMaskIntoConstraints = false
            let treeVC = PartTreeViewController()
            let model = try MeshModel(contentsOf: dir.appending(path: "\(blob).smolblob"))
            let doc = DocumentState(model: model)
            doc.canUndo = canUndo
            doc.canRedo = canRedo
            if selectionCount == 1 && !model.nodes.isEmpty {
                doc.selection = [.node(0)]
            } else if selectionCount >= 2 && model.nodes.count >= 2 {
                doc.selection = [.node(0), .node(1)]
            }
            treeVC.document = doc
            let treeTitle = NSTextField(labelWithString: "ITEMS")
            treeTitle.font = .systemFont(ofSize: 10.5, weight: .semibold)
            treeTitle.textColor = .secondaryLabelColor
            treeTitle.translatesAutoresizingMaskIntoConstraints = false
            treeVC.view.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(treeTitle)
            sidebar.addSubview(treeVC.view)

            // Center viewport: real Metal render PNG behind the real AppKit EditorHUDView
            let viewport = NSView()
            viewport.translatesAutoresizingMaskIntoConstraints = false
            let bgImage = NSImageView()
            bgImage.imageScaling = .scaleProportionallyUpOrDown
            bgImage.image = NSImage(contentsOf: dir.appending(path: "\(bgPNG).png"))
            bgImage.translatesAutoresizingMaskIntoConstraints = false
            viewport.addSubview(bgImage)

            let hud = EditorHUDView(frame: .zero)
            hud.updateState(selectionCount: selectionCount, canUndo: canUndo, canRedo: canRedo,
                            showGrid: true, showEdges: true)
            hud.showMenu(for: openMenu)
            viewport.addSubview(hud)

            // Right inspector: real InspectorViewController (260 pt)
            let inspectorVC = InspectorViewController()
            inspectorVC.document = doc
            let inspectorHost = NSVisualEffectView()
            inspectorHost.material = .sidebar
            inspectorHost.state = .active
            inspectorHost.translatesAutoresizingMaskIntoConstraints = false
            inspectorVC.view.translatesAutoresizingMaskIntoConstraints = false
            inspectorHost.addSubview(inspectorVC.view)

            // Hairline dividers
            let div1 = NSBox(); div1.boxType = .separator; div1.translatesAutoresizingMaskIntoConstraints = false
            let div2 = NSBox(); div2.boxType = .separator; div2.translatesAutoresizingMaskIntoConstraints = false

            root.addSubview(sidebar)
            root.addSubview(div1)
            root.addSubview(viewport)
            root.addSubview(div2)
            root.addSubview(inspectorHost)

            NSLayoutConstraint.activate([
                sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                sidebar.topAnchor.constraint(equalTo: root.topAnchor),
                sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                sidebar.widthAnchor.constraint(equalToConstant: 210),
                treeTitle.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 12),
                treeTitle.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 14),
                treeVC.view.topAnchor.constraint(equalTo: treeTitle.bottomAnchor, constant: 6),
                treeVC.view.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
                treeVC.view.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
                treeVC.view.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),

                div1.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
                div1.topAnchor.constraint(equalTo: root.topAnchor),
                div1.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                div1.widthAnchor.constraint(equalToConstant: 1),

                viewport.leadingAnchor.constraint(equalTo: div1.trailingAnchor),
                viewport.trailingAnchor.constraint(equalTo: div2.leadingAnchor),
                viewport.topAnchor.constraint(equalTo: root.topAnchor),
                viewport.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                bgImage.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
                bgImage.trailingAnchor.constraint(equalTo: viewport.trailingAnchor),
                bgImage.topAnchor.constraint(equalTo: viewport.topAnchor),
                bgImage.bottomAnchor.constraint(equalTo: viewport.bottomAnchor),
                hud.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
                hud.trailingAnchor.constraint(equalTo: viewport.trailingAnchor),
                hud.topAnchor.constraint(equalTo: viewport.topAnchor),
                hud.bottomAnchor.constraint(equalTo: viewport.bottomAnchor),

                div2.trailingAnchor.constraint(equalTo: inspectorHost.leadingAnchor),
                div2.topAnchor.constraint(equalTo: root.topAnchor),
                div2.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                div2.widthAnchor.constraint(equalToConstant: 1),

                inspectorHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                inspectorHost.topAnchor.constraint(equalTo: root.topAnchor),
                inspectorHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                inspectorHost.widthAnchor.constraint(equalToConstant: 260),
                inspectorVC.view.leadingAnchor.constraint(equalTo: inspectorHost.leadingAnchor),
                inspectorVC.view.trailingAnchor.constraint(equalTo: inspectorHost.trailingAnchor),
                inspectorVC.view.topAnchor.constraint(equalTo: inspectorHost.topAnchor),
                inspectorVC.view.bottomAnchor.constraint(equalTo: inspectorHost.bottomAnchor),
            ])

            window.contentView = root
            root.layoutSubtreeIfNeeded()
            try snapshot(root, to: uiDir.appending(path: "\(out).png"))
        }

        try capture(blob: "01_empty", bgPNG: "01_empty_canvas", out: "ui_01_empty_workspace",
                    selectionCount: 0, openMenu: nil, canUndo: false, canRedo: false)
        try capture(blob: "03_boolean", bgPNG: "03_boolean_subtract", out: "ui_02_selected_context_bar",
                    selectionCount: 1, openMenu: nil, canUndo: true, canRedo: true)
        try capture(blob: "09_sketch_extrude", bgPNG: "12_sketch_extrude", out: "ui_03_sketch_menu_open",
                    selectionCount: 0, openMenu: .sketch, canUndo: true, canRedo: false)
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "ui_04_tools_menu_open",
                    selectionCount: 1, openMenu: .tools, canUndo: true, canRedo: false)
        try capture(blob: "05_split", bgPNG: "06_split_plane", out: "ui_05_boolean_two_selected",
                    selectionCount: 2, openMenu: nil, canUndo: true, canRedo: false)
        try capture(blob: "02_primitives", bgPNG: "02_primitives", out: "ui_06_add_primitives_menu",
                    selectionCount: 0, openMenu: .add, canUndo: true, canRedo: false)
    }
}
