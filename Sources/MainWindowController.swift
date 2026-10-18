import AppKit
import Quartz

/// Owns the window, the view settings and the photo library, and handles every
/// menu, toolbar and keyboard command. Commands travel the responder chain,
/// so menus and toolbar buttons share one implementation and one validation.
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private(set) var settings = ViewSettings.load()
    let library = PhotoLibrary()
    let gallery = GalleryViewController()
    let undo = UndoManager()

    var toolbarItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    var quickLookURLs: [URL] = []

    private var pendingFocus: URL?
    var pendingSelection: Set<URL>?
    private var loadingTimer: Timer?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Pinecone Gallery"
        window.minSize = NSSize(width: 420, height: 300)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentViewController = gallery
        window.setContentSize(NSSize(width: 1100, height: 760))
        window.center()
        window.setFrameAutosaveName("MainWindow")
        super.init(window: window)
        window.delegate = self

        library.includeSubfolders = settings.includeSubfolders
        library.onChange = { [weak self] change in self?.libraryChanged(change) }
        gallery.delegate = self
        gallery.apply(settings)
        installToolbar()
        updateTitle()
        gallery.showEmptyState(.noFolder)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Opening

    /// Opens a folder, or an image's folder scrolled to that image (in Flow).
    func open(_ url: URL, focusing focus: URL? = nil) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            NSSound.beep()
            return
        }
        if !isDir.boolValue {
            if settings.mode != .flow { update { $0.mode = .flow } }
            open(url.deletingLastPathComponent(), focusing: url)
            return
        }
        stopAutoScroll(announce: false)
        undo.removeAllActions()
        ImagePipeline.shared.cancelAll()
        pendingFocus = focus?.standardizedFileURL
        pendingSelection = nil
        library.open(url)
        RecentFolders.add(url)
        UserDefaults.standard.set(url.path, forKey: DefaultsKey.lastFolder)
        updateTitle()
    }

    func restoreLastFolder() {
        guard let path = UserDefaults.standard.string(forKey: DefaultsKey.lastFolder) else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        let focus = UserDefaults.standard.string(forKey: DefaultsKey.lastPhoto).map { URL(fileURLWithPath: $0) }
        open(URL(fileURLWithPath: path), focusing: focus)
    }

    @objc func openFolder(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder of photos (or one photo, to open its folder)."
        if let folder = library.folder { panel.directoryURL = folder.deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                self?.open(url)
            }
        }
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        open(url)
    }

    @objc func reloadFolder(_ sender: Any?) {
        guard let folder = library.folder else { return }
        open(folder, focusing: gallery.currentIndex.map { gallery.photos[$0].url })
    }

    // MARK: Library

    private func libraryChanged(_ change: PhotoLibrary.Change) {
        switch change {
        case .reset:
            gallery.setPhotos([], reset: true)
            gallery.showEmptyState(nil)
            scheduleLoadingIndicator()
        case .appended:
            gallery.setPhotos(library.photos, reset: false)
            refreshEmptyState()
            applyPendingFocus(final: false)
        case .updated:
            gallery.setPhotos(library.photos, reset: false)
            refreshEmptyState()
            if let pending = pendingSelection {
                // Restored files can show up across several rescans; select what's
                // back so far and keep waiting for the rest.
                let present = Set(library.photos.map { $0.url.standardizedFileURL }).intersection(pending)
                gallery.select(urls: present, scrollToFirst: true)
                if present == pending { pendingSelection = nil }
            }
        case .finished:
            refreshEmptyState()
            applyPendingFocus(final: true)
            if !library.isScanning, let pending = pendingSelection {
                let present = Set(library.photos.map { $0.url.standardizedFileURL }).intersection(pending)
                if present == pending || present.isEmpty { pendingSelection = nil }
            }
        }
        updateTitle()
        syncToolbar()
    }

    private func applyPendingFocus(final: Bool) {
        guard let focus = pendingFocus else { return }
        if let index = library.photos.firstIndex(where: { $0.url.standardizedFileURL == focus }) {
            gallery.scroll(to: index, mode: settings.mode == .flow ? .start : .center, animated: false)
            pendingFocus = nil
        } else if final {
            pendingFocus = nil
        }
    }

    private func scheduleLoadingIndicator() {
        loadingTimer?.invalidate()
        loadingTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.library.isScanning, self.library.photos.isEmpty else { return }
                self.gallery.showEmptyState(.loading)
            }
        }
    }

    private func refreshEmptyState() {
        guard let folder = library.folder else {
            gallery.showEmptyState(.noFolder)
            return
        }
        let name = FileManager.default.displayName(atPath: folder.path)
        switch library.problem {
        case .missing: gallery.showEmptyState(.missing(folder: name))
        case .unreadable: gallery.showEmptyState(.unreadable(folder: name))
        case nil:
            if !library.photos.isEmpty {
                loadingTimer?.invalidate()
                gallery.showEmptyState(nil)
            } else if !library.isScanning {
                loadingTimer?.invalidate()
                let hasSubfolders = !settings.includeSubfolders && Self.hasSubfolders(folder)
                gallery.showEmptyState(.noPhotos(folder: name, canIncludeSubfolders: hasSubfolders))
            }
        }
    }

    private static func hasSubfolders(_ folder: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items.contains { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    // MARK: Title

    func updateTitle() {
        guard let window else { return }
        guard let folder = library.folder else {
            window.title = "Pinecone Gallery"
            window.subtitle = ""
            window.representedURL = nil
            return
        }
        window.title = FileManager.default.displayName(atPath: folder.path)
        window.representedURL = folder
        let count = library.photos.count
        var parts: [String] = []
        if settings.mode == .flow, count > 0, let i = gallery.currentIndex {
            parts.append("\(Self.number(i + 1)) of \(Self.number(count))")
        } else if count > 0 || !library.isScanning {
            parts.append(count == 1 ? "1 photo" : "\(Self.number(count)) photos")
        }
        if library.isScanning { parts.append("reading…") }
        let selected = gallery.selectedIndexes.count
        if selected > 0 { parts.append("\(Self.number(selected)) selected") }
        window.subtitle = parts.joined(separator: " · ")
    }

    static func number(_ n: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    static func photos(_ n: Int) -> String {
        n == 1 ? "1 photo" : "\(number(n)) photos"
    }

    // MARK: Settings

    /// Applies a settings change everywhere. `focus` keeps a specific photo in view.
    func update(focusing focus: Int? = nil, _ change: (inout ViewSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        let old = settings
        settings = new
        new.save()
        let focusURL = focus.flatMap { gallery.photos.indices.contains($0) ? gallery.photos[$0].url : nil }
        gallery.apply(new)
        if let focusURL, let index = gallery.photos.firstIndex(where: { $0.url == focusURL }) {
            gallery.scroll(to: index, mode: new.mode == .flow ? .start : .center, animated: false)
        }
        if old.includeSubfolders != new.includeSubfolders {
            library.includeSubfolders = new.includeSubfolders
            if let folder = library.folder { open(folder) }
        }
        updateTitle()
        syncToolbar()
    }

    /// Switches Grid ⇄ Flow keeping `index` in view.
    func toggleLayout(focusing index: Int?) {
        let mode: LayoutMode = settings.mode == .grid ? .flow : .grid
        if mode == .flow { gallery.deselectAll() }
        update(focusing: index) { $0.mode = mode }
    }

    // MARK: Window delegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undo }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        proposedOptions.union([.fullScreen, .autoHideToolbar, .autoHideMenuBar])
    }

    func windowWillClose(_ notification: Notification) {
        stopAutoScroll(announce: false)
    }
}

enum DefaultsKey {
    static let lastFolder = "lastFolder"
    static let lastPhoto = "lastPhoto"
    static let recentFolders = "recentFolders"
}

/// Folders opened recently, newest first, for File › Open Recent.
enum RecentFolders {
    static let limit = 10

    static var all: [URL] {
        (UserDefaults.standard.stringArray(forKey: DefaultsKey.recentFolders) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func add(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: DefaultsKey.recentFolders) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(limit)), forKey: DefaultsKey.recentFolders)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: DefaultsKey.recentFolders)
        NSDocumentController.shared.clearRecentDocuments(nil)
    }
}

