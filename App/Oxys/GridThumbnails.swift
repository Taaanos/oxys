import AppKit
import CoreGraphics
import Diagnostics
import Foundation
import Imaging
import Library

/// Loads Grid's thumbnails (M-12): fast disk-cache reads run on a dedicated lane so cached cells stay
/// responsive while slow cold decodes (such as full-frame JXL) occupy their bounded decode lane.
@MainActor
final class GridThumbnailLoader {
    nonisolated struct Key: Hashable, Sendable {
        let frame: FrameKey
        let edge: Int
    }

    // SAFETY: `CGImage` is immutable and safe to send across tasks once created.
    private nonisolated enum DiskResult: @unchecked Sendable {
        case exact(CGImage)
        case placeholder(edge: Int, image: CGImage)
        case miss
    }

    // SAFETY: `CGImage` is immutable and safe to send across tasks once created.
    private nonisolated enum ColdResult: @unchecked Sendable {
        case loaded(CGImage)
        case failed
        case cancelled
    }

    /// The color space the thumbnails are made in, so Core Animation has nothing to convert at commit (P-08).
    // SAFETY: `CGColorSpace` is immutable and thread-safe in Core Graphics.
    private struct Space: @unchecked Sendable {
        let value: CGColorSpace?
    }

    private var cache: ByteBudgetCache<Key, CGImage>
    private var scheduler: ThumbnailLoadScheduler<Key>
    private var tasks: [ThumbnailLoadScheduler<Key>.WorkToken: Task<Void, Never>] = [:]
    private var failed: Set<Key> = []
    private var generation: UInt64 = 0
    private let store: DiskThumbnailCache
    private let priority: TaskPriority
    /// When set, a thumbnail is scaled down from a preview of at least this long edge and never taken from a
    /// smaller one (the film strip's 160 px edge would otherwise pick the camera's padded EXIF thumbnail).
    private let sourceAtLeast: Int?

    /// While true no new load starts; loads already running finish (the film strip, V-20, while keys repeat).
    var isPaused: Bool { scheduler.runMode == .paused }

    /// Called on the main actor each time a thumbnail becomes available (or is known to be impossible).
    var onResolved: ((Key) -> Void)?

    /// Grid's scroll view (P-08). While it is set, the thumbnails that finish within one display refresh reach
    /// `onResolved` together at the next refresh, inside one Core Animation transaction, instead of one commit each.
    /// Nil (the film strip) tells at once.
    weak var batchHost: NSView?
    private var pending: [Key] = []
    private var ticker: FlushTicker?

