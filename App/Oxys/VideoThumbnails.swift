import AVFoundation
import AppKit
import CoreGraphics
import Diagnostics
import Foundation
import Imaging
import Library

/// Loads poster thumbnails and durations for video files using `AVAssetImageGenerator`, kept completely separate
/// from `AppStore`'s RAW/JPEG image cache and `FrameLoader.sharedThumbnails` (ADR-017).
@MainActor
final class VideoThumbnailLoader {
    // SAFETY: `CGImage` is immutable and safe to send across tasks once created.
    private nonisolated struct Loaded: @unchecked Sendable {
        let image: CGImage?
        let duration: VideoDuration?
    }

    // SAFETY: `CGColorSpace` is immutable and thread-safe in Core Graphics.
    private nonisolated struct Space: @unchecked Sendable {
        let value: CGColorSpace?
    }

    // SAFETY: `AVAssetImageGenerator.cancelAllCGImageGeneration()` is thread-safe for cancelling an in-flight `image(at:)`.
    private nonisolated struct GeneratorBox: @unchecked Sendable {
        let generator: AVAssetImageGenerator
    }

    static let sharedDiskCache: DiskThumbnailCache = {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.thanosam.Oxys"
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("video-thumbnails", isDirectory: true)
        return DiskThumbnailCache(directory: dir, byteCap: 256 << 20)
    }()

    static var defaultConcurrency: Int {
        min(3, max(2, GridThumbnailLoader.defaultConcurrency / 2))
    }

    private var cache: ByteBudgetCache<GridThumbnailLoader.Key, CGImage>
    private var durations: [FrameKey: VideoDuration] = [:]
    private var inflight: [GridThumbnailLoader.Key: (id: UInt64, task: Task<Void, Never>)] = [:]
    private var failed: Set<GridThumbnailLoader.Key> = []
    private var wanted: [GridThumbnailLoader.Key] = []
    private var nextID: UInt64 = 0
    private let store: DiskThumbnailCache
    private let concurrency: Int
    private let priority: TaskPriority
    private(set) var isPaused = false

    var onResolved: ((GridThumbnailLoader.Key) -> Void)?

    weak var batchHost: NSView?
    private var pending: [GridThumbnailLoader.Key] = []
    private var ticker: FlushTicker?

    static let defaultBudget = 64 << 20

    init(
        store: DiskThumbnailCache = VideoThumbnailLoader.sharedDiskCache,
        concurrency: Int = VideoThumbnailLoader.defaultConcurrency,
        priority: TaskPriority = .userInitiated,
        budget: Int = VideoThumbnailLoader.defaultBudget
    ) {
        self.store = store
        self.concurrency = concurrency
        self.priority = priority
        self.cache = ByteBudgetCache(budget: budget)
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if !paused { pump() }
    }

    func image(for key: GridThumbnailLoader.Key) -> CGImage? {
        cache.value(for: key)
    }

    var cachedBytes: Int { cache.totalCost }

    func duration(for frame: FrameKey) -> VideoDuration? {
        durations[frame]
    }

    var isIdle: Bool { inflight.isEmpty }
    func isFailed(_ key: GridThumbnailLoader.Key) -> Bool { failed.contains(key) }
    func isResolved(_ key: GridThumbnailLoader.Key) -> Bool { cache.contains(key) || failed.contains(key) }

    func want(_ keys: [GridThumbnailLoader.Key]) {
        wanted = keys
        let set = Set(keys)
        for (key, entry) in inflight where !set.contains(key) {
            entry.task.cancel()
            inflight[key] = nil
        }
        pump()
    }

    func reset() {
        for entry in inflight.values { entry.task.cancel() }
        inflight = [:]
        wanted = []
        failed = []
        durations = [:]
        pending = []
        ticker?.stop()
        ticker = nil
        cache.removeAll()
    }

    func shedMemory() {
        for entry in inflight.values { entry.task.cancel() }
        inflight = [:]
        wanted = []
        pending = []
        ticker?.stop()
        ticker = nil
        cache.removeAll()
    }

