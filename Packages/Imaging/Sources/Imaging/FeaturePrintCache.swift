import CryptoKit
import Darwin
import Diagnostics
import Foundation
import os
import Synchronization

/// Result of a bulk feature-print cache lookup (B-59).
public struct CacheLookupResult: Sendable {
    public let hits: [FeaturePrintKey: FeatureVector]
    /// Deduplicated keys absent from the cache, preserving first-seen input order.
    public let misses: [FeaturePrintKey]

    public init(hits: [FeaturePrintKey: FeatureVector], misses: [FeaturePrintKey]) {
        self.hits = hits
        self.misses = misses
    }
}

/// Indexed binary packfile cache for L2-normalized `Float16` feature vectors (B-59, ADR-007, ADR-020).
///
/// Packfile layout (`featureprints.oxfp`, all integers little-endian):
/// - Header (32 B): magic `"OXFP0001"` (8 B), version `UInt32 = 1` (4 B), flags `UInt32 = 0` (4 B), reserved (16 B).
/// - Payload (`32..<indexOffset`): concatenated little-endian `Float16` vectors (`dimension * 2` B each).
/// - Index (`indexOffset..<(fileSize - 48)`): `entryCount` packed 56-byte records:
///   keyDigest (32 B SHA-256), payloadOffset (8 B), dimension (4 B), visionRevision (4 B), lastUsedSeq (8 B).
/// - Footer (48 B): indexOffset (8 B), entryCount (8 B), nextSeq (8 B), indexChecksum (8 B),
///   footerChecksum (8 B), magic `"OXFPEND1"` (8 B).
public final class FeaturePrintCache: Sendable {
    public static let defaultByteCap = 256 * 1024 * 1024
    public static let packfileName = "featureprints.oxfp"

    private static let headerSize = 32
    private static let entrySize = 56
    private static let footerSize = 48
    private static let formatVersion: UInt32 = 1
    private static let headerMagic: [UInt8] = Array("OXFP0001".utf8)
    private static let footerMagic: [UInt8] = Array("OXFPEND1".utf8)
    private static let maxDimension: UInt32 = 65_536
    private static let deadByteThresholdFloor = 1 << 20

    private struct KeyDigest: Hashable, Sendable {
        let w0: UInt64
        let w1: UInt64
        let w2: UInt64
        let w3: UInt64

        init(key: FeaturePrintKey) {
            var hasher = SHA256()
            let pathBytes = Array(key.path.utf8)
            var pathCountLE = UInt64(pathBytes.count).littleEndian
            withUnsafeBytes(of: &pathCountLE) { hasher.update(bufferPointer: $0) }
            if !pathBytes.isEmpty {
                pathBytes.withUnsafeBytes { hasher.update(bufferPointer: $0) }
            }
            var sizeLE = Int64(key.fileSize).littleEndian
            withUnsafeBytes(of: &sizeLE) { hasher.update(bufferPointer: $0) }
            let rawTime = key.modified.timeIntervalSince1970
            let normalizedTime = rawTime == 0 ? 0.0 : rawTime
            var timeLE = normalizedTime.bitPattern.littleEndian
            withUnsafeBytes(of: &timeLE) { hasher.update(bufferPointer: $0) }
            var revLE = Int64(key.visionRevision).littleEndian
            withUnsafeBytes(of: &revLE) { hasher.update(bufferPointer: $0) }

            let digest = Array(hasher.finalize())
            self.w0 = Self.readUInt64LE(digest, at: 0)
            self.w1 = Self.readUInt64LE(digest, at: 8)
            self.w2 = Self.readUInt64LE(digest, at: 16)
            self.w3 = Self.readUInt64LE(digest, at: 24)
        }

        init(bytes: UnsafeRawBufferPointer, offset: Int) {
            self.w0 = FeaturePrintCache.readUInt64LE(bytes, at: offset)
            self.w1 = FeaturePrintCache.readUInt64LE(bytes, at: offset + 8)
            self.w2 = FeaturePrintCache.readUInt64LE(bytes, at: offset + 16)
            self.w3 = FeaturePrintCache.readUInt64LE(bytes, at: offset + 24)
        }

