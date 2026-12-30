import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Imaging

private func key(_ n: Int, modified: Date = Date(timeIntervalSince1970: 0)) -> FrameKey {
    FrameKey(url: URL(fileURLWithPath: "/photos/\(n).arw"), modified: modified, isRaw: true)
}

// MARK: - ByteBudgetCache

@Test func cacheEvictsLeastRecentlyUsed() {
    var cache = ByteBudgetCache<Int, String>(budget: 30)
    cache.insert("a", cost: 10, for: 1)
    cache.insert("b", cost: 10, for: 2)
    cache.insert("c", cost: 10, for: 3)
    _ = cache.value(for: 1)             // 1 is now newest; 2 is oldest
    cache.insert("d", cost: 10, for: 4)
    #expect(!cache.contains(2))
    #expect(cache.contains(1) && cache.contains(3) && cache.contains(4))
    #expect(cache.totalCost == 30)
}

@Test func cacheNeverExceedsBudgetAndRefusesOversizedEntries() {
    var cache = ByteBudgetCache<Int, Int>(budget: 100)
    for i in 0..<1000 { cache.insert(i, cost: 7 + i % 13, for: i) }
    #expect(cache.totalCost <= 100)
    cache.insert(-1, cost: 101, for: -1)
    #expect(!cache.contains(-1))
    cache.budget = 20
    #expect(cache.totalCost <= 20)
    cache.insert(5, cost: 10, for: 5)
    cache.insert(6, cost: 10, for: 5)   // replacing a key does not double count
    #expect(cache.count <= 2)
}

@Test func cacheLRUOrderAcrossAccessRemovalAndBudgetShrink() {
    var cache = ByteBudgetCache<Int, String>(budget: 50)
    cache.insert("one", cost: 10, for: 1)
    cache.insert("two", cost: 10, for: 2)
    cache.insert("three", cost: 10, for: 3)
    cache.insert("four", cost: 10, for: 4)
    cache.insert("zero", cost: 0, for: 0)

    // Remove middle and tail, then touch head to make it newest.
    cache.remove(2)
    cache.remove(0)
    #expect(cache.value(for: 1) == "one")
    cache.insert("zero-again", cost: 0, for: 0)
    // Order from oldest to newest: 3, 4, 1, 0 (cost = 30).
    cache.retain([3, 4, 1, 0])
    cache.budget = 20
    #expect(!cache.contains(3))
    #expect(cache.contains(4) && cache.contains(1) && cache.contains(0))
    #expect(cache.totalCost == 20)

    // Shrinking to 0 evicts every entry including zero-cost ones when totalCost > 0.
    cache.budget = 0
    #expect(cache.totalCost == 0)
    #expect(!cache.contains(4) && !cache.contains(1))
    #expect(cache.contains(0))
    cache.remove(0)
    #expect(cache.count == 0)
}

@Test func cacheHandlesTenThousandPlusEntriesInLinearTime() {
    let clock = ContinuousClock()
    let start = clock.now
    var cache = ByteBudgetCache<Int, Int>(budget: 10_000)
    for i in 0..<10_000 {
        cache.insert(i, cost: 1, for: i)
    }
    for i in stride(from: 0, to: 10_000, by: 2) {
        #expect(cache.value(for: i) == i)
    }
    // Insert 20,000 more entries, triggering 20,000 LRU evictions.
    for i in 10_000..<30_000 {
        cache.insert(i, cost: 1, for: i)
    }
    #expect(cache.count == 10_000)
    #expect(cache.totalCost == 10_000)
    // Trigger compaction by shrinking from 10,000 down to 100.
    cache.budget = 100
    #expect(cache.count == 100)
    #expect(cache.totalCost == 100)
    for i in 29_900..<30_000 {
        #expect(cache.contains(i))
    }
    #expect(!cache.contains(29_899))
    let elapsed = start.duration(to: clock.now)
    #expect(elapsed < .seconds(2), "elapsed=\(elapsed)")
}

@Test func cacheValueSemanticsCopyIsIndependent() {
    var original = ByteBudgetCache<Int, String>(budget: 20)
    original.insert("a", cost: 10, for: 1)
    original.insert("b", cost: 10, for: 2)
    var copy = original
    copy.insert("c", cost: 10, for: 3)
    copy.remove(2)
    #expect(original.contains(1) && original.contains(2) && !original.contains(3))
    #expect(!copy.contains(1) && !copy.contains(2) && copy.contains(3))
}

