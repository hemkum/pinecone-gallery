#if HARNESS
import AppKit
import QuartzCore

// End-to-end test driver, compiled only into `make harness` builds.
//
// Reads a scenario script (PINECONE_SCRIPT), runs each line against the live
// app, and writes a log plus window screenshots to PINECONE_OUT. Input goes
// through the real event path (NSApp.postEvent), so menus, key equivalents,
// the responder chain and the scroll-wheel monitor are all exercised.
// $DATA and $WORK in scripts expand to the matching environment variables.
//
// Commands (one per line, # comments):
//   size W H | open PATH | wait SECONDS | waitload [TIMEOUT] | shot NAME
//   key [cmd+][shift+][opt+][ctrl+]KEY   (KEY: a letter, digit, space, return,
//       esc, delete, up, down, left, right, pageup, pagedown, home, end, = - [ ])
//   clickitem INDEX [COUNT] [cmd|shift]  | marquee FROM TO
//   wheel DX DY [precise|line] [REPEAT]  | scrollto INDEX | action SELECTOR:
//   select INDEX... | contextmenu INDEX | appearance dark|light | perf NAME SECONDS SPEED
//   expect KEY OP VALUE | expect exists true|false PATH | state | note TEXT
//   Demo recording: record start NAME | record stop | caption [TEXT] |
//       glide SECONDS SPEED | copydir SRC -> DST

@MainActor
enum Harness {
    static weak var controller: MainWindowController?
    static var out = URL(fileURLWithPath: NSTemporaryDirectory())
    static var lines: [String] = []
    static var passed = 0
    static var failed = 0
    static var eventNumber = 100