        func write(to dest: inout [UInt8], at offset: Int) {
            FeaturePrintCache.writeUInt64LE(w0, into: &dest, at: offset)
            FeaturePrintCache.writeUInt64LE(w1, into: &dest, at: offset + 8)
            FeaturePrintCache.writeUInt64LE(w2, into: &dest, at: offset + 16)
            FeaturePrintCache.writeUInt64LE(w3, into: &dest, at: offset + 24)
        }

        private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
            var value: UInt64 = 0
            for i in 0..<8 {
                value |= UInt64(bytes[offset + i]) << (i * 8)
            }
            return value
        }
    }

    private struct IndexEntry: Sendable {
        let digest: KeyDigest
        let payloadOffset: UInt64
        let dimension: UInt32
        let visionRevision: UInt32
        var lastUsedSeq: UInt64

        var payloadBytes: Int { Int(dimension) * MemoryLayout<Float16>.size }
    }

    private struct FileFingerprint: Equatable, Sendable {
        let inode: UInt64
        let size: UInt64
        let mtimeSec: Int
        let mtimeNSec: Int
    }

    private struct State: Sendable {
        var loaded = false
        var fingerprint: FileFingerprint?
        var entries: [KeyDigest: IndexEntry] = [:]
        var nextSeq: UInt64 = 1
        var fileSize: UInt64 = 0
        var lruDirty = false
    }

    public let directory: URL
    public let byteCap: Int
    public var packfileURL: URL { directory.appendingPathComponent(Self.packfileName) }

    private let state = Mutex(State())

    /// `~/Library/Caches/<bundleID>/featureprints/` (ADR-007).
    public static func standardDirectory(bundleID: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("featureprints", isDirectory: true)
    }

    public init(directory: URL, byteCap: Int = defaultByteCap) {
        self.directory = directory
        self.byteCap = max(0, byteCap)
    }

    public var totalBytes: Int {
        guard let fp = statFile(path: packfileURL.path) else { return 0 }
        return Int(fp.size)
    }

    public var entryCount: Int {
        state.withLock { s in
            syncIndexIfNeeded(&s)
            return s.entries.count
        }
    }

    /// Separates cached hits from misses in a single bulk index scan.
    /// Reads matched payloads in ascending offset order for sequential disk I/O.
    public func lookup(keys: [FeaturePrintKey]) -> CacheLookupResult {
        guard !keys.isEmpty else { return CacheLookupResult(hits: [:], misses: []) }

        return Perf.measure(.similarityCacheRead) {
            var uniqueKeys: [FeaturePrintKey] = []
            var seen = Set<FeaturePrintKey>()
            uniqueKeys.reserveCapacity(keys.count)
            for key in keys where seen.insert(key).inserted {
                uniqueKeys.append(key)
            }

            let matched: [(key: FeaturePrintKey, digest: KeyDigest, entry: IndexEntry)]
            let initialMisses: [FeaturePrintKey]

            let scanOutcome: (matched: [(key: FeaturePrintKey, digest: KeyDigest, entry: IndexEntry)], misses: [FeaturePrintKey], hasFile: Bool) =
                state.withLock { s in
                    syncIndexIfNeeded(&s)
                    guard s.fingerprint != nil else {
                        return ([], uniqueKeys, false)
                    }
                    var found: [(key: FeaturePrintKey, digest: KeyDigest, entry: IndexEntry)] = []
                    var missing: [FeaturePrintKey] = []
                    found.reserveCapacity(uniqueKeys.count)
                    for key in uniqueKeys {
                        let digest = KeyDigest(key: key)
                        if let entry = s.entries[digest],
                           key.visionRevision >= 0,
                           entry.visionRevision == UInt32(key.visionRevision) {
                            found.append((key, digest, entry))
                        } else {
                            missing.append(key)
                        }
                    }
                    return (found, missing, true)
                }

            guard scanOutcome.hasFile else {
                return CacheLookupResult(hits: [:], misses: uniqueKeys)
            }

            matched = scanOutcome.matched
            initialMisses = scanOutcome.misses
            guard !matched.isEmpty else {
                return CacheLookupResult(hits: [:], misses: initialMisses)
            }

            let sortedMatches = matched.sorted { $0.entry.payloadOffset < $1.entry.payloadOffset }
            let fd = open(packfileURL.path, O_RDONLY)
            guard fd >= 0 else {
                state.withLock { s in resetState(&s) }
                return CacheLookupResult(hits: [:], misses: uniqueKeys)
            }
            defer { close(fd) }

            var hits: [FeaturePrintKey: FeatureVector] = [:]
            hits.reserveCapacity(sortedMatches.count)
            var hitDigests: [KeyDigest] = []
            hitDigests.reserveCapacity(sortedMatches.count)
            var misses = initialMisses

            for item in sortedMatches {
                let byteLen = item.entry.payloadBytes
                var buffer = Data(count: byteLen)
                let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
                    guard let base = raw.baseAddress else { return false }
                    return Self.preadAll(fd: fd, into: base, count: byteLen, offset: off_t(item.entry.payloadOffset))
                }
                if ok, let vector = FeatureVector(rawFloat16Data: buffer) {
                    hits[item.key] = vector
                    hitDigests.append(item.digest)
                } else {
                    misses.append(item.key)
                }
            }

            if !hitDigests.isEmpty {
                state.withLock { s in
                    for digest in hitDigests {
                        if var entry = s.entries[digest] {
                            entry.lastUsedSeq = s.nextSeq
                            s.nextSeq &+= 1
                            s.entries[digest] = entry
                            s.lruDirty = true
                        }
                    }
                }
            }

            return CacheLookupResult(hits: hits, misses: misses)
        }
    }

    public func store(_ vector: FeatureVector, for key: FeaturePrintKey) {
        store([(key: key, vector: vector)])
    }

    /// Persists a batch of feature vectors, invalidating stale Vision revisions and enforcing `byteCap` by LRU.
    public func store(_ items: [(key: FeaturePrintKey, vector: FeatureVector)]) {
        guard !items.isEmpty else { return }

        // Deduplicate keeping the last vector for each key.
        var lastByKey: [FeaturePrintKey: FeatureVector] = [:]
        var orderedKeys: [FeaturePrintKey] = []
        lastByKey.reserveCapacity(items.count)
        orderedKeys.reserveCapacity(items.count)
        for item in items {
            guard item.key.visionRevision >= 0,
                  item.key.visionRevision <= Int(UInt32.max),
                  item.vector.dimension >= 1,
                  item.vector.dimension <= Int(Self.maxDimension)
            else { continue }
            if lastByKey[item.key] == nil {
                orderedKeys.append(item.key)
            }
            lastByKey[item.key] = item.vector
        }
        guard !orderedKeys.isEmpty else { return }

        let batch: [(key: FeaturePrintKey, digest: KeyDigest, vector: FeatureVector)] = orderedKeys.compactMap { key in
            guard let vector = lastByKey[key] else { return nil }
            return (key, KeyDigest(key: key), vector)
        }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        state.withLock { s in
            syncIndexIfNeeded(&s)

            let incomingRevisions = Set(batch.map { UInt32($0.key.visionRevision) })
            let hadStaleRevision = s.entries.values.contains { !incomingRevisions.contains($0.visionRevision) }
            if hadStaleRevision {
                s.entries = s.entries.filter { incomingRevisions.contains($0.value.visionRevision) }
            }

            let newPayloadBytes = batch.reduce(0) { $0 + $1.vector.byteCount }
            var mergedEntries = s.entries
            for item in batch {
                // Placeholder offset; assigned on append or compaction.
                mergedEntries[item.digest] = IndexEntry(
                    digest: item.digest,
                    payloadOffset: 0,
                    dimension: UInt32(item.vector.dimension),
                    visionRevision: UInt32(item.key.visionRevision),
                    lastUsedSeq: s.nextSeq
                )
                s.nextSeq &+= 1
            }

            let livePayloadBytes = mergedEntries.values.reduce(0) { $0 + $1.payloadBytes }
            let projectedIndexBytes = mergedEntries.count * Self.entrySize
            let projectedAppendSize = Int(s.fileSize) + newPayloadBytes + projectedIndexBytes + Self.footerSize
            let oldPayloadRegion = max(0, Int(s.fileSize) - Self.headerSize)
            let projectedDeadBytes = max(0, oldPayloadRegion + newPayloadBytes - livePayloadBytes)
            let deadThreshold = max(Self.deadByteThresholdFloor, byteCap / 4)

            let canAppend = s.fingerprint != nil
                && !hadStaleRevision
                && s.fileSize >= UInt64(Self.headerSize)
                && projectedAppendSize <= byteCap
                && projectedDeadBytes <= deadThreshold

            if canAppend {
                let appendOffset = s.fileSize
                if appendBatch(state: &s, batch: batch, appendOffset: appendOffset) {
                    return
                }
            }

            compactLocked(state: &s, keepingVisionRevisions: incomingRevisions, additions: batch)
        }
    }

    /// Forces atomic packfile compaction, optionally retaining only `keepingVisionRevision`.
    public func compact(keepingVisionRevision: Int? = nil) {
        let revisions: Set<UInt32>?
        if let rev = keepingVisionRevision {
            guard rev >= 0, rev <= Int(UInt32.max) else {
                _ = clear()
                return
            }
            revisions = [UInt32(rev)]
        } else {
            revisions = nil
        }

        state.withLock { s in
            syncIndexIfNeeded(&s)
            guard s.fingerprint != nil else { return }
            compactLocked(state: &s, keepingVisionRevisions: revisions, additions: [])
        }
    }

    /// Deletes the packfile and any leftover temp files in `directory`. Returns bytes freed.
    @discardableResult
    public func clear() -> Int {
        state.withLock { s in
            var freed = 0
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) {
                for url in files {
                    let name = url.lastPathComponent
                    if name == Self.packfileName || name.hasPrefix(Self.packfileName + ".tmp.") {
                        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        if (try? fm.removeItem(at: url)) != nil {
                            freed += size
                        }
                    }
                }
            }
            resetState(&s)
            s.loaded = true
            return freed
        }
    }

    // MARK: - Private Storage Operations

    private func resetState(_ s: inout State) {
        s.loaded = false
        s.fingerprint = nil
        s.entries.removeAll()
        s.nextSeq = 1
        s.fileSize = 0
        s.lruDirty = false
    }

    private func syncIndexIfNeeded(_ s: inout State) {
        guard let currentFP = statFile(path: packfileURL.path) else {
            if s.fingerprint != nil || !s.entries.isEmpty {
                resetState(&s)
            }
            s.loaded = true
            return
        }

        if s.loaded, s.fingerprint == currentFP {
            return
        }

        loadIndex(from: packfileURL.path, fingerprint: currentFP, into: &s)
    }

    private func loadIndex(from path: String, fingerprint: FileFingerprint, into s: inout State) {
        resetState(&s)
        s.loaded = true

        let minSize = UInt64(Self.headerSize + Self.footerSize)
        guard fingerprint.size >= minSize else {
            OxysLog.similarity.warning("FeaturePrintCache packfile truncated (\(fingerprint.size, privacy: .public) B); treating as empty.")
            return
        }

        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var header = [UInt8](repeating: 0, count: Self.headerSize)
        let headerOK = header.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return Self.preadAll(fd: fd, into: base, count: Self.headerSize, offset: 0)
        }
        guard headerOK,
              Array(header[0..<8]) == Self.headerMagic,
              Self.readUInt32LE(header, at: 8) == Self.formatVersion
        else {
            OxysLog.similarity.warning("FeaturePrintCache header validation failed; treating as empty.")
            return
        }

        let footerOffset = fingerprint.size - UInt64(Self.footerSize)
        var footer = [UInt8](repeating: 0, count: Self.footerSize)
        let footerOK = footer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return Self.preadAll(fd: fd, into: base, count: Self.footerSize, offset: off_t(footerOffset))
        }
        guard footerOK, Array(footer[40..<48]) == Self.footerMagic else {
            OxysLog.similarity.warning("FeaturePrintCache footer magic mismatch; treating as empty.")
            return
        }

        let expectedFooterChecksum = Self.checksum64(footer[0..<32])
        let storedFooterChecksum = Self.readUInt64LE(footer, at: 32)
        guard expectedFooterChecksum == storedFooterChecksum else {
            OxysLog.similarity.warning("FeaturePrintCache footer checksum mismatch; treating as empty.")
            return
        }

        let indexOffset = Self.readUInt64LE(footer, at: 0)
        let countU64 = Self.readUInt64LE(footer, at: 8)
        let nextSeq = Self.readUInt64LE(footer, at: 16)
        let storedIndexChecksum = Self.readUInt64LE(footer, at: 24)

        guard indexOffset >= UInt64(Self.headerSize),
              indexOffset <= footerOffset
        else {
            OxysLog.similarity.warning("FeaturePrintCache index offset out of bounds; treating as empty.")
            return
        }

        let indexByteCount = footerOffset - indexOffset
        let (expectedIndexBytes, mulOverflow) = countU64.multipliedReportingOverflow(by: UInt64(Self.entrySize))
        guard !mulOverflow, expectedIndexBytes == indexByteCount,
              indexByteCount <= UInt64(Int.max),
              countU64 <= UInt64(Int.max)
        else {
            OxysLog.similarity.warning("FeaturePrintCache index size mismatch; treating as empty.")
            return
        }

        var indexBytes = Data(count: Int(indexByteCount))
        if indexByteCount > 0 {
            let indexOK = indexBytes.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                return Self.preadAll(fd: fd, into: base, count: Int(indexByteCount), offset: off_t(indexOffset))
            }
            guard indexOK else {
                OxysLog.similarity.warning("FeaturePrintCache failed reading index; treating as empty.")
                return
            }
        }

        let expectedIndexChecksum = Self.checksum64(indexBytes)
        guard expectedIndexChecksum == storedIndexChecksum else {
            OxysLog.similarity.warning("FeaturePrintCache index checksum mismatch; treating as empty.")
            return
        }

        var entries: [KeyDigest: IndexEntry] = [:]
        entries.reserveCapacity(Int(countU64))
        var maxSeq = nextSeq
        var valid = true

        indexBytes.withUnsafeBytes { raw in
            let count = Int(countU64)
            for i in 0..<count {
                let offset = i * Self.entrySize
                let digest = KeyDigest(bytes: raw, offset: offset)
                let payloadOffset = Self.readUInt64LE(raw, at: offset + 32)
                let dimension = Self.readUInt32LE(raw, at: offset + 40)
                let revision = Self.readUInt32LE(raw, at: offset + 44)
                let lastUsedSeq = Self.readUInt64LE(raw, at: offset + 48)

                guard dimension >= 1, dimension <= Self.maxDimension else {
                    valid = false
                    return
                }
                let payloadBytes = UInt64(dimension) * UInt64(MemoryLayout<Float16>.size)
                let (endOffset, addOverflow) = payloadOffset.addingReportingOverflow(payloadBytes)
                guard !addOverflow,
                      payloadOffset >= UInt64(Self.headerSize),
                      endOffset <= indexOffset
                else {
                    valid = false
                    return
                }

                entries[digest] = IndexEntry(
                    digest: digest,
                    payloadOffset: payloadOffset,
                    dimension: dimension,
                    visionRevision: revision,
                    lastUsedSeq: lastUsedSeq
                )
                if lastUsedSeq >= maxSeq {
                    maxSeq = lastUsedSeq &+ 1
                }
            }
        }

        guard valid else {
            OxysLog.similarity.warning("FeaturePrintCache index entry validation failed; treating as empty.")
            return
        }

        s.fingerprint = fingerprint
        s.entries = entries
        s.nextSeq = max(1, maxSeq)
        s.fileSize = fingerprint.size
        s.lruDirty = false
    }

    private func appendBatch(
        state s: inout State,
        batch: [(key: FeaturePrintKey, digest: KeyDigest, vector: FeatureVector)],
        appendOffset: UInt64
    ) -> Bool {
        let fd = open(packfileURL.path, O_WRONLY | O_APPEND)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var payloadBlob = Data()
        payloadBlob.reserveCapacity(batch.reduce(0) { $0 + $1.vector.byteCount })

        var updatedEntries = s.entries
        var cursor = appendOffset
        var nextSeq = s.nextSeq

        for item in batch {
            let bytes = item.vector.rawFloat16Data()
            updatedEntries[item.digest] = IndexEntry(
                digest: item.digest,
                payloadOffset: cursor,
                dimension: UInt32(item.vector.dimension),
                visionRevision: UInt32(item.key.visionRevision),
                lastUsedSeq: nextSeq
            )
            nextSeq &+= 1
            payloadBlob.append(bytes)
            cursor += UInt64(bytes.count)
        }

        let indexData = encodeIndex(Array(updatedEntries.values))
        let footerData = encodeFooter(indexOffset: cursor, entryCount: updatedEntries.count, nextSeq: nextSeq, indexData: indexData)

        let wrotePayload = payloadBlob.withUnsafeBytes { raw in
            raw.baseAddress.map { Self.writeAll(fd: fd, from: $0, count: raw.count) } ?? true
        }
        let wroteIndex = indexData.withUnsafeBytes { raw in
            raw.baseAddress.map { Self.writeAll(fd: fd, from: $0, count: raw.count) } ?? true
        }
        let wroteFooter = footerData.withUnsafeBytes { raw in
            raw.baseAddress.map { Self.writeAll(fd: fd, from: $0, count: raw.count) } ?? true
        }

        guard wrotePayload, wroteIndex, wroteFooter, fsync(fd) == 0 else {
            return false
        }

        s.entries = updatedEntries
        s.nextSeq = nextSeq
        s.lruDirty = false
        if let fp = statFile(path: packfileURL.path) {
            s.fingerprint = fp
            s.fileSize = fp.size
        } else {
            s.fingerprint = nil
            s.fileSize = 0
        }
        return true
    }

    private func compactLocked(
        state s: inout State,
        keepingVisionRevisions: Set<UInt32>?,
        additions: [(key: FeaturePrintKey, digest: KeyDigest, vector: FeatureVector)]
    ) {
        enum CandidateSource {
            case existing(offset: UInt64)
            case new(vector: FeatureVector)
        }
        struct Candidate {
            let digest: KeyDigest
            let dimension: UInt32
            let revision: UInt32
            let lastUsedSeq: UInt64
            let source: CandidateSource

            var totalBytes: Int { Int(dimension) * MemoryLayout<Float16>.size + FeaturePrintCache.entrySize }
        }

        var byDigest: [KeyDigest: Candidate] = [:]
        byDigest.reserveCapacity(s.entries.count + additions.count)

        for (digest, entry) in s.entries {
            if let allowed = keepingVisionRevisions, !allowed.contains(entry.visionRevision) {
                continue
            }
            byDigest[digest] = Candidate(
                digest: digest,
                dimension: entry.dimension,
                revision: entry.visionRevision,
                lastUsedSeq: entry.lastUsedSeq,
                source: .existing(offset: entry.payloadOffset)
            )
        }

        var nextSeq = s.nextSeq
        for item in additions {
            byDigest[item.digest] = Candidate(
                digest: item.digest,
                dimension: UInt32(item.vector.dimension),
                revision: UInt32(item.key.visionRevision),
                lastUsedSeq: nextSeq,
                source: .new(vector: item.vector)
            )
            nextSeq &+= 1
        }

        // Keep most recently used entries within byteCap.
        let sorted = byDigest.values.sorted { lhs, rhs in
            if lhs.lastUsedSeq != rhs.lastUsedSeq {
                return lhs.lastUsedSeq > rhs.lastUsedSeq
            }
            return lhs.digest.w0 > rhs.digest.w0
        }

        let overhead = Self.headerSize + Self.footerSize
        var used = overhead
        var kept: [Candidate] = []
        kept.reserveCapacity(sorted.count)
        for candidate in sorted {
            if used + candidate.totalBytes <= byteCap {
                kept.append(candidate)
                used += candidate.totalBytes
            }
        }

        if kept.isEmpty {
            try? FileManager.default.removeItem(at: packfileURL)
            resetState(&s)
            s.loaded = true
            return
        }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempURL = directory.appendingPathComponent("\(Self.packfileName).tmp.\(UUID().uuidString)")
        let writeFD = open(tempURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard writeFD >= 0 else { return }

        var cleanupTemp = true
        defer {
            close(writeFD)
            if cleanupTemp {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        let readFD: Int32
        if kept.contains(where: { if case .existing = $0.source { true } else { false } }) {
            readFD = open(packfileURL.path, O_RDONLY)
            if readFD < 0 { return }
        } else {
            readFD = -1
        }
        defer {
            if readFD >= 0 { close(readFD) }
        }

        let header = encodeHeader()
        let wroteHeader = header.withUnsafeBytes { raw in
            raw.baseAddress.map { Self.writeAll(fd: writeFD, from: $0, count: raw.count) } ?? false
        }
        guard wroteHeader else { return }

        var newEntries: [KeyDigest: IndexEntry] = [:]
        newEntries.reserveCapacity(kept.count)
        var cursor = UInt64(Self.headerSize)

        for candidate in kept {
            let payloadByteLen = Int(candidate.dimension) * MemoryLayout<Float16>.size
            let payloadData: Data
            switch candidate.source {
            case .new(let vector):
                payloadData = vector.rawFloat16Data()
            case .existing(let oldOffset):
                var buffer = Data(count: payloadByteLen)
                let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
                    guard let base = raw.baseAddress else { return false }
                    return Self.preadAll(fd: readFD, into: base, count: payloadByteLen, offset: off_t(oldOffset))
                }
                guard ok else { continue }
                payloadData = buffer
            }

            let wrote = payloadData.withUnsafeBytes { raw in
                raw.baseAddress.map { Self.writeAll(fd: writeFD, from: $0, count: raw.count) } ?? false
            }
            guard wrote else { return }

            newEntries[candidate.digest] = IndexEntry(
                digest: candidate.digest,
                payloadOffset: cursor,
                dimension: candidate.dimension,
                visionRevision: candidate.revision,
                lastUsedSeq: candidate.lastUsedSeq
            )
            cursor += UInt64(payloadData.count)
        }

        guard !newEntries.isEmpty else {
            try? FileManager.default.removeItem(at: packfileURL)
            resetState(&s)
            s.loaded = true
            return
        }

        let indexData = encodeIndex(Array(newEntries.values))
        let footerData = encodeFooter(indexOffset: cursor, entryCount: newEntries.count, nextSeq: nextSeq, indexData: indexData)

        let wroteIndex = indexData.withUnsafeBytes { raw in
            raw.baseAddress.map { Self.writeAll(fd: writeFD, from: $0, count: raw.count) } ?? true
        }
        let wroteFooter = footerData.withUnsafeBytes { raw in
            raw.baseAddress.map { Self.writeAll(fd: writeFD, from: $0, count: raw.count) } ?? true
        }
        guard wroteIndex, wroteFooter, fsync(writeFD) == 0 else { return }

        guard rename(tempURL.path, packfileURL.path) == 0 else { return }
        cleanupTemp = false

        s.entries = newEntries
        s.nextSeq = nextSeq
        s.lruDirty = false
        if let fp = statFile(path: packfileURL.path) {
            s.fingerprint = fp
            s.fileSize = fp.size
        } else {
            s.fingerprint = nil
            s.fileSize = 0
        }
    }

    // MARK: - Binary Encoding Helpers

    private func encodeHeader() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Self.headerSize)
        for i in 0..<8 { bytes[i] = Self.headerMagic[i] }
        Self.writeUInt32LE(Self.formatVersion, into: &bytes, at: 8)
        return bytes
    }

    private func encodeIndex(_ entries: [IndexEntry]) -> Data {
        var bytes = [UInt8](repeating: 0, count: entries.count * Self.entrySize)
        for (i, entry) in entries.enumerated() {
            let offset = i * Self.entrySize
            entry.digest.write(to: &bytes, at: offset)
            Self.writeUInt64LE(entry.payloadOffset, into: &bytes, at: offset + 32)
            Self.writeUInt32LE(entry.dimension, into: &bytes, at: offset + 40)
            Self.writeUInt32LE(entry.visionRevision, into: &bytes, at: offset + 44)
            Self.writeUInt64LE(entry.lastUsedSeq, into: &bytes, at: offset + 48)
        }
        return Data(bytes)
    }

    private func encodeFooter(indexOffset: UInt64, entryCount: Int, nextSeq: UInt64, indexData: Data) -> Data {
        var bytes = [UInt8](repeating: 0, count: Self.footerSize)
        Self.writeUInt64LE(indexOffset, into: &bytes, at: 0)
        Self.writeUInt64LE(UInt64(entryCount), into: &bytes, at: 8)
        Self.writeUInt64LE(nextSeq, into: &bytes, at: 16)
        Self.writeUInt64LE(Self.checksum64(indexData), into: &bytes, at: 24)
        Self.writeUInt64LE(Self.checksum64(bytes[0..<32]), into: &bytes, at: 32)
        for i in 0..<8 { bytes[40 + i] = Self.footerMagic[i] }
        return Data(bytes)
    }

    private static func checksum64<S: Collection>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        var hasher = SHA256()
        if let contiguous = bytes.withContiguousStorageIfAvailable({ buf in
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buf))
            return true
        }), contiguous {
            let digest = Array(hasher.finalize())
            return readUInt64LE(digest, at: 0)
        }
        let copy = Array(bytes)
        copy.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        let digest = Array(hasher.finalize())
        return readUInt64LE(digest, at: 0)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(bytes[offset + i]) << (i * 8)
        }
        return value
    }

    private static func readUInt32LE(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(bytes[offset + i]) << (i * 8)
        }
        return value
    }

    private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (i * 8)
        }
        return value
    }

    private static func readUInt64LE(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (i * 8)
        }
        return value
    }

    private static func writeUInt32LE(_ value: UInt32, into dest: inout [UInt8], at offset: Int) {
        for i in 0..<4 {
            dest[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8))
        }
    }

    private static func writeUInt64LE(_ value: UInt64, into dest: inout [UInt8], at offset: Int) {
        for i in 0..<8 {
            dest[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8))
        }
    }

    // MARK: - POSIX I/O Helpers

    private func statFile(path: String) -> FileFingerprint? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_size >= 0 else { return nil }
        return FileFingerprint(
            inode: UInt64(st.st_ino),
            size: UInt64(st.st_size),
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNSec: st.st_mtimespec.tv_nsec
        )
    }

    private static func preadAll(fd: Int32, into buffer: UnsafeMutableRawPointer, count: Int, offset: off_t) -> Bool {
        var total = 0
        while total < count {
            let n = pread(fd, buffer.advanced(by: total), count - total, offset + off_t(total))
            if n > 0 {
                total += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    private static func writeAll(fd: Int32, from buffer: UnsafeRawPointer, count: Int) -> Bool {
        var total = 0
        while total < count {
            let n = write(fd, buffer.advanced(by: total), count - total)
            if n > 0 {
                total += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}
