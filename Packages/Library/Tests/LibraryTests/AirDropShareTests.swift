import Foundation
import Imaging
import Synchronization
import Testing
@testable import Library

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("oxys-airdrop-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeFile(_ url: URL, contents: Data, modified: Date) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try contents.write(to: url)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
}

@Test func cacheHitInvalidationAndCleanFilenameLayout() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
    let cache = AirDropShareCache(rootDirectory: cacheDir, sessionID: "s1")

    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let t1 = Date(timeIntervalSince1970: 1_700_000_120)
    let folderA = root.appendingPathComponent("A", isDirectory: true)
    let folderB = root.appendingPathComponent("B", isDirectory: true)
    let rawA = folderA.appendingPathComponent("IMG_0001.ARW")
    let rawB = folderB.appendingPathComponent("IMG_0001.ARW")
    let sidecarA = folderA.appendingPathComponent("IMG_0001.xmp")

    try writeFile(rawA, contents: Data("raw-a".utf8), modified: t0)
    try writeFile(rawB, contents: Data("raw-b".utf8), modified: t0)
    try writeFile(sidecarA, contents: Data("<xmp/>".utf8), modified: t0)

    let heic80 = AirDropShareOptions(format: .developedHEIC, quality: 0.80, removePrivate: false)
    let keyA = try #require(AirDropShareCacheKey.make(sourceURL: rawA, sidecarURL: sidecarA, options: heic80))
    let keyB = try #require(AirDropShareCacheKey.make(sourceURL: rawB, sidecarURL: nil, options: heic80))
    #expect(keyA.digest != keyB.digest)

    let stagingA = try cache.makeStagingDirectory()
    let stagedA = stagingA.appendingPathComponent("IMG_0001.heic")
    try Data("heic-a".utf8).write(to: stagedA)
    let storedA = try cache.store(stagedFile: stagedA, for: keyA, stem: "IMG_0001", ext: "heic")
    try? FileManager.default.removeItem(at: stagingA)

    let stagingB = try cache.makeStagingDirectory()
    let stagedB = stagingB.appendingPathComponent("IMG_0001.heic")
    try Data("heic-b".utf8).write(to: stagedB)
    let storedB = try cache.store(stagedFile: stagedB, for: keyB, stem: "IMG_0001", ext: "heic")
    try? FileManager.default.removeItem(at: stagingB)

    // Clean original basename preserved despite distinct source folders.
    #expect(storedA.lastPathComponent == "IMG_0001.heic")
    #expect(storedB.lastPathComponent == "IMG_0001.heic")
    #expect(storedA != storedB)
    #expect(cache.cachedURL(for: keyA, stem: "IMG_0001", ext: "heic") == storedA)
    #expect(cache.cachedURL(for: keyB, stem: "IMG_0001", ext: "heic") == storedB)

    // Option changes produce distinct cache keys and miss.
    let heic90 = AirDropShareOptions(format: .developedHEIC, quality: 0.90, removePrivate: false)
    let heicPriv = AirDropShareOptions(format: .developedHEIC, quality: 0.80, removePrivate: true)
    let jpeg80 = AirDropShareOptions(format: .developedJPEG, quality: 0.80, removePrivate: false)
    for opt in [heic90, heicPriv, jpeg80] {
        let key = try #require(AirDropShareCacheKey.make(sourceURL: rawA, sidecarURL: sidecarA, options: opt))
        #expect(key.digest != keyA.digest)
        #expect(cache.cachedURL(for: key, stem: "IMG_0001", ext: opt.format.fileExtension) == nil)
    }

    // Embedded JPEG ignores quality differences.
    let emb1 = AirDropShareOptions(format: .embeddedJPEG, quality: 0.60, removePrivate: false)
    let emb2 = AirDropShareOptions(format: .embeddedJPEG, quality: 0.95, removePrivate: false)
    let embKey1 = try #require(AirDropShareCacheKey.make(sourceURL: rawA, sidecarURL: sidecarA, options: emb1))
    let embKey2 = try #require(AirDropShareCacheKey.make(sourceURL: rawA, sidecarURL: sidecarA, options: emb2))
    #expect(embKey1.digest == embKey2.digest)

    // Mutating sidecar mtime invalidates cache.
    try writeFile(sidecarA, contents: Data("<xmp>5</xmp>".utf8), modified: t1)
    let sidecarUpdatedKey = try #require(AirDropShareCacheKey.make(sourceURL: rawA, sidecarURL: sidecarA, options: heic80))
    #expect(sidecarUpdatedKey.digest != keyA.digest)
    #expect(cache.cachedURL(for: sidecarUpdatedKey, stem: "IMG_0001", ext: "heic") == nil)

    // Mutating source mtime invalidates cache.
    try writeFile(rawB, contents: Data("raw-b".utf8), modified: t1)
    let sourceUpdatedKey = try #require(AirDropShareCacheKey.make(sourceURL: rawB, sidecarURL: nil, options: heic80))
    #expect(sourceUpdatedKey.digest != keyB.digest)
    #expect(cache.cachedURL(for: sourceUpdatedKey, stem: "IMG_0001", ext: "heic") == nil)
}