    static func start(_ wc: MainWindowController) {
        let env = ProcessInfo.processInfo.environment
        guard let script = env["PINECONE_SCRIPT"] else { return }
        controller = wc
        out = URL(fileURLWithPath: env["PINECONE_OUT"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var text = (try? String(contentsOfFile: script)) ?? ""
        for name in ["DATA", "WORK"] { text = text.replacingOccurrences(of: "$\(name)", with: env[name] ?? "") }
        Task { @MainActor in
            await pause(1.0)
            emit("START active=\(NSApp.isActive) key=\(wc.window?.isKeyWindow ?? false) main=\(wc.window?.isMainWindow ?? false)")
            for raw in text.components(separatedBy: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                await run(line)
            }
            emit("SUMMARY passed=\(passed) failed=\(failed)")
            try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    static func emit(_ line: String) {
        lines.append(line)
        print(line)
        fflush(stdout)
    }

    static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static var wc: MainWindowController { controller! }
    static var gallery: GalleryViewController { wc.gallery }
    static var window: NSWindow { wc.window! }

    // MARK: Command dispatch

    static func run(_ line: String) async {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let cmd = parts[0]
        let args = Array(parts.dropFirst())
        let rest = args.joined(separator: " ")
        switch cmd {
        case "size":
            window.setContentSize(NSSize(width: Double(args[0])!, height: Double(args[1])!))
            window.center()
            await pause(0.3)
        case "open":
            wc.open(URL(fileURLWithPath: rest))
            await pause(0.2)
        case "wait":
            await pause(Double(args[0]) ?? 1)
        case "waitload":
            await waitLoad(timeout: Double(args.first ?? "") ?? 10)
        case "shot":
            shot(args[0])
        case "key":
            await key(args[0])
        case "clickitem":
            // INDEX, or vN for the Nth visible photo.
            let index = args[0].hasPrefix("v") ? gallery.visibleRange.lowerBound + Int(args[0].dropFirst())! : Int(args[0])!
            await click(item: index, count: Int(args.count > 1 ? args[1] : "1") ?? 1,
                        modifiers: args.count > 2 ? flags(args[2]) : [])
        case "marquee":
            await marquee(from: Int(args[0])!, to: Int(args[1])!)
        case "wheel":
            await wheel(dx: Double(args[0])!, dy: Double(args[1])!, precise: (args.count > 2 ? args[2] : "precise") == "precise",
                        repeats: Int(args.count > 3 ? args[3] : "1") ?? 1)
        case "scrollto":
            gallery.scroll(to: Int(args[0])!, mode: .start, animated: false)
            await pause(0.2)
        case "action":
            if !perform(Selector(args[0]), from: nil) { emit("WARN action \(args[0]) not handled") }
            await pause(0.3)
        case "contextmenu":
            contextMenu(Int(args[0])!)
        case "appearance":
            NSApp.appearance = NSAppearance(named: args[0] == "dark" ? .darkAqua : .aqua)
            await pause(0.3)
        case "perf":
            await perf(name: args[0], seconds: Double(args[1])!, speed: Double(args[2])!)
        case "expect":
            expect(args[0], args[1], args.dropFirst(2).joined(separator: " "))
        case "select":
            gallery.select(urls: Set(args.compactMap { Int($0) }.map { gallery.photos[$0].url }))
            await pause(0.2)
        case "transfer":
            // transfer move|copy DESTINATION — the folder-picker commands without the panel.
            wc.transfer(gallery.selectedPhotos.map(\.url), to: URL(fileURLWithPath: args.dropFirst().joined(separator: " ")), move: args[0] == "move")
            await pause(0.5)
        case "rmpath":
            try? FileManager.default.removeItem(atPath: rest)
            await pause(1.2)
        case "copyfile":
            let paths = rest.components(separatedBy: " -> ")
            try? FileManager.default.copyItem(atPath: paths[0], toPath: paths[1])
            await pause(1.2)
        case "mkdir":
            try? FileManager.default.createDirectory(atPath: rest, withIntermediateDirectories: true)
        case "fullscreen":
            window.toggleFullScreen(nil)
            await pause(1.5)
        case "copydir":
            let paths = rest.components(separatedBy: " -> ")
            try? FileManager.default.removeItem(atPath: paths[1])
            try? FileManager.default.copyItem(atPath: paths[0], toPath: paths[1])
        case "record":
            if args[0] == "start" { Recorder.start(name: args[1]) } else { Recorder.stop() }
        case "caption":
            DemoOverlay.shared.caption(rest.isEmpty ? nil : rest)
            await pause(0.15)
        case "glide":
            let scroller = gallery.autoScroller
            scroller.style = .continuous
            scroller.speed = Double(args[1])!
            scroller.start()
            await pause(Double(args[0])!)
            scroller.stop()
            gallery.apply(wc.settings)
        case "responder":
            emit("RESPONDER \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") key=\(window.isKeyWindow) active=\(NSApp.isActive)")
        case "state":
            emit("STATE " + state().sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        case "note":
            emit("NOTE \(rest)")
        default:
            emit("WARN unknown command \(cmd)")
        }
    }

    // MARK: State and assertions

    static func state() -> [String: String] {
        let g = gallery
        let s = wc.settings
        let clip = g.scrollView.contentView.bounds
        var visibleBlank = 0, visibleBroken = 0, visible = 0
        for item in g.collectionView.visibleItems() {
            guard let cell = item as? PhotoCell else { continue }
            visible += 1
            if !cell.cellView.hasImage { visibleBlank += 1 }
            if let url = cell.url, ImagePipeline.shared.hasFailed(url) { visibleBroken += 1 }
        }
        return [
            "count": "\(g.photos.count)",
            "selected": "\(g.selectedIndexes.count)",
            "mode": s.mode.rawValue,
            "axis": s.axis.rawValue,
            "columns": "\(s.columns)",
            "square": "\(s.squareThumbnails)",
            "rotation": s.rotation.rawValue,
            "speed": "\(s.autoScrollSpeed)",
            "style": s.autoScrollStyle.rawValue,
            "autoscroll": "\(g.autoScroller.isRunning)",
            "current": "\(g.currentIndex ?? -1)",
            "currentName": g.currentIndex.map { g.photos[$0].name } ?? "-",
            "selectedNames": g.selectedPhotos.map(\.name).joined(separator: ","),
            "offsetY": "\(Int(clip.minY))",
            "offsetX": "\(Int(clip.minX))",
            "title": window.title,
            "subtitle": window.subtitle,
            "gallery": g.isShowingEmptyState ? "empty" : "shown",
            "hud": g.hud.isHidden ? "-" : g.hud.text,
            "visible": "\(visible)",
            "blank": "\(visibleBlank)",
            "broken": "\(visibleBroken)",
            "scanning": "\(wc.library.isScanning)",
            "undo": wc.undo.canUndo ? wc.undo.undoActionName : "-",
            "redo": wc.undo.canRedo ? wc.undo.redoActionName : "-",
        ]
    }

    static func expect(_ key: String, _ op: String, _ value: String) {
        let actual: String
        if key == "exists" {
            // expect exists true|false PATH (the path may contain spaces)
            let path = value
            actual = "\(FileManager.default.fileExists(atPath: path))"
            check("exists \(op) \((path as NSString).lastPathComponent)", actual == op, actual)
            return
        }
        actual = state()[key] ?? "<missing>"
        var ok = false
        switch op {
        case "==": ok = actual == value
        case "!=": ok = actual != value
        case "contains": ok = actual.contains(value)
        case "!contains": ok = !actual.contains(value)
        case ">", "<", ">=", "<=":
            if let a = Double(actual), let b = Double(value) {
                ok = op == ">" ? a > b : op == "<" ? a < b : op == ">=" ? a >= b : a <= b
            }
        default: break
        }
        check("\(key) \(op) \(value)", ok, actual)
    }

    static func check(_ what: String, _ ok: Bool, _ actual: String) {
        if ok {
            passed += 1
            emit("PASS \(what)")
        } else {
            failed += 1
            emit("FAIL \(what) (actual: \(actual))")
        }
    }

    static func waitLoad(timeout: Double) async {
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < timeout {
            await pause(0.05)
            let s = state()
            if s["scanning"] == "false", s["blank"].flatMap(Int.init).map({ $0 <= Int(s["broken"] ?? "0")! }) == true {
                emit(String(format: "LOAD %.2fs visible=%@", CACurrentMediaTime() - start, s["visible"]!))
                return
            }
        }
        emit("WARN waitload timed out (\(state()["blank"]!) blank)")
    }

    // MARK: Screenshots

    static func shot(_ name: String) {
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                  [.boundsIgnoreFraming, .bestResolution]) else {
            emit("WARN shot \(name) failed")
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name).png"))
        emit("SHOT \(name)")
    }

    // MARK: Synthetic input

    static func flags(_ spec: String) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        for part in spec.split(separator: "+") {
            switch part {
            case "cmd": f.insert(.command)
            case "shift": f.insert(.shift)
            case "opt": f.insert(.option)
            case "ctrl": f.insert(.control)
            default: break
            }
        }
        return f
    }

    static func key(_ spec: String) async {
        let parts = spec.split(separator: "+").map(String.init)
        let name = parts.last!
        var mods = flags(spec)
        let named: [String: (String, UInt16)] = [
            "space": (" ", 49), "return": ("\r", 36), "esc": ("\u{1b}", 53), "delete": ("\u{7f}", 51),
            "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126), "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125),
            "left": (String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123), "right": (String(UnicodeScalar(NSRightArrowFunctionKey)!), 124),
            "pageup": (String(UnicodeScalar(NSPageUpFunctionKey)!), 116), "pagedown": (String(UnicodeScalar(NSPageDownFunctionKey)!), 121),
            "home": (String(UnicodeScalar(NSHomeFunctionKey)!), 115), "end": (String(UnicodeScalar(NSEndFunctionKey)!), 119),
        ]
        let codes: [String: UInt16] = [
            "a": 0, "c": 8, "l": 37, "o": 31, "r": 15, "t": 17, "y": 16, "z": 6, "1": 18, "2": 19, "3": 20,
            "4": 21, "5": 23, "=": 24, "-": 27, "[": 33, "]": 30,
        ]
        let (chars, code) = named[name] ?? (name, codes[name] ?? 0)
        if ["up", "down", "left", "right", "pageup", "pagedown", "home", "end"].contains(name) {
            mods.insert(.function)
            if ["up", "down", "left", "right"].contains(name) { mods.insert(.numericPad) }
        }
        if Recorder.isRecording { DemoOverlay.shared.showKeys(spec) }
        let typed = mods.contains(.shift) && chars.count == 1 ? chars.uppercased() : chars
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: typed, charactersIgnoringModifiers: typed,
                                     isARepeat: false, keyCode: code)!
        // Deliver without relying on the window being key (the Mac may be in
        // use while tests run): menu shortcuts first, as AppKit does, then the
        // first responder.
        if let item = menuItem(matching: event, in: NSApp.mainMenu) {
            NSApp.mainMenu?.update()
            if !perform(item.action!, from: item) { emit("WARN shortcut \(spec) not handled") }
        } else {
            window.firstResponder?.keyDown(with: event)
        }
        await pause(0.35)
    }

    /// The enabled-or-not menu item whose shortcut matches `event`.
    static func menuItem(matching event: NSEvent, in menu: NSMenu?) -> NSMenuItem? {
        guard let menu else { return nil }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers ?? ""
        for item in menu.items {
            if let found = menuItem(matching: event, in: item.submenu) { return found }
            guard item.action != nil, !item.keyEquivalent.isEmpty else { continue }
            var itemMods = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
            var key = item.keyEquivalent
            if key != key.lowercased() { itemMods.insert(.shift); key = key.lowercased() }
            let eventKey = chars.lowercased() == "\u{7f}" ? "\u{8}" : chars.lowercased()
            if key == eventKey, itemMods == mods { return item }
        }
        return nil
    }

    /// Sends `action` up the responder chain from the window's first responder,
    /// honouring menu validation like AppKit would.
    @discardableResult
    static func perform(_ action: Selector, from item: NSMenuItem?) -> Bool {
        var responder: NSResponder? = window.firstResponder
        var chain: [AnyObject] = []
        while let r = responder { chain.append(r); responder = r.nextResponder }
        chain.append(wc)
        for target in chain where target.responds(to: action) {
            if let item, let validator = target as? NSMenuItemValidation, !validator.validateMenuItem(item) {
                emit("NOTE \(action) disabled")
                return true
            }
            NSApp.sendAction(action, to: target, from: item ?? window)
            return true
        }
        return false
    }

    static func windowPoint(ofItem index: Int, dx: CGFloat = 0, dy: CGFloat = 0) -> NSPoint? {
        guard let frame = gallery.layout.frame(at: index) else { return nil }
        let p = NSPoint(x: frame.midX + dx * frame.width, y: frame.midY + dy * frame.height)
        return gallery.collectionView.convert(p, to: nil)
    }

    static func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        eventNumber += 1
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: eventNumber, clickCount: clickCount, pressure: 1)!
    }

    static func click(item index: Int, count: Int, modifiers: NSEvent.ModifierFlags) async {
        guard let point = windowPoint(ofItem: index) else { emit("WARN no item \(index)"); return }
        if Recorder.isRecording { DemoOverlay.shared.ripple(at: point, count: count, modifiers: modifiers) }
        for c in 1...count {
            NSApp.postEvent(mouseEvent(.leftMouseDown, at: point, clickCount: c, modifiers: modifiers), atStart: false)
            NSApp.postEvent(mouseEvent(.leftMouseUp, at: point, clickCount: c, modifiers: modifiers), atStart: false)
        }
        await pause(0.4)
    }

    static func marquee(from a: Int, to b: Int) async {
        guard let p0 = windowPoint(ofItem: a, dx: -0.3, dy: -0.3), let p1 = windowPoint(ofItem: b, dx: 0.3, dy: 0.3) else { return }
        NSApp.postEvent(mouseEvent(.leftMouseDown, at: p0, clickCount: 1), atStart: false)
        for k in 1...10 {
            let t = CGFloat(k) / 10
            NSApp.postEvent(mouseEvent(.leftMouseDragged, at: NSPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t), clickCount: 1), atStart: false)
        }
        NSApp.postEvent(mouseEvent(.leftMouseUp, at: p1, clickCount: 1), atStart: false)
        await pause(0.4)
    }

    static func wheel(dx: Double, dy: Double, precise: Bool, repeats: Int) async {
        let content = gallery.view
        let local = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        let inWindow = content.convert(local, to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let global = CGPoint(x: onScreen.x, y: screenHeight - onScreen.y)
        for _ in 0..<repeats {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                   wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) else { continue }
            cg.location = global
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            // Synthetic scroll events can't target a window (AppKit would drop
            // them), so deliver them the way the event monitor would.
            if let event = NSEvent(cgEvent: cg), let passthrough = gallery.routeScrollWheel(event) {
                gallery.scrollView.scrollWheel(with: passthrough)
            }
            await pause(1.0 / 60.0)
        }
        await pause(0.4)
    }

    static func contextMenu(_ index: Int) {
        guard let point = windowPoint(ofItem: index) else { return }
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        guard let menu = gallery.collectionView.menu(for: event) else { emit("MENU none"); return }
        menu.update()
        let items = menu.items.map { $0.isSeparatorItem ? "|" : "\($0.title)\($0.isEnabled ? "" : "(off)")" }
        emit("MENU " + items.joined(separator: " · "))
    }

    // MARK: Performance

    @MainActor
    final class FrameSampler: NSObject {
        var timestamps: [CFTimeInterval] = []
        var blankFrames = 0
        var blankCells = 0
        var cellSamples = 0
        var nominal: CFTimeInterval = 1.0 / 60.0
        private var link: AnyObject?

        func start(on view: NSView) {
            if #available(macOS 14.0, *) {
                let link = view.displayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        }

        func stop() {
            if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
            link = nil
        }

        @available(macOS 14.0, *)
        @objc func tick(_ link: CADisplayLink) {
            timestamps.append(link.timestamp)
            nominal = link.duration > 0 ? link.duration : nominal
            var blank = 0, total = 0
            for item in Harness.gallery.collectionView.visibleItems() {
                guard let cell = item as? PhotoCell else { continue }
                total += 1
                if !cell.cellView.hasImage { blank += 1 }
            }
            cellSamples += total
            blankCells += blank
            if blank > 0 { blankFrames += 1 }
        }
    }

    static func perf(name: String, seconds: Double, speed: Double) async {
        let scroller = gallery.autoScroller
        let sampler = FrameSampler()
        scroller.style = .continuous
        scroller.speed = speed
        sampler.start(on: gallery.collectionView)
        scroller.start()
        await pause(seconds)
        scroller.stop()
        sampler.stop()
        gallery.apply(wc.settings) // restore speed/style from settings
        let ts = sampler.timestamps
        guard ts.count > 2 else { emit("PERF \(name) no frames"); return }
        let intervals = zip(ts.dropFirst(), ts).map { $0 - $1 }
        let sorted = intervals.sorted()
        let p95 = sorted[Int(Double(sorted.count - 1) * 0.95)]
        let hitches = intervals.filter { $0 > sampler.nominal * 1.5 }.count
        let fps = Double(intervals.count) / intervals.reduce(0, +)
        emit(String(format: "PERF %@ speed=%.0fpt/s frames=%d fps=%.1f p95=%.1fms max=%.1fms hitches=%d (%.1f%%) blankFrames=%.1f%% blankCells=%.2f%%",
                     name, speed, intervals.count, fps, p95 * 1000, (sorted.last ?? 0) * 1000, hitches,
                     100 * Double(hitches) / Double(intervals.count),
                     100 * Double(sampler.blankFrames) / Double(ts.count),
                     100 * Double(sampler.blankCells) / Double(max(sampler.cellSamples, 1))))
    }
}
// MARK: - Demo recording

