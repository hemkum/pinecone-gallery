import AppKit
import QuartzCore

/// Hands-free scrolling for slideshows: glides continuously, or steps from
/// stop to stop at an interval. Loops back to the start after the last photo.
@MainActor
final class AutoScroller {
    private weak var scrollView: NSScrollView?
    private(set) var isRunning = false

    var style: AutoScrollStyle = .continuous
    /// Points per second, continuous style.
    var speed: Double = 130
    /// Seconds between steps, stepped style.
    var interval: Double = 4
    var vertical = true
    /// Where the next step should land, given the current offset; nil at the end.
    var nextStop: ((CGFloat) -> CGFloat?)?

    private var displayLink: AnyObject?
    private var frameTimer: Timer?
    private var stepTimer: Timer?
    private var lastTimestamp: CFTimeInterval = 0
    private var position: CGFloat = 0
    private var holdUntil: CFTimeInterval = 0
    private var isLooping = false
    private var activity: NSObjectProtocol?

    init(scrollView: NSScrollView) {
        self.scrollView = scrollView
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Auto-scrolling photos")
        NSCursor.setHiddenUntilMouseMoves(true)
        restartDriver()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        stopDriver()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Call after changing style, speed, interval or axis.
    func settingsChanged() {
        if isRunning { restartDriver() }
    }

    // MARK: Drivers

    private func restartDriver() {
        stopDriver()
        position = currentOffset
        lastTimestamp = 0
        holdUntil = 0
        switch style {
        case .continuous:
            if #available(macOS 14.0, *), let scrollView {
                let link = scrollView.displayLink(target: self, selector: #selector(displayTick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            } else {
                let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.advance(now: CACurrentMediaTime()) }
                }
                RunLoop.main.add(timer, forMode: .common)
                frameTimer = timer
            }
        case .stepped:
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.step() }
            }
            RunLoop.main.add(timer, forMode: .common)
            stepTimer = timer
        }
    }

    private func stopDriver() {
        if #available(macOS 14.0, *), let link = displayLink as? CADisplayLink { link.invalidate() }
        displayLink = nil
        frameTimer?.invalidate()
        frameTimer = nil
        stepTimer?.invalidate()
        stepTimer = nil
    }

    @available(macOS 14.0, *)
    @objc private func displayTick(_ link: CADisplayLink) {
        advance(now: link.timestamp)
    }

    private func advance(now: CFTimeInterval) {
        guard !isLooping, scrollView != nil else { return }
        let dt = lastTimestamp == 0 ? 1.0 / 60.0 : min(now - lastTimestamp, 0.1)
        lastTimestamp = now
        if now < holdUntil { return }
        // Follow external changes (window resize, layout switch) instead of fighting them.
        if abs(currentOffset - snapped(position)) > 1.5 { position = currentOffset }
        if position >= maxOffset - 0.5 {
            if holdUntil == 0 {
                holdUntil = now + 1.5
            } else {
                holdUntil = 0
                loopToStart()
            }
            return
        }
        position = min(position + CGFloat(speed * dt), maxOffset)
        setOffset(snapped(position))
    }

    private func step() {
        guard !isLooping else { return }
        let current = currentOffset
        guard let target = nextStop?(current), target > current + 0.5 else {
            loopToStart()
            return
        }
        animate(to: target)
    }

    // MARK: Scrolling

    private var clip: NSClipView? { scrollView?.contentView }

    private var currentOffset: CGFloat {
        guard let clip else { return 0 }
        return vertical ? clip.bounds.minY : clip.bounds.minX
    }

    private var maxOffset: CGFloat {
        guard let clip, let doc = scrollView?.documentView else { return 0 }
        return vertical
            ? max(0, doc.frame.height - clip.bounds.height)
            : max(0, doc.frame.width - clip.bounds.width)
    }

    private func snapped(_ value: CGFloat) -> CGFloat {
        let scale = scrollView?.window?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }

    private func point(for offset: CGFloat) -> NSPoint {
        guard let clip else { return .zero }
        return vertical ? NSPoint(x: clip.bounds.minX, y: offset) : NSPoint(x: offset, y: clip.bounds.minY)
    }

    private func setOffset(_ offset: CGFloat) {
        guard let clip, let scrollView else { return }
        clip.scroll(to: point(for: offset))
        scrollView.reflectScrolledClipView(clip)
    }

    private func animate(to offset: CGFloat) {
        guard let clip, let scrollView else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setOffset(offset)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.55
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            clip.animator().setBoundsOrigin(point(for: offset))
        }, completionHandler: {
            MainActor.assumeIsolated { scrollView.reflectScrolledClipView(clip) }
        })
    }

    private func loopToStart() {
        guard let scrollView else { return }
        isLooping = true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduceMotion ? 0 : 0.35
            scrollView.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.setOffset(0)
                self.position = 0
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = reduceMotion ? 0 : 0.35
                    scrollView.animator().alphaValue = 1
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        self.isLooping = false
                        self.lastTimestamp = 0
                    }
                })
            }
        })
    }
}
