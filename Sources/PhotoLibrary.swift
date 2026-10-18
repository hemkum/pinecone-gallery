import CoreGraphics
import CoreServices
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Photo: Hashable {
    let url: URL
    /// Pixel size as displayed, with EXIF orientation applied.
    let pixelSize: CGSize

    var aspect: CGFloat { pixelSize.width / max(pixelSize.height, 1) }
    var name: String { url.lastPathComponent }

    static func == (a: Photo, b: Photo) -> Bool { a.url == b.url && a.pixelSize == b.pixelSize }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// The photos in one folder, kept in sync with the disk.
///
/// Scanning lists the folder, reads each image's header (never its pixels) on
/// background threads, and publishes results in batches so the first screenful
/// appears quickly even in folders with thousands of files.
@MainActor
final class PhotoLibrary {
    enum Change {
        /// A different folder was opened; everything is new.
        case reset
        /// More photos arrived from the initial scan, at the end of the list.
        case appended
        /// The list changed in place (files added, removed or renamed).
        case updated
        /// Scanning finished.
        case finished
    }

    enum Problem: Equatable {
        case missing
        case unreadable
    }

    private(set) var folder: URL?
    private(set) var photos: [Photo] = []
    private(set) var isScanning = false
    private(set) var problem: Problem?
    var includeSubfolders = false
    var onChange: ((Change) -> Void)?

    private var generation = 0
    private var headerCache: [URL: CachedHeader] = [:]
    private var watcher: FolderWatcher?
    private var pendingRescan = false

    func open(_ folder: URL) {
        self.folder = folder.standardizedFileURL
        photos = []
        problem = nil
        headerCache = [:]
        pendingRescan = false
        watcher = FolderWatcher(url: folder) { [weak self] in self?.rescan() }
        scan(initial: true)
    }

    /// Re-reads the folder, publishing `.updated` only if something changed.
    func rescan() {
        guard folder != nil else { return }
        if isScanning {
            pendingRescan = true
            return
        }
        scan(initial: false)
    }

    /// Reflects files this app just moved away, without waiting for a rescan.
    func remove(_ urls: Set<URL>) {
        let before = photos.count
        photos.removeAll { urls.contains($0.url) }
        if photos.count != before { onChange?(.updated) }
    }

    private func scan(initial: Bool) {
        guard let folder else { return }
        generation += 1
        let token = generation
        let recursive = includeSubfolders
        let known = headerCache
        isScanning = true
        if initial { onChange?(.reset) }

        DispatchQueue.global(qos: .userInitiated).async {
            let listing = Scanner.list(folder: folder, recursive: recursive)
            var collected: [Photo] = []
            var headers: [URL: CachedHeader] = [:]
            var published = 0
            var batch = initial ? 48 : Int.max
            var index = 0
            let candidates = listing.files

            func publish(final: Bool) {
                let snapshot = collected
                let snapshotHeaders = headers
                let problem = listing.problem
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.receive(token: token, photos: snapshot, headers: snapshotHeaders,
                                     final: final, initial: initial, problem: problem)
                    }
                }
            }

            while index < candidates.count {
                let chunk = Array(candidates[index..<min(index + max(batch, 1), candidates.count)])
                let slots = Slots<CachedHeader>(count: chunk.count)
                DispatchQueue.concurrentPerform(iterations: chunk.count) { i in
                    let file = chunk[i]
                    if let cached = known[file.url], cached.matches(file) {
                        slots[i] = cached
                    } else {
                        slots[i] = CachedHeader(modified: file.modified, bytes: file.bytes,
                                                size: Scanner.pixelSize(of: file.resolved))
                    }
                }
                for (i, file) in chunk.enumerated() {
                    guard let header = slots[i] else { continue }
                    headers[file.url] = header
                    if let size = header.size { collected.append(Photo(url: file.url, pixelSize: size)) }
                }
                index += chunk.count
                if initial, collected.count > published, index < candidates.count {
                    published = collected.count
                    publish(final: false)
                    batch = 512
                }
            }
            publish(final: true)
        }
    }

    private func receive(token: Int, photos new: [Photo], headers: [URL: CachedHeader], final: Bool, initial: Bool, problem: Problem?) {
        guard token == generation else { return }
        self.problem = problem
        if final {
            isScanning = false
            headerCache = headers
        }
        if initial {
            let appended = new.count > photos.count
            photos = new
            if appended { onChange?(.appended) }
        } else if final, new != photos {
            photos = new
            onChange?(.updated)
        }
        if final {
            onChange?(.finished)
            if pendingRescan {
                pendingRescan = false
                rescan()
            }
        }
    }
}

