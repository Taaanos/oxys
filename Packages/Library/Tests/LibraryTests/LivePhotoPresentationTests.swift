import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

private struct PresentationSeededRNG {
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

private func makeStill(name: String, time: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> Photo {
    Photo(
        url: URL(fileURLWithPath: "/tmp/live/\(name).HEIC"),
        format: .heic,
        fileSize: 1000,
        modificationDate: time,
        captureTime: time
    )
}

private func makeMOV(name: String, time: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> Photo {
    Photo(
        url: URL(fileURLWithPath: "/tmp/live/\(name).MOV"),
        format: .mov,
        fileSize: 2000,
        modificationDate: time,
        captureTime: time
    )
}

private func writeTestStill(at url: URL, contentIdentifier: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let ctx = try #require(CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = [
        kCGImagePropertyMakerAppleDictionary: ["17" as CFString: contentIdentifier]
    ]
    CGImageDestinationAddImage(dest, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

private func writeTestMOV(at url: URL, contentIdentifier: String) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let item = AVMutableMetadataItem()
    item.identifier = .quickTimeMetadataContentIdentifier
    item.dataType = kCMMetadataBaseDataType_UTF8 as String
    item.value = contentIdentifier as NSString
    writer.metadata = [item]

    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.jpeg,
        AVVideoWidthKey: 16,
        AVVideoHeightKey: 16,
    ])
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
    try writer.start()
    writer.startSession(atSourceTime: .zero)

    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
    #expect(status == kCVReturnSuccess)
    let pb = try #require(buffer)
    try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: pb), with: .zero)
    receiver.finish()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

@Test func expansionStateDefaultsCollapsedAndSupportsOverridesAndToggleAll() {
    var state = LivePhotoExpansionState()
    let a = URL(fileURLWithPath: "/tmp/a.HEIC")
    let b = URL(fileURLWithPath: "/tmp/b.HEIC")
    #expect(state.defaultMode == .collapsed)
    #expect(!state.isExpanded(a))
    #expect(!state.areAllExpanded(in: [a, b]))

    state.toggle(a)
    #expect(state.isExpanded(a))
    #expect(!state.isExpanded(b))
    #expect(!state.areAllExpanded(in: [a, b]))

    let next = state.toggleAll(in: [a, b])
    #expect(next == .expanded)
    #expect(state.isExpanded(a))
    #expect(state.isExpanded(b))
    #expect(state.areAllExpanded(in: [a, b]))

    let collapsed = state.toggleAll(in: [a, b])
    #expect(collapsed == .collapsed)
    #expect(!state.isExpanded(a))
    #expect(!state.isExpanded(b))

    state.setExpanded(a)
    state.resetOverrides()
    #expect(!state.isExpanded(a))
}

@Test func gridProjectionKeepsCollapsedPairAsOneCellAndExpandsIntoAdjacentStillAndVideo() throws {
    let id = try #require(ContentIdentifier("11111111-2222-3333-4444-555555555555"))
    let still = makeStill(name: "IMG_9353")
    let mov = makeMOV(name: "IMG_9353")
    let plain = makeStill(name: "IMG_9354")
    let paired = LivePhotoPairing.pair([still, mov, plain], identifiers: [still.url: id, mov.url: id])
    let base = paired.photos.map { BurstGridEntry(photo: $0, burst: nil) }

    var expansion = LivePhotoExpansionState(defaultMode: .collapsed)
    let collapsed = LivePhotoGridProjection.expand(entries: base, pairs: paired.pairs, expansion: expansion)
    #expect(collapsed.count == 2)
    #expect(collapsed[0].livePhoto == .collapsed(stillURL: still.url))
    #expect(collapsed[1].livePhoto == nil)

    expansion.setExpanded(still.url)
    let expanded = LivePhotoGridProjection.expand(entries: base, pairs: paired.pairs, expansion: expansion)
    #expect(expanded.count == 3)
    #expect(expanded[0].photo.url == still.url)
    #expect(expanded[0].livePhoto == .expandedStill(stillURL: still.url))
    #expect(expanded[1].photo.url == mov.url)
    #expect(expanded[1].livePhoto == .expandedVideo(stillURL: still.url))
    #expect(expanded[2].photo.url == plain.url)

    let photosOnly = LivePhotoGridProjection.expand(
        entries: base,
        pairs: paired.pairs,
        expansion: expansion,
        allowExpandedVideo: false
    )
    #expect(photosOnly.count == 2)
    #expect(photosOnly[0].livePhoto == .collapsed(stillURL: still.url))
}

