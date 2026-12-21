import AppKit
import XCTest
@testable import SmolStep

/// Renders a realistic full-UI user-walkthrough screen recording of SmolStep's entire workflow:
/// EVERY feature is shown with: Before -> Cursor/Keyboard Action -> After,
/// complete with macOS pointer arrow, click ripple rings, live typing in S-key palette,
/// non-modal inline dimension popover, fx parameters, 2D Sketch mode, GPU analysis modes,
/// Orientation Cube Ortho toggle, Navigation presets, and a crisp bottom-center step caption pill.
@MainActor
final class WorkflowVideoTests: XCTestCase {
    func testRenderFullWorkflowVideoFrames() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["SMOLSTEP_DEMO_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("Set SMOLSTEP_DEMO_DIR to render workflow walkthrough frames.")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let outDir = dir.appending(path: "walkthrough", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let size = NSSize(width: 1280, height: 800)

        func snapshotState(blob: String, bgPNG: String, selectionCount: Int = 0,
                           openMenu: EditorHUDView.ToolCategory? = nil, canUndo: Bool = true,
                           canRedo: Bool = false, showPalette: Bool = false,
                           paletteQuery: String = "", showParameters: Bool = false,
                           historyLabels: [String] = [], showCube: Bool = true,
                           orthographic: Bool = false, showInlinePopover: Bool = false,
                           showNavSettings: Bool = false, showSketch: Bool = false) throws -> NSBitmapImageRep {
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
                let cardHeight = min(max(CGFloat(model.nodes.count) * rowHeight + 40, 72), 184)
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
            guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
                throw NSError(domain: "WorkflowVideo", code: 1)
            }
            root.cacheDisplay(in: root.bounds, to: rep)
            return rep
        }

        // Convert NSBitmapImageRep to CGImage for ultra-fast compositing
        func toCG(_ rep: NSBitmapImageRep) -> CGImage { rep.cgImage! }

        var frameIdx = 0
        func writeFrame(base: CGImage, next: CGImage? = nil, blend: CGFloat = 0,
                        cursor: CGPoint? = nil, ripple: CGFloat = 0,
                        stepTag: String, caption: String, keyBadge: String? = nil) throws {
            let w = Int(size.width), h = Int(size.height)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32
            ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
                throw NSError(domain: "WorkflowVideo", code: 2)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let cg = nsCtx.cgContext
            let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)

            cg.draw(base, in: rect)
            if let next, blend > 0.01 {
                cg.saveGState()
                cg.setAlpha(blend)
                cg.draw(next, in: rect)
                cg.restoreGState()
            }