// MARK: - PrefetchPlan

@Test func prefetchFavorsDirectionOfTravel() {
    let plan = PrefetchPlan()
    let forward = plan.indices(current: 10, count: 100, direction: .forward, slow: false)
    #expect(forward.first == 11)
    #expect(Set(forward) == [11, 12, 13, 14, 9, 8])
    let backward = plan.indices(current: 10, count: 100, direction: .backward, slow: false)
    #expect(backward.first == 9)
    #expect(Set(backward) == [9, 8, 7, 6, 11, 12])
}

@Test func prefetchClampsToTheFolderAndWidensWhenSlow() {
    let plan = PrefetchPlan()
    #expect(Set(plan.indices(current: 0, count: 3, direction: .forward, slow: false)) == [1, 2])
    #expect(plan.indices(current: 0, count: 0, direction: .forward, slow: false).isEmpty)
    #expect(plan.indices(current: 50, count: 100, direction: .forward, slow: true).count == 12)
}

// MARK: - FramePipeline

private actor Recorder {
    var loaded: [Int] = []
    var started: [Int] = []
    var cancelled: [Int] = []
    func started(_ n: Int) { started.append(n) }
    func loaded(_ n: Int) { loaded.append(n) }
    func cancelled(_ n: Int) { cancelled.append(n) }
}

private func number(_ key: FrameKey) -> Int { Int(key.url.deletingPathExtension().lastPathComponent)! }

private func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () async -> Bool) async -> Bool {
    let clock = ContinuousClock(), end = clock.now + timeout
    while !(await condition()), clock.now < end {
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

@Test func pipelineServesRepeatsFromCacheAndPrefetchesNeighbors() async throws {
    let recorder = Recorder()
    let pipeline = FramePipeline<Int>(budget: 1_000) { key in
        await recorder.loaded(number(key))
        return LoadedFrame(frame: number(key), cost: 10)
    }
    let first = try await pipeline.frame(for: key(5), prefetch: [key(6), key(7)])
    #expect(first == 5)
    // Prefetch runs in the background; wait for it.
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.isCached(key(6)))
    #expect(await pipeline.isCached(key(7)))
    let again = try await pipeline.frame(for: key(6), prefetch: [])
    #expect(again == 6)
    let counts = await recorder.loaded.reduce(into: [Int: Int]()) { $0[$1, default: 0] += 1 }
    #expect(counts.values.allSatisfy { $0 == 1 })
}

@Test func newerRequestCancelsStaleOnesBeforeTheyDecode() async throws {
    let recorder = Recorder()
    let started = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 10_000) { key in
        let n = number(key)
        await recorder.started(n)
        if n == 1 { started.continuation.yield() }
        do {
            if n == 1 {
                try await Task.sleep(for: .seconds(5))   // waits until cancelled
            }
            try Task.checkCancellation()
        } catch { await recorder.cancelled(n); throw error }
        await recorder.loaded(n)
        return LoadedFrame(frame: n, cost: 10)
    }
    let stale = Task { try await pipeline.frame(for: key(1), prefetch: []) }
    for await _ in started.stream { break }
    let newest = try await pipeline.frame(for: key(99), prefetch: [])
    #expect(newest == 99)
    #expect(try await stale.value == nil)        // superseded, so it reports nothing to show
    let loaded = await recorder.loaded
    #expect(!loaded.contains(1))
    #expect(await recorder.cancelled.contains(1))
    #expect(!(await pipeline.isCached(key(1))))
}

@Test func pipelineStaysWithinItsBudget() async throws {
    let pipeline = FramePipeline<Int>(budget: 100) { key in LoadedFrame(frame: number(key), cost: 30) }
    for n in 0..<200 { _ = try await pipeline.frame(for: key(n), prefetch: [key(n + 1), key(n + 2)]) }
    #expect(await pipeline.cachedBytes <= 100)
}

@Test func aChangedModificationDateMisses() async throws {
    let recorder = Recorder()
    let pipeline = FramePipeline<Int>(budget: 1_000) { key in
        await recorder.loaded(number(key))
        return LoadedFrame(frame: number(key), cost: 10)
    }
    _ = try await pipeline.frame(for: key(1), prefetch: [])
    _ = try await pipeline.frame(for: key(1, modified: Date(timeIntervalSince1970: 100)), prefetch: [])
    #expect(await recorder.loaded.count == 2)
}

