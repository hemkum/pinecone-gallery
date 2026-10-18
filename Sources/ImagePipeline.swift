import CoreGraphics
import Foundation
import ImageIO

/// Decodes downsampled, display-ready bitmaps off the main thread and caches them.
///
/// Images are requested at a size *bucket* (longest side in pixels), so a photo
/// shown at slightly different sizes reuses one decode. Requests for the same
/// image and bucket share one decode job; a job nobody waits for anymore is
/// cancelled before it starts. All methods must be called on the main thread;
/// completions run on the main thread.
@MainActor
final class ImagePipeline {
    static let shared = ImagePipeline()

    enum Priority {
        case visible, nearby, background

        var queuePriority: Operation.QueuePriority {
            switch self {
            case .visible: return .veryHigh
            case .nearby: return .normal
            case .background: return .low
            }
        }
    }

    /// Returned by `request`; cancel it when the result is no longer wanted.
    @MainActor
    final class Ticket {
        fileprivate let key: Key
        fileprivate let id: Int
        fileprivate weak var pipeline: ImagePipeline?
        fileprivate init(key: Key, id: Int, pipeline: ImagePipeline) {
            self.key = key
            self.id = id
            self.pipeline = pipeline
        }
        func cancel() { pipeline?.cancel(self) }
    }

    fileprivate struct Key: Hashable {
        let url: URL
        let bucket: Int
    }

    private final class Job {
        let operation: Operation
        var waiters: [Int: (CGImage?) -> Void] = [:]
        init(operation: Operation) { self.operation = operation }
    }

    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// Longest-side sizes images are decoded at. Neighbours differ by ~1.5×.
    nonisolated static let buckets = [128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144]

    private let cache = NSCache<NSString, Entry>()
    private let queue = OperationQueue()
    private var jobs: [Key: Job] = [:]
    private var failed: Set<URL> = []
    private var nextID = 0

    init() {
        queue.name = "Pinecone image decoding"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        let memory = ProcessInfo.processInfo.physicalMemory
        cache.totalCostLimit = Int(min(max(memory / 10, 256 << 20), 1 << 30))
    }

    /// The bucket to decode at, so that a photo with `nativeLongest` pixels on its
    /// longest side can be drawn with `neededLongest` pixels without upscaling.
    nonisolated static func bucket(neededLongest: CGFloat, nativeLongest: CGFloat) -> Int {
        let need = Int(neededLongest.rounded(.up))
        let chosen = buckets.first { $0 >= need } ?? buckets.last!
        let native = Int(nativeLongest.rounded(.up))
        // No point decoding bigger than the file; key by the native size so all
        // larger requests share one entry.
        return native > 0 ? min(chosen, native) : chosen
    }

    func cachedImage(_ url: URL, bucket: Int) -> CGImage? {
        cache.object(forKey: Self.cacheKey(url, bucket))?.image
    }

    /// Any cached rendition of `url`, preferring the largest one up to `bucket`.
    /// Used as an instant stand-in while the right size decodes.
    func bestCachedImage(_ url: URL, upTo bucket: Int) -> CGImage? {
        var fallback: CGImage?
        for b in Self.buckets.reversed() {
            guard let image = cache.object(forKey: Self.cacheKey(url, b))?.image else { continue }
            if b <= bucket { return image }
            fallback = image
        }
        return fallback
    }

    func hasFailed(_ url: URL) -> Bool { failed.contains(url) }

    /// Starts (or joins) a decode. Returns nil when the image is already cached
    /// or known to be unreadable; check `cachedImage` / `hasFailed` first.
    @discardableResult
    func request(_ url: URL, bucket: Int, priority: Priority, completion: ((CGImage?) -> Void)? = nil) -> Ticket? {
        let key = Key(url: url, bucket: bucket)
        if failed.contains(url) { return nil }
        if cachedImage(url, bucket: bucket) != nil { return nil }
        nextID += 1
        let ticket = Ticket(key: key, id: nextID, pipeline: self)
        if let job = jobs[key] {
            job.waiters[ticket.id] = completion ?? { _ in }
            if !job.operation.isExecuting, priority.queuePriority.rawValue > job.operation.queuePriority.rawValue {
                job.operation.queuePriority = priority.queuePriority
            }
            return ticket
        }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let image = ImagePipeline.decode(url, maxPixel: bucket)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ImagePipeline.shared.finish(key, image: image) }
            }
        }
        operation.queuePriority = priority.queuePriority
        let job = Job(operation: operation)
        job.waiters[ticket.id] = completion ?? { _ in }
        jobs[key] = job
        queue.addOperation(operation)
        return ticket
    }

    /// Drops every pending decode, e.g. when switching folders.
    func cancelAll() {
        for job in jobs.values { job.operation.cancel() }
        jobs.removeAll()
    }

    func forget(_ url: URL) {
        failed.remove(url)
        for b in Self.buckets { cache.removeObject(forKey: Self.cacheKey(url, b)) }
    }

    private func cancel(_ ticket: Ticket) {
        guard let job = jobs[ticket.key] else { return }
        job.waiters[ticket.id] = nil
        if job.waiters.isEmpty, !job.operation.isExecuting {
            job.operation.cancel()
            jobs[ticket.key] = nil
        }
    }

    private func finish(_ key: Key, image: CGImage?) {
        let job = jobs.removeValue(forKey: key)
        if let image {
            cache.setObject(Entry(image), forKey: Self.cacheKey(key.url, key.bucket), cost: image.bytesPerRow * image.height)
        } else {
            failed.insert(key.url)
        }
        job?.waiters.values.forEach { $0(image) }
    }

    private nonisolated static func cacheKey(_ url: URL, _ bucket: Int) -> NSString {
        "\(bucket)|\(url.path)" as NSString
    }

    // MARK: Decoding (background threads)

    nonisolated static func decode(_ url: URL, maxPixel: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return displayReady(image)
    }

    /// Redraws into 8-bit BGRA, the layout Core Animation uploads directly.
    /// Without this, unusual formats (16-bit, grayscale, CMYK, indexed) get
    /// converted on the main thread when the layer first draws: a dropped frame.
    nonisolated static func displayReady(_ image: CGImage) -> CGImage {
        let alpha = image.alphaInfo
        let opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
        let info = CGBitmapInfo.byteOrder32Little.rawValue
            | (opaque ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var spaces = [srgb]
        if let own = image.colorSpace, own.model == .rgb { spaces.insert(own, at: 0) }
        for space in spaces {
            guard let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: info)
            else { continue }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            if let ready = context.makeImage() { return ready }
        }
        return image
    }
}