@Test func gridProjectionCollapsedBurstKeepsSingleCellEvenWhenLivePhotoExpanded() throws {
    let id = try #require(ContentIdentifier("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
    let still = makeStill(name: "IMG_9353")
    let mov = makeMOV(name: "IMG_9353")
    let burstSecond = makeStill(name: "IMG_9354")
    let paired = LivePhotoPairing.pair([still, mov, burstSecond], identifiers: [still.url: id, mov.url: id])
    let base = [
        BurstGridEntry(
            photo: paired.photos[0],
            burst: .collapsed(burstID: 0, count: 2, memberURLs: paired.photos.map(\.url))
        )
    ]
    let expansion = LivePhotoExpansionState(defaultMode: .expanded)
    let projected = LivePhotoGridProjection.expand(entries: base, pairs: paired.pairs, expansion: expansion)
    #expect(projected.count == 1)
    #expect(projected[0].livePhoto == .collapsed(stillURL: still.url))
}

@Test func gridProjectionSeededSimulationMatchesInvariants() throws {
    let seed: UInt64 = 0x5EED_B350_0001
    var rng = PresentationSeededRNG(seed: seed)
    let id = try #require(ContentIdentifier("12345678-1234-1234-1234-1234567890AB"))

    for iteration in 0..<200 {
        var raw: [Photo] = []
        var ids: [URL: ContentIdentifier] = [:]
        var expectedPairs = 0
        for i in 0..<6 {
            let t = Date(timeIntervalSince1970: 1_700_000_000 + Double(i))
            let still = makeStill(name: "IMG_\(9000 + i)", time: t)
            raw.append(still)
            if rng.bool() {
                let mov = makeMOV(name: "IMG_\(9000 + i)", time: t)
                raw.append(mov)
                ids[still.url] = id
                ids[mov.url] = id
                expectedPairs += 1
            }
        }
        let paired = LivePhotoPairing.pair(raw, identifiers: ids)
        #expect(paired.pairs.count == expectedPairs, "seed=\(seed) iteration=\(iteration)")
        let base = paired.photos.map { BurstGridEntry(photo: $0, burst: nil) }
        var expansion = LivePhotoExpansionState(defaultMode: rng.bool() ? .collapsed : .expanded)
        for pairURL in paired.pairs.keys where rng.bool() {
            expansion.toggle(pairURL)
        }
        let allowExpandedVideo = rng.bool()
        let projected = LivePhotoGridProjection.expand(
            entries: base,
            pairs: paired.pairs,
            expansion: expansion,
            allowExpandedVideo: allowExpandedVideo
        )
        let expandedCount = allowExpandedVideo
            ? paired.pairs.keys.filter { expansion.isExpanded($0) }.count
            : 0
        #expect(projected.count == base.count + expandedCount, "seed=\(seed) iteration=\(iteration)")
        for (idx, entry) in projected.enumerated() where entry.livePhoto?.isExpandedVideo == true {
            #expect(idx > 0, "seed=\(seed) iteration=\(iteration)")
            #expect(projected[idx - 1].livePhoto == .expandedStill(stillURL: entry.livePhoto!.stillURL),
                    "seed=\(seed) iteration=\(iteration)")
        }
    }
}

