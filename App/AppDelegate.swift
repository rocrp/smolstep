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
        // AppKit fills a submenu that contains this item with recent documents.
        recentMenu.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        recent.submenu = recentMenu
        _ = submenu("File", [
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            recent,
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])

        _ = submenu("Edit", [
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])

        _ = submenu("View", [
            item("Fit Model", #selector(DocumentWindowController.fitModel(_:)), "0"),
            item("Play Explode", #selector(DocumentWindowController.playExplode(_:)), "e"),
            .separator(),
            item("Show Edges", #selector(DocumentWindowController.toggleEdges(_:)), "e", [.command, .option]),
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
        #if APP_STORE
        help.addItem(item("Privacy Policy", #selector(AppDelegate.showPrivacyPolicy(_:))))
        #endif
        NSApplication.shared.helpMenu = help
        return main
    }
}
