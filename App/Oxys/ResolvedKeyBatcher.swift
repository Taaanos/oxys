import AppKit
import CoreGraphics
import Library

/// Batches resolved thumbnail keys until the next display refresh so updates commit in one Core Animation transaction.
@MainActor
final class ResolvedKeyBatcher<Key> {
    weak var batchHost: NSView?
    var onResolved: ((Key) -> Void)?
    private var pending: [Key] = []
    private var ticker: FlushTicker?

    func enqueue(_ key: Key) {
        guard let host = batchHost else {
            onResolved?(key)
            return
        }
        pending.append(key)
        guard ticker == nil else { return }
        let ticker = FlushTicker { [weak self] in self?.flush() }
        // Without a window there is no display to follow: deliver immediately.
        guard ticker.start(on: host) else {
            flush()
            return
        }
        self.ticker = ticker
    }

    func flushIfNeeded() {
        guard !pending.isEmpty else { return }
        flush()
    }

    func clear() {
        pending = []
        ticker?.stop()
        ticker = nil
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
}

/// Shared lookup for primary and fallback cached thumbnail tiers across photo and video loaders.
@MainActor
enum ThumbnailCacheLookup {
    static func cachedEntry(
        isVideo: Bool,
        photoLoader: GridThumbnailLoader,
        videoLoader: VideoThumbnailLoader,
        primary: GridThumbnailLoader.Key,
        fallbacks: [GridThumbnailTier],
        makeKey: (Int) -> GridThumbnailLoader.Key
    ) -> (key: GridThumbnailLoader.Key, image: CGImage)? {
        let lookup: (GridThumbnailLoader.Key) -> CGImage? = isVideo
            ? { videoLoader.image(for: $0) }
            : { photoLoader.image(for: $0) }
        if let image = lookup(primary) { return (primary, image) }
        for fallback in fallbacks {
            let candidate = makeKey(fallback.longEdge)
            if let image = lookup(candidate) { return (candidate, image) }
        }
        return nil
    }
}
