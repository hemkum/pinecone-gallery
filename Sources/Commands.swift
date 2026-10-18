import AppKit
import Quartz

/// Menu, toolbar and keyboard commands. Each is an @objc action found through
/// the responder chain; `validateMenuItem` keeps titles, checkmarks and
/// enabled state truthful.
extension MainWindowController: NSMenuItemValidation {

    // MARK: Targets

    /// Photos a non-destructive command acts on: the selection, or in Flow the
    /// photo being looked at.
    var targetPhotos: [Photo] {
        let selected = gallery.selectedPhotos
        if !selected.isEmpty { return selected }
        if settings.mode == .flow, let i = gallery.currentIndex, gallery.photos.indices.contains(i) {
            return [gallery.photos[i]]
        }
        return []
    }

    var hasSelection: Bool { !gallery.selectedIndexes.isEmpty }

    // MARK: View commands

    @objc func showGrid(_ sender: Any?) {
        guard settings.mode != .grid else { return }
        toggleLayout(focusing: gallery.focusIndex)
    }

    @objc func showFlow(_ sender: Any?) {
        guard settings.mode != .flow else { return }
        toggleLayout(focusing: gallery.focusIndex)
    }

    @objc func scrollVertically(_ sender: Any?) {
        update(focusing: gallery.focusIndex) { $0.axis = .vertical }
    }

    @objc func scrollHorizontally(_ sender: Any?) {
        update(focusing: gallery.focusIndex) { $0.axis = .horizontal }
    }

    @objc func toggleSquareThumbnails(_ sender: Any?) {
        update { $0.squareThumbnails.toggle() }
    }

    @objc func zoomIn(_ sender: Any?) { zoom(in: true, focusing: nil) }
    @objc func zoomOut(_ sender: Any?) { zoom(in: false, focusing: nil) }

    /// Bigger or smaller photos. Zooming in past one column opens Flow; zooming
    /// out of Flow returns to the grid.
    func zoom(in zoomIn: Bool, focusing index: Int?) {
        switch (settings.mode, zoomIn) {
        case (.grid, true):
            if settings.columns > ViewSettings.columnRange.lowerBound {
                update { $0.columns -= 1 }
            } else {
                toggleLayout(focusing: index ?? gallery.focusIndex)
            }
        case (.grid, false):
            if settings.columns < ViewSettings.columnRange.upperBound { update { $0.columns += 1 } }
        case (.flow, false):
            toggleLayout(focusing: index ?? gallery.focusIndex)
        case (.flow, true):
            break
        }
    }

    @objc func rotateLeft(_ sender: Any?) {
        update { $0.rotation = $0.rotation == .left ? .none : .left }
        announceRotation()
    }

    @objc func rotateRight(_ sender: Any?) {
        update { $0.rotation = $0.rotation == .right ? .none : .right }
        announceRotation()
    }

    @objc func rotateNone(_ sender: Any?) {
        update { $0.rotation = .none }
        announceRotation()
    }

    private func announceRotation() {
        switch settings.rotation {
        case .none: gallery.hud.show("Rotation off")
        case .left: gallery.hud.show("Rotated left — turn your Mac clockwise")
        case .right: gallery.hud.show("Rotated right — turn your Mac counterclockwise")
        }
    }

    @objc func toggleIncludeSubfolders(_ sender: Any?) {
        update { $0.includeSubfolders.toggle() }
    }

    // MARK: Auto-scroll

    @objc func toggleAutoScroll(_ sender: Any?) {
        if gallery.autoScroller.isRunning {
            stopAutoScroll(announce: true)
        } else {
            startAutoScroll()
        }
    }

    func startAutoScroll() {
        guard !gallery.photos.isEmpty else { NSSound.beep(); return }
        gallery.autoScroller.start()
        gallery.hud.show(autoScrollDescription)
        syncToolbar()
    }

