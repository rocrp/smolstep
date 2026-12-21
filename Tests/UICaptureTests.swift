import AppKit
import XCTest
@testable import SmolStep

/// Captures full-bleed 1440x900 Shapr3D-style UI screenshots covering ALL 12 roadmap items:
/// - OrientationCubeView + Ortho/Persp toggle
/// - Non-modal InlineDimensionPopover with live fx expression preview
/// - S-key CommandPaletteView with shortcut badges
/// - fx ParametersPanelView with inline delete buttons + History Timeline
/// - Overhang / Draft Analysis & Wireframe display modes
/// - NavigationPresets & Shortcuts popover
/// - Interactive 2D SketchOverlayView with constraints & dimensions
/// - Full-bleed default canvas without heavy legacy sidebars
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
                     historyLabels: [String] = [], showCube: Bool = true,
                     orthographic: Bool = false, showInlinePopover: Bool = false,
                     showNavSettings: Bool = false, showSketch: Bool = false) throws {
            let rootSize = NSSize(width: 1440, height: 900)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: rootSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)

            let root = NSView(frame: NSRect(origin: .zero, size: rootSize))
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1).cgColor

            let bgImage = NSImageView()
            bgImage.imageScaling = .scaleAxesIndependently
            bgImage.image = NSImage(contentsOf: dir.appending(path: "\(bgPNG).png"))
            bgImage.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(bgImage)

            let hud = EditorHUDView(frame: .zero)
            hud.updateState(selectionCount: selectionCount, canUndo: canUndo, canRedo: canRedo,
                            showGrid: true, showEdges: true, parametersOpen: showParameters)
            hud.updateHistory(historyLabels)
            hud.showMenu(for: openMenu)
            root.addSubview(hud)

            let model = try MeshModel(contentsOf: dir.appending(path: "\(blob).smolblob"))
            if !model.nodes.isEmpty && !showSketch {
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
                let cardHeight = min(max(CGFloat(model.nodes.count) * rowHeight + 40, 72), 200)
                let itemsTop: CGFloat = showCube ? 168 : 62
                NSLayoutConstraint.activate([
                    itemsCard.topAnchor.constraint(equalTo: root.topAnchor, constant: itemsTop),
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

            if showCube {
                let cube = OrientationCubeView(frame: .zero)
                cube.isOrthographic = orthographic
                root.addSubview(cube)
                NSLayoutConstraint.activate([
                    cube.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                    cube.topAnchor.constraint(equalTo: root.topAnchor, constant: 58),
                ])
            }

            if showSketch {
                let sketch = SketchOverlayView(frame: .zero)
                sketch.loadSampleSketchIfEmpty()
                root.addSubview(sketch)
                NSLayoutConstraint.activate([
                    sketch.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                    sketch.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                    sketch.topAnchor.constraint(equalTo: root.topAnchor),
                    sketch.bottomAnchor.constraint(equalTo: root.bottomAnchor),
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
                    panel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 76),
                    panel.topAnchor.constraint(equalTo: root.topAnchor, constant: 62),
                ])
            }

            if showInlinePopover {
                let pop = InlineDimensionPopover(frame: .zero)
                pop.present(title: "Hole / Counterbore",
                            fields: [
                                .init(label: "Diameter", defaultValue: "bore_d"),
                                .init(label: "Depth", defaultValue: "20"),
                                .init(label: "C-bore Ø", defaultValue: "cbore_d"),
                                .init(label: "Fillet R", defaultValue: "fillet_r"),
                            ],
                            parameters: ParametersStore(),
                            onApply: { _ in })
                root.addSubview(pop)
                NSLayoutConstraint.activate([
                    pop.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                    pop.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -72),
                ])
            }

            if showNavSettings {
                let nav = NavigationSettingsView(frame: .zero)
                root.addSubview(nav)
                NSLayoutConstraint.activate([
                    nav.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                    nav.topAnchor.constraint(equalTo: root.topAnchor, constant: 110),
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

        // Complete 12-item Shapr3D Roadmap Verification Gallery
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "roadmap_01_02_gizmo_context",
                    selectionCount: 1, historyLabels: ["Box", "Bore", "Fillet"])
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "roadmap_03_inline_popover",
                    selectionCount: 1, historyLabels: ["Box", "Bore", "Fillet", "Hole"], showInlinePopover: true)
        try capture(blob: "04_fillet", bgPNG: "19_orthographic_view", out: "roadmap_04_orientation_cube_ortho",
                    selectionCount: 0, historyLabels: ["Box", "Bore", "Fillet"], orthographic: true)
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "roadmap_05_palette_shortcuts",
                    selectionCount: 1, showPalette: true, paletteQuery: "")
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "roadmap_06_params_history",
                    selectionCount: 1, showParameters: true, historyLabels: ["Box", "Bore", "Fillet", "Hole"])
        try capture(blob: "05_split", bgPNG: "06_split_plane", out: "roadmap_07_align_transform",
                    selectionCount: 1, openMenu: .transform, historyLabels: ["Box", "Split"])
        try capture(blob: "12_sweep_pipe", bgPNG: "16_overhang_analysis", out: "roadmap_08a_overhang_analysis",
                    selectionCount: 0, historyLabels: ["Sweep"])
        try capture(blob: "11_loft", bgPNG: "17_draft_analysis", out: "roadmap_08b_draft_analysis",
                    selectionCount: 0, historyLabels: ["Loft"])
        try capture(blob: "04_fillet", bgPNG: "18_wireframe_mode", out: "roadmap_08c_wireframe_mode",
                    selectionCount: 0, historyLabels: ["Box", "Bore", "Fillet"])
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "roadmap_10_navigation_presets",
                    selectionCount: 0, showNavSettings: true)
        try capture(blob: "04_fillet", bgPNG: "04_fillet_housing", out: "roadmap_11_sketch_2d_mode",
                    selectionCount: 0, showCube: false, showSketch: true)
        try capture(blob: "01_empty", bgPNG: "01_empty_canvas", out: "roadmap_12_fullbleed_default",
                    selectionCount: 0, canUndo: false, canRedo: false)
    }
}