    /// One cold loader per performance core: the efficiency cores are left to the main thread, the window server and
    /// the rest of the system, so a first pass over a big folder does not take frames from them (P-08).
    static var defaultConcurrency: Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.logicalcpu", &count, &size, nil, 0) == 0, count > 0 { return Int(count) }
        return max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    }

    static var defaultDiskConcurrency: Int {
        max(4, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    static var defaultBudget: Int {
        GridThumbnailBudget.automaticBytes(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
    }

    init(
        store: DiskThumbnailCache,
        concurrency: Int = GridThumbnailLoader.defaultConcurrency,
        diskConcurrency: Int = GridThumbnailLoader.defaultDiskConcurrency,
        priority: TaskPriority = .userInitiated,
        budget: Int = GridThumbnailLoader.defaultBudget,
        sourceAtLeast: Int? = nil
    ) {
        self.sourceAtLeast = sourceAtLeast
        cache = ByteBudgetCache(budget: budget)
        scheduler = ThumbnailLoadScheduler(diskConcurrency: diskConcurrency, coldConcurrency: concurrency)
        self.store = store
        self.priority = priority
    }

    func setPaused(_ paused: Bool) {
        let mode: ThumbnailLoadScheduler<Key>.RunMode = paused ? .paused : .active
        let effects = scheduler.setRunMode(mode) { [cache, failed] key in
            cache.contains(key) || failed.contains(key)
        }
        apply(effects)
    }

    func image(for key: Key) -> CGImage? { cache.value(for: key) }
    var cachedBytes: Int { cache.totalCost }
    /// Nothing is loading or draining: whatever is still missing on screen will not arrive unless asked for again.
    var isIdle: Bool { scheduler.isIdle }
    func isFailed(_ key: Key) -> Bool { failed.contains(key) }
    func isResolved(_ key: Key) -> Bool { cache.contains(key) || failed.contains(key) }

    /// Replaces the wish list, most wanted first.
    func want(_ keys: [Key]) {
        let effects = scheduler.setWanted(keys) { [cache, failed] key in
            cache.contains(key) || failed.contains(key)
        }
        apply(effects)
    }

    /// A new folder: forget everything. Draining tasks still release their scheduler slots on exit.
    func reset() {
        generation &+= 1
        let effects = scheduler.cancelAll()
        apply(effects)
        failed = []
        pending = []
        ticker?.stop()
        ticker = nil
        cache.removeAll()
    }

    /// Background tab or memory pressure: cancel active decodes and drop decoded pixel buffers; disk cache stays warm.
    func shedMemory() {
        generation &+= 1
        let effects = scheduler.cancelAll()
        apply(effects)
        pending = []
        ticker?.stop()
        ticker = nil
        cache.removeAll()
    }

    /// Memory pressure while visible: keep only the specified thumbnail keys in RAM.
    func trim(retaining keys: Set<Key>) {
        cache.retain(keys)
    }

    private func apply(_ effects: [ThumbnailLoadScheduler<Key>.Effect]) {
        for effect in effects {
            switch effect {
            case .startDisk(let key, let token):
                startDisk(key, token: token)
            case .startCold(let key, let token):
                startCold(key, token: token)
            case .cancel(_, let token):
                tasks[token]?.cancel()
            }
        }
    }

    private func startDisk(_ key: Key, token: ThumbnailLoadScheduler<Key>.WorkToken) {
        let gen = generation
        let store = store
        let sourceAtLeast = sourceAtLeast
        let space = Space(value: (batchHost?.window?.colorSpace ?? NSScreen.main?.colorSpace)?.cgColorSpace)
        let task = Task.detached(priority: priority) { [weak self] in
            let result = Self.loadDisk(key, store: store, sourceAtLeast: sourceAtLeast, space: space)
            await self?.finishedDisk(key, token: token, generation: gen, result: result)
        }
        tasks[token] = task
    }

    private func startCold(_ key: Key, token: ThumbnailLoadScheduler<Key>.WorkToken) {
        let gen = generation
        let store = store
        let sourceAtLeast = sourceAtLeast
        let space = Space(value: (batchHost?.window?.colorSpace ?? NSScreen.main?.colorSpace)?.cgColorSpace)
        let task = Task.detached(priority: priority) { [weak self] in
            let result = Self.loadCold(key, store: store, sourceAtLeast: sourceAtLeast, space: space)
            await self?.finishedCold(key, token: token, generation: gen, result: result)
        }
        tasks[token] = task
    }

    private func finishedDisk(
        _ key: Key,
        token: ThumbnailLoadScheduler<Key>.WorkToken,
        generation taskGeneration: UInt64,
        result: DiskResult
    ) {
        tasks.removeValue(forKey: token)
        let outcome: ThumbnailLoadScheduler<Key>.DiskOutcome
        if taskGeneration == generation {
            switch result {
            case .exact(let image):
                cache.insert(image, cost: image.width * image.height * 4, for: key)
                notify(key)
                outcome = .hit
            case .placeholder(let edge, let image):
                let placeholderKey = Key(frame: key.frame, edge: edge)
                if !cache.contains(placeholderKey) {
                    cache.insert(image, cost: image.width * image.height * 4, for: placeholderKey)
                    notify(placeholderKey)
                }
                outcome = .miss
            case .miss:
                outcome = .miss
            }
        } else {
            outcome = .miss
        }
        let effects = scheduler.finishDisk(key: key, id: token.id, outcome: outcome) { [cache, failed] k in
            cache.contains(k) || failed.contains(k)
        }
        apply(effects)
    }

    private func finishedCold(
        _ key: Key,
        token: ThumbnailLoadScheduler<Key>.WorkToken,
        generation taskGeneration: UInt64,
        result: ColdResult
    ) {
        tasks.removeValue(forKey: token)
        if taskGeneration == generation {
            switch result {
            case .loaded(let image):
                cache.insert(image, cost: image.width * image.height * 4, for: key)
                notify(key)
            case .failed:
                failed.insert(key)
                notify(key)
            case .cancelled:
                break
            }
        }
        let effects = scheduler.finishCold(key: key, id: token.id) { [cache, failed] k in
            cache.contains(k) || failed.contains(k)
        }
        apply(effects)
    }

    private func notify(_ key: Key) {
        guard let host = batchHost else {
            onResolved?(key)
            return
        }
        pending.append(key)
        guard ticker == nil else { return }
        let ticker = FlushTicker { [weak self] in self?.flush() }
        // Without a window there is no display to follow: tell at once.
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

    private nonisolated static func loadDisk(
        _ key: Key,
        store: DiskThumbnailCache,
        sourceAtLeast: Int?,
        space: Space
    ) -> DiskResult {
        let f = key.frame
        let variant = sourceAtLeast.map { "source\($0)" } ?? ""
        if let hit = store.thumbnail(path: f.url.path, size: f.fileSize, modified: f.modified, longEdge: key.edge, variant: variant) {
            if let ready = hit.image.displayReady(hit.orientation, in: space.value) {
                return .exact(ready)
            }
            return .miss
        }
        guard !Task.isCancelled else { return .miss }

        // Downscale a larger disk-cached tier instead of re-decoding a full-frame source file (e.g. JXL).
        let minSourceEdge = sourceAtLeast ?? 0
        let largerEdges = GridThumbnailTier.allCases
            .map(\.longEdge)
            .filter { $0 > key.edge && $0 >= minSourceEdge }
            .sorted()
        for largerEdge in largerEdges {
            guard !Task.isCancelled else { return .miss }
            if let hit = store.thumbnail(path: f.url.path, size: f.fileSize, modified: f.modified, longEdge: largerEdge, variant: "") {
                let preserveAlpha = hit.image.hasAlphaChannel
                if let scaled = hit.image.downscaled(longEdge: key.edge, preserveAlpha: preserveAlpha),
                   let ready = scaled.displayReady(hit.orientation, in: space.value) {
                    let orientation = hit.orientation
                    Task.detached(priority: .utility) {
                        store.store(scaled, orientation: orientation, path: f.url.path, size: f.fileSize,
                                    modified: f.modified, longEdge: key.edge, variant: variant, preserveAlpha: preserveAlpha)
                    }
                    return .exact(ready)
                }
            }
        }

        // Serve a smaller disk-cached tier as an immediate placeholder while the primary tier cold-decodes.
        if sourceAtLeast == nil {
            let smallerEdges = GridThumbnailTier.allCases
                .map(\.longEdge)
                .filter { $0 < key.edge }
                .sorted(by: >)
            for smallerEdge in smallerEdges {
                guard !Task.isCancelled else { return .miss }
                if let hit = store.thumbnail(path: f.url.path, size: f.fileSize, modified: f.modified, longEdge: smallerEdge, variant: ""),
                   let ready = hit.image.displayReady(hit.orientation, in: space.value) {
                    return .placeholder(edge: smallerEdge, image: ready)
                }
            }
        }

        return .miss
    }

    private nonisolated static func loadCold(
        _ key: Key,
        store: DiskThumbnailCache,
        sourceAtLeast: Int?,
        space: Space
    ) -> ColdResult {
        guard !Task.isCancelled else { return .cancelled }
        let token = Perf.begin(.gridThumbnail)
        defer { Perf.end(token) }
        let f = key.frame
        let variant = sourceAtLeast.map { "source\($0)" } ?? ""
        guard let source = try? PreviewSource.open(f.url, isRaw: f.isRaw) else {
            return .failed
        }
        guard !Task.isCancelled else { return .cancelled }
        guard let decoded = try? decode(source, edge: key.edge, sourceAtLeast: sourceAtLeast) else {
            return .failed
        }
        let imageToStore = decoded.image
        let orientation = decoded.orientation
        let preserveAlpha = decoded.hasAlpha
        // Always persist a completed decode off the cold slot so scrolling back hits the disk cache.
        Task.detached(priority: .utility) {
            store.store(imageToStore, orientation: orientation, path: f.url.path, size: f.fileSize,
                        modified: f.modified, longEdge: key.edge, variant: variant, preserveAlpha: preserveAlpha)
        }
        guard let ready = decoded.image.displayReady(decoded.orientation, in: space.value) else {
            return .failed
        }
        return .loaded(ready)
    }

    private nonisolated static func decode(_ source: PreviewSource, edge: Int, sourceAtLeast: Int?) throws(PreviewError) -> DecodedPreview {
        if let sourceAtLeast { return try source.decodeGrid(longEdge: edge, sourceAtLeast: sourceAtLeast) }
        return try source.decodeGrid(longEdge: edge)
    }
}

/// A display link that fires once, at the next refresh of the screen the view is on, and then stops, so nothing
/// runs while no thumbnail is waiting (idle CPU stays at the P-09 value).
@MainActor
final class FlushTicker: NSObject {
    private static let fallbackDelay: DispatchTimeInterval = .milliseconds(60)
    private let action: @MainActor () -> Void
    private var link: CADisplayLink?
    private var fallback: DispatchWorkItem?

    init(action: @escaping @MainActor () -> Void) { self.action = action }

    /// False when the view has no window yet.
    func start(on view: NSView) -> Bool {
        guard let window = view.window else { return false }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.fire() }
        }
        fallback = work
        if window.isVisible, window.screen != nil, window.occlusionState.contains(.visible) {
            let link = view.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
            // Guard against a display link stalling while a tab window transitions on screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fallbackDelay, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
        return true
    }

    func stop() {
        link?.invalidate()
        link = nil
        fallback?.cancel()
        fallback = nil
    }

    @objc private func tick() {
        stop()
        action()
    }

    private func fire() {
        stop()
        action()
    }
}