/// Captures the app's own window as JPEG frames on a background thread
/// (no Screen Recording permission needed), plus an ffmpeg concat list with
/// each frame's real duration.
final class Recorder: @unchecked Sendable {
    private static var current: Recorder?
    @MainActor static var isRecording: Bool { current != nil }

    private let dir: URL
    private let windowID: CGWindowID
    private let lock = NSLock()
    private var running = true
    private var times: [Double] = []
    private var thread: Thread?

    private init(dir: URL, windowID: CGWindowID) {
        self.dir = dir
        self.windowID = windowID
    }

    @MainActor static func start(name: String) {
        let dir = Harness.out.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let recorder = Recorder(dir: dir, windowID: CGWindowID(Harness.window.windowNumber))
        current = recorder
        let thread = Thread { recorder.loop(fps: 30) }
        thread.qualityOfService = .userInitiated
        recorder.thread = thread
        thread.start()
        Harness.emit("RECORD start \(name)")
    }

    @MainActor static func stop() {
        guard let recorder = current else { return }
        current = nil
        recorder.lock.lock()
        recorder.running = false
        recorder.lock.unlock()
        while recorder.thread?.isFinished == false { usleep(10_000) }
        recorder.writeConcatList()
        Harness.emit("RECORD stop frames=\(recorder.times.count)")
    }

