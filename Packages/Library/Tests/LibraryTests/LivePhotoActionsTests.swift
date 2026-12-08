import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

private func writeTestStill(at url: URL, contentIdentifier: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = [
        kCGImagePropertyMakerAppleDictionary: ["17" as CFString: contentIdentifier],
    ]
    CGImageDestinationAddImage(dest, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

private func writeTestMov(at url: URL, contentIdentifier: String) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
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

    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
    #expect(status == kCVReturnSuccess)
    let buffer = try #require(pixelBuffer)
    try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: .zero)
    receiver.finish()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

private func makeSamplePair(stem: String = "IMG_9353", id: String = "11111111-2222-3333-4444-555555555555") throws -> LivePhotoPair {
    let stillURL = URL(fileURLWithPath: "/tmp/\(stem).HEIC")
    let videoURL = URL(fileURLWithPath: "/tmp/\(stem).MOV")
    let still = Photo(url: stillURL, format: .heic, fileSize: 100, modificationDate: .now)
    let video = Photo(url: videoURL, format: .mov, fileSize: 200, modificationDate: .now)
    let cid = try #require(ContentIdentifier(id))
    return try #require(LivePhotoPair(still: still, video: video, contentIdentifier: cid))
}

@Test func trashPlanKeepsLivePhotoFilesTogetherAcrossCollapsedAndExpandedTargets() throws {
    let pair = try makeSamplePair()
    let plainURL = URL(fileURLWithPath: "/tmp/IMG_9400.ARW")
    let companionURL = URL(fileURLWithPath: "/tmp/IMG_9400.JPG")
    var plain = Photo(url: plainURL, format: .arw, fileSize: 300, modificationDate: .now)
    plain.companion = Photo.Companion(url: companionURL, format: .jpeg, fileSize: 150, modificationDate: .now)

    let pairs = [pair.still.url: pair]
    let stillByVideo = [pair.video.url: pair.still.url]
    let photos = [pair.still, plain]

    // Targeting the expanded MOV still resolves the whole Live Photo pair.
    let expandedVideoPlan = LivePhotoTrashPlan.plan(
        targets: [pair.video.url],
        photos: photos,
        livePhotoPairs: pairs,
        stillURLByVideoURL: stillByVideo
    )
    #expect(expandedVideoPlan.livePhotoPairs == [pair])
    #expect(expandedVideoPlan.plainPhotos.isEmpty)
    #expect(expandedVideoPlan.urlsToTrash(livePhotoAction: .both) == [pair.still.url, pair.video.url])
    #expect(expandedVideoPlan.urlsToTrash(livePhotoAction: .photoOnly) == [pair.still.url])

    // Selecting both still and MOV deduplicates the pair and keeps plain RAW+JPEG companions.
    let mixedPlan = LivePhotoTrashPlan.plan(
        targets: [pair.still.url, pair.video.url, plainURL],
        photos: photos,
        livePhotoPairs: pairs,
        stillURLByVideoURL: stillByVideo
    )
    #expect(mixedPlan.totalItemCount == 2)
    #expect(mixedPlan.needsPrompt(preference: .ask))
    #expect(!mixedPlan.needsPrompt(preference: .both))
    #expect(mixedPlan.resolvedAction(preference: .photoOnly) == .photoOnly)
    #expect(mixedPlan.urlsToTrash(livePhotoAction: .both) == [pair.still.url, pair.video.url, plainURL, companionURL])
    #expect(mixedPlan.urlsToTrash(livePhotoAction: .photoOnly) == [pair.still.url, plainURL, companionURL])
}

@Test func deleteDialogCopyAndDontAskAgainResolution() throws {
    let pair = try makeSamplePair()
    let singlePlan = LivePhotoTrashPlan(livePhotoPairs: [pair], plainPhotos: [])
    let singleCopy = LivePhotoDeleteDialogCopy(plan: singlePlan)
    #expect(singleCopy.messageText == "Move “IMG_9353.HEIC” to the Trash?")
    #expect(singleCopy.moveBothTitle == "Move Both to Trash")
    #expect(singleCopy.movePhotoOnlyTitle == "Move Photo Only to Trash")
    #expect(singleCopy.cancelTitle == "Cancel")

    let plain = Photo(url: URL(fileURLWithPath: "/tmp/IMG_9400.JPG"), format: .jpeg, fileSize: 100, modificationDate: .now)
    let multiPlan = LivePhotoTrashPlan(livePhotoPairs: [pair], plainPhotos: [plain])
    let multiCopy = LivePhotoDeleteDialogCopy(plan: multiPlan)
    #expect(multiCopy.messageText == "Move 2 items to the Trash?")

    let keepAsk = LivePhotoDeleteDialogCopy.resolve(choice: .moveBoth, dontAskAgain: false, currentPreference: .ask)
    #expect(keepAsk == .init(action: .both, nextPreference: .ask))

    let saveBoth = LivePhotoDeleteDialogCopy.resolve(choice: .moveBoth, dontAskAgain: true, currentPreference: .ask)
    #expect(saveBoth == .init(action: .both, nextPreference: .both))

    let savePhotoOnly = LivePhotoDeleteDialogCopy.resolve(choice: .movePhotoOnly, dontAskAgain: true, currentPreference: .ask)
    #expect(savePhotoOnly == .init(action: .photoOnly, nextPreference: .photoOnly))

    let cancelled = LivePhotoDeleteDialogCopy.resolve(choice: .cancel, dontAskAgain: true, currentPreference: .ask)
    #expect(cancelled == .init(action: nil, nextPreference: .ask))
}

@Test func pairingRespectsSplitStillURLsAndRejoinsCleanly() throws {
    let still = Photo(url: URL(fileURLWithPath: "/tmp/a/IMG_9353.HEIC"), format: .heic, fileSize: 10, modificationDate: .now)
    let video = Photo(url: URL(fileURLWithPath: "/tmp/b/IMG_9353.MOV"), format: .mov, fileSize: 20, modificationDate: .now)
    let cid = try #require(ContentIdentifier("AAAA-BBBB"))
    let ids = [still.url: cid, video.url: cid]

    let split = LivePhotoPairing.pair([still, video], identifiers: ids, splitStillURLs: [still.url])
    #expect(split.photos.count == 2)
    #expect(split.pairs.isEmpty)
    #expect(split.splitPairs[still.url]?.video.url == video.url)
    #expect(split.splitStillByVideoURL[video.url] == still.url)
    #expect(split.photos.allSatisfy { !$0.isLivePhoto })

    let rejoined = LivePhotoPairing.pair([still, video], identifiers: ids, splitStillURLs: [])
    #expect(rejoined.photos.count == 1)
    #expect(rejoined.pairs[still.url]?.video.url == video.url)
    #expect(rejoined.splitPairs.isEmpty)
}

@MainActor
@Test func folderModelSplitCopiesMetadataToBothSidecarsAndRejoinRestoresPairWithoutTouchingOriginals() async throws {
    let rawRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("oxys-live-b36-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
    let resolvedPath = (rawRoot.path as NSString).resolvingSymlinksInPath
    let root = URL(fileURLWithPath: resolvedPath, isDirectory: true)
    let stillsFolder = root.appendingPathComponent("Stills")
    let videosFolder = root.appendingPathComponent("Videos")
    defer { try? FileManager.default.removeItem(at: root) }

    let stillURL = stillsFolder.appendingPathComponent("IMG_9353.HEIC")
    let videoURL = videosFolder.appendingPathComponent("IMG_9353.MOV")
    let cid = "12345678-1234-1234-1234-1234567890AB"
    try writeTestStill(at: stillURL, contentIdentifier: cid)
    try await writeTestMov(at: videoURL, contentIdentifier: cid)

    let stillBytesBefore = try Data(contentsOf: stillURL)
    let videoBytesBefore = try Data(contentsOf: videoURL)

    let model = FolderModel()
    model.sidecarNaming = .stem
    model.open([stillsFolder, videosFolder])
    for _ in 0..<200 {
        if !model.isResolvingLivePhotos && !model.livePhotoPairs.isEmpty { break }
        try await Task.sleep(for: .milliseconds(20))
    }

    let pair = try #require(model.livePhotoPairs.values.first)
    let resolvedStillURL = pair.still.url
    let resolvedVideoURL = pair.video.url
    #expect(model.livePhotoPairs[resolvedStillURL]?.video.url == resolvedVideoURL)
    model.apply(.setRating(4), to: resolvedStillURL)
    model.apply(.toggleLabel(.green), to: resolvedStillURL)

    let splitCount = model.splitLivePhotos([resolvedStillURL])
    #expect(splitCount == 1)
    model.flushSidecarWrites()

    #expect(model.livePhotoPairs.isEmpty)
    #expect(model.photos.count == 2)
    #expect(model.rejoinableLivePhotoStillURLs(for: [resolvedVideoURL]) == [resolvedStillURL])

    let stillSidecarURL = resolvedStillURL.deletingPathExtension().appendingPathExtension("xmp")
    let videoSidecarURL = resolvedVideoURL.deletingPathExtension().appendingPathExtension("xmp")
    #expect(FileManager.default.fileExists(atPath: stillSidecarURL.path))
    #expect(FileManager.default.fileExists(atPath: videoSidecarURL.path))

    let stillSidecarText = try String(contentsOf: stillSidecarURL, encoding: .utf8)
    let videoSidecarText = try String(contentsOf: videoSidecarURL, encoding: .utf8)
    #expect(stillSidecarText.contains("Rating=\"4\"") || stillSidecarText.contains("<xmp:Rating>4</xmp:Rating>"))
    #expect(videoSidecarText.contains("Rating=\"4\"") || videoSidecarText.contains("<xmp:Rating>4</xmp:Rating>"))
    #expect(videoSidecarText.contains("Green"))

    let rejoinCount = model.rejoinLivePhotos([resolvedStillURL])
    #expect(rejoinCount == 1)
    #expect(model.livePhotoPairs[resolvedStillURL]?.video.url == resolvedVideoURL)
    #expect(model.photos.count == 1)
    #expect(model.splitLivePhotoStills.isEmpty)

    // Simulate "Move Photo Only to Trash": removing the still leaves the MOV as a plain video item.
    model.removeTrashedURLs([resolvedStillURL])
    #expect(model.photos.count == 1)
    #expect(model.photos.first?.url == resolvedVideoURL)
    #expect(model.livePhotoPairs.isEmpty)

    #expect(try Data(contentsOf: stillURL) == stillBytesBefore)
    #expect(try Data(contentsOf: videoURL) == videoBytesBefore)
}
