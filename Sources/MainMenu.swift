import AppKit

/// Builds the menu bar. Items have nil targets so they reach whichever
/// responder implements them (normally MainWindowController).
enum MenuBuilder {
    static func item(_ title: String, _ action: Selector?, _ key: String,
                     _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        return item
    }

    private static func arrow(_ key: Int) -> String { String(Character(UnicodeScalar(key)!)) }

    static func mainMenu(recentsDelegate: NSMenuDelegate) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu(recentsDelegate: recentsDelegate)))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(photoMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(autoScrollMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        let help = helpMenu()
        main.addItem(submenu(help))
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func appMenu() -> NSMenu {
        let name = "Pinecone Gallery"
        let menu = NSMenu(title: name)
        menu.addItem(item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""))
        menu.addItem(.separator())
        let services = item("Services", nil, "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu(recentsDelegate: NSMenuDelegate) -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("Open…", #selector(MainWindowController.openFolder(_:)), "o"))
        let recent = item("Open Recent", nil, "")
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = recentsDelegate
        menu.addItem(recent)
        menu.addItem(.separator())
        menu.addItem(item("Reload Folder", #selector(MainWindowController.reloadFolder(_:)), "r", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Copy", #selector(MainWindowController.copy(_:)), "c"))
        menu.addItem(item("Select All", #selector(NSResponder.selectAll(_:)), "a"))
        menu.addItem(item("Deselect All", #selector(MainWindowController.deselectAll(_:)), "a", [.command, .option]))
        return menu
    }

    /// Commands for the selected photos (or, in Flow, the photo in view).
    /// Shared by the Photo menu and the right-click menu.
    static func photoItems(context: Bool, shareURLs: [URL]) -> [NSMenuItem] {
        func key(_ k: String) -> String { context ? "" : k }
        var items: [NSMenuItem] = [
            item("Open in Default App", #selector(MainWindowController.openInDefaultApp(_:)), key(arrow(NSDownArrowFunctionKey))),
            item("Quick Look", #selector(MainWindowController.quickLook(_:)), key("y")),
            item("Reveal in Finder", #selector(MainWindowController.revealInFinder(_:)), key("r"), [.command, .shift]),
        ]
        if context {
            items.append(item("Copy", #selector(MainWindowController.copy(_:)), ""))
            items.append(NSSharingServicePicker(items: shareURLs).standardShareMenuItem)
        } else {
            items.append(item("Share…", #selector(MainWindowController.shareSelection(_:)), ""))
        }
        items += [
            .separator(),
            item("Copy to Folder…", #selector(MainWindowController.copyToFolder(_:)), ""),
            item("Move to Folder…", #selector(MainWindowController.moveToFolder(_:)), ""),
            .separator(),
            item("Move to Trash", #selector(MainWindowController.moveToTrash(_:)), key("\u{8}")),
        ]
        return items
    }

    private static func photoMenu() -> NSMenu {
        let menu = NSMenu(title: "Photo")
        photoItems(context: false, shareURLs: []).forEach(menu.addItem)
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Grid", #selector(MainWindowController.showGrid(_:)), "1"))
        menu.addItem(item("Flow", #selector(MainWindowController.showFlow(_:)), "2"))
        menu.addItem(.separator())
        menu.addItem(item("Scroll Vertically", #selector(MainWindowController.scrollVertically(_:)), "3"))
        menu.addItem(item("Scroll Horizontally", #selector(MainWindowController.scrollHorizontally(_:)), "4"))
        menu.addItem(.separator())
        menu.addItem(item("Square Thumbnails", #selector(MainWindowController.toggleSquareThumbnails(_:)), "5"))
        menu.addItem(item("Bigger Thumbnails", #selector(MainWindowController.zoomIn(_:)), "+"))
        let equals = item("Bigger Thumbnails", #selector(MainWindowController.zoomIn(_:)), "=")
        equals.isHidden = true
        equals.allowsKeyEquivalentWhenHidden = true
        menu.addItem(equals)
        menu.addItem(item("Smaller Thumbnails", #selector(MainWindowController.zoomOut(_:)), "-"))
        menu.addItem(.separator())
        menu.addItem(item("No Rotation", #selector(MainWindowController.rotateNone(_:)), ""))
        menu.addItem(item("Rotate Left", #selector(MainWindowController.rotateLeft(_:)), "l"))
        menu.addItem(item("Rotate Right", #selector(MainWindowController.rotateRight(_:)), "r"))
        menu.addItem(.separator())
        menu.addItem(item("Include Subfolders", #selector(MainWindowController.toggleIncludeSubfolders(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]))
        menu.addItem(item("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func autoScrollMenu() -> NSMenu {
        let menu = NSMenu(title: "Play")
        menu.addItem(item("Start Auto-Scroll", #selector(MainWindowController.toggleAutoScroll(_:)), " ", []))
        menu.addItem(.separator())
        autoScrollOptionsMenu(includeSpeedList: false).items.forEach { option in
            option.menu?.removeItem(option)
            menu.addItem(option)
        }
        menu.addItem(item("Faster", #selector(MainWindowController.autoScrollFaster(_:)), "]"))
        menu.addItem(item("Slower", #selector(MainWindowController.autoScrollSlower(_:)), "["))
        return menu
    }

    /// Style choices plus, for the toolbar, a speed list.
    static func autoScrollOptionsMenu(includeSpeedList: Bool = true) -> NSMenu {
        let menu = NSMenu(title: "Auto-Scroll")
        menu.addItem(item("Continuous", #selector(MainWindowController.autoScrollContinuous(_:)), ""))
        menu.addItem(item("Photo by Photo", #selector(MainWindowController.autoScrollStepped(_:)), ""))
        menu.addItem(.separator())
        if includeSpeedList {
            let header = NSMenuItem(title: "Speed", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for speed in ViewSettings.speedRange {
                let label = speed == 1 ? "1 — Slowest" : speed == ViewSettings.speedRange.upperBound ? "\(speed) — Fastest" : "\(speed)"
                let option = item(label, #selector(MainWindowController.setAutoScrollSpeed(_:)), "")
                option.tag = speed
                option.indentationLevel = 1
                menu.addItem(option)
            }
        }
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""))
        return menu
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(item("Pinecone Gallery Help", #selector(AppDelegate.showHelp(_:)), "?"))
        menu.addItem(item("Keyboard Shortcuts", #selector(AppDelegate.showShortcuts(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("Report an Issue", #selector(AppDelegate.reportIssue(_:)), ""))
        return menu
    }
}
