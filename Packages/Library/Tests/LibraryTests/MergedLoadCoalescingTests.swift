import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Library

private struct CoalescingTestRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: Range<Int>) -> Int {
        Int(next() % UInt64(range.count)) + range.lowerBound
    }

    mutating func bool() -> Bool {
        (next() & 1) == 1
    }
}

private func writeCoalescingTestStill(at url: URL, contentIdentifier: String?) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try #require(CGContext(
        data: nil,
        width: 8,
        height: 8,
        bitsPerComponent: 8,
        bytesPerRow: 32,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
    var properties: [CFString: Any] = [:]
    if let contentIdentifier {
        properties[kCGImagePropertyMakerAppleDictionary] = ["17" as CFString: contentIdentifier]
    }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
}

private func writeCoalescingTestMOV(at url: URL, contentIdentifier: String?) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    if let contentIdentifier {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = contentIdentifier as NSString
        writer.metadata = [item]
    }
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.jpeg,
        AVVideoWidthKey: 16,
        AVVideoHeightKey: 16
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
    #expect(status == kCVReturnSuccess)
    let pixelBuffer = try #require(buffer)
    try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: pixelBuffer), with: .zero)
    receiver.finish()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

@Suite struct ListRebuildCoalescerTests {
    @Test func singleFolderAlwaysRebuildsImmediatelyWithoutTimer() {
        var coalescer = ListRebuildCoalescer()
        let singleLoading = ListRebuildCoalescer.LoadContext(
            sourceCount: 1,
            isMultiFolderLoading: false,
            hasVisiblePhotos: false,
            allListWorkSettled: false
        )
        let effect = coalescer.handle(.listChanged(removed: [], context: singleLoading))
        #expect(effect == .rebuildNow(removed: [], cancelTimer: false))
        #expect(coalescer.phase == .idle)
        #expect(!coalescer.hasPendingRebuild)
    }

    @Test func batchAbsorbsSynchronousOpenEventsIntoSingleRebuild() {
        var coalescer = ListRebuildCoalescer()
        let loading = ListRebuildCoalescer.LoadContext(
            sourceCount: 10,
            isMultiFolderLoading: true,
            hasVisiblePhotos: false,
            allListWorkSettled: false
        )

        let beginEffect = coalescer.handle(.beginBatch)
        #expect(beginEffect == nil)
        #expect(coalescer.isBatching)
        for _ in 0..<10 {
            let listEffect = coalescer.handle(.listChanged(removed: [], context: loading))
            let statusEffect = coalescer.handle(.statusChanged(context: loading))
            #expect(listEffect == nil)
            #expect(statusEffect == nil)
        }
        #expect(coalescer.hasPendingRebuild)
        let endEffect = coalescer.handle(.endBatch(loading))
        #expect(endEffect == .rebuildNow(removed: [], cancelTimer: false))
        #expect(coalescer.phase == .idle)
        #expect(!coalescer.isBatching)
    }

