import Canvas
import CoreGraphics
import CoreImage
import ImageIO
import Diagnostics
import Foundation
import Imaging
import Library
import Synchronization

/// What the pipeline holds per photo: the uploaded texture and the size of the preview it came from.
nonisolated struct LoupeFrame: Sendable {
    /// What kind of frame this is: a screen-size stand-in (P-03), a full embedded preview/original,
    /// or a developed RAW (which always records what the decoder did about lens correction, V-19).
    enum Kind: Sendable, Equatable {
        case screenSize
        case preview
        case raw(lensCorrection: LensCorrection)
    }

    let image: PreparedImage
    let width: Int
    let height: Int
    /// Computed with the frame, so a prefetched frame has its histogram ready (M-17); nil if it could not be.
    let histogram: Histogram?
    let kind: Kind

    init(image: PreparedImage, width: Int, height: Int, histogram: Histogram?, kind: Kind = .preview) {
        self.image = image
        self.width = width
        self.height = height
        self.histogram = histogram
        self.kind = kind
    }

    /// P-03: a stand-in decoded at the size of the screen. `width` and `height` are still the full preview's, so the
    /// zoom geometry and the badge talk about the picture; the texture behind `image` is smaller.
    var isScreenSize: Bool { kind == .screenSize }
    /// V-19: what the decoder did about the lens; nil for an embedded preview or screen-size stand-in.
    var lensCorrection: LensCorrection? {
        if case .raw(let correction) = kind { return correction }
        return nil
    }

    /// The upright size of the pixels in the texture.
    var pixelSize: CGSize { image.displaySize }
    /// How much larger the full preview is than the texture (1 for a full-size frame).
    var sizeFactor: CGFloat {
        let texture = max(image.displaySize.width, image.displaySize.height)
        return texture > 0 ? CGFloat(max(width, height)) / texture : 1
    }
}

/// What the screen-size load needs to know about the window, written by the main actor before a load and read by the
/// quick loader on another thread.
nonisolated final class ScreenFrameRequest: Sendable {
    private let storage = Mutex((edge: 0, histogram: false))
    /// The long edge of the drawable in pixels.
    var edge: Int {
        get { storage.withLock { $0.edge } }
        set { storage.withLock { $0.edge = newValue } }
    }
    /// The histogram is on screen, so the screen-size frame brings one. Off, it is left to the full-size frame: the
    /// count is work on the critical path of a frame nobody is looking at the histogram of.
    var histogram: Bool {
        get { storage.withLock { $0.histogram } }
        set { storage.withLock { $0.histogram = newValue } }
    }
}