@Test func playbackStateAutoplaysOnceSilentlyAndRespectsSettingAndZoom() {
    let still = URL(fileURLWithPath: "/tmp/IMG_9353.HEIC")
    let mov = URL(fileURLWithPath: "/tmp/IMG_9353.MOV")

    var disabled = LivePhotoPlaybackState.idle
    #expect(disabled.handle(.select(stillURL: still, videoURL: mov, autoplay: false, isFit: true)) == [])
    #expect(disabled == .ready(stillURL: still, videoURL: mov))
    #expect(disabled.handle(.autoplayDwellElapsed(stillURL: still)) == [])

    var state = LivePhotoPlaybackState.idle
    #expect(state.handle(.select(stillURL: still, videoURL: mov, autoplay: true, isFit: true)) == [.scheduleAutoplayDwell(stillURL: still)])
    #expect(state == .pendingAutoplay(stillURL: still, videoURL: mov))

    // Re-selecting the same pair (e.g. stand-in -> full preview) does not restart dwell or playback.
    #expect(state.handle(.select(stillURL: still, videoURL: mov, autoplay: true, isFit: true)) == [])

    #expect(state.handle(.autoplayDwellElapsed(stillURL: still)) == [.prepareSilentPlayer(videoURL: mov)])
    #expect(state == .preparing(stillURL: still, videoURL: mov, trigger: .autoplay))
    #expect(state.handle(.playerReady(videoURL: mov)) == [.replaySilentFromStart])
    #expect(state == .playing(stillURL: still, videoURL: mov, trigger: .autoplay))
    #expect(state.isOverlayVisible)

    #expect(state.handle(.playerReachedEnd(videoURL: mov)) == [.pauseAndHideOverlay])
    #expect(state == .pausedStandby(stillURL: still, videoURL: mov))
    #expect(!state.isOverlayVisible)

    // Hold replays from standby and stops when released.
    #expect(state.handle(.beginHoldReplay) == [.replaySilentFromStart])
    #expect(state == .playing(stillURL: still, videoURL: mov, trigger: .hold))
    #expect(state.handle(.endHoldReplay) == [.pauseAndHideOverlay])
    #expect(state == .pausedStandby(stillURL: still, videoURL: mov))

    // Command replay starts playback and zooming past Fit stops it.
    #expect(state.handle(.triggerCommandReplay) == [.replaySilentFromStart])
    #expect(state.handle(.zoomChanged(isFit: false)) == [.pauseAndHideOverlay])
    #expect(state == .pausedStandby(stillURL: still, videoURL: mov))
}

@Test func playbackStateSeededSimulationPreservesInvariants() {
    let seed: UInt64 = 0x5EED_B350_0002
    var rng = PresentationSeededRNG(seed: seed)
    let stills = [
        URL(fileURLWithPath: "/tmp/IMG_9353.HEIC"),
        URL(fileURLWithPath: "/tmp/IMG_9355.HEIC"),
    ]
    let movs = [
        URL(fileURLWithPath: "/tmp/IMG_9353.MOV"),
        URL(fileURLWithPath: "/tmp/IMG_9355.MOV"),
    ]

    var state = LivePhotoPlaybackState.idle
    for step in 0..<400 {
        let pairIdx = rng.int(in: 0..<2)
        let event: LivePhotoPlaybackEvent = switch rng.int(in: 0..<11) {
        case 0: .select(stillURL: stills[pairIdx], videoURL: movs[pairIdx], autoplay: rng.bool(), isFit: rng.bool())
        case 1: .clear
        case 2: .autoplayDwellElapsed(stillURL: stills[pairIdx])
        case 3: .zoomChanged(isFit: rng.bool())
        case 4: .cancelPlayback
        case 5: .beginHoldReplay
        case 6: .endHoldReplay
        case 7: .triggerCommandReplay
        case 8: .playerReady(videoURL: movs[pairIdx])
        case 9: .playerReachedEnd(videoURL: movs[pairIdx])
        default: .playerFailed(videoURL: movs[pairIdx])
        }

        _ = state.handle(event)
        if state.isOverlayVisible {
            #expect(state.isPlaying, "seed=\(seed) step=\(step)")
            #expect(state.stillURL != nil && state.videoURL != nil, "seed=\(seed) step=\(step)")
        }
        if case .idle = state {
            #expect(!state.canReplay, "seed=\(seed) step=\(step)")
        }
    }
}

