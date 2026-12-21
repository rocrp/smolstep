import AppKit
import XCTest
@testable import SmolStep

/// Captures full-bleed 1440x900 Shapr3D-style UI screenshots:
/// - Full-bleed studio 3D canvas (no heavy sidebars or cluttered inspector)
/// - Icon-only floating left tool rail + crisp popout submenus
/// - Top-left Undo/Redo + active mode pill
/// - Top-right View Preset pill + compact floating Items card
/// - Bottom contextual action dock (adapts to 1-part vs 2-part Boolean selection)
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
                     canRedo: Bool = false, showPalette: Bool = false,
                     paletteQuery: String = "", showParameters: Bool = false,
                     historyLabels: [String] = []) throws {
            let rootSize = NSSize(width: 1440, height: 900)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: rootSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)

            let root = NSView(frame: NSRect(origin: .zero, size: rootSize))
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1).cgColor

            // Full-bleed Metal render (1440x900 matches 1280x800 exact 16:10 aspect ratio -> zero letterboxing!)
            let bgImage = NSImageView()
            bgImage.imageScaling = .scaleAxesIndependently
            bgImage.image = NSImage(contentsOf: dir.appending(path: "\(bgPNG).png"))
            bgImage.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(bgImage)

            // Shapr3D-style minimal floating HUD
            let hud = EditorHUDView(frame: .zero)
            hud.updateState(selectionCount: selectionCount, canUndo: canUndo, canRedo: canRedo,
                            showGrid: true, showEdges: true, parametersOpen: showParameters)
            hud.updateHistory(historyLabels)
            hud.showMenu(for: openMenu)
            root.addSubview(hud)

            // Sleek floating ITEMS card tucked below the top-right View Preset pill (only when model has items)
            let model = try MeshModel(contentsOf: dir.appending(path: "\(blob).smolblob"))
            if !model.nodes.isEmpty {
                let doc = DocumentState(model: model)
                if selectionCount == 1 {
                    doc.selection = [.node(0)]
                } else if selectionCount >= 2 && model.nodes.count >= 2 {
                    doc.selection = [.node(0), .node(1)]
                }
                let itemsCard = NSVisualEffectView()
                itemsCard.material = .menu
                itemsCard.blendingMode = .withinWindow
                itemsCard.state = .active
                itemsCard.wantsLayer = true
                itemsCard.layer?.cornerRadius = 12
                itemsCard.layer?.borderWidth = 0.5
                itemsCard.layer?.borderColor = NSColor.black.withAlphaComponent(0.085).cgColor
                itemsCard.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.86).cgColor
                itemsCard.shadow = NSShadow()
                itemsCard.layer?.shadowColor = NSColor.black.cgColor
                itemsCard.layer?.shadowOpacity = 0.08
                itemsCard.layer?.shadowRadius = 12
                itemsCard.layer?.shadowOffset = CGSize(width: 0, height: -4)
                itemsCard.translatesAutoresizingMaskIntoConstraints = false

                let header = NSTextField(labelWithString: "ITEMS")
                header.font = .systemFont(ofSize: 10.5, weight: .semibold)
                header.textColor = NSColor(srgbRed: 0.50, green: 0.50, blue: 0.54, alpha: 1)
                header.translatesAutoresizingMaskIntoConstraints = false

                let treeVC = PartTreeViewController()
                treeVC.document = doc
                treeVC.view.translatesAutoresizingMaskIntoConstraints = false

                itemsCard.addSubview(header)
                itemsCard.addSubview(treeVC.view)
                root.addSubview(itemsCard)

                let rowHeight: CGFloat = 24
                let cardHeight = min(max(CGFloat(model.nodes.count) * rowHeight + 40, 72), 240)
                NSLayoutConstraint.activate([
                    itemsCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 62),
                    itemsCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                    itemsCard.widthAnchor.constraint(equalToConstant: 204),
                    itemsCard.heightAnchor.constraint(equalToConstant: cardHeight),
                    header.topAnchor.constraint(equalTo: itemsCard.topAnchor, constant: 10),
                    header.leadingAnchor.constraint(equalTo: itemsCard.leadingAnchor, constant: 12),
                    treeVC.view.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
                    treeVC.view.leadingAnchor.constraint(equalTo: itemsCard.leadingAnchor, constant: 4),
                    treeVC.view.trailingAnchor.constraint(equalTo: itemsCard.trailingAnchor, constant: -4),
                    treeVC.view.bottomAnchor.constraint(equalTo: itemsCard.bottomAnchor, constant: -6),
                ])
            }

            if showPalette {
                let palette = CommandPaletteView(frame: .zero)
                palette.setQuery(paletteQuery)
                root.addSubview(palette)
                NSLayoutConstraint.activate([
                    palette.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                    palette.topAnchor.constraint(equalTo: root.topAnchor, constant: 120),
                ])
            }

            if showParameters {
                let store = ParametersStore()
                let panel = ParametersPanelView(frame: .zero)
                panel.bind(to: store)
                root.addSubview(panel)
                NSLayoutConstraint.activate([
                    panel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                    panel.topAnchor.constraint(equalTo: root.topAnchor, constant: 62),
                ])
            }

            NSLayoutConstraint.activate([
                bgImage.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                bgImage.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                bgImage.topAnchor.constraint(equalTo: root.topAnchor),
                bgImage.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                hud.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                hud.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                hud.topAnchor.constraint(equalTo: root.topAnchor),
                hud.bottomAnchor.constraint(equalTo: root.bottomAnchor),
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
        // Module 5: Fusion 360 Power-User Workflow captures
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "ui_07_command_palette_s_key",
                    selectionCount: 1, openMenu: nil, canUndo: true, canRedo: false,
                    showPalette: true, paletteQuery: "")
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "ui_08_history_timeline",
                    selectionCount: 1, openMenu: nil, canUndo: true, canRedo: false,
                    historyLabels: ["Box", "Bore", "Fillet", "Hole"])
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "ui_09_parameters_panel",
                    selectionCount: 1, openMenu: nil, canUndo: true, canRedo: false,
                    showParameters: true, historyLabels: ["Box", "Bore", "Fillet"])
    }
}