@Test func prunePreviousSessionsHonorsGraceWindowAndClearFreesBytes() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_700_010_000)
    let oldTime = now.addingTimeInterval(-900) // 15 min ago -> pruned
    let recentTime = now.addingTimeInterval(-120) // 2 min ago -> kept

    let cache = AirDropShareCache(rootDirectory: root, sessionID: "active")
    let activeFile = cache.sessionDirectory.appendingPathComponent("digest-active/photo.heic")
    let staleSibling = root.appendingPathComponent("session-old/digest-old/old.heic")
    let recentSibling = root.appendingPathComponent("session-recent/digest-recent/recent.heic")
    let staleStaging = cache.sessionDirectory.appendingPathComponent(".staging-old/partial.heic")

    try writeFile(activeFile, contents: Data(repeating: 1, count: 100), modified: oldTime)
    try writeFile(staleSibling, contents: Data(repeating: 2, count: 250), modified: oldTime)
    try writeFile(recentSibling, contents: Data(repeating: 3, count: 150), modified: recentTime)
    try writeFile(staleStaging, contents: Data(repeating: 4, count: 50), modified: oldTime)

    // Ensure directory timestamps match intended ages so prune checks latestModified accurately.
    for dir in [staleSibling.deletingLastPathComponent(), staleSibling.deletingLastPathComponent().deletingLastPathComponent(),
                staleStaging.deletingLastPathComponent()] {
        try FileManager.default.setAttributes([.modificationDate: oldTime], ofItemAtPath: dir.path)
    }

    let freed = cache.prunePreviousSessions(olderThan: 600, now: now)
    #expect(freed == 300)
    #expect(FileManager.default.fileExists(atPath: activeFile.path))
    #expect(FileManager.default.fileExists(atPath: recentSibling.path))
    #expect(!FileManager.default.fileExists(atPath: staleSibling.path))
    #expect(!FileManager.default.fileExists(atPath: staleStaging.path))
    #expect(cache.totalBytes == 250)

    let cleared = cache.clear()
    #expect(cleared == 250)
    #expect(cache.totalBytes == 0)
}

@Test func lruEvictionProtectsActiveBatch() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let cache = AirDropShareCache(rootDirectory: root.appendingPathComponent("cache", isDirectory: true), sessionID: "lru", byteCap: 200)
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    func storeEntry(name: String, byteCount: Int, ageSeconds: TimeInterval) throws -> String {
        let src = root.appendingPathComponent("src-\(name).ARW")
        try writeFile(src, contents: Data(name.utf8), modified: base)
        let key = try #require(AirDropShareCacheKey.make(
            sourceURL: src,
            sidecarURL: nil,
            options: AirDropShareOptions(format: .developedHEIC)
        ))
        let staging = try cache.makeStagingDirectory()
        let file = staging.appendingPathComponent("\(name).heic")
        try Data(repeating: 9, count: byteCount).write(to: file)
        let stored = try cache.store(stagedFile: file, for: key, stem: name, ext: "heic")
        try? FileManager.default.removeItem(at: staging)
        let date = base.addingTimeInterval(ageSeconds)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: stored.path)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: stored.deletingLastPathComponent().path)
        return key.digest
    }

    let d1 = try storeEntry(name: "A", byteCount: 100, ageSeconds: 10) // oldest, protected
    let d2 = try storeEntry(name: "B", byteCount: 100, ageSeconds: 20) // second oldest, evictable
    let d3 = try storeEntry(name: "C", byteCount: 100, ageSeconds: 30) // newest, evictable

    cache.trim(excluding: [d1])
    #expect(FileManager.default.fileExists(atPath: cache.sessionDirectory.appendingPathComponent("\(d1)/A.heic").path))
    #expect(!FileManager.default.fileExists(atPath: cache.sessionDirectory.appendingPathComponent("\(d2)/B.heic").path))
    #expect(FileManager.default.fileExists(atPath: cache.sessionDirectory.appendingPathComponent("\(d3)/C.heic").path))
    #expect(cache.totalBytes == 200)
}