@Test func failuresAreReportedNotCached() async throws {
    struct Boom: Error {}
    let pipeline = FramePipeline<Int>(budget: 1_000) { _ in throw Boom() }
    await #expect(throws: Boom.self) { _ = try await pipeline.frame(for: key(1), prefetch: []) }
    #expect(!(await pipeline.isCached(key(1))))
}

// MARK: - Quick frames (P-03)

@Test func aQuickFrameIsNotCachedAndTheFullFrameStillLoads() async throws {
    let pipeline = FramePipeline<Int>(budget: 1_000, quick: { key in -number(key) }) { key in
        LoadedFrame(frame: number(key), cost: 10)
    }
    #expect(await pipeline.quickFrame(for: key(3)) == -3)
    #expect(await pipeline.cachedBytes == 0)
    #expect(!(await pipeline.isCached(key(3))))
    #expect(try await pipeline.frame(for: key(3), prefetch: []) == 3)
}

@Test func thereIsNoQuickFrameForACachedOrLoadingPhotoOrWithoutALoader() async throws {
    let plain = FramePipeline<Int>(budget: 1_000) { key in LoadedFrame(frame: number(key), cost: 10) }
    #expect(await plain.quickFrame(for: key(1)) == nil)

    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 1_000, quick: { key in -number(key) }) { key in
        if number(key) == 2 {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        return LoadedFrame(frame: number(key), cost: 10)
    }
    _ = try await pipeline.frame(for: key(1), prefetch: [])
    #expect(await pipeline.quickFrame(for: key(1)) == nil)          // cached
    let loading = Task { try await pipeline.frame(for: key(2), prefetch: []) }
    for await _ in started.stream { break }
    #expect(await pipeline.quickFrame(for: key(2)) == nil)          // already running: waiting is cheaper
    release.continuation.finish()
    _ = try await loading.value
}

@Test func aQuickFrameStopsTheLoadsOfPhotosTheUserHasLeft() async throws {
    let recorder = Recorder()
    let started = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 10_000, quick: { key in -number(key) }) { key in
        let n = number(key)
        if n == 1 { started.continuation.yield() }
        do {
            try await Task.sleep(for: .seconds(5))
            try Task.checkCancellation()
        } catch { await recorder.cancelled(n); throw error }
        await recorder.loaded(n)
        return LoadedFrame(frame: n, cost: 10)
    }
    let behind = Task { try await pipeline.frame(for: key(1), prefetch: [key(2)]) }
    for await _ in started.stream { break }
    #expect(await pipeline.quickFrame(for: key(50)) == -50)
    #expect(try await behind.value == nil)
    #expect(await recorder.cancelled.contains(1))
    #expect(!(await recorder.loaded.contains(1)))
}

@Test func aFailingQuickLoadShowsNothingInsteadOfAnError() async {
    struct Boom: Error {}
    let pipeline = FramePipeline<Int>(budget: 1_000, quick: { _ in throw Boom() }) { key in
        LoadedFrame(frame: number(key), cost: 10)
    }
    #expect(await pipeline.quickFrame(for: key(1)) == nil)
}

@Test func theScreenSizeFrameIsAnExactFractionOfThePreview() {
    // 1/4 of 7,008 is 1,752, enough for a 1,920 px screen at 0.75 sharpness; a 2,560 px screen needs 1/2.
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 7008, drawableLongEdge: 1920) == 4)
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 7008, drawableLongEdge: 2560) == 2)
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 5760, drawableLongEdge: 2560) == 2)
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 5760, drawableLongEdge: 800) == 8)
    // A rounded-up fraction, so an odd size never falls under the exact scale.
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 6001, drawableLongEdge: 2560) == 2)
}

@Test func thereIsNoScreenSizeFrameWhenNoCheapFractionCoversTheScreen() {
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 5760, drawableLongEdge: 3840) == 2)    // exactly 0.75
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 5000, drawableLongEdge: 3840) == nil)
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 960, drawableLongEdge: 2560) == nil)
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 6000, drawableLongEdge: 0) == nil)
    #expect(ScreenSizePolicy.subsampleFactor(sourceLongEdge: 0, drawableLongEdge: 1920) == nil)
}

// MARK: - DiskThumbnailCache

