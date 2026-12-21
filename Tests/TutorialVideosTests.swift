import AppKit
import XCTest
@testable import SmolStep

/// Generates 20 individual interaction walkthrough videos (t01..t20), one corresponding
/// to each of the 20 official Shapr3D beginner & Manual tutorial videos.
/// Each video shows: Before -> Cursor / Menu / Popover / Key Action -> After.
@MainActor
final class TutorialVideosTests: XCTestCase {
    func testGenerate20TutorialVideos() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["SMOLSTEP_DEMO_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("Set SMOLSTEP_DEMO_DIR to generate 20 tutorial videos.")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let rootOut = dir.appending(path: "tutorials", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootOut, withIntermediateDirectories: true)

        let vidSize = NSSize(width: 960, height: 600)
        var cache: [String: CGImage] = [:]

        func snap(_ key: String, blob: String, bgPNG: String, selectionCount: Int = 0,
                  openMenu: EditorHUDView.ToolCategory? = nil, canUndo: Bool = true,
                  showPalette: Bool = false, paletteQuery: String = "",
                  showParameters: Bool = false, historyLabels: [String] = [],
                  showCube: Bool = true, orthographic: Bool = false,
                  showInlinePopover: Bool = false, showSketch: Bool = false) throws -> CGImage {
            if let hit = cache[key] { return hit }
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
            hud.updateState(selectionCount: selectionCount, canUndo: canUndo, canRedo: false,
                            showGrid: true, showEdges: true, parametersOpen: showParameters)
            hud.updateHistory(historyLabels)
            hud.showMenu(for: openMenu)
            root.addSubview(hud)

            let model = try MeshModel(contentsOf: dir.appending(path: "\(blob).smolblob"))
            if !model.nodes.isEmpty && !showSketch {
                let doc = DocumentState(model: model)
                if selectionCount == 1 { doc.selection = [.node(0)] }
                else if selectionCount >= 2 && model.nodes.count >= 2 { doc.selection = [.node(0), .node(1)] }
                let card = NSVisualEffectView()
                card.material = .menu; card.blendingMode = .withinWindow; card.state = .active
                card.wantsLayer = true; card.layer?.cornerRadius = 12
                card.layer?.borderWidth = 0.5
                card.layer?.borderColor = NSColor.black.withAlphaComponent(0.085).cgColor
                card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.86).cgColor
                card.translatesAutoresizingMaskIntoConstraints = false
                let header = NSTextField(labelWithString: "ITEMS")
                header.font = .systemFont(ofSize: 10.5, weight: .semibold)
                header.textColor = NSColor(srgbRed: 0.50, green: 0.50, blue: 0.54, alpha: 1)
                header.translatesAutoresizingMaskIntoConstraints = false
                let treeVC = PartTreeViewController()
                treeVC.document = doc
                treeVC.view.translatesAutoresizingMaskIntoConstraints = false
                card.addSubview(header); card.addSubview(treeVC.view); root.addSubview(card)
                let h = min(max(CGFloat(model.nodes.count) * 24 + 40, 72), 184)
                NSLayoutConstraint.activate([
                    card.topAnchor.constraint(equalTo: root.topAnchor, constant: showCube ? 168 : 62),
                    card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                    card.widthAnchor.constraint(equalToConstant: 204),
                    card.heightAnchor.constraint(equalToConstant: h),
                    header.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                    header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                    treeVC.view.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
                    treeVC.view.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
                    treeVC.view.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
                    treeVC.view.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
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
                let sk = SketchOverlayView(frame: .zero)
                sk.loadSampleSketchIfEmpty()
                root.addSubview(sk)
                NSLayoutConstraint.activate([
                    sk.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                    sk.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                    sk.topAnchor.constraint(equalTo: root.topAnchor),
                    sk.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                ])
            }
            if showPalette {
                let pal = CommandPaletteView(frame: .zero)
                pal.setQuery(paletteQuery)
                root.addSubview(pal)
                NSLayoutConstraint.activate([
                    pal.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                    pal.topAnchor.constraint(equalTo: root.topAnchor, constant: 120),
                ])
            }
            if showParameters {
                let panel = ParametersPanelView(frame: .zero)
                panel.bind(to: ParametersStore())
                root.addSubview(panel)
                NSLayoutConstraint.activate([
                    panel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 76),
                    panel.topAnchor.constraint(equalTo: root.topAnchor, constant: 62),
                ])
            }
            if showInlinePopover {
                let pop = InlineDimensionPopover(frame: .zero)
                pop.present(title: "Hole / Counterbore",
                            fields: [.init(label: "Diameter", defaultValue: "bore_d"),
                                     .init(label: "Depth", defaultValue: "20"),
                                     .init(label: "C-bore Ø", defaultValue: "cbore_d")],
                            parameters: ParametersStore(), onApply: { _ in })
                root.addSubview(pop)
                NSLayoutConstraint.activate([
                    pop.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                    pop.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -72),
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
            guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds),
                  case _ = root.cacheDisplay(in: root.bounds, to: rep),
                  let cg = rep.cgImage else {
                throw NSError(domain: "TutorialVideos", code: 1)
            }
            cache[key] = cg
            return cg
        }

        // Pre-cache all reusable UI states
        let empty = try snap("empty", blob: "01_empty", bgPNG: "01_empty_canvas", canUndo: false)
        let addMenu = try snap("addMenu", blob: "01_empty", bgPNG: "01_empty_canvas", openMenu: .add, canUndo: false)
        let prims = try snap("prims", blob: "02_primitives", bgPNG: "02_primitives", historyLabels: ["Box", "Cyl", "Sphere"])
        let twoSel = try snap("twoSel", blob: "02_primitives", bgPNG: "02_primitives", selectionCount: 2, historyLabels: ["Box", "Cyl"])
        let boolSub = try snap("boolSub", blob: "03_boolean", bgPNG: "03_boolean_subtract", selectionCount: 1, historyLabels: ["Box", "Cyl", "Cut"])
        let toolsMenu = try snap("toolsMenu", blob: "03_boolean", bgPNG: "03_boolean_subtract", selectionCount: 1, openMenu: .tools, historyLabels: ["Box", "Cyl"])
        let fillet = try snap("fillet", blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, historyLabels: ["Box", "Bore", "Fillet"])
        let filletChamfer = try snap("filletChamfer", blob: "04_fillet_chamfer", bgPNG: "05_fillet_vs_chamfer", historyLabels: ["Fillet", "Chamfer"])
        let split = try snap("split", blob: "05_split", bgPNG: "06_split_plane", selectionCount: 1, historyLabels: ["Box", "Split"])
        let extrude = try snap("extrude", blob: "07_extrude", bgPNG: "08_extrude_face", selectionCount: 1, historyLabels: ["Box", "Extrude"])
        let section = try snap("section", blob: "04_fillet", bgPNG: "09_section_and_xray", historyLabels: ["Shell", "Section"])
        let sketchMode = try snap("sketchMode", blob: "04_fillet", bgPNG: "04_fillet_housing", showCube: false, showSketch: true)
        let sketchExt = try snap("sketchExt", blob: "09_sketch_extrude", bgPNG: "12_sketch_extrude", historyLabels: ["Sketch", "Extrude"])
        let revolve = try snap("revolve", blob: "10_revolve", bgPNG: "13_revolve_profile", historyLabels: ["Revolve"])
        let loft = try snap("loft", blob: "11_loft", bgPNG: "14_loft_transition", historyLabels: ["Loft"])
        let sweep = try snap("sweep", blob: "12_sweep_pipe", bgPNG: "15_sweep_pipe", historyLabels: ["Sweep"])
        let transformMenu = try snap("transformMenu", blob: "05_split", bgPNG: "06_split_plane", selectionCount: 1, openMenu: .transform, historyLabels: ["Body A"])
        let patternMenu = try snap("patternMenu", blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, openMenu: .pattern, historyLabels: ["Part"])
        let patterns = try snap("patterns", blob: "06_patterns", bgPNG: "07_patterns_and_mirror", historyLabels: ["Mirror", "Pattern"])
        let ortho = try snap("ortho", blob: "04_fillet", bgPNG: "19_orthographic_view", historyLabels: ["View"], orthographic: true)
        let params = try snap("params", blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showParameters: true, historyLabels: ["Box", "Bore"])
        let holePop = try snap("holePop", blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showParameters: true, historyLabels: ["Box", "Hole"], showInlinePopover: true)
        let palMenu = try snap("palMenu", blob: "04_fillet", bgPNG: "04_fillet_housing", selectionCount: 1, showPalette: true, paletteQuery: "")

        func emitVideo(index: Int, tag: String, title: String,
                       before: CGImage, action: CGImage, after: CGImage,
                       fromPt: CGPoint, clickPt: CGPoint) throws {
            let folder = rootOut.appending(path: String(format: "t%02d", index), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            var f = 0
            func write(_ base: CGImage, next: CGImage? = nil, blend: CGFloat = 0,
                       cursor: CGPoint, ripple: CGFloat = 0, caption: String) throws {
                let w = Int(vidSize.width), h = Int(vidSize.height)
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32
                ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                let cg = nsCtx.cgContext
                let rect = CGRect(origin: .zero, size: vidSize)
                cg.draw(base, in: rect)
                if let next, blend > 0.01 {
                    cg.saveGState(); cg.setAlpha(blend); cg.draw(next, in: rect); cg.restoreGState()
                }
                if ripple > 0 && ripple < 1 {
                    let r = 6 + ripple * 22
                    let oval = NSBezierPath(ovalIn: NSRect(x: cursor.x - r, y: cursor.y - r, width: r * 2, height: r * 2))
                    NSColor(srgbRed: 0, green: 0.44, blue: 0.89, alpha: (1 - ripple) * 0.78).setStroke()
                    oval.lineWidth = 2.6; oval.stroke()
                }
                let cur = NSBezierPath()
                cur.move(to: cursor)
                cur.line(to: CGPoint(x: cursor.x, y: cursor.y - 18))
                cur.line(to: CGPoint(x: cursor.x + 4.5, y: cursor.y - 14))
                cur.line(to: CGPoint(x: cursor.x + 8.5, y: cursor.y - 21))
                cur.line(to: CGPoint(x: cursor.x + 11.5, y: cursor.y - 19))
                cur.line(to: CGPoint(x: cursor.x + 7.5, y: cursor.y - 12))
                cur.line(to: CGPoint(x: cursor.x + 13, y: cursor.y - 11.5))
                cur.close()
                NSColor.black.withAlphaComponent(0.92).setFill(); cur.fill()
                NSColor.white.setStroke(); cur.lineWidth = 1.4; cur.stroke()

                // Caption pill
                let tA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                                                         .foregroundColor: NSColor(srgbRed: 0.4, green: 0.74, blue: 1, alpha: 1)]
                let cA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                                                         .foregroundColor: NSColor.white]
                let tS = (tag as NSString).size(withAttributes: tA)
                let cS = (caption as NSString).size(withAttributes: cA)
                let pw = tS.width + cS.width + 30
                let pill = NSRect(x: (vidSize.width - pw) / 2, y: vidSize.height - 42, width: pw, height: 28)
                let pbg = NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14)
                NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.84).setFill(); pbg.fill()
                (tag as NSString).draw(at: CGPoint(x: pill.minX + 12, y: pill.midY - tS.height / 2), withAttributes: tA)
                (caption as NSString).draw(at: CGPoint(x: pill.minX + 20 + tS.width, y: pill.midY - cS.height / 2), withAttributes: cA)

                NSGraphicsContext.restoreGraphicsState()
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: folder.appending(path: String(format: "f_%04d.png", f)))
                    if f == 22 {
                        try png.write(to: rootOut.appending(path: String(format: "tutorial_%02d_thumb.png", index)))
                    }
                }
                f += 1
            }

            // Before (10 frames) -> Move & Click (14 frames) -> Action (12 frames) -> Transition (6) -> After (14) = 56 frames (~3.7s)
            for _ in 0..<10 { try write(before, cursor: fromPt, caption: "Before · \(title)") }
            for i in 0..<8 {
                let p = CGFloat(i) / 7.0
                let pt = CGPoint(x: fromPt.x + (clickPt.x - fromPt.x) * p, y: fromPt.y + (clickPt.y - fromPt.y) * p)
                try write(before, cursor: pt, caption: "Action · \(title)")
            }
            for i in 0..<6 {
                try write(before, next: action, blend: CGFloat(i + 1) / 6.0, cursor: clickPt, ripple: CGFloat(i + 1) / 6.0, caption: "Action · \(title)")
            }
            for _ in 0..<12 { try write(action, cursor: clickPt, caption: "Action · \(title)") }
            for i in 0..<6 {
                try write(action, next: after, blend: CGFloat(i + 1) / 6.0, cursor: clickPt, caption: "After · \(title)")
            }
            for _ in 0..<14 { try write(after, cursor: fromPt, caption: "After · \(title)") }
        }

        // Scaled coordinates for 960x600 (origin bottom-left)
        let mid = CGPoint(x: 480, y: 300)
        let railAdd = CGPoint(x: 26, y: 328)
        let railSketch = CGPoint(x: 26, y: 358)
        let railTransform = CGPoint(x: 26, y: 298)
        let railTools = CGPoint(x: 26, y: 270)
        let railPattern = CGPoint(x: 26, y: 242)
        let railMeasure = CGPoint(x: 26, y: 214)
        let cubeOrtho = CGPoint(x: 920, y: 496)
        let dockSub = CGPoint(x: 456, y: 27)
        let dockFillet = CGPoint(x: 376, y: 27)
        let dockExt = CGPoint(x: 294, y: 27)
        let dockSplit = CGPoint(x: 500, y: 27)
        let dockMeasure = CGPoint(x: 616, y: 27)
        let topFx = CGPoint(x: 86, y: 576)

        // All 20 official Shapr3D beginner & Manual video counterparts
        let specs: [(Int, String, String, CGImage, CGImage, CGImage, CGPoint)] = [
            (1,  "#01/20", "Modeling Space & Workspace", empty, palMenu, prims, CGPoint(x: 72, y: 576)),
            (2,  "#02/20", "Ch.1 Create 2D Sketch", empty, sketchMode, sketchMode, railSketch),
            (3,  "#03/20", "Ch.2 Sketch → 3D Extrude", sketchMode, sketchExt, sketchExt, CGPoint(x: 632, y: 544)),
            (4,  "#04/20", "Ch.3 Navigate & Orientation Cube", fillet, ortho, ortho, cubeOrtho),
            (5,  "#05/20", "Ch.4 Basic Solid Tools", prims, toolsMenu, fillet, railTools),
            (6,  "#06/20", "Ch.5 Sketch on 3D Model", fillet, sketchMode, sketchMode, railSketch),
            (7,  "#07/20", "Ch.6 Modify Body (Boolean Cut)", twoSel, boolSub, boolSub, dockSub),
            (8,  "#08/20", "Manual: Extrude (Push/Pull)", fillet, toolsMenu, extrude, dockExt),
            (9,  "#09/20", "Manual: Chamfer & Fillet", boolSub, toolsMenu, filletChamfer, dockFillet),
            (10, "#10/20", "Manual: Shell / Hollow", fillet, toolsMenu, section, railTools),
            (11, "#11/20", "Manual: Split Body", fillet, toolsMenu, split, dockSplit),
            (12, "#12/20", "Manual: Revolve", sketchMode, revolve, revolve, railSketch),
            (13, "#13/20", "Manual: Loft (Circle → Rect)", sketchMode, loft, loft, railSketch),
            (14, "#14/20", "Manual: Sweep Curved Pipe", sketchMode, sweep, sweep, railSketch),
            (15, "#15/20", "Manual: Move / Rotate Gizmo", fillet, transformMenu, split, railTransform),
            (16, "#16/20", "Manual: Translate & Duplicate", empty, addMenu, prims, railAdd),
            (17, "#17/20", "Manual: Mirror Copy", split, transformMenu, patterns, railTransform),
            (18, "#18/20", "Manual: Linear & Circular Pattern", prims, patternMenu, patterns, railPattern),
            (19, "#19/20", "Manual: Align & Snap", split, transformMenu, patterns, railTransform),
            (20, "#20/20", "Manual: Measure & fx Params", fillet, params, holePop, topFx),
        ]

        for (idx, tag, title, before, action, after, clickPt) in specs {
            try emitVideo(index: idx, tag: tag, title: title, before: before, action: action, after: after,
                          fromPt: mid, clickPt: clickPt == mid ? railMeasure : clickPt)
        }
    }
}