// MARK: - Gallery delegate

extension MainWindowController: GalleryDelegate {
    func gallery(_ gallery: GalleryViewController, open url: URL) { open(url) }

    func galleryRequestsOpenPanel(_ gallery: GalleryViewController) { openFolder(nil) }

    func galleryRequestsSubfolders(_ gallery: GalleryViewController) {
        update { $0.includeSubfolders = true }
    }

    func gallerySelectionDidChange(_ gallery: GalleryViewController) {
        updateTitle()
        syncToolbar()
    }

    func galleryPositionDidChange(_ gallery: GalleryViewController) {
        if settings.mode == .flow { updateTitle() }
        if let i = gallery.currentIndex, gallery.photos.indices.contains(i) {
            UserDefaults.standard.set(gallery.photos[i].url.path, forKey: DefaultsKey.lastPhoto)
        }
    }

    func gallery(_ gallery: GalleryViewController, toggleLayoutAt index: Int) {
        toggleLayout(focusing: index)
    }

    func gallery(_ gallery: GalleryViewController, pinchZoomIn zoomIn: Bool, at index: Int?) {
        zoom(in: zoomIn, focusing: index)
    }

    func galleryDeleteKeyPressed(_ gallery: GalleryViewController) {
        moveToTrash(nil)
    }

    func galleryToggleAutoScroll(_ gallery: GalleryViewController) {
        toggleAutoScroll(nil)
    }

    func galleryUserDidScroll(_ gallery: GalleryViewController) {
        if gallery.autoScroller.isRunning { stopAutoScroll(announce: true) }
    }

    func galleryContextMenu(_ gallery: GalleryViewController) -> NSMenu? {
        guard !gallery.selectedIndexes.isEmpty else { return nil }
        return photoMenu(forContext: true)
    }
}