private func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-cache-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func solidImage(_ width: Int, _ height: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

@Test func diskCacheRoundTripsAndKeysOnSizeAndDate() throws {
    let dir = tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = DiskThumbnailCache(directory: dir.appendingPathComponent("t"))
    let date = Date(timeIntervalSince1970: 1_000)
    cache.store(solidImage(64, 40), orientation: .right, path: "/p/a.arw", size: 123, modified: date, longEdge: 64)
    let hit = try #require(cache.thumbnail(path: "/p/a.arw", size: 123, modified: date, longEdge: 64))
    #expect(hit.image.width == 64 && hit.image.height == 40)
    #expect(hit.orientation == .right)
    #expect(cache.thumbnail(path: "/p/a.arw", size: 124, modified: date, longEdge: 64) == nil)
    #expect(cache.thumbnail(path: "/p/a.arw", size: 123, modified: date.addingTimeInterval(1), longEdge: 64) == nil)
    #expect(cache.thumbnail(path: "/p/a.arw", size: 123, modified: date, longEdge: 128) == nil)
}

@Test func diskCachePreservesAlphaInPNGThumbnails() throws {
    let dir = tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = DiskThumbnailCache(directory: dir.appendingPathComponent("t"))
    let date = Date(timeIntervalSince1970: 2_000)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.clear(CGRect(x: 0, y: 0, width: 16, height: 16))
    ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.8, blue: 0.4, alpha: 0.5))
    ctx.fill(CGRect(x: 8, y: 0, width: 8, height: 16))
    let alphaImg = ctx.makeImage()!

    cache.store(alphaImg, orientation: .left, path: "/p/a.jxl", size: 456, modified: date, longEdge: 16)
    #expect(cache.contains(path: "/p/a.jxl", size: 456, modified: date, longEdge: 16))
    let hit = try #require(cache.thumbnail(path: "/p/a.jxl", size: 456, modified: date, longEdge: 16))
    #expect(hit.orientation == .left)
    #expect(hit.image.hasAlphaChannel)
    let data = try #require(hit.image.dataProvider?.data as Data?)
    let bpr = hit.image.bytesPerRow
    // Alpha byte (last in RGBA) is 0 on left half and ~128 on right half.
    #expect(data[3] == 0)
    #expect(abs(Int(data[12 * 4 + 3]) - 128) <= 4)
    #expect(data[bpr + 3] == 0)
    #expect(cache.clear() > 0)
    #expect(!cache.contains(path: "/p/a.jxl", size: 456, modified: date, longEdge: 16))
}

@Test func diskCacheTrimsLeastRecentlyUsedFirst() throws {
    let dir = tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = DiskThumbnailCache(directory: dir.appendingPathComponent("t"), byteCap: 1)
    let date = Date(timeIntervalSince1970: 1_000)
    for n in 0..<3 {
        cache.store(solidImage(32, 32), orientation: .up, path: "/p/\(n).arw", size: n, modified: date, longEdge: 32)
        let file = cache.fileURL(path: "/p/\(n).arw", size: n, modified: date, longEdge: 32)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(n - 10))], ofItemAtPath: file.path)
    }
    #expect(cache.totalBytes > 0)
    // Touch the oldest by reading it in a later session (a file stored in this session counts as used already),
    // then trim to one file's worth.
    let later = DiskThumbnailCache(directory: cache.directory)
    _ = later.thumbnail(path: "/p/0.arw", size: 0, modified: date, longEdge: 32)
    let one = try #require(try FileManager.default.attributesOfItem(
        atPath: cache.fileURL(path: "/p/0.arw", size: 0, modified: date, longEdge: 32).path)[.size] as? Int)
    let capped = DiskThumbnailCache(directory: cache.directory, byteCap: one + one / 2)
    capped.trim()
    #expect(capped.thumbnail(path: "/p/0.arw", size: 0, modified: date, longEdge: 32) != nil)   // recently used
    #expect(capped.thumbnail(path: "/p/1.arw", size: 1, modified: date, longEdge: 32) == nil)
    #expect(capped.thumbnail(path: "/p/2.arw", size: 2, modified: date, longEdge: 32) == nil)
}