    @Test func multiFolderUpdatesUseFixedWindowAndFlushOnSettleOrRemoval() {
        var coalescer = ListRebuildCoalescer(initialDelay: .milliseconds(50), progressiveDelay: .milliseconds(100))
        let loadingInitial = ListRebuildCoalescer.LoadContext(
            sourceCount: 4,
            isMultiFolderLoading: true,
            hasVisiblePhotos: false,
            allListWorkSettled: false
        )
        let loadingProgressive = ListRebuildCoalescer.LoadContext(
            sourceCount: 4,
            isMultiFolderLoading: true,
            hasVisiblePhotos: true,
            allListWorkSettled: false
        )
        let settled = ListRebuildCoalescer.LoadContext(
            sourceCount: 4,
            isMultiFolderLoading: false,
            hasVisiblePhotos: true,
            allListWorkSettled: true
        )

        guard case .scheduleTimer(let gen1, let delay1) = coalescer.handle(.listChanged(removed: [], context: loadingInitial)) else {
            Issue.record("expected initial timer schedule")
            return
        }
        #expect(delay1 == .milliseconds(50))
        let absorbedList = coalescer.handle(.listChanged(removed: [], context: loadingProgressive))
        let absorbedStatus = coalescer.handle(.statusChanged(context: loadingProgressive))
        let fired1 = coalescer.handle(.timerFired(generation: gen1))
        #expect(absorbedList == nil)
        #expect(absorbedStatus == nil)
        #expect(fired1 == .rebuildNow(removed: [], cancelTimer: false))

        guard case .scheduleTimer(let gen2, let delay2) = coalescer.handle(.listChanged(removed: [], context: loadingProgressive)) else {
            Issue.record("expected progressive timer schedule")
            return
        }
        #expect(delay2 == .milliseconds(100))
        let stale1 = coalescer.handle(.timerFired(generation: gen1))
        let settledEffect = coalescer.handle(.statusChanged(context: settled))
        let stale2 = coalescer.handle(.timerFired(generation: gen2))
        #expect(stale1 == nil)
        #expect(settledEffect == .rebuildNow(removed: [], cancelTimer: true))
        #expect(stale2 == nil)

        let deletedURL = URL(fileURLWithPath: "/tmp/deleted.ARW")
        guard case .scheduleTimer(let gen3, _) = coalescer.handle(.listChanged(removed: [], context: loadingProgressive)) else {
            Issue.record("expected third timer schedule")
            return
        }
        let removalEffect = coalescer.handle(.listChanged(removed: [deletedURL], context: loadingProgressive))
        let stale3 = coalescer.handle(.timerFired(generation: gen3))
        #expect(removalEffect == .rebuildNow(removed: [deletedURL], cancelTimer: true))
        #expect(stale3 == nil)
        #expect(coalescer.phase == .idle)
    }

    @Test func coalescerAccumulatesAndFlattensReplacedURLs() {
        var coalescer = ListRebuildCoalescer()
        let urlA = URL(fileURLWithPath: "/tmp/a.jpg")
        let urlB = URL(fileURLWithPath: "/tmp/a.arw")
        let urlC = URL(fileURLWithPath: "/tmp/a.dng")
        let context = ListRebuildCoalescer.LoadContext(
            sourceCount: 2,
            isMultiFolderLoading: true,
            hasVisiblePhotos: false,
            allListWorkSettled: false
        )
        #expect(coalescer.handle(.beginBatch) == nil)
        #expect(coalescer.handle(.listChanged(removed: [], replaced: [urlA: urlB], context: context)) == nil)
        #expect(coalescer.handle(.listChanged(removed: [], replaced: [urlB: urlC], context: context)) == nil)
        let effect = coalescer.handle(.endBatch(context))
        #expect(effect == .rebuildNow(removed: [], replaced: [urlA: urlC, urlB: urlC], cancelTimer: false))
    }
}

@Suite struct LivePhotoResolutionQueueTests {
    @Test func deduplicatesInFlightAndDrainsFollowUpWavesUnderOneGeneration() {
        var queue = LivePhotoResolutionQueue<String, Int>()
        let start = queue.sync(uncached: [.init(key: "a", payload: 1), .init(key: "b", payload: 2), .init(key: "a", payload: 1)])
        guard case .startWorker(let gen) = start else {
            Issue.record("expected worker start")
            return
        }
        let batch1 = queue.takeNextBatch(generation: gen)
        #expect(batch1?.map(\.key) == ["a", "b"])
        #expect(queue.inFlightCount == 2)
        #expect(queue.pendingCount == 0)

        // New wave includes in-flight "a", new "c", and duplicate "c".
        let followUp = queue.sync(uncached: [.init(key: "a", payload: 1), .init(key: "c", payload: 3), .init(key: "c", payload: 3)])
        #expect(followUp == .none)
        #expect(queue.pendingCount == 1)

        let finished1 = queue.finishBatch(["a", "b"], generation: gen)
        #expect(finished1)
        let batch2 = queue.takeNextBatch(generation: gen)
        #expect(batch2?.map(\.key) == ["c"])
        let finished2 = queue.finishBatch(["c"], generation: gen)
        #expect(finished2)
        let batch3 = queue.takeNextBatch(generation: gen)
        #expect(batch3 == nil)
        #expect(!queue.isResolving)
    }

