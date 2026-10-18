import AppKit

/// Keyboard, mouse and gesture input the gallery controller handles.
@MainActor
protocol GalleryInputHandler: AnyObject {
    func handleKeyDown(_ event: NSEvent) -> Bool
    func handleDoubleClick(at index: Int)
    func handleMagnify(_ event: NSEvent)
    func contextMenu(for event: NSEvent) -> NSMenu?
    func selectionChangedByUser()
}

final class GalleryCollectionView: NSCollectionView {
    weak var inputHandler: GalleryInputHandler?

    /// NSCollectionView sizes itself as if every custom layout scrolled
    /// vertically, pinning its width to the window. Size to the layout instead,
    /// so horizontal layouts can scroll.
    override func setFrameSize(_ newSize: NSSize) {
        guard let layout = collectionViewLayout as? GalleryLayout,
              let clip = enclosingScrollView?.contentView.bounds.size else {
            super.setFrameSize(newSize)
            return
        }
        let content = layout.collectionViewContentSize
        super.setFrameSize(NSSize(width: max(content.width, clip.width), height: max(content.height, clip.height)))
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if inputHandler?.handleKeyDown(event) != true { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let layout = collectionViewLayout as? GalleryLayout {
            let point = convert(event.locationInWindow, from: nil)
            if let index = layout.index(at: point) {
                inputHandler?.handleDoubleClick(at: index)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func magnify(with event: NSEvent) {
        inputHandler?.handleMagnify(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        inputHandler?.contextMenu(for: event)
    }

    override func selectAll(_ sender: Any?) {
        super.selectAll(sender)
        inputHandler?.selectionChangedByUser()
    }

    override func deselectAll(_ sender: Any?) {
        super.deselectAll(sender)
        inputHandler?.selectionChangedByUser()
    }

    override func cancelOperation(_ sender: Any?) {
        deselectAll(sender)
        inputHandler?.selectionChangedByUser()
    }
}

/// NSScrollView that never overrides scrollWheel(with:): doing so would turn off
/// AppKit's responsive scrolling, which keeps trackpad scrolling smooth.
/// Wheel remapping for rotated and horizontal layouts happens in an event
/// monitor in GalleryViewController instead.
final class GalleryScrollView: NSScrollView {}

/// Holds the gallery's content and turns it a quarter turn when the laptop is
/// on its side. Uses NSView frame rotation, so clicks, selection, drag and
/// drop and scrolling all keep working in the rotated coordinate space.
final class RotatingHostView: NSView {
    let content = NSView()

    var rotation: Rotation = .none {
        didSet { if rotation != oldValue { needsLayout = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        content.wantsLayer = true
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let b = bounds
        content.frameRotation = 0
        switch rotation {
        case .none:
            content.frame = b
        case .left:
            content.setFrameSize(NSSize(width: b.height, height: b.width))
            content.setFrameOrigin(NSPoint(x: b.width, y: 0))
            content.frameRotation = 90
        case .right:
            content.setFrameSize(NSSize(width: b.height, height: b.width))
            content.setFrameOrigin(NSPoint(x: 0, y: b.height))
            content.frameRotation = -90
        }
    }
}

/// Root view of the window: accepts folders and images dropped from Finder.
final class GalleryRootView: NSView {
    var onDropURL: ((URL) -> Void)?
    private let highlight = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        highlight.wantsLayer = true
        highlight.layer?.cornerRadius = 10
        highlight.layer?.borderWidth = 3
        highlight.isHidden = true
        addSubview(highlight)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        highlight.frame = bounds.insetBy(dx: 8, dy: 8)
    }

    override func updateLayer() {
        highlight.layer?.borderColor = NSColor.controlAccentColor.cgColor
        highlight.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    private func droppedURL(_ info: NSDraggingInfo) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.first
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard droppedURL(sender) != nil, sender.draggingSource == nil else { return [] }
        highlight.isHidden = false
        addSubview(highlight, positioned: .above, relativeTo: nil)
        needsDisplay = true
        return .generic
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlight.isHidden = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight.isHidden = true
        guard let url = droppedURL(sender) else { return false }
        onDropURL?(url)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        highlight.isHidden = true
    }
}