@Test func aHitSetsTheUseDateOncePerSession() throws {
    let dir = tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let date = Date(timeIntervalSince1970: 1_000)
    DiskThumbnailCache(directory: dir.appendingPathComponent("t"))
        .store(solidImage(32, 32), orientation: .up, path: "/p/a.arw", size: 1, modified: date, longEdge: 32)
    let cache = DiskThumbnailCache(directory: dir.appendingPathComponent("t"))
    let file = cache.fileURL(path: "/p/a.arw", size: 1, modified: date, longEdge: 32)
    func modified() throws -> Date { try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) }
    let old = Date(timeIntervalSince1970: 5_000)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
    _ = cache.thumbnail(path: "/p/a.arw", size: 1, modified: date, longEdge: 32)
    let first = try modified()
    #expect(first > old)
    // The second hit in the same session leaves the date alone, until `clear` starts the session over.
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
    _ = cache.thumbnail(path: "/p/a.arw", size: 1, modified: date, longEdge: 32)
    #expect(try modified() == old)
}

@Test func theTrimRunsOnItsOwnQueueAfterEvery64Writes() throws {
    let dir = tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = DiskThumbnailCache(directory: dir.appendingPathComponent("t"), byteCap: 1)
    let date = Date(timeIntervalSince1970: 1_000)
    for n in 0..<63 {
        cache.store(solidImage(16, 16), orientation: .up, path: "/p/\(n).arw", size: n, modified: date, longEdge: 16)
    }
    cache.waitForTrim()
    #expect(try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).count == 63)
    cache.store(solidImage(16, 16), orientation: .up, path: "/p/63.arw", size: 63, modified: date, longEdge: 16)
    cache.waitForTrim()
    #expect(try FileManager.default.contentsOfDirectory(atPath: cache.directory.path).isEmpty)
}

@Test func diskCacheClearRemovesOnlyThumbnailsAndKeepsWorking() throws {
    let dir = tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let decoyBeside = dir.appendingPathComponent("keep.jpg")
    try Data([9]).write(to: decoyBeside)
    let cache = DiskThumbnailCache(directory: dir.appendingPathComponent("t"))
    let date = Date(timeIntervalSince1970: 1_000)
    for n in 0..<3 {
        cache.store(solidImage(32, 32), orientation: .up, path: "/p/\(n).arw", size: n, modified: date, longEdge: 32)
    }
    let before = cache.totalBytes
    #expect(before > 0)
    #expect(cache.clear() == before)
    #expect(cache.totalBytes == 0)
    #expect(cache.thumbnail(path: "/p/0.arw", size: 0, modified: date, longEdge: 32) == nil)
    #expect(FileManager.default.fileExists(atPath: decoyBeside.path))
    // It fills again, and clearing an absent folder is harmless.
    cache.store(solidImage(32, 32), orientation: .up, path: "/p/0.arw", size: 0, modified: date, longEdge: 32)
    #expect(cache.thumbnail(path: "/p/0.arw", size: 0, modified: date, longEdge: 32) != nil)
    try FileManager.default.removeItem(at: cache.directory)
    #expect(cache.clear() == 0)
}

@Test func diskCacheNeverWritesIntoThePhotoFolder() throws {
    let photos = tempDirectory(), caches = tempDirectory()
    defer { try? FileManager.default.removeItem(at: photos); try? FileManager.default.removeItem(at: caches) }
    try Data([1, 2, 3]).write(to: photos.appendingPathComponent("a.arw"))
    let before = try FileManager.default.contentsOfDirectory(atPath: photos.path)
    let cache = DiskThumbnailCache(directory: caches.appendingPathComponent("t"))
    cache.store(solidImage(16, 16), orientation: .up, path: photos.appendingPathComponent("a.arw").path, size: 3,
                modified: .now, longEdge: 16)
    #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path) == before)
    #expect(!cache.directory.path.hasPrefix(photos.path))
    #expect(DiskThumbnailCache.standardDirectory(bundleID: "com.thanosam.Oxys").path.contains("/Library/Caches/com.thanosam.Oxys/"))
}

@Test func loadsInFlightTakeTheirWorkingMemoryOutOfTheCache() async throws {
    // Budget 100, frames cost 20, a load needs 2x its cost while it runs: with 3 loads at once the cache
    // may hold 100 - 3 * 40 -> floored at 25. Once the loads end the cache returns to the full 100.
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 100, transientFactor: 2) { key in
        let n = number(key)
        if n >= 10 {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        return LoadedFrame(frame: n, cost: 20)
    }
    for n in 0..<5 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.cachedBytes == 80)

    let inflight = Task { try await pipeline.frame(for: key(10), prefetch: [key(11), key(12)]) }
    var runningStarted = 0
    for await _ in started.stream {
        runningStarted += 1
        if runningStarted == 3 { break }
    }
    #expect(await waitUntil { await pipeline.running == 3 })
    #expect(await pipeline.running == 3)
    #expect(await pipeline.budgetForCache == 25)
    #expect(await pipeline.cachedBytes <= 25)

    release.continuation.finish()
    #expect(try await inflight.value == 10)
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.budgetForCache == 100)
    #expect(await pipeline.cachedBytes <= 100)
}