    func stopAutoScroll(announce: Bool) {
        guard gallery.autoScroller.isRunning else { return }
        gallery.autoScroller.stop()
        if announce { gallery.hud.show("Auto-scroll paused") }
        syncToolbar()
    }

    var autoScrollDescription: String {
        let style = settings.autoScrollStyle == .continuous ? "Continuous" : (settings.mode == .flow ? "Photo by photo" : "Page by page")
        return "Auto-scroll · \(style) · Speed \(settings.autoScrollSpeed)"
    }

    @objc func autoScrollContinuous(_ sender: Any?) {
        update { $0.autoScrollStyle = .continuous }
        if gallery.autoScroller.isRunning { gallery.hud.show(autoScrollDescription) }
    }

    @objc func autoScrollStepped(_ sender: Any?) {
        update { $0.autoScrollStyle = .stepped }
        if gallery.autoScroller.isRunning { gallery.hud.show(autoScrollDescription) }
    }

    @objc func autoScrollFaster(_ sender: Any?) { changeSpeed(by: 1) }
    @objc func autoScrollSlower(_ sender: Any?) { changeSpeed(by: -1) }

    @objc func setAutoScrollSpeed(_ sender: NSMenuItem) {
        let speed = sender.tag.clamped(to: ViewSettings.speedRange)
        update { $0.autoScrollSpeed = speed }
        gallery.hud.show("Speed \(speed) of \(ViewSettings.speedRange.upperBound)")
    }

    func changeSpeed(by delta: Int) {
        let speed = (settings.autoScrollSpeed + delta).clamped(to: ViewSettings.speedRange)
        guard speed != settings.autoScrollSpeed else { NSSound.beep(); return }
        update { $0.autoScrollSpeed = speed }
        gallery.hud.show("Speed \(speed) of \(ViewSettings.speedRange.upperBound)")
    }

    // MARK: Photo commands

    @objc func moveToTrash(_ sender: Any?) {
        let urls = gallery.selectedPhotos.map(\.url)
        guard !urls.isEmpty else { NSSound.beep(); return }
        trash(urls)
    }

    func trash(_ urls: [URL]) {
        stopAutoScroll(announce: false)
        let result = FileOperations.trash(urls)
        let moved = result.done
        if !moved.isEmpty {
            moved.forEach { ImagePipeline.shared.forget($0.from) }
            library.remove(Set(moved.map(\.from)))
            undo.registerUndo(withTarget: self) { wc in
                MainActor.assumeIsolated { wc.putBack(moved, actionName: "Move to Trash") }
            }
            undo.setActionName("Move to Trash")
            gallery.hud.show("Moved \(Self.photos(moved.count)) to Trash", actionTitle: "Undo") { [weak self] in
                self?.undo.undo()
            }
        }
        reportFailures(result.failed, verb: "move to the Trash")
    }

    /// Undo for Move to Trash and Move to Folder: moves files back and selects them.
    func putBack(_ moved: [FileOperations.Moved], actionName: String) {
        let result = FileOperations.putBack(moved)
        let restored = result.done.map(\.to)
        if !restored.isEmpty {
            pendingSelection = Set(restored.map(\.standardizedFileURL))
            library.rescan()
            let returned = result.done.map { FileOperations.Moved(from: $0.to, to: $0.from) }
            undo.registerUndo(withTarget: self) { wc in
                MainActor.assumeIsolated {
                    if actionName == "Move to Trash" {
                        wc.trash(restored)
                    } else {
                        wc.redoMove(returned)
                    }
                }
            }
            undo.setActionName(actionName)
            gallery.hud.show("Put back \(Self.photos(restored.count))")
        }
        reportFailures(result.failed, verb: "put back")
    }

    private func redoMove(_ moves: [FileOperations.Moved]) {
        guard let folder = moves.first?.to.deletingLastPathComponent() else { return }
        transfer(moves.map(\.from), to: folder, move: true)
    }