    private func loop(fps: Double) {
        let start = CACurrentMediaTime()
        var n = 0
        while true {
            lock.lock()
            let keepGoing = running
            lock.unlock()
            if !keepGoing { break }
            let t = CACurrentMediaTime() - start
            if let image = CGWindowListCreateImage(.null, .optionIncludingWindow, windowID,
                                                   [.boundsIgnoreFraming, .nominalResolution]) {
                let url = dir.appendingPathComponent(String(format: "frame-%05d.jpg", n)) as CFURL
                if let dest = CGImageDestinationCreateWithURL(url, "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
                    CGImageDestinationFinalize(dest)
                    times.append(t)
                    n += 1
                }
            }
            let next = start + Double(n) / fps
            let wait = next - CACurrentMediaTime()
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
    }

    private func writeConcatList() {
        var lines: [String] = []
        for (i, t) in times.enumerated() {
            let duration = i + 1 < times.count ? times[i + 1] - t : 1.0 / 30
            lines.append(String(format: "file 'frame-%05d.jpg'\nduration %.4f", i, duration))
        }
        if !times.isEmpty { lines.append(String(format: "file 'frame-%05d.jpg'", times.count - 1)) }
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
    }
}

/// Captions, keystroke badges and click ripples drawn over the window while
/// recording a demo. Lives above the rotating host, so it never turns sideways.
@MainActor
final class DemoOverlay {
    static let shared = DemoOverlay()

