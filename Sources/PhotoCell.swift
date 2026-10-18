import AppKit

/// Colors shared by the gallery views. All adapt to light and dark mode.
enum Palette {
    /// Behind the photos: white in light mode, black in dark mode, like Photos.
    static let galleryBackground = NSColor(name: "galleryBackground") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
    }
    /// Shown where a photo is still loading.
    static let placeholder = NSColor(name: "photoPlaceholder") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.13, alpha: 1)
            : NSColor(white: 0.92, alpha: 1)
    }
}

/// Layer-only view for one photo: the image, a selection ring and checkmark,
/// or a warning symbol when the file can't be decoded.
final class PhotoCellView: NSView {
    private let imageLayer = CALayer()
    private let ringLayer = CALayer()
    private let badgeLayer = CALayer()
    private let brokenLayer = CALayer()

    var fill = true {
        didSet { imageLayer.contentsGravity = fill ? .resizeAspectFill : .resizeAspect }
    }
    var ringWidth: CGFloat = 3 {
        didSet { if ringWidth != oldValue { needsLayout = true } }
    }
    var isPhotoSelected = false {
        didSet {
            guard isPhotoSelected != oldValue else { return }
            needsDisplay = true
            setAccessibilitySelected(isPhotoSelected)
        }
    }
    private(set) var hasImage = false
    private var isBroken = false

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = true
        for sublayer in [imageLayer, ringLayer, badgeLayer, brokenLayer] {
            sublayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                "hidden": NSNull(), "borderWidth": NSNull(), "borderColor": NSNull()]
            layer?.addSublayer(sublayer)
        }
        imageLayer.contentsGravity = .resizeAspectFill
        brokenLayer.contentsGravity = .center
        badgeLayer.shadowOpacity = 0.35
        badgeLayer.shadowRadius = 1.5
        badgeLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        ringLayer.isHidden = true
        badgeLayer.isHidden = true
        brokenLayer.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ image: CGImage?, fade: Bool) {
        isBroken = false
        hasImage = image != nil
        if fade, image != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.12
            imageLayer.add(transition, forKey: "fade")
        }
        imageLayer.contents = image
        brokenLayer.isHidden = true
        needsDisplay = true
    }

    func showBroken() {
        imageLayer.contents = nil
        hasImage = false
        isBroken = true
        brokenLayer.isHidden = false
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        ringLayer.frame = bounds
        ringLayer.borderWidth = ringWidth
        let size: CGFloat = bounds.width < 90 ? 18 : 22
        badgeLayer.frame = CGRect(x: bounds.maxX - size - 6, y: bounds.maxY - size - 6, width: size, height: size)
        brokenLayer.frame = bounds
        CATransaction.commit()
    }

    override func updateLayer() {
        layer?.backgroundColor = (hasImage ? NSColor.clear : Palette.placeholder).cgColor
        ringLayer.isHidden = !isPhotoSelected
        badgeLayer.isHidden = !isPhotoSelected
        if isPhotoSelected {
            ringLayer.borderColor = NSColor.controlAccentColor.cgColor
            badgeLayer.contents = Self.symbol("checkmark.circle.fill", size: 22, weight: .semibold,
                                              colors: [.white, .controlAccentColor], scale: backingScale)
        }
        if isBroken {
            brokenLayer.contents = Self.symbol("exclamationmark.triangle", size: 24, weight: .regular,
                                               colors: [.tertiaryLabelColor], scale: backingScale)
            brokenLayer.contentsScale = backingScale
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        badgeLayer.contentsScale = backingScale
        needsDisplay = true
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Renders an SF Symbol to a bitmap in the current appearance.
    private static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, colors: [NSColor], scale: CGFloat) -> CGImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: colors))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        let hints: [NSImageRep.HintKey: Any] = [.ctm: AffineTransform(scale: scale)]
        return image.cgImage(forProposedRect: &rect, context: nil, hints: hints)
    }
}

/// Collection view item that loads its photo through ImagePipeline.
final class PhotoCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("PhotoCell")

    private(set) var url: URL?
    private var bucket = 0
    private var ticket: ImagePipeline.Ticket?

    var cellView: PhotoCellView { view as! PhotoCellView }

    override func loadView() {
        view = PhotoCellView(frame: .zero)
    }

    func configure(_ photo: Photo, bucket: Int, fill: Bool, ringWidth: CGFloat) {
        cellView.fill = fill
        cellView.ringWidth = ringWidth
        cellView.setAccessibilityLabel(photo.name)
        if url == photo.url, self.bucket == bucket { return }

        let sameURL = url == photo.url
        ticket?.cancel()
        ticket = nil
        url = photo.url
        self.bucket = bucket

        let pipeline = ImagePipeline.shared
        if let exact = pipeline.cachedImage(photo.url, bucket: bucket) {
            cellView.show(exact, fade: false)
            return
        }
        if pipeline.hasFailed(photo.url) {
            cellView.showBroken()
            return
        }
        // Show any cached size right away (sharpened when the right one decodes);
        // for a resized cell, keep the current image rather than flashing blank.
        let interim = pipeline.bestCachedImage(photo.url, upTo: bucket)
        if interim != nil || !sameURL { cellView.show(interim, fade: false) }
        let fade = interim == nil && !sameURL
        ticket = pipeline.request(photo.url, bucket: bucket, priority: .visible) { [weak self] image in
            guard let self, self.url == photo.url, self.bucket == bucket else { return }
            self.ticket = nil
            if let image {
                self.cellView.show(image, fade: fade)
            } else {
                self.cellView.showBroken()
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        ticket?.cancel()
        ticket = nil
        url = nil
        bucket = 0
        cellView.show(nil, fade: false)
        cellView.isPhotoSelected = false
    }

    override var isSelected: Bool {
        didSet { cellView.isPhotoSelected = isSelected }
    }
}
