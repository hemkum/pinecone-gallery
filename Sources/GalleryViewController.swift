import AppKit

/// What the gallery asks of its window controller.
@MainActor
protocol GalleryDelegate: AnyObject {
    func gallery(_ gallery: GalleryViewController, open url: URL)
    func galleryRequestsOpenPanel(_ gallery: GalleryViewController)
    func galleryRequestsSubfolders(_ gallery: GalleryViewController)
    func gallerySelectionDidChange(_ gallery: GalleryViewController)
    func galleryPositionDidChange(_ gallery: GalleryViewController)
    /// Double-click or Return: switch between Grid and Flow at this photo.
    func gallery(_ gallery: GalleryViewController, toggleLayoutAt index: Int)
    /// Pinch gesture: zoom in (bigger photos) or out, centered on this photo.
    func gallery(_ gallery: GalleryViewController, pinchZoomIn zoomIn: Bool, at index: Int?)
    func galleryDeleteKeyPressed(_ gallery: GalleryViewController)
    func galleryToggleAutoScroll(_ gallery: GalleryViewController)
    func galleryUserDidScroll(_ gallery: GalleryViewController)
    func galleryContextMenu(_ gallery: GalleryViewController) -> NSMenu?
}

/// Shows the photos: owns the collection view, scrolling, selection,
/// keyboard and gesture handling, prefetching, rotation and auto-scroll.
final class GalleryViewController: NSViewController {
    weak var delegate: GalleryDelegate?
    private(set) var photos: [Photo] = []
    private(set) var settings = ViewSettings()

    let scrollView = GalleryScrollView()
    let collectionView = GalleryCollectionView()
    let layout = GalleryLayout()
    let hud = HUDView()
    private let host = RotatingHostView()
    private let emptyState = EmptyStateView()
    private(set) lazy var autoScroller = AutoScroller(scrollView: scrollView)

    private var hasAppliedSettings = false
    private var prefetchTickets: [Int: ImagePipeline.Ticket] = [:]
    private(set) var visibleRange: Range<Int> = 0..<0
    private var lastOffset: CGFloat = 0
    private var scrollingForward = true
    private var anchor: Anchor?
    private var isRelayingOut = false
    private var lastViewport: CGSize = .zero
    private var wheelMonitor: Any?
    private var pinchAmount: CGFloat = 0
    private var keyboardFocus: Int?

    // MARK: View setup