@Test func aCancelledLoadKeepsItsReservationUntilItEnds() async throws {
    // The load below ignores its cancellation until released, as a decode or an upload does. The pipeline must keep
    // counting its working memory until it returns, not until it was cancelled.
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 1_000, transientFactor: 2) { key in
        // A detached task does not see the load's cancellation, so this wait stays blocked until released.
        if number(key) == 1 {
            started.continuation.yield()
            await Task.detached { for await _ in release.stream { break } }.value
        }
        return LoadedFrame(frame: number(key), cost: 100)
    }
    _ = try await pipeline.frame(for: key(0), prefetch: [])   // the pipeline now knows a frame costs 100
    let slow = Task { try await pipeline.frame(for: key(1), prefetch: []) }
    for await _ in started.stream { break }
    _ = try await pipeline.frame(for: key(2), prefetch: [])   // cancels key 1; its task still runs
    #expect(await pipeline.running >= 1)
    #expect(await pipeline.budgetForCache <= 1_000 - 200)     // at least one load is reserved
    release.continuation.finish()
    _ = try await slow.value
    #expect(await waitUntil { await pipeline.running == 0 })
    #expect(await pipeline.running == 0)
    #expect(await pipeline.budgetForCache == 1_000)
}

@Test func pipelineReportsIdleOnlyWhenNoLoadIsRunning() async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 1_000) { key in
        if number(key) == 1 {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        return LoadedFrame(frame: number(key), cost: 10)
    }
    #expect(await pipeline.isIdle)
    let load = Task { try await pipeline.frame(for: key(1), prefetch: [key(2)]) }
    for await _ in started.stream { break }
    #expect(!(await pipeline.isIdle))
    release.continuation.finish()
    _ = try await load.value
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.isIdle)
    #expect(await pipeline.isCached(key(2)))
}

// MARK: - One memory budget (P-04)

@Test func theFrameCacheGivesWayToDevelopedRaws() async throws {
    let memory = MemoryBudget(total: 1_000)
    let pipeline = FramePipeline<Int>(budget: 1_000, memory: memory) { key in LoadedFrame(frame: number(key), cost: 100) }
    memory.setUsed(.raw, 400)
    for n in 0..<10 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await pipeline.cachedBytes <= 600)
    #expect(memory.used <= 1_000)
    // The frames never go under a quarter of the total, however much the RAWs hold.
    memory.setUsed(.raw, 900)
    for n in 10..<20 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await pipeline.cachedBytes == 200)   // the floor is 250; two 100-byte frames fit
}

@Test func developedRawsKeepWithinTheirShare() async throws {
    let memory = MemoryBudget(total: 1_000)
    let cache = RawFrameCache<Int>(maxCount: 100, budget: memory)
    memory.setUsed(.frames, 700)
    for n in 0..<10 { _ = try await cache.develop(key(n)) { LoadedFrame(frame: number($0), cost: 100) } }
    #expect(cache.totalCost <= 300)
    #expect(cache.count >= 1)
    #expect(memory.used == 700 + cache.totalCost)
    cache.trim(keeping: key(9))
    #expect(cache.count == 1 && cache.contains(key(9)))
    cache.removeAll()
    #expect(memory.used == 700)
}

@Test func overlayMasksCountAgainstTheBudgetAndTakeFromTheFrames() async throws {
    let memory = MemoryBudget(total: 1_000)
    let pipeline = FramePipeline<Int>(budget: 1_000, memory: memory) { key in LoadedFrame(frame: number(key), cost: 100) }
    memory.setUsed(.overlays, 300)
    #expect(memory.used == 300)
    #expect(memory.share(of: .frames) == 700)
    for n in 0..<10 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await pipeline.cachedBytes <= 700)
    #expect(memory.used <= 1_000)
    memory.setUsed(.overlays, 0)
    #expect(memory.share(of: .frames) == 1_000)
}