    @Test func prunesPendingCandidatesAndInvalidatesResetGenerations() {
        var queue = LivePhotoResolutionQueue<String, Int>()
        guard case .startWorker(let gen1) = queue.sync(uncached: [.init(key: "a", payload: 1)]) else {
            Issue.record("expected gen1 start")
            return
        }
        _ = queue.takeNextBatch(generation: gen1)
        _ = queue.sync(uncached: [.init(key: "b", payload: 2), .init(key: "c", payload: 3)])
        #expect(queue.pendingCount == 2)

        // Pruning "b" drops it from pending while keeping in-flight "a".
        _ = queue.sync(uncached: [.init(key: "c", payload: 3)])
        #expect(queue.pendingCount == 1)
        #expect(queue.inFlightCount == 1)

        let wasRunning = queue.reset()
        #expect(wasRunning)
        #expect(!queue.isResolving)
        let staleFinish = queue.finishBatch(["a"], generation: gen1)
        let staleTake = queue.takeNextBatch(generation: gen1)
        #expect(!staleFinish)
        #expect(staleTake == nil)

        guard case .startWorker(let gen2) = queue.sync(uncached: [.init(key: "d", payload: 4)]) else {
            Issue.record("expected gen2 start")
            return
        }
        #expect(gen2 != gen1)
    }

    @Test func seededSimulationConvergesAndDispatchesEachKeyOncePerGeneration() {
        for seed in UInt64(1)...UInt64(64) {
            var rng = CoalescingTestRNG(seed: seed)
            var coalescer = ListRebuildCoalescer()
            var queue = LivePhotoResolutionQueue<Int, Int>()
            let folderCount = rng.int(in: 2..<40)
            var activeTimers = Set<UInt64>()
            var deliveredRemovals = Set<URL>()
            var expectedRemovals = Set<URL>()
            var resolvedKeys = Set<Int>()
            var dispatchedKeys = Set<Int>()
            var activeGeneration: UInt64?
            var inFlightKeys: [Int] = []
            var nextRemovalID = 0
            var hasPhotos = false

            for step in 0..<80 {
                let allSettled = step >= 70
                let context = ListRebuildCoalescer.LoadContext(
                    sourceCount: folderCount,
                    isMultiFolderLoading: !allSettled,
                    hasVisiblePhotos: hasPhotos,
                    allListWorkSettled: allSettled
                )
                let roll = rng.int(in: 0..<10)
                let effect: ListRebuildCoalescer.Effect?
                if roll < 4 {
                    hasPhotos = true
                    effect = coalescer.handle(.listChanged(removed: [], context: context))
                } else if roll == 4 {
                    let url = URL(fileURLWithPath: "/tmp/sim/\(nextRemovalID).ARW")
                    nextRemovalID += 1
                    expectedRemovals.insert(url)
                    effect = coalescer.handle(.listChanged(removed: [url], context: context))
                } else if roll < 7 {
                    effect = coalescer.handle(.statusChanged(context: context))
                } else if roll == 7, let timerGen = activeTimers.first {
                    activeTimers.remove(timerGen)
                    effect = coalescer.handle(.timerFired(generation: timerGen))
                } else {
                    effect = coalescer.handle(.timerFired(generation: UInt64(rng.int(in: 1..<100))))
                }

                switch effect {
                case .none, .syncStatusOnly:
                    break
                case .cancelTimer:
                    activeTimers.removeAll()
                case .scheduleTimer(let gen, _):
                    activeTimers.insert(gen)
                case .rebuildNow(let removed, _, let cancelTimer):
                    if cancelTimer { activeTimers.removeAll() }
                    deliveredRemovals.formUnion(removed)
                    let candidates = (0..<rng.int(in: 0..<6)).compactMap { _ -> LivePhotoResolutionQueue<Int, Int>.Item? in
                        let key = rng.int(in: 0..<12)
                        guard !resolvedKeys.contains(key) else { return nil }
                        return LivePhotoResolutionQueue<Int, Int>.Item(key: key, payload: key)
                    }
                    if case .startWorker(let gen) = queue.sync(uncached: candidates) {
                        activeGeneration = gen
                    }
                }

                if let gen = activeGeneration, rng.bool() {
                    if !inFlightKeys.isEmpty {
                        guard queue.finishBatch(inFlightKeys, generation: gen) else {
                            Issue.record("failing seed: \(seed) step \(step): finishBatch failed for active generation")
                            return
                        }
                        resolvedKeys.formUnion(inFlightKeys)
                        inFlightKeys.removeAll()
                    }
                    if let batch = queue.takeNextBatch(generation: gen) {
                        for item in batch {
                            if !dispatchedKeys.insert(item.key).inserted {
                                Issue.record("failing seed: \(seed) step \(step): duplicate dispatch for key \(item.key)")
                                return
                            }
                        }
                        inFlightKeys = batch.map(\.key)
                    } else {
                        activeGeneration = nil
                    }
                }
            }

            let finalSettled = ListRebuildCoalescer.LoadContext(
                sourceCount: folderCount,
                isMultiFolderLoading: false,
                hasVisiblePhotos: true,
                allListWorkSettled: true
            )
            if let finalEffect = coalescer.handle(.statusChanged(context: finalSettled)),
               case .rebuildNow(let removed, _, _) = finalEffect {
                deliveredRemovals.formUnion(removed)
            }

            if coalescer.phase != .idle || coalescer.hasPendingRebuild {
                Issue.record("failing seed: \(seed): coalescer did not settle to idle (\(coalescer.phase))")
                return
            }
            if deliveredRemovals != expectedRemovals {
                Issue.record("failing seed: \(seed): missing removals \(expectedRemovals.subtracting(deliveredRemovals))")
                return
            }
        }
    }
}