    override func loadView() {
        let root = GalleryRootView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760))
        root.onDropURL = { [weak self] url in
            guard let self else { return }
            self.delegate?.gallery(self, open: url)
        }
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host, positioned: .below, relativeTo: nil)

        let content = host.content
        scrollView.frame = content.bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Palette.galleryBackground
        scrollView.autohidesScrollers = true
        scrollView.documentView = collectionView
        // The document size comes from the layout (see syncDocumentSize), not
        // from tracking the clip view, or horizontal layouts couldn't scroll.
        collectionView.autoresizingMask = []
        content.addSubview(scrollView)

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [Palette.galleryBackground]
        collectionView.register(PhotoCell.self, forItemWithIdentifier: PhotoCell.identifier)
        collectionView.inputHandler = self
        collectionView.setAccessibilityLabel("Photos")

        emptyState.frame = content.bounds
        emptyState.autoresizingMask = [.width, .height]
        emptyState.onOpenFolder = { [weak self] in
            guard let self else { return }
            self.delegate?.galleryRequestsOpenPanel(self)
        }
        emptyState.onIncludeSubfolders = { [weak self] in
            guard let self else { return }
            self.delegate?.galleryRequestsSubfolders(self)
        }
        content.addSubview(emptyState)

        hud.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hud)
        NSLayoutConstraint.activate([
            hud.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            hud.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            hud.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -40),
        ])

        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(clipFrameChanged),
                                               name: NSView.frameDidChangeNotification, object: clip)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.remapScrollWheel(event) ?? event }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusGallery()
    }

    // MARK: Content

    func setPhotos(_ newPhotos: [Photo], reset: Bool) {
        if reset {
            cancelPrefetch()
            photos = newPhotos
            keyboardFocus = nil
            layout.setAspects(newPhotos.map(\.aspect))
            collectionView.reloadData()
            syncDocumentSize()
            setOffset(0)
            refreshVisibleRange()
            return
        }
        let oldCount = photos.count
        let appendOnly = newPhotos.count > oldCount && zip(photos, newPhotos).allSatisfy { $0 == $1 }
        if appendOnly {
            photos = newPhotos
            layout.setAspects(newPhotos.map(\.aspect))
            collectionView.insertItems(at: Set((oldCount..<newPhotos.count).map { IndexPath(item: $0, section: 0) }))
            syncDocumentSize()
            refreshVisibleRange()
            return
        }
        let kept = anchor
        let selected = selectedURLs
        cancelPrefetch()
        photos = newPhotos
        layout.setAspects(newPhotos.map(\.aspect))
        reloadKeepingSelection(selected)
        restore(kept, mode: .top)
    }

    var isShowingEmptyState: Bool { !emptyState.isHidden }

    func showEmptyState(_ state: EmptyStateView.State?) {
        emptyState.isHidden = state == nil
        scrollView.isHidden = state != nil
        if let state { emptyState.set(state) } else { focusGallery() }
    }

    /// Gives the photos keyboard focus unless something else deliberately has it.
    func focusGallery() {
        guard let window = view.window, !scrollView.isHidden else { return }
        let current = window.firstResponder
        if current == nil || current === window || current === collectionView { window.makeFirstResponder(collectionView) }
    }

    // MARK: Settings

    func apply(_ new: ViewSettings) {
        let old = settings
        settings = new
        let first = !hasAppliedSettings
        hasAppliedSettings = true

        let switched = first || old.mode != new.mode || old.axis != new.axis
        let regridded = old.columns != new.columns || old.squareThumbnails != new.squareThumbnails
        if switched || regridded {
            let target: (Anchor?, RestoreMode)
            if switched {
                target = (anchorForSwitch(), new.mode == .flow ? .start : .center)
            } else {
                target = (centerAnchor(), .center)
            }
            let selected = selectedURLs
            let atStart = offset <= 0.5
            layout.configure(style: layoutStyle(for: new), vertical: new.axis == .vertical,
                             spacing: new.mode == .grid ? 2 : 0)
            scrollView.hasVerticalScroller = new.axis == .vertical
            scrollView.hasHorizontalScroller = new.axis == .horizontal
            scrollView.verticalScrollElasticity = new.axis == .vertical ? .allowed : .none
            scrollView.horizontalScrollElasticity = new.axis == .horizontal ? .allowed : .none
            cancelPrefetch()
            reloadKeepingSelection(selected)
            restore(target.0, mode: target.1, keepStart: atStart)
        }
        if first || old.rotation != new.rotation {
            host.rotation = new.rotation
            host.layoutSubtreeIfNeeded()
        }
        autoScroller.style = new.autoScrollStyle
        autoScroller.speed = new.continuousSpeed
        autoScroller.interval = new.stepInterval
        autoScroller.vertical = new.axis == .vertical
        autoScroller.nextStop = { [weak self] offset in self?.nextStop(after: offset) }
        autoScroller.settingsChanged()
    }

    private func layoutStyle(for s: ViewSettings) -> LayoutStyle {
        switch s.mode {
        case .flow: return .flow
        case .grid: return s.squareThumbnails ? .squareGrid(columns: s.columns) : .justifiedGrid(columns: s.columns)
        }
    }

    // MARK: Selection

    var selectedIndexes: [Int] {
        collectionView.selectionIndexPaths.map(\.item).filter { $0 < photos.count }.sorted()
    }

    var selectedPhotos: [Photo] { selectedIndexes.map { photos[$0] } }

    var selectedURLs: Set<URL> { Set(selectedPhotos.map(\.url)) }

    func select(urls: Set<URL>, scrollToFirst: Bool = false) {
        let wanted = Set(urls.map(\.standardizedFileURL))
        let paths = Set(photos.indices.filter { wanted.contains(photos[$0].url.standardizedFileURL) }
            .map { IndexPath(item: $0, section: 0) })
        collectionView.deselectAll(nil)
        collectionView.selectItems(at: paths, scrollPosition: [])
        if scrollToFirst, let first = paths.map(\.item).min() { scroll(to: first, mode: .center, animated: false) }
        keyboardFocus = paths.map(\.item).min()
        delegate?.gallerySelectionDidChange(self)
    }

    func deselectAll() {
        collectionView.deselectAll(nil)
        delegate?.gallerySelectionDidChange(self)
    }

    private func reloadKeepingSelection(_ urls: Set<URL>) {
        collectionView.reloadData()
        syncDocumentSize()
        let paths = Set(photos.indices.filter { urls.contains(photos[$0].url) }.map { IndexPath(item: $0, section: 0) })
        collectionView.selectItems(at: paths, scrollPosition: [])
        if let focus = keyboardFocus, focus >= photos.count { keyboardFocus = nil }
    }

    // MARK: Position

    enum RestoreMode { case top, start, center }

    private struct Anchor {
        let url: URL
        /// How far into the photo the viewport starts, 0...1.
        let fraction: CGFloat
    }

    var isVertical: Bool { settings.axis == .vertical }
    private var viewportLength: CGFloat { isVertical ? scrollView.contentView.bounds.height : scrollView.contentView.bounds.width }
    private var offset: CGFloat { isVertical ? scrollView.contentView.bounds.minY : scrollView.contentView.bounds.minX }
    private var maxOffset: CGFloat {
        let content = layout.collectionViewContentSize
        return max(0, (isVertical ? content.height : content.width) - viewportLength)
    }

    private func start(of frame: CGRect) -> CGFloat { isVertical ? frame.minY : frame.minX }
    private func length(of frame: CGRect) -> CGFloat { isVertical ? frame.height : frame.width }

    /// The photo the viewer is looking at: in Flow, the one under a reading
    /// line a third of the way into the window; in Grid, the first visible one.
    var currentIndex: Int? {
        guard !photos.isEmpty else { return nil }
        let clip = scrollView.contentView.bounds
        if settings.mode == .flow {
            let line = offset + viewportLength / 3
            let probe = isVertical ? CGRect(x: clip.midX, y: line, width: 1, height: 1)
                                   : CGRect(x: line, y: clip.midY, width: 1, height: 1)
            return layout.indexRange(in: probe).first ?? visibleRange.first
        }
        return firstFullyVisibleIndex() ?? visibleRange.first
    }

    /// Selected photo if one is in view, otherwise the current photo.
    var focusIndex: Int? {
        let visibleSelected = selectedIndexes.first { visibleRange.contains($0) }
        return visibleSelected ?? currentIndex
    }

    private func firstFullyVisibleIndex() -> Int? {
        let start = offset
        return visibleRange.first { i in
            guard let f = layout.frame(at: i) else { return false }
            return self.start(of: f) >= start - 0.5
        }
    }

    private func topAnchor() -> Anchor? {
        let clip = scrollView.contentView.bounds
        let probe = isVertical ? CGRect(x: clip.minX, y: offset, width: clip.width, height: 1)
                               : CGRect(x: offset, y: clip.minY, width: 1, height: clip.height)
        guard let i = layout.indexRange(in: probe).first, let f = layout.frame(at: i) else { return nil }
        let fraction = length(of: f) > 0 ? (offset - start(of: f)) / length(of: f) : 0
        return Anchor(url: photos[i].url, fraction: min(max(fraction, 0), 1))
    }

    private func centerAnchor() -> Anchor? {
        let clip = scrollView.contentView.bounds
        let probe = CGRect(x: clip.midX, y: clip.midY, width: 1, height: 1)
        let range = layout.indexRange(in: isVertical ? probe.insetBy(dx: -clip.width, dy: 0) : probe.insetBy(dx: 0, dy: -clip.height))
        let hit = range.first { layout.frame(at: $0)?.contains(CGPoint(x: clip.midX, y: clip.midY)) == true } ?? range.first
        guard let i = hit ?? visibleRange.first else { return nil }
        return Anchor(url: photos[i].url, fraction: 0)
    }

    private func anchorForSwitch() -> Anchor? {
        if let i = focusIndex { return Anchor(url: photos[i].url, fraction: 0) }
        return nil
    }

    /// Scrolls so the anchored photo is where it was. With `keepStart`, a view
    /// that was scrolled to the very beginning stays there as long as the
    /// anchored photo is still on the first screen.
    private func restore(_ anchor: Anchor?, mode: RestoreMode, keepStart: Bool = false) {
        guard let anchor, let i = photos.firstIndex(where: { $0.url == anchor.url }) else {
            setOffset(keepStart ? 0 : min(offset, maxOffset))
            refreshVisibleRange()
            return
        }
        if keepStart, let f = layout.frame(at: i), start(of: f) + min(length(of: f), viewportLength) <= viewportLength + 0.5 {
            setOffset(0)
            refreshVisibleRange()
            return
        }
        scroll(to: i, mode: mode, animated: false, fraction: anchor.fraction)
    }

    func scroll(to index: Int, mode: RestoreMode, animated: Bool, fraction: CGFloat = 0) {
        guard let f = layout.frame(at: index) else { return }
        var target: CGFloat
        switch mode {
        case .top: target = start(of: f) + fraction * length(of: f)
        case .start: target = start(of: f)
        case .center: target = start(of: f) + length(of: f) / 2 - viewportLength / 2
        }
        target = min(max(target, 0), maxOffset)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let clip = scrollView.contentView
            let point = isVertical ? NSPoint(x: clip.bounds.minX, y: target) : NSPoint(x: target, y: clip.bounds.minY)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(point)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                }
            })
        } else {
            setOffset(target)
        }
        refreshVisibleRange()
    }

    private func setOffset(_ value: CGFloat) {
        let clip = scrollView.contentView
        let point = isVertical ? NSPoint(x: 0, y: value) : NSPoint(x: value, y: 0)
        clip.scroll(to: point)
        scrollView.reflectScrolledClipView(clip)
    }

    /// Next photo (Flow) or the rest of an oversized one; previous with negative steps.
    func step(_ delta: Int, animated: Bool = true) {
        guard !photos.isEmpty else { return }
        let here = offset
        if delta > 0 {
            if let stop = nextStop(after: here) { scroll(toOffset: stop, animated: animated) }
        } else {
            // Previous photo: the last item starting before the current offset.
            let range = layout.indexRange(in: visibleRectExtended(by: -viewportLength * 3))
            let candidates = range.compactMap { i -> CGFloat? in
                guard let f = layout.frame(at: i) else { return nil }
                return start(of: f) < here - 0.5 ? start(of: f) : nil
            }
            var target = candidates.max() ?? 0
            // Inside a tall photo: go back one screen at a time.
            if here - target > viewportLength { target = here - viewportLength }
            scroll(toOffset: max(target, 0), animated: animated)
        }
    }

    func page(_ delta: Int) {
        scroll(toOffset: offset + CGFloat(delta) * viewportLength * 0.9, animated: true)
    }

    func scrollToEdge(end: Bool) {
        scroll(toOffset: end ? maxOffset : 0, animated: true)
    }

    private func scroll(toOffset value: CGFloat, animated: Bool) {
        let target = min(max(value, 0), maxOffset)
        let clip = scrollView.contentView
        let point = isVertical ? NSPoint(x: clip.bounds.minX, y: target) : NSPoint(x: target, y: clip.bounds.minY)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(point)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
                }
            })
        } else {
            setOffset(target)
        }
    }

    /// Where a "next" step lands from `current`: the start of the next photo in
    /// Flow (or one screen further inside a photo taller than the window), the
    /// first row not fully visible in Grid. Nil when already at the end.
    func nextStop(after current: CGFloat) -> CGFloat? {
        let limit = maxOffset
        guard current < limit - 0.5 else { return nil }
        let viewEnd = current + viewportLength
        let range = layout.indexRange(in: visibleRectExtended(by: viewportLength * 2, from: current))
        var target: CGFloat?
        if settings.mode == .flow {
            for i in range {
                guard let f = layout.frame(at: i) else { continue }
                let s = start(of: f)
                if s > current + 0.5 { target = s; break }
            }
            // The current photo continues beyond the window: show the rest first.
            if let t = target, t > viewEnd + 0.5 { target = current + viewportLength }
            if target == nil { target = current + viewportLength }
        } else {
            for i in range {
                guard let f = layout.frame(at: i) else { continue }
                if start(of: f) + length(of: f) > viewEnd + 0.5 {
                    let s = start(of: f)
                    target = s > current + 0.5 ? s : current + viewportLength
                    break
                }
            }
            if target == nil { target = limit }
        }
        return min(target!, limit)
    }

    private func visibleRectExtended(by amount: CGFloat, from start: CGFloat? = nil) -> CGRect {
        let clip = scrollView.contentView.bounds
        let s = start ?? offset
        let lo = amount < 0 ? s + amount : s
        let len = viewportLength + abs(amount)
        return isVertical ? CGRect(x: clip.minX, y: lo, width: clip.width, height: len)
                          : CGRect(x: lo, y: clip.minY, width: len, height: clip.height)
    }

    // MARK: Scroll tracking and prefetch

    @objc private func clipBoundsChanged() {
        let now = offset
        if now != lastOffset {
            scrollingForward = now > lastOffset
            lastOffset = now
        }
        refreshVisibleRange()
        // Mid-resize the layout may already reflect the new size while the
        // offset doesn't yet; an anchor taken then would point at the wrong photo.
        if !isRelayingOut, scrollView.contentView.bounds.size == lastViewport {
            anchor = topAnchor()
            centerAnchorBeforeResize = centerAnchor()
        }
        let current = currentIndex
        if current != lastCurrentIndex {
            lastCurrentIndex = current
            delegate?.galleryPositionDidChange(self)
        }
    }

    private var lastCurrentIndex: Int?

    @objc private func clipFrameChanged() {
        let size = scrollView.contentView.bounds.size
        guard size != lastViewport else { return }
        lastViewport = size
        guard !photos.isEmpty else { return }
        // Keep the same photo in view while the window resizes.
        let kept = settings.mode == .flow ? anchor : (centerAnchorBeforeResize ?? anchor)
        let atStart = offset <= 0.5
        isRelayingOut = true
        layout.invalidateLayout()
        syncDocumentSize()
        restore(kept, mode: settings.mode == .flow ? .top : .center, keepStart: atStart)
        isRelayingOut = false
        anchor = topAnchor()
        centerAnchorBeforeResize = centerAnchor()
        refreshVisibleCellsResolution()
    }

    private var centerAnchorBeforeResize: Anchor?

    private func refreshVisibleRange() {
        let range = layout.indexRange(in: scrollView.contentView.bounds)
        guard range != visibleRange else { return }
        visibleRange = range
        updatePrefetch()
    }

    /// Decodes photos just outside the window, mostly in the scroll direction,
    /// and abandons decodes that scrolled out of range.
    private func updatePrefetch() {
        guard !photos.isEmpty, !visibleRange.isEmpty else {
            cancelPrefetch()
            return
        }
        let span = visibleRange.count
        let ahead = settings.mode == .grid ? span * 2 : 4
        let behind = settings.mode == .grid ? span / 2 : 1
        let lo = max(0, visibleRange.lowerBound - (scrollingForward ? behind : ahead))
        let hi = min(photos.count, visibleRange.upperBound + (scrollingForward ? ahead : behind))
        for (i, ticket) in prefetchTickets where i < lo || i >= hi || visibleRange.contains(i) {
            ticket.cancel()
            prefetchTickets[i] = nil
        }
        let order: [Int] = scrollingForward
            ? Array(visibleRange.upperBound..<hi) + Array((lo..<visibleRange.lowerBound).reversed())
            : Array((lo..<visibleRange.lowerBound).reversed()) + Array(visibleRange.upperBound..<hi)
        for (rank, i) in order.enumerated() where prefetchTickets[i] == nil {
            let photo = photos[i]
            let priority: ImagePipeline.Priority = rank < span ? .nearby : .background
            if let ticket = ImagePipeline.shared.request(photo.url, bucket: bucket(for: i), priority: priority) {
                prefetchTickets[i] = ticket
            }
        }
    }

    private func cancelPrefetch() {
        prefetchTickets.values.forEach { $0.cancel() }
        prefetchTickets.removeAll()
    }

    /// Pixel size to decode photo `index` at, for its current frame on screen.
    func bucket(for index: Int) -> Int {
        let photo = photos[index]
        guard let frame = layout.frame(at: index), frame.width > 0, frame.height > 0 else { return 256 }
        let w = max(photo.pixelSize.width, 1), h = max(photo.pixelSize.height, 1)
        let fill = settings.mode == .grid && settings.squareThumbnails
        let scale = fill ? max(frame.width / w, frame.height / h) : min(frame.width / w, frame.height / h)
        let backing = view.window?.backingScaleFactor ?? 2
        return ImagePipeline.bucket(neededLongest: scale * max(w, h) * backing, nativeLongest: max(w, h))
    }

    private func syncDocumentSize() {
        layout.ensureComputed()
        let content = layout.collectionViewContentSize
        let clip = scrollView.contentView.bounds.size
        let size = NSSize(width: max(content.width, isVertical ? clip.width : 0),
                          height: max(content.height, isVertical ? 0 : clip.height))
        if collectionView.frame.size != size { collectionView.setFrameSize(size) }
    }

    /// After a resize, visible photos may need sharper (or can use smaller) decodes.
    private func refreshVisibleCellsResolution() {
        for path in collectionView.indexPathsForVisibleItems() {
            guard let cell = collectionView.item(at: path) as? PhotoCell, path.item < photos.count else { continue }
            configure(cell, at: path.item)
        }
    }

    private func configure(_ cell: PhotoCell, at index: Int) {
        cell.configure(photos[index], bucket: bucket(for: index),
                       fill: settings.mode == .grid && settings.squareThumbnails,
                       ringWidth: settings.mode == .flow ? 4 : 3)
    }

    // MARK: Scroll wheel remapping

    /// Rotated gallery: trackpad swipes arrive in screen directions, so turn them
    /// into the rotated scroll view's directions. Horizontal layouts: let a plain
    /// vertical wheel or swipe scroll sideways. Everything else passes through
    /// untouched, keeping AppKit's responsive-scrolling fast path.
    private func remapScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard let window = view.window, event.window === window, !scrollView.isHidden else { return event }
        let point = view.convert(event.locationInWindow, from: nil)
        guard view.bounds.contains(point) else { return event }
        return routeScrollWheel(event)
    }

    /// Pauses auto-scroll on user scrolling and remaps deltas when needed.
    /// Returns the event untouched when AppKit should handle it normally, or
    /// nil after sending a remapped copy to the scroll view.
    func routeScrollWheel(_ event: NSEvent) -> NSEvent? {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            delegate?.galleryUserDidScroll(self)
        }

        var matrix = (a: CGFloat(1), b: CGFloat(0), c: CGFloat(0), d: CGFloat(1)) // new = [a b; c d] * (dx, dy)
        var changed = false
        if settings.rotation != .none, event.hasPreciseScrollingDeltas {
            matrix = screenToScrollViewMatrix()
            changed = true
        }
        if settings.axis == .horizontal {
            let dx = matrix.a * event.scrollingDeltaX + matrix.b * event.scrollingDeltaY
            let dy = matrix.c * event.scrollingDeltaX + matrix.d * event.scrollingDeltaY
            if abs(dy) > abs(dx) {
                // Fold the vertical component onto the horizontal axis.
                matrix = (a: matrix.a + matrix.c, b: matrix.b + matrix.d, c: 0, d: 0)
                changed = true
            }
        }
        guard changed, let remapped = Self.transform(event, matrix) else { return event }
        scrollView.scrollWheel(with: remapped)
        return nil
    }

    /// Maps a screen-space scroll delta to the scroll view's own axes, derived
    /// from the actual view geometry so any rotation works.
    private func screenToScrollViewMatrix() -> (a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat) {
        // Basis vectors of the scroll view (unflipped) in window coordinates.
        let o = scrollView.convert(NSPoint.zero, to: nil)
        let ex = scrollView.convert(NSPoint(x: 1, y: 0), to: nil)
        let ey = scrollView.convert(NSPoint(x: 0, y: 1), to: nil)
        let (p, q) = (ex.x - o.x, ex.y - o.y)
        let (r, s) = (ey.x - o.x, ey.y - o.y)
        let det = p * s - r * q
        guard abs(det) > 1e-6 else { return (1, 0, 0, 1) }
        // Scroll deltas use y-down; window coordinates use y-up.
        // window = (dx, -dy); local = inverse([p r; q s]) * window; delta = (lx, -ly).
        let inv = (a: s / det, b: -r / det, c: -q / det, d: p / det)
        return (a: inv.a, b: -inv.b, c: -inv.c, d: inv.d)
    }

    private static func transform(_ event: NSEvent, _ m: (a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat)) -> NSEvent? {
        guard let cg = event.cgEvent?.copy() else { return nil }
        func apply(_ horizontal: CGEventField, _ vertical: CGEventField, integer: Bool) {
            let x = integer ? Double(cg.getIntegerValueField(horizontal)) : cg.getDoubleValueField(horizontal)
            let y = integer ? Double(cg.getIntegerValueField(vertical)) : cg.getDoubleValueField(vertical)
            let nx = Double(m.a) * x + Double(m.b) * y
            let ny = Double(m.c) * x + Double(m.d) * y
            if integer {
                cg.setIntegerValueField(horizontal, value: Int64(nx.rounded()))
                cg.setIntegerValueField(vertical, value: Int64(ny.rounded()))
            } else {
                cg.setDoubleValueField(horizontal, value: nx)
                cg.setDoubleValueField(vertical, value: ny)
            }
        }
        apply(.scrollWheelEventDeltaAxis2, .scrollWheelEventDeltaAxis1, integer: true)
        apply(.scrollWheelEventPointDeltaAxis2, .scrollWheelEventPointDeltaAxis1, integer: true)
        apply(.scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis1, integer: false)
        return NSEvent(cgEvent: cg)
    }

    // MARK: Keyboard selection in Grid

    private func moveSelection(_ direction: Direction, extend: Bool) {
        guard !photos.isEmpty else { return }
        let from = keyboardFocus.flatMap { $0 < photos.count ? $0 : nil } ?? selectedIndexes.last
        guard let from else {
            if let first = currentIndex { select(index: first, extend: false) }
            return
        }
        guard let target = neighbor(of: from, direction) else { return }
        select(index: target, extend: extend)
    }

    private enum Direction { case up, down, left, right }

    /// The photo next to `index` on screen, using the actual layout geometry.
    private func neighbor(of index: Int, _ direction: Direction) -> Int? {
        guard let f = layout.frame(at: index) else { return nil }
        // Along the reading order within a row (or column, when horizontal).
        let sequential: (Direction, Direction) = isVertical ? (.left, .right) : (.up, .down)
        if direction == sequential.0 { return index > 0 ? index - 1 : nil }
        if direction == sequential.1 { return index + 1 < photos.count ? index + 1 : nil }
        // Across rows: nearest photo in the previous / next row.
        let forward = isVertical ? direction == .down : direction == .right
        let lineStart = start(of: f), lineEnd = lineStart + length(of: f)
        let center = isVertical ? f.midX : f.midY
        let window = forward
            ? (isVertical ? CGRect(x: 0, y: lineEnd + 0.5, width: 1e6, height: viewportLength * 2)
                          : CGRect(x: lineEnd + 0.5, y: 0, width: viewportLength * 2, height: 1e6))
            : (isVertical ? CGRect(x: 0, y: max(lineStart - viewportLength * 2, 0), width: 1e6, height: max(lineStart - 0.5 - max(lineStart - viewportLength * 2, 0), 0))
                          : CGRect(x: max(lineStart - viewportLength * 2, 0), y: 0, width: max(lineStart - 0.5 - max(lineStart - viewportLength * 2, 0), 0), height: 1e6))
        let range = layout.indexRange(in: window)
        // The adjacent row is the nearest group of photos sharing a start.
        let rowStarts = range.compactMap { layout.frame(at: $0).map(start(of:)) }
        guard let rowStart = forward ? rowStarts.min() : rowStarts.max() else { return nil }
        let row = range.filter { layout.frame(at: $0).map(start(of:)) == rowStart }
        return row.min { a, b in
            let ca = isVertical ? layout.frame(at: a)!.midX : layout.frame(at: a)!.midY
            let cb = isVertical ? layout.frame(at: b)!.midX : layout.frame(at: b)!.midY
            return abs(ca - center) < abs(cb - center)
        }
    }

    private func select(index: Int, extend: Bool) {
        let path = IndexPath(item: index, section: 0)
        if extend, let anchorIndex = keyboardAnchor ?? keyboardFocus {
            let range = min(anchorIndex, index)...max(anchorIndex, index)
            collectionView.deselectAll(nil)
            collectionView.selectItems(at: Set(range.map { IndexPath(item: $0, section: 0) }), scrollPosition: [])
            keyboardAnchor = anchorIndex
        } else {
            collectionView.deselectAll(nil)
            collectionView.selectItems(at: [path], scrollPosition: [])
            keyboardAnchor = index
        }
        keyboardFocus = index
        revealIfNeeded(index)
        delegate?.gallerySelectionDidChange(self)
    }

    private var keyboardAnchor: Int?

    private func revealIfNeeded(_ index: Int) {
        guard let f = layout.frame(at: index) else { return }
        let s = start(of: f), e = s + length(of: f)
        if s < offset { scroll(toOffset: s, animated: false) }
        else if e > offset + viewportLength { scroll(toOffset: e - viewportLength, animated: false) }
        refreshVisibleRange()
    }
}