@Test func preparerMixedMediaRawPairsRepeatCacheAndCancellation() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let rawPairURL = root.appendingPathComponent("PAIR_0001.ARW")
    let jpegStandaloneURL = root.appendingPathComponent("JPEG_0002.JPG")
    let videoURL = root.appendingPathComponent("CLIP_0003.MOV")
    let brokenRawURL = root.appendingPathComponent("BROKEN_0004.ARW")

    try writeFile(rawPairURL, contents: Data("raw".utf8), modified: t0)
    try writeFile(jpegStandaloneURL, contents: Data("jpg".utf8), modified: t0)
    try writeFile(videoURL, contents: Data("mov".utf8), modified: t0)
    try writeFile(brokenRawURL, contents: Data("bad".utf8), modified: t0)

    let companion = Photo.Companion(
        url: root.appendingPathComponent("PAIR_0001.JPG"),
        format: .jpeg,
        fileSize: 100,
        modificationDate: t0
    )
    var pairPhoto = Photo(url: rawPairURL, format: .arw, fileSize: 3, modificationDate: t0)
    pairPhoto.companion = companion
    let jpegPhoto = Photo(url: jpegStandaloneURL, format: .jpeg, fileSize: 3, modificationDate: t0)
    let videoPhoto = Photo(url: videoURL, format: .mov, fileSize: 3, modificationDate: t0)
    let byURL = [rawPairURL: pairPhoto, jpegStandaloneURL: jpegPhoto, videoURL: videoPhoto]

    let items = AirDropSharePreparer.makeItems(for: [rawPairURL, jpegStandaloneURL, videoURL]) { byURL[$0] }
    #expect(items.count == 3)
    // RAW+JPEG pair always resolves to the RAW source URL.
    #expect(items[0].sourceURL == rawPairURL && items[0].isRaw)
    #expect(items[1].sourceURL == jpegStandaloneURL && !items[1].isRaw)
    #expect(items[2].sourceURL == videoURL && !items[2].isRaw)

    let cache = AirDropShareCache(rootDirectory: root.appendingPathComponent("cache"), sessionID: "prep")
    let options = AirDropShareOptions(format: .developedHEIC, quality: 0.80, removePrivate: false)
    let calls = Mutex(0)

    let fakeMaterialize: AirDropSharePreparer.RawMaterializer = { item, stagingDir, opt, _, _ in
        calls.withLock { $0 += 1 }
        if item.sourceURL.lastPathComponent == "BROKEN_0004.ARW" {
            throw ExportFailure.cannotDevelop("bad raw")
        }
        let stem = item.sourceURL.deletingPathExtension().lastPathComponent
        let out = stagingDir.appendingPathComponent("\(stem).\(opt.format.fileExtension)")
        try Data("heic-\(stem)".utf8).write(to: out)
        return out
    }

    // Cold cache: resolveImmediate returns nil.
    #expect(AirDropSharePreparer.resolveImmediate(items: items, options: options, cache: cache) == nil)

    // First prepare materializes RAW once and passes non-RAW through unchanged.
    let first = AirDropSharePreparer.prepare(items: items, options: options, cache: cache, materializeRaw: fakeMaterialize)
    #expect(!first.cancelled)
    #expect(first.failed.isEmpty)
    #expect(first.newlyPrepared == 1)
    #expect(first.cacheHits == 0)
    #expect(first.passedThrough == 2)
    #expect(first.outputURLs.count == 3)
    #expect(first.outputURLs[0].lastPathComponent == "PAIR_0001.heic")
    #expect(first.outputURLs[1] == jpegStandaloneURL)
    #expect(first.outputURLs[2] == videoURL)
    #expect(calls.withLock { $0 } == 1)

    // Warm cache: resolveImmediate succeeds and second prepare makes zero materializer calls.
    let immediate = AirDropSharePreparer.resolveImmediate(items: items, options: options, cache: cache)
    #expect(immediate == first.outputURLs)
    let second = AirDropSharePreparer.prepare(items: items, options: options, cache: cache, materializeRaw: fakeMaterialize)
    #expect(second.cacheHits == 1)
    #expect(second.newlyPrepared == 0)
    #expect(second.passedThrough == 2)
    #expect(calls.withLock { $0 } == 1)

    // Partial failure still delivers valid items.
    let brokenItem = AirDropShareItem(sourceURL: brokenRawURL, isRaw: true, sidecarURL: nil)
    let partial = AirDropSharePreparer.prepare(
        items: [brokenItem, items[0], items[1]],
        options: options,
        cache: cache,
        materializeRaw: fakeMaterialize
    )
    #expect(partial.failed.count == 1)
    #expect(partial.failed[0].name == "BROKEN_0004.ARW")
    #expect(partial.outputURLs.count == 2)
    #expect(partial.outputURLs[0].lastPathComponent == "PAIR_0001.heic")
    #expect(partial.outputURLs[1] == jpegStandaloneURL)

    // Cancellation stops before processing further items.
    let cancelCalls = Mutex(0)
    let cancelled = AirDropSharePreparer.prepare(
        items: [brokenItem, items[0]],
        options: options,
        cache: cache,
        isCancelled: { true },
        materializeRaw: { item, dir, opt, renderer, isCancelled in
            cancelCalls.withLock { $0 += 1 }
            return try fakeMaterialize(item, dir, opt, renderer, isCancelled)
        }
    )
    #expect(cancelled.cancelled)
    #expect(cancelled.outputURLs.isEmpty)
    #expect(cancelCalls.withLock { $0 } == 0)
}