    private let captionBox = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let keyBox = NSView()
    private let keyLabel = NSTextField(labelWithString: "")
    private var keyTimer: Timer?
    private var installed = false

    private func install() {
        guard !installed else { return }
        installed = true
        let root = Harness.gallery.view
        for (box, label, size) in [(captionBox, captionLabel, CGFloat(22)), (keyBox, keyLabel, CGFloat(24))] {
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor(white: 0, alpha: 0.72).cgColor
            box.layer?.cornerRadius = 12
            box.alphaValue = 0
            box.translatesAutoresizingMaskIntoConstraints = false
            label.font = .systemFont(ofSize: size, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            root.addSubview(box, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 22),
                label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -22),
                label.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
                label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            ])
        }
        NSLayoutConstraint.activate([
            captionBox.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            captionBox.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -72),
            captionBox.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -60),
            keyBox.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            keyBox.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
        ])
    }

    func caption(_ text: String?) {
        install()
        let box = captionBox
        if let text { captionLabel.stringValue = text }
        box.superview?.addSubview(box, positioned: .above, relativeTo: nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            box.animator().alphaValue = text == nil ? 0 : 1
        }
    }

    func showKeys(_ spec: String) {
        install()
        let names = ["cmd": "⌘", "shift": "⇧", "opt": "⌥", "ctrl": "⌃", "space": "Space", "delete": "⌫",
                     "return": "↩", "esc": "esc", "up": "↑", "down": "↓", "left": "←", "right": "→",
                     "=": "+", "pageup": "Page Up", "pagedown": "Page Down", "home": "Home", "end": "End"]
        keyLabel.stringValue = spec.split(separator: "+").map { names[String($0)] ?? $0.uppercased() }.joined()
        let box = keyBox
        box.superview?.addSubview(box, positioned: .above, relativeTo: nil)
        box.alphaValue = 1
        keyTimer?.invalidate()
        keyTimer = Timer.scheduledTimer(withTimeInterval: 1.1, repeats: false) { _ in
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.3
                    box.animator().alphaValue = 0
                }
            }
        }
    }

    func ripple(at windowPoint: NSPoint, count: Int, modifiers: NSEvent.ModifierFlags) {
        install()
        let root = Harness.gallery.view
        let p = root.convert(windowPoint, from: nil)
        let ring = NSView(frame: NSRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44))
        ring.wantsLayer = true
        ring.layer?.cornerRadius = 22
        ring.layer?.borderWidth = 3
        ring.layer?.borderColor = NSColor.white.cgColor
        ring.layer?.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
        ring.layer?.shadowOpacity = 0.6
        ring.layer?.shadowRadius = 4
        root.addSubview(ring, positioned: .above, relativeTo: nil)
        if modifiers.contains(.command) { showKeys("cmd+click") }
        if modifiers.contains(.shift) { showKeys("shift+click") }
        if count == 2 { showKeys("double-click") }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.6
            ring.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { ring.removeFromSuperview() }
        })
    }
}
#endif