@Test @MainActor func folderModelLivePhotoExpandCollapseAndSingleSidecar() async throws {
    let rawRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("oxys-live-photo-b35-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
    let root = rawRoot.resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }

    let stillA = root.appendingPathComponent("IMG_9353.HEIC")
    let movA = root.appendingPathComponent("IMG_9353.MOV")
    let stillB = root.appendingPathComponent("IMG_9355.HEIC")
    let movB = root.appendingPathComponent("IMG_9355.MOV")

    let idA = "534B2E83-A863-42B6-910F-630955D7271E"
    let idB = "200918EA-A945-4FFD-A3C8-1FB911EE4DE6"

    try writeTestStill(at: stillA, contentIdentifier: idA)
    try await writeTestMOV(at: movA, contentIdentifier: idA)
    try writeTestStill(at: stillB, contentIdentifier: idB)
    try await writeTestMOV(at: movB, contentIdentifier: idB)

    let model = FolderModel()
    model.open(root)
    for _ in 0..<500 {
        if model.content == .photos,
           !model.isReadingCaptureTimes,
           !model.isReadingSidecars,
           !model.isResolvingLivePhotos {
            break
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.livePhotoPairs.count == 2)
    let resolvedStillA = try #require(model.photos.first { $0.name == "IMG_9353.HEIC" }).url
    let resolvedMovA = try #require(model.livePhotoPairs[resolvedStillA]?.video.url)

    // Default collapsed: 1 cell per pair.
    #expect(model.gridEntries.count == 2)
    #expect(model.gridEntries.allSatisfy { $0.livePhoto == .collapsed(stillURL: $0.photo.url) })

    // Expand one pair -> 3 cells; both cells share the still's decision and single sidecar.
    model.toggleLivePhoto(resolvedStillA)
    #expect(model.gridEntries.count == 3)
    #expect(model.gridEntries[0].photo.url == resolvedStillA)
    #expect(model.gridEntries[0].livePhoto == .expandedStill(stillURL: resolvedStillA))
    #expect(model.gridEntries[1].photo.url == resolvedMovA)
    #expect(model.gridEntries[1].livePhoto == .expandedVideo(stillURL: resolvedStillA))

    // Culling both cells of the expanded pair applies once to the still's sidecar (no double-toggle).
    model.clickInGrid(resolvedStillA, mode: .replace)
    model.clickInGrid(resolvedMovA, mode: .range)
    model.apply(.toggleReject, toAll: model.cullTargets)
    #expect(model.decision(for: resolvedStillA)?.isReject == true)
    #expect(model.decision(for: resolvedMovA)?.isReject == true)
    model.flushSidecarWrites()

    let stillSidecar = root.appendingPathComponent("IMG_9353.xmp")
    let movSidecar = root.appendingPathComponent("IMG_9353.MOV.xmp")
    #expect(FileManager.default.fileExists(atPath: stillSidecar.path))
    #expect(!FileManager.default.fileExists(atPath: movSidecar.path))

    // Collapsing while currentURL is the expanded MOV remaps currentURL and selection back to the still.
    model.clickInGrid(resolvedMovA, mode: .replace)
    #expect(model.currentURL == resolvedMovA)
    model.toggleLivePhoto(resolvedStillA)
    #expect(model.gridEntries.count == 2)
    #expect(model.currentURL == resolvedStillA)
    #expect(model.selection.urls == [resolvedStillA])
}