    @objc func moveToFolder(_ sender: Any?) { chooseFolderAndTransfer(move: true) }
    @objc func copyToFolder(_ sender: Any?) { chooseFolderAndTransfer(move: false) }

    private func chooseFolderAndTransfer(move: Bool) {
        let urls = (move ? gallery.selectedPhotos : targetPhotos).map(\.url)
        guard !urls.isEmpty, let window else { NSSound.beep(); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = move ? "Move" : "Copy"
        panel.message = "\(move ? "Move" : "Copy") \(Self.photos(urls.count)) to:"
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let folder = panel.url else { return }
                self?.transfer(urls, to: folder, move: move)
            }
        }
    }

    func transfer(_ urls: [URL], to folder: URL, move: Bool) {
        if move, urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL }) {
            gallery.hud.show("Already in “\(folder.lastPathComponent)”")
            return
        }
        let result = FileOperations.transfer(urls, to: folder, move: move)
        let done = result.done
        if !done.isEmpty {
            let name = FileManager.default.displayName(atPath: folder.path)
            if move {
                done.forEach { ImagePipeline.shared.forget($0.from) }
                library.remove(Set(done.map(\.from)))
                undo.registerUndo(withTarget: self) { wc in
                    MainActor.assumeIsolated { wc.putBack(done, actionName: "Move") }
                }
                undo.setActionName("Move")
                gallery.hud.show("Moved \(Self.photos(done.count)) to “\(name)”", actionTitle: "Undo") { [weak self] in
                    self?.undo.undo()
                }
            } else {
                let copies = done.map(\.to)
                undo.registerUndo(withTarget: self) { wc in
                    MainActor.assumeIsolated { _ = FileOperations.trash(copies) }
                }
                undo.setActionName("Copy")
                gallery.hud.show("Copied \(Self.photos(done.count)) to “\(name)”", actionTitle: "Undo") { [weak self] in
                    self?.undo.undo()
                }
            }
        }
        reportFailures(result.failed, verb: move ? "move" : "copy")
    }

    private func reportFailures(_ failed: [URL], verb: String) {
        guard !failed.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t \(verb) \(Self.photos(failed.count))"
        let names = failed.prefix(5).map(\.lastPathComponent).joined(separator: "\n")
        alert.informativeText = names + (failed.count > 5 ? "\n…" : "")
            + "\n\nCheck that the files still exist and that you have permission to change them."
        alert.beginSheetModal(for: window)
    }

    @objc func openInDefaultApp(_ sender: Any?) {
        let urls = targetPhotos.map(\.url)
        guard let first = urls.first, let app = NSWorkspace.shared.urlForApplication(toOpen: first) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    var defaultAppName: String? {
        guard let first = targetPhotos.first?.url,
              let app = NSWorkspace.shared.urlForApplication(toOpen: first) else { return nil }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    @objc func revealInFinder(_ sender: Any?) {
        let urls = targetPhotos.map(\.url)
        guard !urls.isEmpty else { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func copy(_ sender: Any?) {
        let urls = targetPhotos.map(\.url)
        guard !urls.isEmpty else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        gallery.hud.show("Copied \(Self.photos(urls.count))")
    }

    @objc func deselectAll(_ sender: Any?) {
        gallery.deselectAll()
    }

    @objc func shareSelection(_ sender: Any?) {
        let urls = targetPhotos.map(\.url)
        guard !urls.isEmpty else { NSSound.beep(); return }
        let content = gallery.view
        let anchor = NSRect(x: content.bounds.midX, y: content.bounds.maxY - 1, width: 1, height: 1)
        NSSharingServicePicker(items: urls).show(relativeTo: anchor, of: content, preferredEdge: .minY)
    }

    // MARK: Quick Look

    @objc func quickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard !targetPhotos.isEmpty else { NSSound.beep(); return }
        panel.makeKeyAndOrderFront(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLookURLs = targetPhotos.map(\.url)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: Menus

    /// Right-click menu: the Photo menu's commands for the clicked photos.
    func photoMenu(forContext: Bool) -> NSMenu {
        let menu = NSMenu(title: "Photo")
        MenuBuilder.photoItems(context: forContext, shareURLs: targetPhotos.map(\.url)).forEach(menu.addItem)
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let hasPhotos = !gallery.photos.isEmpty
        let targets = targetPhotos.count
        let selected = gallery.selectedIndexes.count
        switch item.action {
        case #selector(showGrid(_:)):
            item.state = settings.mode == .grid ? .on : .off
            return hasPhotos || library.folder != nil
        case #selector(showFlow(_:)):
            item.state = settings.mode == .flow ? .on : .off
            return hasPhotos || library.folder != nil
        case #selector(scrollVertically(_:)):
            item.state = settings.axis == .vertical ? .on : .off
            return true
        case #selector(scrollHorizontally(_:)):
            item.state = settings.axis == .horizontal ? .on : .off
            return true
        case #selector(toggleSquareThumbnails(_:)):
            item.state = settings.squareThumbnails ? .on : .off
            return settings.mode == .grid
        case #selector(zoomIn(_:)):
            return settings.mode == .grid
        case #selector(zoomOut(_:)):
            return settings.mode == .flow || settings.columns < ViewSettings.columnRange.upperBound
        case #selector(rotateLeft(_:)):
            item.state = settings.rotation == .left ? .on : .off
            return true
        case #selector(rotateRight(_:)):
            item.state = settings.rotation == .right ? .on : .off
            return true
        case #selector(rotateNone(_:)):
            item.state = settings.rotation == .none ? .on : .off
            return true
        case #selector(toggleIncludeSubfolders(_:)):
            item.state = settings.includeSubfolders ? .on : .off
            return true
        case #selector(toggleAutoScroll(_:)):
            item.title = gallery.autoScroller.isRunning ? "Stop Auto-Scroll" : "Start Auto-Scroll"
            return hasPhotos
        case #selector(autoScrollContinuous(_:)):
            item.state = settings.autoScrollStyle == .continuous ? .on : .off
            return true
        case #selector(autoScrollStepped(_:)):
            item.state = settings.autoScrollStyle == .stepped ? .on : .off
            return true
        case #selector(setAutoScrollSpeed(_:)):
            item.state = item.tag == settings.autoScrollSpeed ? .on : .off
            return true
        case #selector(autoScrollFaster(_:)):
            return settings.autoScrollSpeed < ViewSettings.speedRange.upperBound
        case #selector(autoScrollSlower(_:)):
            return settings.autoScrollSpeed > ViewSettings.speedRange.lowerBound
        case #selector(moveToTrash(_:)):
            item.title = selected > 1 ? "Move \(Self.photos(selected)) to Trash" : "Move to Trash"
            return selected > 0
        case #selector(moveToFolder(_:)):
            item.title = selected > 1 ? "Move \(Self.photos(selected)) to Folder…" : "Move to Folder…"
            return selected > 0
        case #selector(copyToFolder(_:)):
            item.title = targets > 1 ? "Copy \(Self.photos(targets)) to Folder…" : "Copy to Folder…"
            return targets > 0
        case #selector(openInDefaultApp(_:)):
            item.title = defaultAppName.map { "Open in \($0)" } ?? "Open in Default App"
            return targets > 0
        case #selector(quickLook(_:)), #selector(revealInFinder(_:)), #selector(shareSelection(_:)):
            return targets > 0
        case #selector(copy(_:)):
            item.title = targets > 1 ? "Copy \(Self.photos(targets))" : "Copy"
            return targets > 0
        case #selector(deselectAll(_:)):
            return selected > 0
        case #selector(reloadFolder(_:)):
            return library.folder != nil
        default:
            return true
        }
    }
}

extension MainWindowController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        quickLookURLs[index] as NSURL
    }
}
