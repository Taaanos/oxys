import CryptoKit
import Darwin
import Foundation

/// Options that affect the bytes written for a prepared AirDrop share file.
public struct AirDropShareOptions: Equatable, Hashable, Sendable {
    public let format: ExportFormat
    public let quality: Double
    public let removePrivate: Bool

    public init(format: ExportFormat, quality: Double? = nil, removePrivate: Bool = false) {
        self.format = format
        let raw = quality ?? Self.defaultQuality(for: format)
        self.quality = min(max(raw, 0.50), 1.0)
        self.removePrivate = removePrivate
    }

    public static func defaultQuality(for format: ExportFormat) -> Double {
        format.developedFormat?.defaultQuality ?? 0.92
    }

    /// Quantized quality for cache keying. Embedded JPEGs are never re-encoded, so quality is normalized to `0`.
    public var normalizedQualityMilli: Int {
        format == .embeddedJPEG ? 0 : Int((quality * 1000).rounded())
    }
}

/// Cache key capturing source identity, sidecar metadata state, format, quality, and privacy mode.
public struct AirDropShareCacheKey: Equatable, Hashable, Sendable {
    public let sourcePath: String
    public let sourceSize: Int64
    public let sourceModifiedNanoseconds: Int64
    public let sidecarPath: String?
    public let sidecarSize: Int64?
    public let sidecarModifiedNanoseconds: Int64?
    public let format: ExportFormat
    public let qualityMilli: Int
    public let removePrivate: Bool

    public init(
        sourcePath: String,
        sourceSize: Int64,
        sourceModifiedNanoseconds: Int64,
        sidecarPath: String?,
        sidecarSize: Int64?,
        sidecarModifiedNanoseconds: Int64?,
        format: ExportFormat,
        qualityMilli: Int,
        removePrivate: Bool
    ) {
        self.sourcePath = sourcePath
        self.sourceSize = sourceSize
        self.sourceModifiedNanoseconds = sourceModifiedNanoseconds
        self.sidecarPath = sidecarPath
        self.sidecarSize = sidecarSize
        self.sidecarModifiedNanoseconds = sidecarModifiedNanoseconds
        self.format = format
        self.qualityMilli = qualityMilli
        self.removePrivate = removePrivate
    }

    /// Builds a cache key from on-disk metadata. Returns `nil` if the source file cannot be inspected.
    public static func make(sourceURL: URL, sidecarURL: URL?, options: AirDropShareOptions) -> AirDropShareCacheKey? {
        guard let sourceMeta = fileStamp(for: sourceURL) else { return nil }
        let sidecarMeta = sidecarURL.flatMap(fileStamp(for:))
        return AirDropShareCacheKey(
            sourcePath: sourceURL.standardizedFileURL.path,
            sourceSize: sourceMeta.size,
            sourceModifiedNanoseconds: sourceMeta.modifiedNanoseconds,
            sidecarPath: sidecarMeta == nil ? nil : sidecarURL?.standardizedFileURL.path,
            sidecarSize: sidecarMeta?.size,
            sidecarModifiedNanoseconds: sidecarMeta?.modifiedNanoseconds,
            format: options.format,
            qualityMilli: options.normalizedQualityMilli,
            removePrivate: options.removePrivate
        )
    }

    /// Deterministic 24-character hex digest used as the subdirectory name for a cached file.
    public var digest: String {
        let canonical = [
            sourcePath,
            String(sourceSize),
            String(sourceModifiedNanoseconds),
            sidecarPath ?? "",
            sidecarSize.map(String.init) ?? "",
            sidecarModifiedNanoseconds.map(String.init) ?? "",
            format.rawValue,
            String(qualityMilli),
            removePrivate ? "1" : "0",
        ].joined(separator: "\0")
        let hash = SHA256.hash(data: Data(canonical.utf8))
        return hash.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private struct FileStamp {
        let size: Int64
        let modifiedNanoseconds: Int64
    }

    private static func fileStamp(for url: URL) -> FileStamp? {
        // Use attributesOfItem rather than URL.resourceValues to avoid stale cached stamps on reused URL instances.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              let modified = attrs[.modificationDate] as? Date
        else { return nil }
        let nanos = Int64((modified.timeIntervalSince1970 * 1_000_000_000).rounded())
        return FileStamp(size: size, modifiedNanoseconds: nanos)
    }
}

/// Session-scoped disk cache for prepared AirDrop files (ADR-007, ADR-022).
///
/// Each file lives in `<root>/session-<sessionID>/<digest>/<stem>.<ext>` so AirDrop always displays the original
/// filename without collisions across merged folders. Old sessions are pruned on the next launch past a grace window
/// because `sharingd` reads shared URLs asynchronously after the picker returns.
public final class AirDropShareCache: Sendable {
    public let rootDirectory: URL
    public let sessionID: String
    public let sessionDirectory: URL
    public let byteCap: Int

