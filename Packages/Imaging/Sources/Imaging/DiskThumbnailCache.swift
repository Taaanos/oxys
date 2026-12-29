import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Small decoded previews kept on disk so a frame can be shown at once while the full preview loads, and so
/// Grid never re-reads the RAW (M-04). Entries are keyed by path, size and modification date (a changed file
/// misses), live in the caches directory (never the photo folder, G-7) and are evicted least recently used
/// first once the total passes the cap.
public final class DiskThumbnailCache: Sendable {
    // SAFETY: `CGImage` and stored value fields are immutable once constructed.
    public struct Thumbnail: @unchecked Sendable {
        public let image: CGImage
        public let orientation: CGImagePropertyOrientation
    }

    private enum TrimState {
        case counting(writes: Int)
        case scheduled
    }

    private struct State {
        var trim: TrimState = .counting(writes: 0)
        /// Files whose use date was set in this session. A hit sets it once: reading the same file again in an hour
        /// changes nothing the eviction can use, and each write is a file-system call in a loader slot (P-08).
        var touched: Set<String> = []
    }

    public let directory: URL
    public let byteCap: Int
    private let state = Mutex(State())
    private let trimQueue = DispatchQueue(label: "com.thanosam.Oxys.thumbnail-trim", qos: .utility)

    /// `directory` is created on demand. `byteCap` defaults to 2 GB (M-04 open question 2).
    public init(directory: URL, byteCap: Int = 2 << 30) {
        self.directory = directory
        self.byteCap = byteCap
    }

    /// `~/Library/Caches/<bundle id>/<subdirectory>` (defaults to `thumbnails`, ADR-007).
    public static func standardDirectory(bundleID: String, subdirectory: String = "thumbnails") -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent(subdirectory, isDirectory: true)
    }

    /// `variant` names a different way of making the same edge (V-20: a 160 px strip thumbnail scaled from a real
    /// preview, not taken from the camera's padded one), so the two never share an entry. Empty for Grid's.
    public func fileURL(path: String, size: Int, modified: Date, longEdge: Int, variant: String = "") -> URL {
        let key = "\(path)|\(size)|\(modified.timeIntervalSince1970)|\(longEdge)" + (variant.isEmpty ? "" : "|\(variant)")
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".jpg")
    }

    /// True when a thumbnail file exists on disk.
    public func contains(path: String, size: Int, modified: Date, longEdge: Int, variant: String = "") -> Bool {
        FileManager.default.fileExists(atPath: fileURL(path: path, size: size, modified: modified, longEdge: longEdge, variant: variant).path)
    }

    /// The cached thumbnail, or nil on a miss. A hit counts as a use for eviction.
    public func thumbnail(path: String, size: Int, modified: Date, longEdge: Int, variant: String = "") -> Thumbnail? {
        let file = fileURL(path: path, size: size, modified: modified, longEdge: longEdge, variant: variant)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let raw = props?[kCGImagePropertyOrientation] as? UInt32
        touchOnce(file)
        return Thumbnail(image: image, orientation: raw.flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up)
    }

    private func touchOnce(_ file: URL) {
        let first = state.withLock { $0.touched.insert(file.path).inserted }
        if first { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) }
    }

    /// Stores `image` (stored unrotated, with the orientation still to apply). Writes PNG bytes when alpha must be
    /// preserved and JPEG otherwise; Image I/O sniffs the format by content. Failures are silent.
    public func store(_ image: CGImage, orientation: CGImagePropertyOrientation, path: String, size: Int,
                      modified: Date, longEdge: Int, variant: String = "", preserveAlpha: Bool? = nil) {
        let usePNG = preserveAlpha ?? image.hasAlphaChannel
        let file = fileURL(path: path, size: size, modified: modified, longEdge: longEdge, variant: variant)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = NSMutableData()
        let uti = (usePNG ? UTType.png : UTType.jpeg).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(data, uti, 1, nil) else { return }
        var props: [CFString: Any] = [kCGImagePropertyOrientation: orientation.rawValue]
        if !usePNG {
            props[kCGImageDestinationLossyCompressionQuality] = 0.85
        }
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        try? (data as Data).write(to: file, options: .atomic)
        let due = state.withLock { state -> Bool in
            // A new file carries today's date, so it counts as used in this session.
            state.touched.insert(file.path)
            switch state.trim {
            case .scheduled:
                return false
            case .counting(let writes):
                if writes + 1 >= 64 {
                    state.trim = .scheduled
                    return true
                }
                state.trim = .counting(writes: writes + 1)
                return false
            }
        }
        if due { scheduleTrim() }
    }

    /// Lists the whole folder, which is slow for tens of thousands of files, so it runs on its own utility queue
    /// and never in a loader slot (P-08). At most one is waiting or running at a time.
    private func scheduleTrim() {
        trimQueue.async { [self] in
            trim()
            state.withLock { $0.trim = .counting(writes: 0) }
        }
    }

    /// Returns when every trim started so far has finished (tests).
    func waitForTrim() { trimQueue.sync {} }

    /// Deletes the least recently used files until the total is within the cap.
    public func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        var entries: [(url: URL, date: Date, size: Int)] = files.compactMap { url in
            guard url.pathExtension == "jpg", let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > byteCap else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > byteCap {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    /// Deletes every thumbnail (V-23). Only `.jpg` files directly in `directory` go; the folder itself and
    /// anything beside it stay. Safe while loads run: a read of a removed file is a miss and the thumbnail is
    /// built again. Returns the bytes freed.
    @discardableResult
    public func clear() -> Int {
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return 0 }
        var freed = 0
        for url in files where url.pathExtension == "jpg" {
            let size = (try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        state.withLock { state in
            if case .counting = state.trim { state.trim = .counting(writes: 0) }
            state.touched.removeAll()
        }
        return freed
    }

    public var totalBytes: Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