@Suite @MainActor struct MergedLoadCoalescingIntegrationTests {
    private func waitUntil(_ timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition(), clock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func multiFolderOpenCoalescesRebuildsAvoidsEagerProjectionAndKeepsLivePhotoPairing() async throws {
        let rawRoot = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-b57-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = FolderSourceRegistry.canonicalURL(for: rawRoot)
        defer { try? FileManager.default.removeItem(at: root) }

        let folderCount = 24
        var folders: [URL] = []
        let liveID1 = "534B2E83-A863-42B6-910F-630955D7271E"
        let liveID2 = "200918EA-A945-4FFD-A3C8-1FB911EE4DE6"

        for index in 0..<folderCount {
            let dir = root.appendingPathComponent(String(format: "day-%02d", index), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("raw-\(index)".utf8).write(to: dir.appendingPathComponent(String(format: "DSC_%04d.ARW", index)))
            folders.append(dir)
        }

        // Cross-folder Live Photo pairs spanning separate directories.
        try writeCoalescingTestStill(at: folders[0].appendingPathComponent("IMG_9001.HEIC"), contentIdentifier: liveID1)
        try await writeCoalescingTestMOV(at: folders[12].appendingPathComponent("IMG_9001.MOV"), contentIdentifier: liveID1)
        try writeCoalescingTestStill(at: folders[3].appendingPathComponent("IMG_9002.HEIC"), contentIdentifier: liveID2)
        try await writeCoalescingTestMOV(at: folders[20].appendingPathComponent("IMG_9002.MOV"), contentIdentifier: liveID2)

        let model = FolderModel()
        model.open(folders)

        let loaded = await waitUntil {
            let allScanned = model.sources.allSatisfy { $0.state != .idle && $0.state != .opening }
            return allScanned && !model.isReadingCaptureTimes && !model.isReadingSidecars && !model.isResolvingLivePhotos
        }
        #expect(loaded)
        model.stopWatcher()

        #expect(model.folders.count == folderCount)
        #expect(model.livePhotoPairs.count == 2)
        #expect(model.photos.count == folderCount + 2)
        #expect(model.rebuildPhotosCount < folderCount)
        #expect(model.livePhotoWorkerStartCount <= 2)
        #expect(model.gridProjectionBuildCount == 0)

        // After initial Grid projection build, arrow navigation keeps zero rebuilds (B-53 invariant).
        let initialEntries = model.gridEntries
        #expect(initialEntries.count == model.photos.count)
        let buildsAfterFirstRead = model.gridProjectionBuildCount
        #expect(buildsAfterFirstRead == 1)
        for _ in 0..<10 {
            _ = model.moveInGrid(.next)
        }
        #expect(model.gridProjectionBuildCount == buildsAfterFirstRead)
    }
}