/// Fixed-size buffer that concurrent workers fill at distinct indexes.
private final class Slots<T>: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<T?>
    private let count: Int

    init(count: Int) {
        self.count = count
        storage = .allocate(capacity: max(count, 1))
        storage.initialize(repeating: nil, count: count)
    }

    deinit {
        storage.deinitialize(count: count)
        storage.deallocate()
    }

    subscript(index: Int) -> T? {
        get { storage[index] }
        set { storage[index] = newValue }
    }
}

private struct CachedHeader {
    let modified: Date?
    let bytes: Int?
    let size: CGSize?

    func matches(_ file: Scanner.File) -> Bool { modified == file.modified && bytes == file.bytes }
}

private enum Scanner {
    struct File {
        let url: URL
        let resolved: URL
        let modified: Date?
        let bytes: Int?
    }

    struct Listing {
        var files: [File] = []
        var problem: PhotoLibrary.Problem?
    }

    /// Image formats ImageIO can decode, minus GPU texture formats nobody browses.
    static let supportedTypes: Set<String> = {
        let ids = (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? []
        let textures: Set<String> = [
            "org.khronos.astc", "org.khronos.ktx", "org.khronos.ktx2", "com.apple.atx",
            "com.microsoft.dds", "public.pvr",
        ]
        return Set(ids).subtracting(textures)
    }()

    static func isSupported(_ type: UTType) -> Bool {
        if supportedTypes.contains(type.identifier) { return true }
        return supportedTypes.contains { UTType($0).map { type.conforms(to: $0) } ?? false }
    }

    static func list(folder: URL, recursive: Bool) -> Listing {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return Listing(problem: .missing)
        }
        let keys: [URLResourceKey] = [.contentTypeKey, .isRegularFileKey, .isSymbolicLinkKey,
                                      .contentModificationDateKey, .fileSizeKey]
        var urls: [URL] = []
        if recursive {
            guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { return Listing(problem: .unreadable) }
            for case let url as URL in e { urls.append(url) }
        } else {
            do {
                urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            } catch {
                return Listing(problem: .unreadable)
            }
        }

        let base = folder.standardizedFileURL.path
        var files: [(String, File)] = []
        for url in urls {
            guard var values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            var resolved = url
            if values.isSymbolicLink == true {
                resolved = url.resolvingSymlinksInPath()
                guard let target = try? resolved.resourceValues(forKeys: Set(keys)) else { continue }
                values = target
            }
            guard values.isRegularFile == true, let type = values.contentType, isSupported(type) else { continue }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            files.append((relative, File(url: url, resolved: resolved, modified: values.contentModificationDate, bytes: values.fileSize)))
        }
        files.sort { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        return Listing(files: files.map(\.1))
    }

    /// Reads dimensions from the file header. Returns nil for anything ImageIO
    /// can't make sense of (empty, corrupt, or mislabelled files), which keeps
    /// them out of the gallery instead of showing blank tiles.
    static func pixelSize(of url: URL) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0
        else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // EXIF orientations 5–8 are quarter turns: displayed width and height swap.
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}

/// Calls back (debounced, on the main thread) when anything under a folder changes.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let callback: () -> Void

    init?(url: URL, onChange: @escaping () -> Void) {
        callback = onChange
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let handler: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().callback()
        }
        guard let stream = FSEventStreamCreate(
            nil, handler, &context, [url.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