/// The pipeline's work for one photo: map the file, decode the embedded preview, upload it. Checks for
/// cancellation between the steps, so a request that was superseded stops before the next expensive one.
nonisolated enum FrameLoader {
    /// Long edge of the disk thumbnails, which double as Loupe's stand-in while a full preview loads.
    static let thumbnailEdge = 512

    /// One disk cache for Loupe's stand-ins and Grid's thumbnails, so a photo is decoded for them once.
    static let sharedThumbnails = DiskThumbnailCache(
        directory: DiskThumbnailCache.standardDirectory(bundleID: Bundle.main.bundleIdentifier ?? "com.thanosam.Oxys"))

    static func key(for photo: Photo) -> FrameKey {
        FrameKey(url: photo.shownURL, fileSize: photo.shownFileSize, modified: photo.shownModificationDate, isRaw: photo.showsRaw)
    }

    /// Compare shows RAW pixels only (V-14): for a RAW+JPEG pair this is the RAW file, never the camera JPEG.
    static func compareKey(for photo: Photo) -> FrameKey {
        FrameKey(url: photo.url, fileSize: photo.fileSize, modified: photo.modificationDate, isRaw: photo.format.isRaw)
    }

    /// Developer hook for slow media (G-11, P-01): `OXYS_BENCH_DELAY_MS=<n>` makes every frame load wait n ms before
    /// it reads, as an SD card or a network share would. The wait is cut into steps, so a cancelled load stops at once.
    private static let readDelay: Int = Int(DevHooks.environment["OXYS_BENCH_DELAY_MS"] ?? "") ?? 0

    private static func simulateSlowRead() throws {
        var left = readDelay
        while left > 0 {
            try Task.checkCancellation()
            let step = min(left, 5)
            usleep(UInt32(step) * 1000)
            left -= step
        }
    }

    private static func withNormalizedPreviewError<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as PreviewError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PreviewError.corrupt
        }
    }

    private static func uploadPreview(_ decoded: DecodedPreview, key: FrameKey, mipmapped: Bool,
                                      wantsHistogram: Bool, thumbnails: DiskThumbnailCache)
        async throws -> (prepared: PreparedImage, histogram: Histogram?) {
        guard let gpu = LoupeGPU.shared else { throw PreviewError.corrupt }
        let needsThumbnail = !thumbnails.contains(path: key.url.path, size: key.fileSize, modified: key.modified,
                                                  longEdge: thumbnailEdge)
        let hasAlpha = decoded.hasAlpha
        let uploaded = try await gpu.prepare(decoded.image, orientation: decoded.orientation, mipmapped: mipmapped) { pixels in
            (histogram: wantsHistogram ? Perf.measure(.histogram) { Histogram.compute(pixels.image, source: .preview) } : nil,
             thumbnail: needsThumbnail ? pixels.image.downscaled(longEdge: thumbnailEdge, preserveAlpha: hasAlpha) : nil)
        }
        guard let (prepared, extras) = uploaded else { throw PreviewError.corrupt }
        if let thumbnail = extras.thumbnail {
            storeThumbnail(thumbnail, orientation: decoded.orientation, key: key, preserveAlpha: hasAlpha, into: thumbnails)
        }
        return (prepared, extras.histogram)
    }

    static func expectedByteCost(width: Int, height: Int, mipmapped: Bool) -> Int {
        guard width > 0, height > 0 else { return 0 }
        return mipmapped ? width * height * 4 * 4 / 3 : width * height * 4
    }

    /// P-02: the preview is decoded once, straight into the upload buffer (it is handed over undecoded), and the
    /// histogram and the 512 px thumbnail are made from the pixels in that buffer beside the GPU copy. Nothing
    /// blocks a pool thread: the GPU copy is awaited. Cancellation is checked between the steps, and once more
    /// after the decode, before the GPU copy is queued.
    static func load(_ key: FrameKey, thumbnails: DiskThumbnailCache,
                     reserve: FramePipeline<LoupeFrame>.ReserveCost = { _ in }) async throws -> LoadedFrame<LoupeFrame> {
        try await withNormalizedPreviewError {
            try Task.checkCancellation()
            try simulateSlowRead()
            let source = try PreviewSource.open(key.url, isRaw: key.isRaw)
            try Task.checkCancellation()
            if let size = source.loupePixelSize {
                let long = max(size.width, size.height)
                let (w, h): (Int, Int)
                if long > 8192 {
                    let scale = 8192.0 / Double(long)
                    w = Int((Double(size.width) * scale).rounded(.up))
                    h = Int((Double(size.height) * scale).rounded(.up))
                } else {
                    (w, h) = (size.width, size.height)
                }
                await reserve(expectedByteCost(width: w, height: h, mipmapped: true))
                try Task.checkCancellation()
            }
            let decoded = try source.decodeLoupe(maxPixelSize: 8192, deferred: true)
            try Task.checkCancellation()
            await reserve(expectedByteCost(width: decoded.image.width, height: decoded.image.height, mipmapped: true))
            try Task.checkCancellation()
            let (prepared, histogram) = try await uploadPreview(decoded, key: key, mipmapped: true,
                                                                wantsHistogram: true, thumbnails: thumbnails)
            let size = decoded.sourceDisplaySize
            return LoadedFrame(frame: LoupeFrame(image: prepared, width: size.width, height: size.height,
                                                 histogram: histogram),
                               cost: prepared.byteCost)
        }
    }

    /// P-03: the preview decoded at the size of the screen (ImageIO scales the JPEG while it decodes, which is much
    /// cheaper than the full frame), without a mip chain, with its histogram and the 512 px thumbnail from its own
    /// pixels. Nil when the preview is not at least twice the screen (`ScreenSizePolicy`): one step is then as fast.
    /// Throws like `load`; the pipeline treats a failure here as "nothing quick", and the full load reports it.
    static func loadScreenSize(_ key: FrameKey, request: ScreenFrameRequest, thumbnails: DiskThumbnailCache,
                               reserve: FramePipeline<LoupeFrame>.ReserveCost = { _ in }) async throws -> LoupeFrame? {
        let token = Perf.begin(.screenFrame)
        defer { Perf.end(token) }
        return try await withNormalizedPreviewError {
            try Task.checkCancellation()
            try simulateSlowRead()
            let source = try PreviewSource.open(key.url, isRaw: key.isRaw)
            try Task.checkCancellation()
            guard let long = source.loupeLongEdge,
                  let factor = ScreenSizePolicy.subsampleFactor(sourceLongEdge: long, drawableLongEdge: request.edge),
                  let decoded = try source.decodeLoupe(subsampledBy: factor)
            else { return nil }
            try Task.checkCancellation()
            await reserve(expectedByteCost(width: decoded.image.width, height: decoded.image.height, mipmapped: false))
            try Task.checkCancellation()
            let (prepared, histogram) = try await uploadPreview(decoded, key: key, mipmapped: false,
                                                                wantsHistogram: request.histogram, thumbnails: thumbnails)
            let size = decoded.sourceDisplaySize
            return LoupeFrame(image: prepared, width: size.width, height: size.height, histogram: histogram, kind: .screenSize)
        }
    }

    /// Decodes an upright preview `CGImage` off the main actor for Lightweight Sequence Preview (Light Table).
    static func decodeUprightPreview(url: URL, isRaw: Bool, maxPixelSize: Int) async throws -> CGImage {
        let task = Task.detached(priority: .userInitiated) {
            try await withNormalizedPreviewError {
                try Task.checkCancellation()
                let source = try PreviewSource.open(url, isRaw: isRaw)
                try Task.checkCancellation()
                let frame = try source.decodeLoupe(maxPixelSize: maxPixelSize, deferred: false)
                try Task.checkCancellation()
                return frame.image.upright(frame.orientation) ?? frame.image
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Writes the 512 px thumbnail once per file version, off the critical path.
    private static func storeThumbnail(_ image: CGImage, orientation: CGImagePropertyOrientation, key: FrameKey,
                                       preserveAlpha: Bool, into cache: DiskThumbnailCache) {
        Task.detached(priority: .background) {
            cache.store(image, orientation: orientation, path: key.url.path, size: key.fileSize,
                        modified: key.modified, longEdge: thumbnailEdge, preserveAlpha: preserveAlpha)
        }
    }

    /// Develops the RAW of `key` into a texture (V-02): the neutral filter, the render, the mip chain, then the
    /// histogram from a small mip level (the frame never exists as a `CGImage`). Checks for cancellation between
    /// the steps; a render already running cannot be stopped, so its result is dropped by the caller's cache.
    /// `lensCorrection` is the setting (V-19), read by the caller on the main actor when it asked for the frame.
    static func develop(_ key: FrameKey, minLongEdge: Int, lensCorrection: Bool) throws -> LoadedFrame<LoupeFrame> {
        let token = Perf.begin(.rawDevelop)
        defer { Perf.end(token) }
        try Task.checkCancellation()
        guard let gpu = LoupeGPU.shared else { throw RawDevelopError.unsupported }
        let filter = try RawDeveloper.neutralFilter(for: key.url, minLongEdge: minLongEdge, lensCorrection: lensCorrection)
        try Task.checkCancellation()
        guard let output = filter.outputImage, let prepared = try gpu.prepare(developed: output) else {
            throw RawDevelopError.unsupported
        }
        var histogram: Histogram?
        if let small = Perf.measure(.histogram, { gpu.readback(prepared, maxEdge: 1024) }) {
            histogram = Histogram.compute(bgra: small.bgra, pixelCount: small.width * small.height, source: .raw)
        }
        let size = prepared.displaySize
        let frame = LoupeFrame(image: prepared, width: Int(size.width), height: Int(size.height), histogram: histogram,
                               kind: .raw(lensCorrection: LensCorrection(requested: lensCorrection, filter: filter)))
        return LoadedFrame(frame: frame, cost: prepared.byteCost)
    }

    /// The disk thumbnail of `key` as a texture, or nil when there is none yet.
    static func placeholder(for key: FrameKey, thumbnails: DiskThumbnailCache) -> PreparedImage? {
        guard let thumb = thumbnails.thumbnail(path: key.url.path, size: key.fileSize, modified: key.modified,
                                               longEdge: thumbnailEdge),
              let gpu = LoupeGPU.shared
        else { return nil }
        return gpu.prepare(thumb.image, orientation: thumb.orientation)
    }
}
