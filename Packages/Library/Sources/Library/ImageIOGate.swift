import Foundation
import Metadata
import Sidecar
import Synchronization

/// Limits how many ImageIO opens of RAW and TIFF files run at the same time, across every reader (P-08 crash).
///
/// ImageIO hands these files to Apple's RawCamera plugin. The plugin keeps a shared `libcache` cache, and concurrent
/// opens can release a cached value twice in `_value_entry_release` (`EXC_BAD_ACCESS`), even with 8 threads.
/// Setting `limit: 1` strictly serializes RawCamera opens. Folder-open capture-time scanning now reads headers
/// directly (`CaptureTime.readDirect`) without ImageIO, so serializing the fallback path keeps folder open fast.
///
/// A task that waits is suspended, not blocked, so it does not hold a thread of the cooperative pool. Waiters go
/// first in, first out, so neither pass starves the other. A task that is cancelled while it waits still takes its
/// turn, as its read did before the gate existed.
final class ImageIOGate: Sendable {
    static let shared = ImageIOGate(limit: 1)

    private struct State {
        var running = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    let limit: Int
    private let state = Mutex(State())

    init(limit: Int) { self.limit = max(1, limit) }

    /// Runs `body` when fewer than `limit` bodies are running. `body` is synchronous on purpose: the slot is held
    /// for exactly one ImageIO call and is never held across a suspension.
    func run<T: Sendable>(_ body: @Sendable () -> T) async -> T {
        await acquire()
        defer { release() }
        return body()
    }

    /// Like `run`, but a file that does not go through RawCamera (`needed` false) skips the gate.
    func run<T: Sendable>(if needed: Bool, _ body: @Sendable () -> T) async -> T {
        needed ? await run(body) : body()
    }

    private func acquire() async {
        let free = state.withLock { state in
            guard state.running < limit else { return false }
            state.running += 1
            return true
        }
        if free { return }
        await withCheckedContinuation { continuation in
            // The slot may have been released between the check above and here.
            let granted = state.withLock { state in
                guard state.running >= limit else { state.running += 1; return true }
                state.waiting.append(continuation)
                return false
            }
            if granted { continuation.resume() }
        }
    }

    private func release() {
        let next = state.withLock { state in
            // A waiter takes over the slot, so `running` stays as it is.
            if state.waiting.isEmpty { state.running -= 1; return nil as CheckedContinuation<Void, Never>? }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}

extension PhotoFormat {
    /// True when ImageIO reads the file through Apple's RawCamera plugin. JPEG, HEIC, JXL, and videos do not use it.
    /// TIFF is counted too: it costs one gate check and the plugin's cache is the thing we protect.
    var readsThroughRawCamera: Bool {
        switch self {
        case .arw, .cr2, .cr3, .nef, .raf, .dng, .orf, .rw2, .pef, .tiff:
            true
        case .jpeg, .heic, .jxl, .mov, .mp4, .m4v:
            false
        }
    }
}

/// The metadata readers of a folder open; RAW and TIFF still reads share `ImageIOGate`.
enum GatedRead {
    static func mediaMetadata(of url: URL, format: PhotoFormat) async -> (captureTime: Date?, videoDuration: VideoDuration?) {
        switch format.mediaKind {
        case .photo:
            if let direct = CaptureTime.readDirect(from: url) { return (direct, nil) }
            let time = await ImageIOGate.shared.run(if: format.readsThroughRawCamera) { CaptureTime.readViaImageIO(from: url) }
            return (time, nil)
        case .video:
            let metadata = await CaptureTime.readVideoMetadata(from: url)
            return (metadata.captureTime, metadata.durationSeconds.flatMap(VideoDuration.init(seconds:)))
        }
    }

    /// Only a file without a sidecar whose format can hold XMP inside reaches ImageIO; the rest needs no slot.
    static func sidecar(of url: URL, format: PhotoFormat, index: SidecarIndex, naming: SidecarNaming) async -> SidecarReadResult {
        await ImageIOGate.shared.run(if: format.hasEmbeddedXMP && format.readsThroughRawCamera) {
            SidecarReader.read(photo: url, embeddedFallback: format.hasEmbeddedXMP, index: index, naming: naming)
        }
    }

    static func contentIdentifier(of url: URL, format: PhotoFormat) async -> ContentIdentifier? {
        let raw: String? = switch format {
        case .heic, .jpeg:
            LivePhotoMetadata.readStillContentIdentifier(from: url)
        case .mov:
            await LivePhotoMetadata.readVideoContentIdentifier(from: url)
        case .arw, .cr2, .cr3, .nef, .raf, .dng, .orf, .rw2, .pef, .tiff, .jxl, .mp4, .m4v:
            nil
        }
        return raw.flatMap(ContentIdentifier.init)
    }
}
