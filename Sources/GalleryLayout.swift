import AppKit

/// NSCollectionViewLayout backed by LayoutEngine.
///
/// Frames for every item are computed once per (data, settings, viewport size)
/// and cached, so scrolling only does a binary search for the visible range.
final class GalleryLayout: NSCollectionViewLayout {
    private(set) var style: LayoutStyle = .squareGrid(columns: 5)
    private(set) var vertical = true
    private(set) var spacing: CGFloat = 2
    private var aspects: [CGFloat] = []

    private var frames: [CGRect] = []
    private var contentSize: CGSize = .zero
    private var computedViewport: CGSize = .zero
    private var computedScale: CGFloat = 0
    private var dirty = true

    func configure(style: LayoutStyle, vertical: Bool, spacing: CGFloat) {
        guard style != self.style || vertical != self.vertical || spacing != self.spacing else { return }
        self.style = style
        self.vertical = vertical
        self.spacing = spacing
        dirty = true
        invalidateLayout()
    }

    func setAspects(_ aspects: [CGFloat]) {
        self.aspects = aspects
        dirty = true
        invalidateLayout()
    }

    var viewportSize: CGSize {
        collectionView?.enclosingScrollView?.contentView.bounds.size ?? .zero
    }

    /// Makes sure frames match the current data and viewport.
    func ensureComputed() {
        let viewport = viewportSize
        let scale = collectionView?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard dirty || viewport != computedViewport || scale != computedScale else { return }
        let result = LayoutEngine.layout(aspects: aspects, style: style, vertical: vertical,
                                         viewport: viewport, spacing: spacing, scale: scale)
        frames = result.frames
        contentSize = result.contentSize
        computedViewport = viewport
        computedScale = scale
        dirty = false
    }

    func frame(at index: Int) -> CGRect? {
        ensureComputed()
        return frames.indices.contains(index) ? frames[index] : nil
    }

    /// Items intersecting `rect` along the scroll axis.
    func indexRange(in rect: CGRect) -> Range<Int> {
        ensureComputed()
        return vertical
            ? LayoutEngine.indexRange(frames: frames, vertical: true, from: rect.minY, to: rect.maxY)
            : LayoutEngine.indexRange(frames: frames, vertical: false, from: rect.minX, to: rect.maxX)
    }

    /// Index of the item containing `point`, if any.
    func index(at point: CGPoint) -> Int? {
        let range = indexRange(in: CGRect(origin: point, size: CGSize(width: 1, height: 1)))
        return range.first { frames[$0].contains(point) }
    }

    var itemCount: Int { aspects.count }

    // MARK: NSCollectionViewLayout

    override func prepare() {
        super.prepare()
        ensureComputed()
    }

    override var collectionViewContentSize: NSSize {
        ensureComputed()
        return contentSize
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        indexRange(in: rect).compactMap { i in
            frames[i].intersects(rect) ? attributes(at: i) : nil
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        ensureComputed()
        return frames.indices.contains(indexPath.item) ? attributes(at: indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        viewportSize != computedViewport
    }

    private func attributes(at index: Int) -> NSCollectionViewLayoutAttributes {
        let attrs = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        attrs.frame = frames[index]
        return attrs
    }
}
