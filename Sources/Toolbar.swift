import AppKit

extension NSToolbarItem.Identifier {
    static let openFolder = Self("openFolder")
    static let layoutMode = Self("layoutMode")
    static let squareThumbnails = Self("squareThumbnails")
    static let thumbnailSize = Self("thumbnailSize")
    static let scrollDirection = Self("scrollDirection")
    static let rotate = Self("rotate")
    static let trash = Self("trash")
    static let share = Self("share")
    static let autoScroll = Self("autoScroll")
    static let autoScrollOptions = Self("autoScrollOptions")
}

extension MainWindowController: NSToolbarDelegate, NSToolbarItemValidation, NSSharingServicePickerToolbarItemDelegate {

    func installToolbar() {
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window?.toolbarStyle = .unified
        window?.toolbar = toolbar
        syncToolbar()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.openFolder, .flexibleSpace, .layoutMode, .squareThumbnails, .thumbnailSize, .scrollDirection, .rotate,
         .space, .trash, .share, .space, .autoScroll, .autoScrollOptions]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch id {
        case .openFolder:
            item = button(id, "Open", symbol: "folder", action: #selector(openFolder(_:)), tip: "Open a folder (⌘O)")
            item.visibilityPriority = .low

        case .layoutMode:
            let group = NSToolbarItemGroup(
                itemIdentifier: id, images: [symbol("square.grid.2x2", "Grid"), symbol("rectangle.split.1x2", "Flow")],
                selectionMode: .selectOne, labels: ["Grid", "Flow"], target: self, action: #selector(layoutModeChanged(_:)))
            group.subitems[0].toolTip = "Grid: many photos side by side (⌘1)"
            group.subitems[1].toolTip = "Flow: one photo after another at full width (⌘2)"
            group.label = "Layout"
            group.visibilityPriority = .high
            item = group

        case .squareThumbnails:
            let group = NSToolbarItemGroup(
                itemIdentifier: id, images: [symbol("crop", "Square thumbnails")],
                selectionMode: .selectAny, labels: ["Square"], target: self, action: #selector(squareThumbnailsChanged(_:)))
            group.subitems[0].toolTip = "Crop grid thumbnails to squares; off shows whole photos (⌘5)"
            group.label = "Square"
            group.visibilityPriority = .low
            item = group

        case .thumbnailSize:
            let slider = NSSlider(value: 8, minValue: 1, maxValue: 12, target: self, action: #selector(thumbnailSizeChanged(_:)))
            slider.controlSize = .small
            slider.isContinuous = true
            slider.toolTip = "Thumbnail size (⌘+ and ⌘−, or pinch)"
            slider.setAccessibilityLabel("Thumbnail size")
            slider.widthAnchor.constraint(equalToConstant: 90).isActive = true
            item = NSToolbarItem(itemIdentifier: id)
            item.view = slider
            item.label = "Size"
            let menu = NSMenuItem(title: "Thumbnail Size", action: nil, keyEquivalent: "")
            menu.submenu = NSMenu(title: "Thumbnail Size")
            menu.submenu?.addItem(withTitle: "Bigger", action: #selector(zoomIn(_:)), keyEquivalent: "")
            menu.submenu?.addItem(withTitle: "Smaller", action: #selector(zoomOut(_:)), keyEquivalent: "")
            item.menuFormRepresentation = menu
            item.visibilityPriority = .low

        case .scrollDirection:
            let group = NSToolbarItemGroup(
                itemIdentifier: id, images: [symbol("arrow.up.and.down", "Vertical"), symbol("arrow.left.and.right", "Horizontal")],
                selectionMode: .selectOne, labels: ["Vertical", "Horizontal"], target: self, action: #selector(scrollDirectionChanged(_:)))
            group.subitems[0].toolTip = "Scroll vertically (⌘3)"
            group.subitems[1].toolTip = "Scroll horizontally (⌘4)"
            group.label = "Direction"
            item = group

        case .rotate:
            let menuItem = NSMenuToolbarItem(itemIdentifier: id)
            menuItem.image = symbol("rotate.left", "Rotate")
            menuItem.label = "Rotate"
            menuItem.toolTip = "Rotate the gallery to use your Mac on its side"
            let menu = NSMenu()
            menu.addItem(MenuBuilder.item("No Rotation", #selector(rotateNone(_:)), ""))
            menu.addItem(MenuBuilder.item("Rotate Left", #selector(rotateLeft(_:)), "l"))
            menu.addItem(MenuBuilder.item("Rotate Right", #selector(rotateRight(_:)), "r"))
            menuItem.menu = menu
            menuItem.visibilityPriority = .low
            item = menuItem

        case .trash:
            item = button(id, "Delete", symbol: "trash", action: #selector(moveToTrash(_:)), tip: "Move selected photos to the Trash (⌘⌫)")
            item.visibilityPriority = .high

        case .share:
            let share = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            share.delegate = self
            share.label = "Share"
            share.toolTip = "Share photos"
            share.visibilityPriority = .low
            item = share

        case .autoScroll:
            item = button(id, "Play", symbol: "play.fill", action: #selector(toggleAutoScroll(_:)), tip: "Start auto-scroll (Space)")
            item.visibilityPriority = .high

        case .autoScrollOptions:
            let menuItem = NSMenuToolbarItem(itemIdentifier: id)
            menuItem.image = symbol("speedometer", "Auto-scroll speed")
            menuItem.label = "Speed"
            menuItem.toolTip = "Auto-scroll style and speed"
            menuItem.menu = MenuBuilder.autoScrollOptionsMenu()
            menuItem.visibilityPriority = .low
            item = menuItem

        default:
            return nil
        }
        if item.paletteLabel.isEmpty { item.paletteLabel = item.label }
        toolbarItems[id] = item
        syncToolbarItem(item)
        return item
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, symbol name: String,
                        action: Selector, tip: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = symbol(name, label)
        item.label = label
        item.paletteLabel = label
        item.toolTip = tip
        item.action = action
        item.isBordered = true
        return item
    }

    private func symbol(_ name: String, _ description: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage()
    }

    // MARK: Sync

    /// Reflects current state in every toolbar control that isn't validated automatically.
    func syncToolbar() {
        toolbarItems.values.forEach(syncToolbarItem)
        window?.toolbar?.validateVisibleItems()
    }

    private func syncToolbarItem(_ item: NSToolbarItem) {
        let hasFolder = library.folder != nil
        switch item.itemIdentifier {
        case .layoutMode:
            guard let group = item as? NSToolbarItemGroup else { return }
            group.selectedIndex = settings.mode == .grid ? 0 : 1
            group.isEnabled = hasFolder
        case .squareThumbnails:
            guard let group = item as? NSToolbarItemGroup else { return }
            group.setSelected(settings.squareThumbnails, at: 0)
            group.isEnabled = hasFolder && settings.mode == .grid
        case .thumbnailSize:
            guard let slider = item.view as? NSSlider else { return }
            slider.doubleValue = Double(ViewSettings.columnRange.upperBound + 1 - settings.columns)
            slider.isEnabled = hasFolder && settings.mode == .grid
        case .scrollDirection:
            guard let group = item as? NSToolbarItemGroup else { return }
            group.selectedIndex = settings.axis == .vertical ? 0 : 1
            group.isEnabled = hasFolder
        case .autoScroll:
            let running = gallery.autoScroller.isRunning
            item.image = symbol(running ? "pause.fill" : "play.fill", running ? "Pause" : "Play")
            item.label = running ? "Pause" : "Play"
            item.toolTip = running ? "Pause auto-scroll (Space)" : "Start auto-scroll (Space)"
        default:
            break
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .trash: return hasSelection
        case .autoScroll: return !gallery.photos.isEmpty
        case .share: return !targetPhotos.isEmpty
        default: return true
        }
    }

    // MARK: Toolbar actions

    @objc func layoutModeChanged(_ sender: NSToolbarItemGroup) {
        let mode: LayoutMode = sender.selectedIndex == 0 ? .grid : .flow
        if mode != settings.mode { toggleLayout(focusing: gallery.focusIndex) }
        restoreFocus()
    }

    @objc func scrollDirectionChanged(_ sender: NSToolbarItemGroup) {
        if sender.selectedIndex == 0 { scrollVertically(sender) } else { scrollHorizontally(sender) }
        restoreFocus()
    }

    @objc func squareThumbnailsChanged(_ sender: NSToolbarItemGroup) {
        let square = sender.isSelected(at: 0)
        if square != settings.squareThumbnails { update { $0.squareThumbnails = square } }
        restoreFocus()
    }

    @objc func thumbnailSizeChanged(_ sender: NSSlider) {
        let columns = (ViewSettings.columnRange.upperBound + 1 - Int(sender.doubleValue.rounded()))
            .clamped(to: ViewSettings.columnRange)
        if columns != settings.columns { update { $0.columns = columns } }
        if NSApp.currentEvent?.type == .leftMouseUp {
            sender.doubleValue = Double(ViewSettings.columnRange.upperBound + 1 - settings.columns)
            restoreFocus()
        }
    }

    /// Toolbar controls shouldn't keep keyboard focus away from the photos.
    private func restoreFocus() {
        window?.makeFirstResponder(gallery.collectionView)
    }

    // MARK: Sharing

    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        targetPhotos.map(\.url)
    }
}