    func trim(retaining keys: Set<GridThumbnailLoader.Key>) {
        cache.retain(keys)
    }

    private func pump() {
        guard !isPaused else { return }
        for key in wanted {
            if inflight.count >= concurrency { break }
            if cache.contains(key) || failed.contains(key) || inflight[key] != nil { continue }
            start(key)
        }
    }

    private func start(_ key: GridThumbnailLoader.Key) {
        nextID += 1
        let id = nextID
        let store = store
        let knownDuration = durations[key.frame]
        let space = Space(value: (batchHost?.window?.colorSpace ?? NSScreen.main?.colorSpace)?.cgColorSpace)
        let task = Task.detached(priority: priority) { [weak self] in
            let loaded = await Self.load(key, store: store, knownDuration: knownDuration, space: space)
            guard !Task.isCancelled else { return }
            await self?.finished(key, id: id, loaded: loaded)
        }
        inflight[key] = (id, task)
    }

    private func finished(_ key: GridThumbnailLoader.Key, id: UInt64, loaded: Loaded) {
        guard inflight[key]?.id == id else { return }
        inflight[key] = nil
        if let duration = loaded.duration {
            durations[key.frame] = duration
        }
        if let image = loaded.image {
            cache.insert(image, cost: image.width * image.height * 4, for: key)
        } else {
            failed.insert(key)
        }
        notify(key)
        pump()
    }

    private func notify(_ key: GridThumbnailLoader.Key) {
        guard let host = batchHost else {
            onResolved?(key)
            return
        }
        pending.append(key)
        guard ticker == nil else { return }
        let ticker = FlushTicker { [weak self] in self?.flush() }
        guard ticker.start(on: host) else {
            flush()
            return
        }
        self.ticker = ticker
    }

    func flushPendingIfNeeded() {
        guard !pending.isEmpty else { return }
        flush()
    }

    private func flush() {
        ticker?.stop()
        ticker = nil
        let keys = pending
        pending = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for key in keys { onResolved?(key) }
        CATransaction.commit()
    }

    private nonisolated static func load(
        _ key: GridThumbnailLoader.Key,
        store: DiskThumbnailCache,
        knownDuration: VideoDuration?,
        space: Space
    ) async -> Loaded {
        let token = Perf.begin(.gridThumbnail)
        defer { Perf.end(token) }

        let f = key.frame
        if let hit = store.thumbnail(path: f.url.path, size: f.fileSize, modified: f.modified, longEdge: key.edge) {
            let duration: VideoDuration?
            if let knownDuration {
                duration = knownDuration
            } else {
                let asset = AVURLAsset(url: f.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
                duration = await loadDuration(for: asset)
            }
            return Loaded(image: hit.image.displayReady(hit.orientation, in: space.value), duration: duration)
        }

        guard !Task.isCancelled else { return Loaded(image: nil, duration: knownDuration) }

        let asset = AVURLAsset(url: f.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let duration = await loadDuration(for: asset) ?? knownDuration
        guard !Task.isCancelled else { return Loaded(image: nil, duration: duration) }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: key.edge, height: key.edge)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        let box = GeneratorBox(generator: generator)
        let rawImage: CGImage?
        do {
            rawImage = try await withTaskCancellationHandler {
                try await box.generator.image(at: .zero).image
            } onCancel: {
                box.generator.cancelAllCGImageGeneration()
            }
        } catch {
            return Loaded(image: nil, duration: duration)
        }

        guard !Task.isCancelled, let rawImage else {
            return Loaded(image: nil, duration: duration)
        }

        store.store(rawImage, orientation: .up, path: f.url.path, size: f.fileSize,
                    modified: f.modified, longEdge: key.edge, preserveAlpha: false)
        return Loaded(image: rawImage.displayReady(.up, in: space.value), duration: duration)
    }

    private nonisolated static func loadDuration(for asset: AVURLAsset) async -> VideoDuration? {
        guard !Task.isCancelled, let cmDuration = try? await asset.load(.duration) else { return nil }
        return VideoDuration(seconds: CMTimeGetSeconds(cmDuration))
    }
}