    public init(rootDirectory: URL, sessionID: String = UUID().uuidString, byteCap: Int = 512 << 20) {
        self.rootDirectory = rootDirectory
        self.sessionID = sessionID
        self.sessionDirectory = rootDirectory.appendingPathComponent("session-\(sessionID)", isDirectory: true)
        self.byteCap = max(0, byteCap)
    }

    /// `~/Library/Caches/<bundle id>/airdrop-share`.
    public static func standardRootDirectory(bundleID: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("airdrop-share", isDirectory: true)
    }

    /// Returns the cached URL on a hit and updates its modification date for LRU eviction.
    public func cachedURL(for key: AirDropShareCacheKey, stem: String, ext: String) -> URL? {
        let target = entryDirectory(for: key).appendingPathComponent("\(stem).\(ext)")
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        touch(target)
        return target
    }

    /// Creates a hidden staging directory inside the active session directory.
    public func makeStagingDirectory() throws -> URL {
        let dir = sessionDirectory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Atomically installs `stagedFile` at `<session>/<digest>/<stem>.<ext>` without replacing an existing entry.
    public func store(stagedFile: URL, for key: AirDropShareCacheKey, stem: String, ext: String) throws -> URL {
        let folder = entryDirectory(for: key)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(stem).\(ext)")
        if renamex_np(stagedFile.path, target.path, UInt32(RENAME_EXCL)) == 0 {
            touch(target)
            return target
        }
        let code = errno
        if code == EEXIST {
            try? FileManager.default.removeItem(at: stagedFile)
            touch(target)
            return target
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// Evicts oldest cache entries in the current session until total bytes fit within `byteCap`.
    /// Entries whose digest is in `protectedDigests` are never evicted during the active batch.
    public func trim(excluding protectedDigests: Set<String> = []) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: sessionDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        struct Entry {
            let url: URL
            let digest: String
            let bytes: Int
            let modified: Date
        }

        var entries: [Entry] = []
        var total = 0
        for child in children {
            let name = child.lastPathComponent
            if name.hasPrefix(".staging-") { continue }
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let info = directoryStats(for: child)
            total += info.bytes
            entries.append(Entry(url: child, digest: name, bytes: info.bytes, modified: info.latestModified))
        }

        guard total > byteCap else { return }
        let evictable = entries
            .filter { !protectedDigests.contains($0.digest) }
            .sorted { $0.modified < $1.modified }

        for entry in evictable where total > byteCap {
            try? fm.removeItem(at: entry.url)
            total -= entry.bytes
        }
    }

    /// Removes sibling session directories (and stale staging folders in the current session) older than `gracePeriod`.
    /// Returns the number of bytes freed.
    @discardableResult
    public func prunePreviousSessions(olderThan gracePeriod: TimeInterval = 600, now: Date = Date()) -> Int {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-gracePeriod)
        var freed = 0

        if let stagingChildren = try? fm.contentsOfDirectory(at: sessionDirectory, includingPropertiesForKeys: nil, options: []) {
            for child in stagingChildren where child.lastPathComponent.hasPrefix(".staging-") {
                let stats = directoryStats(for: child)
                if stats.latestModified < cutoff {
                    try? fm.removeItem(at: child)
                    freed += stats.bytes
                }
            }
        }

        guard let children = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil, options: []) else {
            return freed
        }
        let currentName = sessionDirectory.lastPathComponent
        for child in children where child.lastPathComponent != currentName {
            let stats = directoryStats(for: child)
            if stats.latestModified < cutoff {
                try? fm.removeItem(at: child)
                freed += stats.bytes
            }
        }
        return freed
    }

    /// Total bytes occupied by all regular files under `rootDirectory`.
    public var totalBytes: Int {
        directoryStats(for: rootDirectory).bytes
    }

    /// Deletes all cached AirDrop files under `rootDirectory` and returns the bytes freed.
    @discardableResult
    public func clear() -> Int {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil, options: []) else {
            return 0
        }
        var freed = 0
        for child in children {
            freed += directoryStats(for: child).bytes
            try? fm.removeItem(at: child)
        }
        return freed
    }

    private func entryDirectory(for key: AirDropShareCacheKey) -> URL {
        sessionDirectory.appendingPathComponent(key.digest, isDirectory: true)
    }

    private func touch(_ url: URL) {
        let now = Date()
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: parent.path)
    }

    private func directoryStats(for url: URL) -> (bytes: Int, latestModified: Date) {
        let fm = FileManager.default
        let dirModified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        var latest = dirModified
        var bytes = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else {
            return (0, latest)
        }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if let modified = values.contentModificationDate, modified > latest {
                latest = modified
            }
            if values.isRegularFile == true, let size = values.fileSize {
                bytes += size
            }
        }
        return (bytes, latest)
    }
}