@Test func seededCacheLifecycleSimulation() throws {
    struct SeededRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
    }

    let seed: UInt64 = 0xA12D_2026_0001
    var rng = SeededRNG(state: seed)
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }

    let cache = AirDropShareCache(rootDirectory: root.appendingPathComponent("cache"), sessionID: "sim", byteCap: 512)
    let formats: [ExportFormat] = [.developedHEIC, .developedJPEG, .embeddedJPEG]
    var sources: [URL] = []
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    for i in 0..<8 {
        let url = root.appendingPathComponent("IMG_\(i).ARW")
        try writeFile(url, contents: Data(repeating: UInt8(i), count: 16), modified: base)
        sources.append(url)
    }

    var versions = Array(repeating: 0, count: sources.count)

    let materializer: AirDropSharePreparer.RawMaterializer = { item, dir, opt, _, _ in
        let stem = item.sourceURL.deletingPathExtension().lastPathComponent
        let out = dir.appendingPathComponent("\(stem).\(opt.format.fileExtension)")
        try Data(repeating: 7, count: 120).write(to: out)
        return out
    }

    for step in 0..<200 {
        let action = rng.int(10)
        switch action {
        case 0...5:
            let count = 1 + rng.int(3)
            let items = (0..<count).map { _ in
                let idx = rng.int(sources.count)
                return AirDropShareItem(sourceURL: sources[idx], isRaw: true, sidecarURL: nil)
            }
            let format = formats[rng.int(formats.count)]
            let options = AirDropShareOptions(format: format, quality: 0.80, removePrivate: rng.int(2) == 1)
            let res = AirDropSharePreparer.prepare(items: items, options: options, cache: cache, materializeRaw: materializer)
            #expect(!res.cancelled, "seed=\(seed) step=\(step)")
            #expect(res.failed.isEmpty, "seed=\(seed) step=\(step)")
            #expect(res.outputURLs.count == items.count, "seed=\(seed) step=\(step)")
            for (item, out) in zip(items, res.outputURLs) {
                #expect(out.deletingPathExtension().lastPathComponent == item.sourceURL.deletingPathExtension().lastPathComponent,
                        "seed=\(seed) step=\(step)")
                #expect(out.pathExtension == format.fileExtension, "seed=\(seed) step=\(step)")
                #expect(FileManager.default.fileExists(atPath: out.path), "seed=\(seed) step=\(step)")
            }
        case 6...7:
            let idx = rng.int(sources.count)
            versions[idx] += 1
            let mtime = base.addingTimeInterval(TimeInterval(versions[idx]))
            try writeFile(sources[idx], contents: Data(repeating: UInt8(idx), count: 16 + versions[idx]), modified: mtime)
        case 8:
            _ = cache.prunePreviousSessions(olderThan: 600, now: base.addingTimeInterval(1000))
        default:
            _ = cache.clear()
            #expect(cache.totalBytes == 0, "seed=\(seed) step=\(step)")
        }
    }
}

@Test func shareDestinationAndStateProperties() {
    #expect(ShareDestination.airDrop.displayName == "AirDrop")
    #expect(ShareDestination.localSend.displayName == "LocalSend")

    let idle = AirDropShareState.idle
    #expect(!idle.isPreparing)
    #expect(!idle.isShowing)
    #expect(idle.destination == nil)

    let airDropPreparing = AirDropShareState.preparing(destination: .airDrop, format: .developedHEIC, done: 1, total: 3)
    #expect(airDropPreparing.isPreparing)
    #expect(airDropPreparing.isShowing)
    #expect(airDropPreparing.destination == .airDrop)

    let localSendPreparing = AirDropShareState.preparing(destination: .localSend, format: .developedJPEG, done: 2, total: 4)
    #expect(localSendPreparing.isPreparing)
    #expect(localSendPreparing.isShowing)
    #expect(localSendPreparing.destination == .localSend)

    let airDropFailed = AirDropShareState.failed(destination: .airDrop, message: "err", details: [])
    #expect(!airDropFailed.isPreparing)
    #expect(airDropFailed.isShowing)
    #expect(airDropFailed.destination == .airDrop)

    let localSendFailed = AirDropShareState.failed(destination: .localSend, message: "missing", details: [])
    #expect(!localSendFailed.isPreparing)
    #expect(localSendFailed.isShowing)
    #expect(localSendFailed.destination == .localSend)
}