// MARK: - Collection view data source and delegate

extension GalleryViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        photos.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: PhotoCell.identifier, for: indexPath)
        if let cell = item as? PhotoCell, indexPath.item < photos.count {
            configure(cell, at: indexPath.item)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if let first = indexPaths.map(\.item).min() {
            keyboardFocus = first
            keyboardAnchor = first
        }
        delegate?.gallerySelectionDidChange(self)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        delegate?.gallerySelectionDidChange(self)
    }
}

// MARK: - Input

extension GalleryViewController: GalleryInputHandler {
    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = Int(scalar.value)
        switch key {
        case NSDeleteCharacter, NSBackspaceCharacter, NSDeleteFunctionKey:
            guard mods.isEmpty || mods == .command else { return false }
            delegate?.galleryDeleteKeyPressed(self)
            return true
        case 0x20: // Space
            guard mods.isEmpty else { return false }
            delegate?.galleryToggleAutoScroll(self)
            return true
        case NSCarriageReturnCharacter, NSEnterCharacter:
            guard mods.isEmpty, let i = focusIndex else { return false }
            delegate?.gallery(self, toggleLayoutAt: i)
            return true
        case NSPageDownFunctionKey:
            page(1); return true
        case NSPageUpFunctionKey:
            page(-1); return true
        case NSHomeFunctionKey:
            scrollToEdge(end: false); return true
        case NSEndFunctionKey:
            scrollToEdge(end: true); return true
        case NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey:
            let direction: Direction = [NSUpArrowFunctionKey: .up, NSDownArrowFunctionKey: .down,
                                        NSLeftArrowFunctionKey: .left][key] ?? .right
            if mods.contains(.command) {
                scrollToEdge(end: direction == .down || direction == .right)
                return true
            }
            if settings.mode == .flow {
                step(direction == .down || direction == .right ? 1 : -1)
            } else {
                moveSelection(direction, extend: mods.contains(.shift))
            }
            return true
        default:
            return false
        }
    }

    func handleDoubleClick(at index: Int) {
        delegate?.gallery(self, toggleLayoutAt: index)
    }

    func handleMagnify(_ event: NSEvent) {
        if event.phase == .began { pinchAmount = 0 }
        pinchAmount += event.magnification
        guard abs(pinchAmount) > 0.22 else { return }
        let zoomIn = pinchAmount > 0
        pinchAmount = 0
        let point = collectionView.convert(event.locationInWindow, from: nil)
        delegate?.gallery(self, pinchZoomIn: zoomIn, at: layout.index(at: point) ?? focusIndex)
    }

    func contextMenu(for event: NSEvent) -> NSMenu? {
        let point = collectionView.convert(event.locationInWindow, from: nil)
        if let index = layout.index(at: point), !selectedIndexes.contains(index) {
            select(index: index, extend: false)
        }
        return delegate?.galleryContextMenu(self)
    }

    func selectionChangedByUser() {
        delegate?.gallerySelectionDidChange(self)
    }
}