@Test func aWarningKeepsTheFrameOnScreenAndTwoNeighborsAndCriticalOnlyTheFrame() async throws {
    let pipeline = FramePipeline<Int>(budget: 10_000) { key in LoadedFrame(frame: number(key), cost: 100) }
    let window = (1...6).map { key($0) }
    _ = try await pipeline.frame(for: key(0), prefetch: window)
    #expect(await waitUntil {
        guard await pipeline.isIdle else { return false }
        return await pipeline.cachedBytes == 700
    })
    await pipeline.setPressure(.warning)
    #expect(await pipeline.cachedBytes == 300)
    let kept = [await pipeline.isCached(key(0)), await pipeline.isCached(key(1)), await pipeline.isCached(key(2))]
    #expect(kept == [true, true, true])
    await pipeline.setPressure(.critical)
    #expect(await pipeline.cachedBytes == 100)
    #expect(await pipeline.isCached(key(0)))
    // Under critical pressure a new request loads its target and nothing else.
    _ = try await pipeline.frame(for: key(3), prefetch: [key(4), key(5)])
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(!(await pipeline.isCached(key(4))))
}

@Test func aHeldKeyLoadsTheTargetOnlyAndThePrefetchStartsWhenTheKeyIsUp() async throws {
    let recorder = Recorder()
    let pipeline = FramePipeline<Int>(budget: 10_000, prefetchHold: .milliseconds(300)) { key in
        await recorder.loaded(number(key))
        return LoadedFrame(frame: number(key), cost: 10)
    }
    // A key held down: a new target every 10 ms, each with a window.
    for n in 0..<5 {
        _ = try await pipeline.frame(for: key(n), prefetch: [key(n + 1), key(n + 2)])
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await recorder.loaded == [0, 1, 2, 3, 4])
    // The key goes up: the window of the last target loads.
    #expect(await waitUntil {
        guard await pipeline.isIdle else { return false }
        let c5 = await pipeline.isCached(key(5))
        let c6 = await pipeline.isCached(key(6))
        return c5 && c6
    })
    let window = [await pipeline.isCached(key(5)), await pipeline.isCached(key(6))]
    #expect(window == [true, true])
}

@Test func whenTheFramesFillUpTheDevelopedRawsGiveBack() async throws {
    let memory = MemoryBudget(total: 1_000)
    let raws = RawFrameCache<Int>(maxCount: 100, budget: memory)
    let pipeline = FramePipeline<Int>(budget: 1_000, memory: memory) { key in LoadedFrame(frame: number(key), cost: 100) }
    for n in 0..<9 { _ = try await raws.develop(key(100 + n)) { LoadedFrame(frame: number($0), cost: 100) } }
    // The RAWs hold 900 of 1,000; the frames come in and take 200 (within their 250 floor). The RAWs give back to 800.
    for n in 0..<10 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await waitUntil { memory.used <= 1_000 })
    #expect(memory.used <= 1_000)
    #expect(raws.count == 8)
    #expect(raws.totalCost == 800)
}

@Test func aHolderThatCannotGoLowerDoesNotLoopTheBudget() async throws {
    // One RAW over the whole total: the cache keeps its newest entry, so the budget stays over. It must not recurse.
    let memory = MemoryBudget(total: 100)
    let raws = RawFrameCache<Int>(maxCount: 5, budget: memory)
    memory.setUsed(.frames, 60)
    _ = try await raws.develop(key(1)) { LoadedFrame(frame: number($0), cost: 500) }
    _ = try await raws.develop(key(2)) { LoadedFrame(frame: number($0), cost: 500) }
    #expect(raws.count == 1)
    #expect(memory.used == 560)
}

@Test func staleSequencedMemoryUsageReportIsIgnored() {
    let memory = MemoryBudget(total: 1_000)
    memory.setUsed(.raw, 900, sequence: 2)
    memory.setUsed(.raw, 800, sequence: 1)
    #expect(memory.used == 900)
    memory.setUsed(.raw, 700, sequence: 3)
    #expect(memory.used == 700)
}

@Test func frameCompletionUpdatesCacheAndIdleBeforeReturning() async throws {
    let pipeline = FramePipeline<Int>(budget: 1_000) { key in
        LoadedFrame(frame: number(key), cost: 50)
    }
    let result = try await pipeline.frame(for: key(7), prefetch: [])
    #expect(result == 7)
    #expect(await pipeline.isCached(key(7)))
    #expect(await pipeline.isIdle)
    #expect(await pipeline.running == 0)
}