            // Click ripple ring (normalized coords: origin bottom-left)
            if let cursor, ripple > 0 && ripple < 1 {
                let r = 8 + ripple * 28
                let alpha = (1 - ripple) * 0.72
                let oval = NSBezierPath(ovalIn: NSRect(x: cursor.x - r, y: cursor.y - r, width: r * 2, height: r * 2))
                NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: alpha).setStroke()
                oval.lineWidth = 3.0 * (1 - ripple * 0.5)
                oval.stroke()
            }

            // macOS-style crisp pointer cursor (tip at cursor)
            if let cursor {
                let p = NSBezierPath()
                p.move(to: cursor)
                p.line(to: CGPoint(x: cursor.x, y: cursor.y - 22))
                p.line(to: CGPoint(x: cursor.x + 5.5, y: cursor.y - 17))
                p.line(to: CGPoint(x: cursor.x + 10.5, y: cursor.y - 25.5))
                p.line(to: CGPoint(x: cursor.x + 14, y: cursor.y - 23.5))
                p.line(to: CGPoint(x: cursor.x + 9, y: cursor.y - 15))
                p.line(to: CGPoint(x: cursor.x + 16, y: cursor.y - 14.5))
                p.close()
                NSColor.black.withAlphaComponent(0.92).setFill()
                p.fill()
                NSColor.white.setStroke()
                p.lineWidth = 1.6
                p.stroke()
            }

            // Optional floating keyboard shortcut badge (e.g. "S", "Space", "↵")
            if let keyBadge {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .bold),
                    .foregroundColor: NSColor.white,
                ]
                let sz = (keyBadge as NSString).size(withAttributes: attrs)
                let box = NSRect(x: size.width / 2 - sz.width / 2 - 14, y: size.height - 96,
                                 width: sz.width + 28, height: sz.height + 10)
                let bg = NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9)
                NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.86).setFill()
                bg.fill()
                (keyBadge as NSString).draw(at: CGPoint(x: box.minX + 14, y: box.minY + 5), withAttributes: attrs)
            }

            // Crisp top-center workflow step caption pill (Before -> Action -> After)
            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor(srgbRed: 0.38, green: 0.72, blue: 1.0, alpha: 1),
            ]
            let capAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            let tSz = (stepTag as NSString).size(withAttributes: tagAttrs)
            let cSz = (caption as NSString).size(withAttributes: capAttrs)
            let pillW = tSz.width + cSz.width + 36
            let pill = NSRect(x: (size.width - pillW) / 2, y: size.height - 52, width: pillW, height: 32)
            let pillBg = NSBezierPath(roundedRect: pill, xRadius: 16, yRadius: 16)
            NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.82).setFill()
            pillBg.fill()
            NSColor.white.withAlphaComponent(0.14).setStroke()
            pillBg.lineWidth = 0.8
            pillBg.stroke()
            (stepTag as NSString).draw(at: CGPoint(x: pill.minX + 14, y: pill.midY - tSz.height / 2), withAttributes: tagAttrs)
            (caption as NSString).draw(at: CGPoint(x: pill.minX + 24 + tSz.width, y: pill.midY - cSz.height / 2), withAttributes: capAttrs)

            NSGraphicsContext.restoreGraphicsState()
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "WorkflowVideo", code: 3)
            }
            try png.write(to: outDir.appending(path: String(format: "wf_%04d.png", frameIdx)))
            frameIdx += 1
        }

        func ease(_ t: CGFloat) -> CGFloat { t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        func hold(_ img: CGImage, frames: Int, cursor: CGPoint? = nil, tag: String, cap: String, key: String? = nil) throws {
            for _ in 0..<frames {
                try writeFrame(base: img, cursor: cursor, stepTag: tag, caption: cap, keyBadge: key)
            }
        }

        func moveCursor(_ img: CGImage, from: CGPoint, to: CGPoint, frames: Int, tag: String, cap: String, key: String? = nil) throws {
            for i in 0..<frames {
                let p = ease(CGFloat(i) / CGFloat(max(frames - 1, 1)))
                try writeFrame(base: img, cursor: lerp(from, to, p), stepTag: tag, caption: cap, keyBadge: key)
            }
        }

        func click(_ img: CGImage, at pt: CGPoint, tag: String, cap: String, key: String? = nil) throws {
            for i in 0..<8 {
                try writeFrame(base: img, cursor: pt, ripple: CGFloat(i + 1) / 8.0, stepTag: tag, caption: cap, keyBadge: key)
            }
        }

        func transition(_ a: CGImage, _ b: CGImage, frames: Int = 8, cursor: CGPoint? = nil, tag: String, cap: String) throws {
            for i in 0..<frames {
                let p = ease(CGFloat(i + 1) / CGFloat(frames))
                try writeFrame(base: a, next: b, blend: p, cursor: cursor, stepTag: tag, caption: cap)
            }
        }

        // Pre-render real AppKit UI state keyframes (coordinates mapped to 1280x800, origin bottom-left)
        let s01Empty = toCG(try snapshotState(blob: "01_empty", bgPNG: "01_empty_canvas", canUndo: false))
        let s01AddMenu = toCG(try snapshotState(blob: "01_empty", bgPNG: "01_empty_canvas", openMenu: .add, canUndo: false))
        let s02Primitives = toCG(try snapshotState(blob: "02_primitives", bgPNG: "02_primitives", historyLabels: ["Box", "Cyl", "Sphere"]))
        let s03TwoSelected = toCG(try snapshotState(blob: "02_primitives", bgPNG: "02_primitives", selectionCount: 2, historyLabels: ["Box", "Cyl"]))
        let s03BooleanDone = toCG(try snapshotState(blob: "03_boolean", bgPNG: "03_boolean_subtract", selectionCount: 1, historyLabels: ["Box", "Cyl", "Subtract"]))
        let s04ToolsMenu = toCG(try snapshotState(blob: "03_boolean", bgPNG: "03_boolean_subtract", selectionCount: 1, openMenu: .tools, historyLabels: ["Box", "Cyl", "Subtract"]))
        let s04Fillet = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, historyLabels: ["Box", "Bore", "Fillet"]))
        let s04Split = toCG(try snapshotState(blob: "05_split", bgPNG: "06_split_plane", selectionCount: 1, historyLabels: ["Box", "Bore", "Fillet", "Split"]))
        let s05Transform = toCG(try snapshotState(blob: "05_split", bgPNG: "06_split_plane", selectionCount: 1, openMenu: .transform, historyLabels: ["Box", "Split"]))
        let s05Patterns = toCG(try snapshotState(blob: "06_patterns", bgPNG: "07_patterns_and_mirror", historyLabels: ["Part", "Mirror", "Pattern"]))
        let s06FxPanel = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showParameters: true, historyLabels: ["Box", "Bore", "Fillet"]))
        let s06InlineHole = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showParameters: true, historyLabels: ["Box", "Bore", "Fillet", "Hole"], showInlinePopover: true))
        let s07PaletteEmpty = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showPalette: true, paletteQuery: ""))
        let s07PaletteSk = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showPalette: true, paletteQuery: "sk"))
        let s07PaletteSketch = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showPalette: true, paletteQuery: "sketch"))
        let s08SketchMode = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", showCube: false, showSketch: true))
        let s08SketchDone = toCG(try snapshotState(blob: "09_sketch_extrude", bgPNG: "12_sketch_extrude", historyLabels: ["Sketch", "Extrude"]))
        let s09Revolve = toCG(try snapshotState(blob: "10_revolve", bgPNG: "13_revolve_profile", historyLabels: ["Revolve"]))
        let s09Loft = toCG(try snapshotState(blob: "11_loft", bgPNG: "14_loft_transition", historyLabels: ["Loft"]))
        let s09Sweep = toCG(try snapshotState(blob: "12_sweep_pipe", bgPNG: "15_sweep_pipe", historyLabels: ["Sweep"]))
        let s10Ortho = toCG(try snapshotState(blob: "04_fillet", bgPNG: "19_orthographic_view", orthographic: true, historyLabels: ["Box", "Bore", "Fillet"]))
        let s10Wire = toCG(try snapshotState(blob: "04_fillet", bgPNG: "18_wireframe_mode", historyLabels: ["Box", "Bore", "Fillet"]))
        let s10Overhang = toCG(try snapshotState(blob: "12_sweep_pipe", bgPNG: "16_overhang_analysis", historyLabels: ["Sweep"]))
        let s10Draft = toCG(try snapshotState(blob: "11_loft", bgPNG: "17_draft_analysis", historyLabels: ["Loft"]))
        let s11Nav = toCG(try snapshotState(blob: "04_fillet", bgPNG: "04_fillet_housing", showNavSettings: true))

        // Key UI hotspots in 1280x800 (origin bottom-left)
        let ptCenter = CGPoint(x: 640, y: 400)
        let ptAddRail = CGPoint(x: 34, y: 438)
        let ptAddBox = CGPoint(x: 145, y: 436)
        let ptToolsRail = CGPoint(x: 34, y: 360)
        let ptFilletItem = CGPoint(x: 145, y: 312)
        let ptTransformRail = CGPoint(x: 34, y: 398)
        let ptBoolSubtract = CGPoint(x: 608, y: 36)
        let ptFxTop = CGPoint(x: 114, y: 768)
        let ptHoleDock = CGPoint(x: 446, y: 36)
        let ptApplyPopover = CGPoint(x: 726, y: 100)
        let ptPaletteSketch = CGPoint(x: 640, y: 606)
        let ptSketchExtrude = CGPoint(x: 842, y: 726)
        let ptOrthoBtn = CGPoint(x: 1226, y: 662)

        // Scene 1: Launch & Add Primitives (Before -> Click -> After)
        try hold(s01Empty, frames: 14, cursor: ptCenter, tag: "1/10 · Start", cap: "Full-bleed Shapr3D workspace — zero sidebars")
        try moveCursor(s01Empty, from: ptCenter, to: ptAddRail, frames: 12, tag: "1/10 · Add", cap: "Open Add menu from left icon rail")
        try click(s01Empty, at: ptAddRail, tag: "1/10 · Add", cap: "Click Add (+) tool")
        try transition(s01Empty, s01AddMenu, frames: 6, cursor: ptAddRail, tag: "1/10 · Add", cap: "Choose Box / Cylinder / Sphere / Cone / Torus")
        try moveCursor(s01AddMenu, from: ptAddRail, to: ptAddBox, frames: 10, tag: "1/10 · Add", cap: "Select primitives to place on Z=0 grid")
        try click(s01AddMenu, at: ptAddBox, tag: "1/10 · Add", cap: "Create solids")
        try transition(s01AddMenu, s02Primitives, frames: 10, cursor: ptAddBox, tag: "1/10 · After", cap: "Primitives created on studio grid (1.66 ms)")
        try hold(s02Primitives, frames: 18, cursor: ptCenter, tag: "1/10 · After", cap: "Primitives ready — ITEMS & History updated")

        // Scene 2: Boolean Subtract (Adaptive 2-Part Dock)
        try transition(s02Primitives, s03TwoSelected, frames: 8, cursor: ptCenter, tag: "2/10 · Before", cap: "Select 2 solids — bottom dock adapts to Booleans")
        try moveCursor(s03TwoSelected, from: ptCenter, to: ptBoolSubtract, frames: 14, tag: "2/10 · Action", cap: "Click Subtract in contextual dock")
        try click(s03TwoSelected, at: ptBoolSubtract, tag: "2/10 · Action", cap: "Boolean Subtract (Cut)")
        try transition(s03TwoSelected, s03BooleanDone, frames: 10, cursor: ptBoolSubtract, tag: "2/10 · After", cap: "Exact B-Rep bore cut (16.9 ms)")
        try hold(s03BooleanDone, frames: 18, cursor: ptCenter, tag: "2/10 · After", cap: "Clean bored solid + selection gizmo")

        // Scene 3: Direct Modeling (Fillet & Split)
        try moveCursor(s03BooleanDone, from: ptCenter, to: ptToolsRail, frames: 12, tag: "3/10 · Fillet", cap: "Open Tools menu")
        try click(s03BooleanDone, at: ptToolsRail, tag: "3/10 · Fillet", cap: "Tools popover")
        try transition(s03BooleanDone, s04ToolsMenu, frames: 6, cursor: ptToolsRail, tag: "3/10 · Fillet", cap: "Pick Fillet Edges")
        try moveCursor(s04ToolsMenu, from: ptToolsRail, to: ptFilletItem, frames: 10, tag: "3/10 · Fillet", cap: "Apply edge fillet")
        try click(s04ToolsMenu, at: ptFilletItem, tag: "3/10 · Fillet", cap: "Fillet applied")
        try transition(s04ToolsMenu, s04Fillet, frames: 10, cursor: ptFilletItem, tag: "3/10 · After", cap: "Filleted housing — History: Box › Bore › Fillet")
        try hold(s04Fillet, frames: 16, cursor: ptCenter, tag: "3/10 · After", cap: "Smooth fillets & exact edge rendering")
        try transition(s04Fillet, s04Split, frames: 10, cursor: ptCenter, tag: "3/10 · Split", cap: "Split by plane → Body A & Body B with RGB Gizmo")
        try hold(s04Split, frames: 16, cursor: ptCenter, tag: "3/10 · After", cap: "Ready to move/align independently")

        // Scene 4: Transform, Align & Patterns
        try moveCursor(s04Split, from: ptCenter, to: ptTransformRail, frames: 12, tag: "4/10 · Transform", cap: "Open Transform & Align menu")
        try click(s04Split, at: ptTransformRail, tag: "4/10 · Transform", cap: "Transform popover")
        try transition(s04Split, s05Transform, frames: 6, cursor: ptTransformRail, tag: "4/10 · Align", cap: "Mirror X/Y/Z, Align to Ground (Z=0), Center")
        try hold(s05Transform, frames: 14, cursor: ptTransformRail, tag: "4/10 · Align", cap: "Apply mirror & linear/circular patterns")
        try transition(s05Transform, s05Patterns, frames: 10, cursor: ptCenter, tag: "4/10 · After", cap: "50-copy shared-mesh pattern (0.60 ms)")
        try hold(s05Patterns, frames: 18, cursor: ptCenter, tag: "4/10 · After", cap: "Mirror copy + linear & circular patterns")

        // Scene 5: fx Parameters & Non-Modal Inline Hole Popover
        try transition(s05Patterns, s04Fillet, frames: 8, cursor: ptCenter, tag: "5/10 · fx Params", cap: "Return to housing — open fx Parameters")
        try moveCursor(s04Fillet, from: ptCenter, to: ptFxTop, frames: 12, tag: "5/10 · fx Params", cap: "Click fx button in top-left pill")
        try click(s04Fillet, at: ptFxTop, tag: "5/10 · fx Params", cap: "Open Parameters (fx)")
        try transition(s04Fillet, s06FxPanel, frames: 6, cursor: ptFxTop, tag: "5/10 · fx Params", cap: "Expressions: bore_d = width * 0.4 → 16.0 mm")
        try hold(s06FxPanel, frames: 18, cursor: ptFxTop, tag: "5/10 · fx Params", cap: "Use variable names in any dimension prompt")
        try moveCursor(s06FxPanel, from: ptFxTop, to: ptHoleDock, frames: 14, tag: "5/10 · Hole", cap: "Click Hole in contextual dock")
        try click(s06FxPanel, at: ptHoleDock, tag: "5/10 · Hole", cap: "1-click Hole / Counterbore")
        try transition(s06FxPanel, s06InlineHole, frames: 6, cursor: ptHoleDock, tag: "5/10 · Hole", cap: "Non-modal inline input evaluates bore_d =16.0 live")
        try moveCursor(s06InlineHole, from: ptHoleDock, to: ptApplyPopover, frames: 12, tag: "5/10 · Hole", cap: "Click Apply — History appends Hole")
        try click(s06InlineHole, at: ptApplyPopover, tag: "5/10 · Hole", cap: "Hole applied")
        try hold(s06InlineHole, frames: 12, cursor: ptApplyPopover, tag: "5/10 · After", cap: "Exact counterbore volume verified in C++ tests")

        // Scene 6: Fusion 360 S-Key Command Palette (Live Typing!)
        try hold(s04Fillet, frames: 8, cursor: ptCenter, tag: "6/10 · Search", cap: "Press S anywhere to search 40+ commands", key: "S")
        try transition(s04Fillet, s07PaletteEmpty, frames: 6, cursor: ptCenter, tag: "6/10 · Search", cap: "Command Palette opens with shortcut badges")
        try hold(s07PaletteEmpty, frames: 10, cursor: ptCenter, tag: "6/10 · Type", cap: "Type 'sketch' to filter instantly", key: "S")
        try transition(s07PaletteEmpty, s07PaletteSk, frames: 5, cursor: ptCenter, tag: "6/10 · Type", cap: "Typing: sk…")
        try hold(s07PaletteSk, frames: 8, cursor: ptCenter, tag: "6/10 · Type", cap: "Live fuzzy match…")
        try transition(s07PaletteSk, s07PaletteSketch, frames: 5, cursor: ptCenter, tag: "6/10 · Type", cap: "Found: 2D Sketch Mode (Space)")
        try moveCursor(s07PaletteSketch, from: ptCenter, to: ptPaletteSketch, frames: 10, tag: "6/10 · Run", cap: "Press ↵ or click to launch 2D Sketch Mode")
        try click(s07PaletteSketch, at: ptPaletteSketch, tag: "6/10 · Run", cap: "Launch 2D Sketch Mode", key: "↵")

        // Scene 7: Interactive 2D Sketch Mode -> Extrude
        try transition(s07PaletteSketch, s08SketchMode, frames: 8, cursor: ptCenter, tag: "7/10 · 2D Sketch", cap: "Snap grid, construction lines, H/V/⊥/= constraints", key: nil)
        try hold(s08SketchMode, frames: 22, cursor: ptCenter, tag: "7/10 · 2D Sketch", cap: "Draw Line / Rect / Circle / Arc / Slot / Polygon")
        try moveCursor(s08SketchMode, from: ptCenter, to: ptSketchExtrude, frames: 14, tag: "7/10 · Extrude", cap: "Click Extrude to turn sketch into 3D solid")
        try click(s08SketchMode, at: ptSketchExtrude, tag: "7/10 · Extrude", cap: "Finish & Extrude")
        try transition(s08SketchMode, s08SketchDone, frames: 10, cursor: ptCenter, tag: "7/10 · After", cap: "Rounded Rect, Polygon & Slot extruded (0.59 ms)")
        try hold(s08SketchDone, frames: 18, cursor: ptCenter, tag: "7/10 · After", cap: "3D solids generated directly from sketch profiles")

        // Scene 8: Revolve / Loft / Sweep Pipe
        try transition(s08SketchDone, s09Revolve, frames: 10, cursor: ptCenter, tag: "8/10 · Revolve", cap: "Revolve profile (270° cutaway, 0.15 ms)")
        try hold(s09Revolve, frames: 16, cursor: ptCenter, tag: "8/10 · Revolve", cap: "Rotational solids")
        try transition(s09Revolve, s09Loft, frames: 10, cursor: ptCenter, tag: "8/10 · Loft", cap: "Loft Circle → Rectangle transition (2.60 ms)")
        try hold(s09Loft, frames: 16, cursor: ptCenter, tag: "8/10 · Loft", cap: "Smooth ruled/blend solid")
        try transition(s09Loft, s09Sweep, frames: 10, cursor: ptCenter, tag: "8/10 · Sweep", cap: "Sweep curved 3D BSpline pipe (3.70 ms)")
        try hold(s09Sweep, frames: 16, cursor: ptCenter, tag: "8/10 · Sweep", cap: "Pipe along arbitrary 3D curve")

        // Scene 9: Orientation Cube Ortho + GPU Visual Analysis
        try moveCursor(s04Fillet, from: ptCenter, to: ptOrthoBtn, frames: 12, tag: "9/10 · ViewCube", cap: "Click PERSP under Orientation Cube to switch ORTHO")
        try click(s04Fillet, at: ptOrthoBtn, tag: "9/10 · ViewCube", cap: "Toggle Orthographic projection")
        try transition(s04Fillet, s10Ortho, frames: 8, cursor: ptOrthoBtn, tag: "9/10 · ORTHO", cap: "True orthographic parallel projection active")
        try hold(s10Ortho, frames: 14, cursor: ptCenter, tag: "9/10 · ORTHO", cap: "Zero perspective distortion for precision work")
        try transition(s10Ortho, s10Wire, frames: 8, cursor: ptCenter, tag: "9/10 · Wireframe", cap: "Switch display mode → Wireframe")
        try hold(s10Wire, frames: 14, cursor: ptCenter, tag: "9/10 · Wireframe", cap: "Inspect internal bores & hidden edges")
        try transition(s10Wire, s10Overhang, frames: 8, cursor: ptCenter, tag: "9/10 · Overhang", cap: "GPU 3D Print Overhang Analysis (amber/red > 45°)")
        try hold(s10Overhang, frames: 16, cursor: ptCenter, tag: "9/10 · Overhang", cap: "Spot unsupported overhangs instantly")
        try transition(s10Overhang, s10Draft, frames: 8, cursor: ptCenter, tag: "9/10 · Draft", cap: "GPU Draft Angle Analysis (green/amber/red)")
        try hold(s10Draft, frames: 16, cursor: ptCenter, tag: "9/10 · Draft", cap: "Check mold pull angles in real time")

        // Scene 10: Navigation Presets & Real STEP Assembly Explode
        try transition(s10Draft, s11Nav, frames: 8, cursor: ptCenter, tag: "10/10 · Prefs", cap: "Switch Shapr3D / Fusion 360 / SolidWorks navigation")
        try hold(s11Nav, frames: 20, cursor: ptCenter, tag: "10/10 · Prefs", cap: "Single-key shortcuts reference built in")

        if FileManager.default.fileExists(atPath: dir.appending(path: "08_fixture.smolblob").path) {
            let s10Assembly = toCG(try snapshotState(blob: "08_fixture", bgPNG: "10_step_assembly_exploded", historyLabels: ["Open STEP", "Explode"]))
            let s10Top = toCG(try snapshotState(blob: "08_fixture", bgPNG: "11_step_assembly_top", historyLabels: ["Open STEP", "Top"]))
            try transition(s11Nav, s10Assembly, frames: 10, cursor: ptCenter, tag: "10/10 · STEP", cap: "Open real 64-part STEP assembly + Explode view")
            try hold(s10Assembly, frames: 20, cursor: ptCenter, tag: "10/10 · STEP", cap: "Full assembly hierarchy + exploded inspection")
            try transition(s10Assembly, s10Top, frames: 8, cursor: ptCenter, tag: "10/10 · Top View", cap: "Click Top on Orientation Cube → Export STEP/IGES/STL/OBJ")
            try hold(s10Top, frames: 18, cursor: ptCenter, tag: "10/10 · Done", cap: "SmolStep — Shapr3D & Fusion 360 workflow on macOS")
        }
    }
}
