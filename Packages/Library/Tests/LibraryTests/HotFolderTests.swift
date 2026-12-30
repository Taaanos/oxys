import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

@Suite @MainActor struct HotFolderTests {
    private func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition(), clock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func open(_ folder: TempFolder, settle: Duration = .milliseconds(80)) async -> FolderModel {
        let registry = FolderSourceRegistry(incomingSettleInterval: settle)
        let model = FolderModel(registry: registry)
        model.open(folder.url)
        _ = await waitUntil {
            switch model.content {
            case .photos, .empty:
                !model.isReadingSidecars && !model.isReadingCaptureTimes
            case .none, .opening, .failed:
                false
            }
        }
        return model
    }

    private func writeStill(at url: URL, contentIdentifier: String?) throws {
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
        let image = try #require(context.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let contentIdentifier {
            props[kCGImagePropertyMakerAppleDictionary] = ["17" as CFString: contentIdentifier]
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    nonisolated private func writeMOV(at url: URL, contentIdentifier: String) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = contentIdentifier as NSString
        writer.metadata = [item]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.jpeg,
            AVVideoWidthKey: 16,
            AVVideoHeightKey: 16,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixelBuffer = try #require(buffer)
        try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: pixelBuffer), with: .zero)
        receiver.finish()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    @Test func liveFSEventsIngestsNewPhotoSilently() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW")
        let model = await open(folder)
        let initialCurrent = model.currentURL
        model.selectAll()
        let initialSelection = model.selection.urls

        try Data("new-photo-bytes".utf8).write(to: folder.url.appendingPathComponent("b.ARW"))
        #expect(await waitUntil(.seconds(5)) { model.photos.contains { $0.name == "b.ARW" } })
        #expect(model.currentURL == initialCurrent)
        #expect(model.selection.urls == initialSelection)
    }

    @Test func multiChunkWriteStabilizesToFinalSize() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW")
        let model = await open(folder, settle: .milliseconds(250))

        let file = folder.url.appendingPathComponent("slow.ARW")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        model.handleChanges(["slow.ARW"])
        try? await Task.sleep(for: .milliseconds(80))
        #expect(!model.photos.contains { $0.name == "slow.ARW" })

        try Data(repeating: 1, count: 100).write(to: file)
        model.handleChanges(["slow.ARW"])
        try? await Task.sleep(for: .milliseconds(80))
        #expect(!model.photos.contains { $0.name == "slow.ARW" })

        try Data(repeating: 2, count: 512).write(to: file)
        model.handleChanges(["slow.ARW"])
        #expect(await waitUntil(.seconds(5)) {
            model.photos.first { $0.name == "slow.ARW" }?.fileSize == 512
        })
    }

    @Test func emptyOpenFolderTransitionsToPhotosOnArrival() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let model = await open(folder)
        #expect(model.content == .empty(hasSubfolderPhotos: false))

        try Data("first".utf8).write(to: folder.url.appendingPathComponent("first.ARW"))
        #expect(await waitUntil(.seconds(5)) { model.content == .photos && model.photos.count == 1 })
    }

    @Test func lateRawUpgradesSelectedRatedJPEGAndWritesRAWSidecar() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("shot.jpg")
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()

        let jpgURL = try #require(model.photos.first { $0.name == "shot.jpg" }?.url)
        #expect(model.currentURL == jpgURL)
        model.selectAll()
        model.apply(.setRating(5))
        model.flushSidecarWrites()

        try folder.add("shot.ARW")
        model.handleChanges(["shot.ARW"])
        #expect(await waitUntil(.seconds(5)) {
            model.photos.count == 1 && model.photos[0].name == "shot.ARW"
        })
        let rawURL = model.photos[0].url
        model.flushSidecarWrites()
        #expect(model.photos[0].companion?.url == jpgURL)
        #expect(model.photos[0].decision.rating == 5)
        #expect(model.currentURL == rawURL)
        #expect(model.selection.urls == [rawURL])
    }

    @Test func lateLivePhotoMOVPairsWithExistingHEIC() async throws {
        // ImageIO right-pads MakerNote tag 17 shorter than 36 bytes with '.' characters.
        let contentID = "534B2E83-A863-42B6-910F-630955D7271E"
        let folder = try TempFolder(); defer { folder.remove() }
        let stillURL = folder.url.appendingPathComponent("IMG_LIVE.HEIC")
        try writeStill(at: stillURL, contentIdentifier: contentID)
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()

        let movURL = folder.url.appendingPathComponent("IMG_LIVE.MOV")
        try await writeMOV(at: movURL, contentIdentifier: contentID)
        model.handleChanges(["IMG_LIVE.MOV"])
        let scannedStillURL = try #require(model.photos.first { $0.name == "IMG_LIVE.HEIC" }?.url)
        #expect(await waitUntil(.seconds(5)) {
            model.livePhotoPairs[scannedStillURL] != nil
        })
        #expect(model.photos.count == 1)
        #expect(model.photos[0].livePhotoVideo?.url.lastPathComponent == "IMG_LIVE.MOV")
    }

    @Test func lateLivePhotoHEICPairsWithExistingMOV() async throws {
        let contentID = "534B2E83-A863-42B6-910F-630955D7271E"
        let folder = try TempFolder(); defer { folder.remove() }
        let movURL = folder.url.appendingPathComponent("IMG_LIVE.MOV")
        try await writeMOV(at: movURL, contentIdentifier: contentID)
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()

        let scannedMovURL = try #require(model.photos.first { $0.name == "IMG_LIVE.MOV" }?.url)
        #expect(model.currentURL == scannedMovURL)

        let stillURL = folder.url.appendingPathComponent("IMG_LIVE.HEIC")
        try writeStill(at: stillURL, contentIdentifier: contentID)
        model.handleChanges(["IMG_LIVE.HEIC"])
        #expect(await waitUntil(.seconds(5)) {
            model.livePhotoPairs.count == 1
        })
        #expect(model.photos.count == 1)
        #expect(model.photos[0].name == "IMG_LIVE.HEIC")
        #expect(model.photos[0].livePhotoVideo?.url == scannedMovURL)
        #expect(model.currentURL == model.photos[0].url)
    }

    @Test func filterAndSimilaritySnapshotStayIntactDuringIngestion() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("keep.ARW")
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()
        model.apply(.setRating(4))
        model.flushSidecarWrites()
        model.updateFilter { $0.setMinimumStars(4) }

        let keepURL = try #require(model.photos.first { $0.name == "keep.ARW" }?.url)
        model.setSimilarityGroups([SimilarityGroup(id: 0, anchorURL: keepURL, memberURLs: [keepURL], minSimilarity: 0.9)])

        try folder.add("new.ARW")
        model.handleChanges(["new.ARW"])
        #expect(await waitUntil(.seconds(5)) { model.photos.contains { $0.name == "new.ARW" } })
        #expect(model.visible.map(\.name) == ["keep.ARW"])
        #expect(model.filter.stars == [4, 5])
        #expect(model.isSimilarityActive)
    }

    @Test func sharedSourcePropagatesIncomingPhotoToMergedViewAndTab() async throws {
        let dirA = try TempFolder(); defer { dirA.remove() }
        let dirB = try TempFolder(); defer { dirB.remove() }
        try dirA.add("a1.ARW")
        try dirB.add("b1.ARW")

        let registry = FolderSourceRegistry(incomingSettleInterval: .milliseconds(60))
        let tabA = FolderModel(registry: registry)
        let merged = FolderModel(registry: registry)
        tabA.open(dirA.url)
        merged.open([dirA.url, dirB.url])
        _ = await waitUntil { tabA.content == .photos && merged.photos.count == 2 }

        try Data("new".utf8).write(to: dirA.url.appendingPathComponent("a2.ARW"))
        #expect(await waitUntil(.seconds(5)) {
            tabA.photos.contains { $0.name == "a2.ARW" } && merged.photos.contains { $0.name == "a2.ARW" }
        })
    }

    @Test func hotFolderArrivalKeepsCurrentURLOnCollapsedBurstNonCoverFrame() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try folder.add("b1.ARW", modified: base)
        try folder.add("b2.ARW", modified: base.addingTimeInterval(0.2))
        try folder.add("b3.ARW", modified: base.addingTimeInterval(0.4))

        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.burstExpansion = BurstExpansionState(defaultMode: .collapsed)

        let secondURL = try #require(model.photos.first { $0.name == "b2.ARW" }?.url)
        model.setCurrent(secondURL)
        #expect(model.currentURL == secondURL)

        try folder.add("late.ARW", modified: base.addingTimeInterval(10))
        model.handleChanges(["late.ARW"])
        #expect(await waitUntil(.seconds(5)) { model.photos.contains { $0.name == "late.ARW" } })
        #expect(model.currentURL == secondURL)
    }

    @Test func lateRawUpgradeRemapsUndoSimilarityAndNotifiesRegistry() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("shot.jpg")
        let registry = FolderSourceRegistry(incomingSettleInterval: .milliseconds(60))
        var syncedURLs: [URL] = []
        registry.onPhotosUpdated = { photos in
            syncedURLs.append(contentsOf: photos.map(\.url))
        }
        let model = FolderModel(registry: registry)
        model.open(folder.url)
        #expect(await waitUntil { model.content == .photos && !model.isReadingSidecars && !model.isReadingCaptureTimes })
        model.stopWatcher()

        let jpgURL = try #require(model.photos.first { $0.name == "shot.jpg" }?.url)
        model.apply(.setRating(4))
        model.flushSidecarWrites()
        model.setSimilarityGroups([SimilarityGroup(id: 0, anchorURL: jpgURL, memberURLs: [jpgURL], minSimilarity: 0.95)])

        try folder.add("shot.ARW")
        model.handleChanges(["shot.ARW"])
        #expect(await waitUntil(.seconds(5)) { model.photos.count == 1 && model.photos[0].name == "shot.ARW" })
        let rawURL = model.photos[0].url
        #expect(model.lastReplacedURLs == [jpgURL: rawURL])
        #expect(model.similarityGroups?.first?.anchorURL == rawURL)
        #expect(model.similarityGroups?.first?.memberURLs == [rawURL])
        #expect(model.undoStack.undoSteps.last?.changes.first?.url == rawURL)
        #expect(syncedURLs.contains(rawURL))
    }

    @Test func droppedEventRescanReconcilesExternalXMPChanges() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("shot.ARW")
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()

        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="5"/>
         </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(xmp.utf8).write(to: folder.url.appendingPathComponent("shot.xmp"))
        let source = try #require(model.sources.first)
        source.handleWatcherBatch(.init(changedNames: [], requiresRescan: true))
        #expect(await waitUntil(.seconds(5)) { model.photos.first?.decision.rating == 5 })
    }

    @Test func externalRawDeletionPromotesSurvivingJPEGCompanion() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("pair.ARW")
        try folder.add("pair.JPG")
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()

        #expect(model.photos.count == 1)
        #expect(model.photos[0].name == "pair.ARW")
        let jpgURL = try #require(model.photos[0].companion?.url)
        let rawURL = model.photos[0].url

        try FileManager.default.removeItem(at: rawURL)
        model.handleChanges(["pair.ARW"])
        #expect(model.photos.count == 1)
        #expect(model.photos[0].url == jpgURL)
        #expect(model.photos[0].companion == nil)
        #expect(model.currentURL == jpgURL)
        #expect(model.lastReplacedURLs == [rawURL: jpgURL])
    }

    @Test func inPlaceHEICEditTriggersLivePhotoReevaluation() async throws {
        let contentID = "534B2E83-A863-42B6-910F-630955D7271E"
        let folder = try TempFolder(); defer { folder.remove() }
        let stillURL = folder.url.appendingPathComponent("IMG_EDIT.HEIC")
        let movURL = folder.url.appendingPathComponent("IMG_EDIT.MOV")
        try writeStill(at: stillURL, contentIdentifier: nil)
        try await writeMOV(at: movURL, contentIdentifier: contentID)

        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()
        #expect(model.livePhotoPairs.isEmpty)
        #expect(model.photos.count == 2)

        try writeStill(at: stillURL, contentIdentifier: contentID)
        let futureDate = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: stillURL.path)
        model.handleChanges(["IMG_EDIT.HEIC"])
        #expect(await waitUntil(.seconds(5)) { model.livePhotoPairs.count == 1 && model.photos.count == 1 })
    }

    @Test func sharedSourcePrunesDeadObserversAndCancelsIncomingTasksOnStop() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW")
        let registry = FolderSourceRegistry(incomingSettleInterval: .milliseconds(500))
        let keeper = FolderModel(registry: registry)
        keeper.open(folder.url)
        #expect(await waitUntil { keeper.content == .photos && !keeper.isReadingSidecars && !keeper.isReadingCaptureTimes })
        let source = try #require(keeper.sources.first)
        #expect(source.liveObserverCount == 1)

        do {
            let temporary = FolderModel(registry: registry)
            temporary.open(folder.url)
            #expect(source.liveObserverCount == 2)
        }
        #expect(source.liveObserverCount == 1)

        try Data("incoming".utf8).write(to: folder.url.appendingPathComponent("b.ARW"))
        source.handleChanges(["b.ARW"])
        #expect(source.activeIncomingTaskCount > 0)
        source.stopWatcher()
        #expect(source.activeIncomingTaskCount == 0)
    }

    @Test func lateRawUpgradeReadsPreExistingRawSidecarBeforePersistingCarriedDecision() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("shot.jpg")
        let model = await open(folder, settle: .milliseconds(60))
        model.stopWatcher()
        model.sidecarNaming = .fullName

        model.apply(.setRating(4))
        model.flushSidecarWrites()

        let rawSidecarURL = folder.url.appendingPathComponent("shot.ARW.xmp")
        let existingXMP = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+1.25"/>
         </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(existingXMP.utf8).write(to: rawSidecarURL)
        try folder.add("shot.ARW")
        model.handleChanges(["shot.ARW"])
        #expect(await waitUntil(.seconds(5)) {
            model.photos.count == 1
                && model.photos[0].name == "shot.ARW"
                && model.photos[0].sidecar.isRead
        })
        model.flushSidecarWrites()

        let written = try String(contentsOf: rawSidecarURL, encoding: .utf8)
        #expect(written.contains("Exposure2012=\"+1.25\""))
        #expect(written.contains("Rating=\"4\""))
    }
}