@Test func failedLoadReleasesTransientMemoryReservation() async throws {
    struct Boom: Error {}
    let pipeline = FramePipeline<Int>(budget: 1_000, transientFactor: 2) { key in
        if number(key) == 1 { throw Boom() }
        return LoadedFrame(frame: number(key), cost: 100)
    }
    _ = try await pipeline.frame(for: key(0), prefetch: [])
    await #expect(throws: Boom.self) {
        _ = try await pipeline.frame(for: key(1), prefetch: [])
    }
    #expect(await pipeline.running == 0)
    #expect(await pipeline.budgetForCache == 1_000)
}

@Test func pipelineStaysBusyUntilPrefetchCompletes() async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(budget: 1_000) { key in
        if number(key) == 2 {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        return LoadedFrame(frame: number(key), cost: 10)
    }
    #expect(try await pipeline.frame(for: key(1), prefetch: [key(2)]) == 1)
    for await _ in started.stream { break }
    #expect(!(await pipeline.isIdle))
    release.continuation.finish()
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.isCached(key(2)))
}

// MARK: - Upfront reservations and held prefetch (BUG-39)

@Test func upfrontLoadReservationShrinksCacheAfterSmallFrames() async throws {
    let reserved = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(
        budget: 1_000,
        transientFactor: 2,
        reservingLoad: { key, reserve in
            if number(key) == 100 {
                await reserve(200)
                reserved.continuation.yield()
                for await _ in release.stream { break }
                return LoadedFrame(frame: 100, cost: 200)
            }
            return LoadedFrame(frame: number(key), cost: 10)
        }
    )
    for n in 0..<100 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await pipeline.cachedBytes >= 980)

    let large = Task { try await pipeline.frame(for: key(100), prefetch: []) }
    for await _ in reserved.stream { break }
    #expect(await pipeline.budgetForCache == 600)
    #expect(await pipeline.cachedBytes <= 600)

    release.continuation.finish()
    #expect(try await large.value == 100)
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.budgetForCache == 1_000)
}

@Test func upfrontQuickReservationShrinksCacheAndReleasesOnCompletion() async throws {
    let reserved = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(
        budget: 1_000,
        transientFactor: 2,
        reservingQuick: { key, reserve in
            await reserve(150)
            reserved.continuation.yield()
            for await _ in release.stream { break }
            return -number(key)
        },
        reservingLoad: { key, _ in
            LoadedFrame(frame: number(key), cost: 10)
        }
    )
    for n in 0..<100 { _ = try await pipeline.frame(for: key(n), prefetch: []) }
    #expect(await pipeline.cachedBytes >= 980)

    let quick = Task { await pipeline.quickFrame(for: key(200)) }
    for await _ in reserved.stream { break }
    #expect(await pipeline.budgetForCache == 700)
    #expect(await pipeline.cachedBytes <= 700)

    release.continuation.finish()
    #expect(await quick.value == -200)
    #expect(await waitUntil { await pipeline.isIdle })
    #expect(await pipeline.budgetForCache == 1_000)
}

@Test func heldPrefetchWaitsForSlowForegroundTarget() async throws {
    let recorder = Recorder()
    let targetStarted = AsyncStream<Void>.makeStream()
    let releaseTarget = AsyncStream<Void>.makeStream()
    let pipeline = FramePipeline<Int>(
        budget: 10_000,
        prefetchHold: .milliseconds(40),
        load: { key in
            let n = number(key)
            await recorder.loaded(n)
            if n == 0 {
                targetStarted.continuation.yield()
                for await _ in releaseTarget.stream { break }
            }
            return LoadedFrame(frame: n, cost: 10)
        }
    )
    let foreground = Task { try await pipeline.frame(for: key(0), prefetch: [key(1), key(2)]) }
    for await _ in targetStarted.stream { break }
    // Wait longer than prefetchHold while the foreground target is still blocked.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await recorder.loaded == [0])

    releaseTarget.continuation.finish()
    #expect(try await foreground.value == 0)
    #expect(await waitUntil {
        guard await pipeline.isIdle else { return false }
        let c1 = await pipeline.isCached(key(1))
        let c2 = await pipeline.isCached(key(2))
        return c1 && c2
    })
    #expect(await pipeline.isCached(key(1)))
    #expect(await pipeline.isCached(key(2)))
}
