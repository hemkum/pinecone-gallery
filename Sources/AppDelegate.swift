import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let repository = URL(string: "https://github.com/hemkum/pinecone-gallery")!

    private var windowController: MainWindowController?
    private var pendingURL: URL?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MenuBuilder.mainMenu(recentsDelegate: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController()
        windowController = controller
        controller.showWindow(nil)
        if let url = pendingURL ?? Self.commandLineURL() {
            controller.open(url)
        } else {
            controller.restoreLastFolder()
        }
        pendingURL = nil
        #if HARNESS
        Harness.start(controller)
        #endif
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Finder's Open With, drops on the Dock icon, `open -a "Pinecone Gallery" <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        guard let controller = windowController else {
            pendingURL = url
            return
        }
        controller.open(url)
        controller.showWindow(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// A folder or image path passed as the first argument (when run from a terminal).
    private static func commandLineURL() -> URL? {
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        guard let path = args.first else { return nil }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Help

    @objc func showHelp(_ sender: Any?) {
        NSWorkspace.shared.open(Self.repository.appendingPathComponent("#readme"))
    }

    @objc func showShortcuts(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "\(Self.repository.absoluteString)#keyboard-shortcuts")!)
    }

    @objc func reportIssue(_ sender: Any?) {
        NSWorkspace.shared.open(Self.repository.appendingPathComponent("issues"))
    }

    // MARK: Open Recent

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let recents = RecentFolders.all
        for url in recents {
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path),
                                  action: #selector(MainWindowController.openRecent(_:)), keyEquivalent: "")
            item.representedObject = url
            item.toolTip = (url.path as NSString).abbreviatingWithTildeInPath
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !recents.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecents(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !recents.isEmpty
        menu.autoenablesItems = false
        menu.addItem(clear)
        menu.items.dropLast().forEach { $0.isEnabled = $0.action != nil }
    }

    @objc func clearRecents(_ sender: Any?) {
        RecentFolders.clear()
    }
}
