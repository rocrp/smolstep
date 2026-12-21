import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Like Preview: with nothing to show, offer the Open panel.
        DispatchQueue.main.async {
            if NSDocumentController.shared.documents.isEmpty {
                NSDocumentController.shared.openDocument(nil)
            }
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

/// The main menu, built in code (no storyboard).
enum MainMenu {
    @MainActor
    static func make() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }

        _ = submenu("SmolStep", [
            item("About SmolStep", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide SmolStep", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit SmolStep", #selector(NSApplication.terminate(_:)), "q"),
        ])

        let recent = item("Open Recent", nil)
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        recent.submenu = recentMenu

        let exportItem = item("Export", nil)
        let exportMenu = NSMenu(title: "Export")
        exportMenu.addItem(item("Export STEP…", #selector(DocumentWindowController.exportSTEP(_:))))
        exportMenu.addItem(item("Export IGES…", #selector(DocumentWindowController.exportIGES(_:))))
        exportMenu.addItem(item("Export STL (Binary)…", #selector(DocumentWindowController.exportSTLBinary(_:))))
        exportMenu.addItem(item("Export STL (ASCII)…", #selector(DocumentWindowController.exportSTLASCII(_:))))
        exportMenu.addItem(item("Export OBJ…", #selector(DocumentWindowController.exportOBJ(_:))))
        exportItem.submenu = exportMenu

        _ = submenu("File", [
            item("New CAD Document", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            recent,
            .separator(),
            item("Save", #selector(DocumentWindowController.saveDocument(_:)), "s"),
            item("Save As…", #selector(DocumentWindowController.saveDocumentAs(_:)), "s", [.command, .shift]),
            exportItem,
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])

        _ = submenu("Edit", [
            item("Undo", #selector(DocumentWindowController.undoEdit(_:)), "z"),
            item("Redo", #selector(DocumentWindowController.redoEdit(_:)), "z", [.command, .shift]),
            .separator(),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Delete Selected Part", #selector(DocumentWindowController.deleteSelection(_:)), "\u{7f}", []),
        ])

        let addPrim = item("Add Primitive", nil)
        let addPrimMenu = NSMenu(title: "Add Primitive")
        addPrimMenu.addItem(item("Box…", #selector(DocumentWindowController.addBox(_:))))
        addPrimMenu.addItem(item("Cylinder…", #selector(DocumentWindowController.addCylinder(_:))))
        addPrimMenu.addItem(item("Sphere…", #selector(DocumentWindowController.addSphere(_:))))
        addPrimMenu.addItem(item("Cone…", #selector(DocumentWindowController.addCone(_:))))
        addPrimMenu.addItem(item("Torus…", #selector(DocumentWindowController.addTorus(_:))))
        addPrim.submenu = addPrimMenu

        let boolItem = item("Boolean", nil)
        let boolMenu = NSMenu(title: "Boolean")
        boolMenu.addItem(item("Union (Fuse)", #selector(DocumentWindowController.booleanUnion(_:))))
        boolMenu.addItem(item("Subtract (Cut)", #selector(DocumentWindowController.booleanSubtract(_:))))
        boolMenu.addItem(item("Intersect (Common)", #selector(DocumentWindowController.booleanIntersect(_:))))
        boolItem.submenu = boolMenu

        let splitItem = item("Split by Center Plane", nil)
        let splitMenu = NSMenu(title: "Split by Center Plane")
        splitMenu.addItem(item("X Plane", #selector(DocumentWindowController.splitSelectionX(_:))))
        splitMenu.addItem(item("Y Plane", #selector(DocumentWindowController.splitSelectionY(_:))))
        splitMenu.addItem(item("Z Plane", #selector(DocumentWindowController.splitSelectionZ(_:))))
        splitItem.submenu = splitMenu

        let mirrorItem = item("Mirror Copy", nil)
        let mirrorMenu = NSMenu(title: "Mirror Copy")
        mirrorMenu.addItem(item("Across X Plane", #selector(DocumentWindowController.mirrorSelectionX(_:))))
        mirrorMenu.addItem(item("Across Y Plane", #selector(DocumentWindowController.mirrorSelectionY(_:))))
        mirrorMenu.addItem(item("Across Z Plane", #selector(DocumentWindowController.mirrorSelectionZ(_:))))
        mirrorItem.submenu = mirrorMenu

        _ = submenu("Model", [
            addPrim,
            .separator(),
            boolItem,
            .separator(),
            item("Extrude Face (Push/Pull)…", #selector(DocumentWindowController.extrudeFaceSelection(_:))),
            item("Hole / Counterbore…", #selector(DocumentWindowController.addHoleSelection(_:))),
            item("Fillet Edges…", #selector(DocumentWindowController.filletSelection(_:))),
            item("Chamfer Edges…", #selector(DocumentWindowController.chamferSelection(_:))),
            item("Shell / Hollow…", #selector(DocumentWindowController.shellSelection(_:))),
            splitItem,
            .separator(),
            item("Duplicate", #selector(DocumentWindowController.duplicateSelection(_:)), "d"),
            mirrorItem,
            item("Linear Pattern…", #selector(DocumentWindowController.linearPatternSelection(_:))),
            item("Circular Pattern…", #selector(DocumentWindowController.circularPatternSelection(_:))),
            .separator(),
            item("Align to Ground (Z = 0)", #selector(DocumentWindowController.alignToGroundSelection(_:))),
            item("Center on Origin", #selector(DocumentWindowController.centerOnOriginSelection(_:))),
            .separator(),
            item("Search Commands…", #selector(DocumentWindowController.openCommandPalette(_:))),
            item("Parameters (fx)", #selector(DocumentWindowController.toggleParameters(_:))),
            item("Measure Exact Volume & Area", #selector(DocumentWindowController.measureSelection(_:)), "m", [.command, .shift]),
        ])

        _ = submenu("Sketch", [
            item("Extrude Rounded Rectangle…", #selector(DocumentWindowController.sketchRoundedRect(_:))),
            item("Extrude Polygon (N-gon)…", #selector(DocumentWindowController.sketchPolygon(_:))),
            item("Extrude Slot…", #selector(DocumentWindowController.sketchSlot(_:))),
            .separator(),
            item("Revolve Profile…", #selector(DocumentWindowController.sketchRevolve(_:))),
            item("Loft Circle → Rectangle…", #selector(DocumentWindowController.sketchLoft(_:))),
            item("Sweep Curved Pipe…", #selector(DocumentWindowController.sketchSweepPipe(_:))),
        ])

        let viewsItem = item("Standard Views", nil)
        let viewsMenu = NSMenu(title: "Standard Views")
        viewsMenu.addItem(item("Top", #selector(DocumentWindowController.viewTop(_:)), "1"))
        viewsMenu.addItem(item("Front", #selector(DocumentWindowController.viewFront(_:)), "2"))
        viewsMenu.addItem(item("Right", #selector(DocumentWindowController.viewRight(_:)), "3"))
        viewsMenu.addItem(item("Isometric", #selector(DocumentWindowController.viewIsometric(_:)), "4"))
        viewsItem.submenu = viewsMenu

        _ = submenu("View", [
            item("Fit Model", #selector(DocumentWindowController.fitModel(_:)), "0"),
            viewsItem,
            item("Play Explode", #selector(DocumentWindowController.playExplode(_:)), "e"),
            .separator(),
            item("Show Edges", #selector(DocumentWindowController.toggleEdges(_:)), "e", [.command, .option]),
            item("Show Grid", #selector(DocumentWindowController.toggleGrid(_:)), "g", [.command, .control]),
            item("X-Ray", #selector(DocumentWindowController.toggleXray(_:)), "x", [.command, .option]),
            item("Section Plane", #selector(DocumentWindowController.toggleSection(_:)), "s", [.command, .option]),
            .separator(),
            item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Show Inspector", #selector(NSSplitViewController.toggleInspector(_:)), "i", [.command, .option]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        _ = submenu("Part", [
            item("Hide", #selector(DocumentWindowController.hideSelection(_:)), "\u{8}"),
            item("Isolate", #selector(DocumentWindowController.isolateSelection(_:)), "i", [.command, .shift]),
            item("Show All Parts", #selector(DocumentWindowController.showAllParts(_:)), "a", [.command, .option]),
            .separator(),
            item("Select Similar Parts", #selector(DocumentWindowController.selectSimilar(_:)), "a", [.command, .control]),
            .separator(),
            item("Group", #selector(DocumentWindowController.groupSelection(_:)), "g"),
            item("Smart Group Boards", #selector(DocumentWindowController.smartGroup(_:)), "g", [.command, .option]),
            item("Ungroup", #selector(DocumentWindowController.ungroupSelection(_:)), "g", [.command, .shift]),
            item("Lock (Explode as One)", #selector(DocumentWindowController.toggleLock(_:)), "l"),
        ])

        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApplication.shared.windowsMenu = window
        let help = submenu("Help", [])
        NSApplication.shared.helpMenu = help
        return main
    }
}
