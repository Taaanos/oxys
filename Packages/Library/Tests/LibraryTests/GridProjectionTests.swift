import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

private struct GridProjectionSeededRNG {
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

private func writeGridTestStill(
    at url: URL,
    captureTime: Date,
    contentIdentifier: String? = nil,
    type: UTType = .heic
) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let ctx = try #require(CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
    var properties: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: formatter.string(from: captureTime)
        ]
    ]
    if let contentIdentifier {
        properties[kCGImagePropertyMakerAppleDictionary] = ["17" as CFString: contentIdentifier]
    }
    CGImageDestinationAddImage(dest, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

private func writeGridTestMOV(at url: URL, contentIdentifier: String?) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    if let contentIdentifier {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = contentIdentifier as NSString
        writer.metadata = [item]
    }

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

@MainActor private func waitForLoaded(_ model: FolderModel) async {
    for _ in 0..<500 {
        if model.content == .photos,
           !model.isReadingCaptureTimes,
           !model.isReadingSidecars,
           !model.isResolvingLivePhotos {
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor private func referenceProjection(for model: FolderModel) -> (
    visible: [Photo],
    entries: [BurstGridEntry],
    visibleLivePhotoStillURLs: Set<URL>,
    areAllLivePhotosExpanded: Bool,
    visibleBurstIDs: Set<Int>,
    areAllBurstsCollapsed: Bool,
    videoCount: Int
) {
    let keeping = model.filter.isNarrowing ? model.currentURL : nil
    let labels = model.filter.sortKey.usesFolderLabels ? model.folderLabels : [:]
    let shown = (model.filter.isNarrowing || !model.filter.isDefaultSort)
        ? model.filter.apply(to: model.photos, keeping: keeping, folderLabels: labels)
        : model.photos
    let canCollapse = model.canCollapseBursts
    let members = model.stackRule.isEnabled
        ? BurstGrouping.members(in: model.photos, rule: model.stackRule, scope: model.burstScope)
        : [:]
    let base = canCollapse
        ? BurstGrouping.gridEntries(from: shown, members: members, expansion: model.burstExpansion)
        : shown.map { BurstGridEntry(photo: $0, burst: nil) }
    let allowExpandedVideo = !(model.filter.isNarrowing && model.filter.mediaType == .photos)
    let entries = LivePhotoGridProjection.expand(
        entries: base,
        pairs: model.livePhotoPairs,
        expansion: model.livePhotoExpansion,
        allowExpandedVideo: allowExpandedVideo
    )
    var liveStills = Set<URL>()
    for entry in entries where entry.burst?.isCollapsed != true {
        if let livePhoto = entry.livePhoto {
            liveStills.insert(livePhoto.stillURL)
        }
    }
    let burstIDs = canCollapse ? Set(entries.compactMap { $0.burst?.burstID }) : []
    let videoCount = model.photos.reduce(0) { $0 + ($1.isVideo ? 1 : 0) }
    return (
        visible: shown,
        entries: entries,
        visibleLivePhotoStillURLs: liveStills,
        areAllLivePhotosExpanded: model.livePhotoExpansion.areAllExpanded(in: liveStills),
        visibleBurstIDs: burstIDs,
        areAllBurstsCollapsed: model.burstExpansion.areAllCollapsed(in: burstIDs),
        videoCount: videoCount
    )
}

private func makeMixedFixture(at root: URL) async throws {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    // Burst of 3 stills within 1 s
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0001.HEIC"), captureTime: base)
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0002.HEIC"), captureTime: base.addingTimeInterval(0.3))
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0003.HEIC"), captureTime: base.addingTimeInterval(0.6))
    // Live Photo pair (still + MOV with matching Content Identifier)
    let liveID1 = "534B2E83-A863-42B6-910F-630955D7271E"
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0010.HEIC"), captureTime: base.addingTimeInterval(10), contentIdentifier: liveID1)
    try await writeGridTestMOV(at: root.appendingPathComponent("IMG_0010.MOV"), contentIdentifier: liveID1)
    // Standalone JPEG
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0020.JPG"), captureTime: base.addingTimeInterval(20), type: .jpeg)
    // Live Photo pair inside a burst
    let liveID2 = "200918EA-A945-4FFD-A3C8-1FB911EE4DE6"
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0030.HEIC"), captureTime: base.addingTimeInterval(30), contentIdentifier: liveID2)
    try await writeGridTestMOV(at: root.appendingPathComponent("IMG_0030.MOV"), contentIdentifier: liveID2)
    try writeGridTestStill(at: root.appendingPathComponent("IMG_0031.HEIC"), captureTime: base.addingTimeInterval(30.4))
    // Standalone video
    try await writeGridTestMOV(at: root.appendingPathComponent("CLIP_0040.MOV"), contentIdentifier: nil)
}

@Suite @MainActor struct GridProjectionTests {
    @Test func arrowNavigationAndLookupsPerformZeroRebuilds() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try await makeMixedFixture(at: root.url)

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(root.url)
        await waitForLoaded(model)
        model.stopWatcher()

        // Warm caches in unfiltered state.
        let initialEntries = model.gridEntries
        #expect(!initialEntries.isEmpty)
        let projBuildsBefore = model.gridProjectionBuildCount
        let visBuildsBefore = model.visibleBuildCount

        _ = model.videoCount
        #expect(model.videoCount == 1)
        let videoBuildsAfterFirst = model.videoCountBuildCount

        // Walk forward and backward across Grid.
        for _ in 0..<initialEntries.count {
            model.moveInGrid(.next)
            _ = model.gridEntries
            _ = model.currentGridIndex
            _ = model.visibleLivePhotoStillURLs
            _ = model.areAllLivePhotosExpanded
            _ = model.visibleBurstIDs
            _ = model.areAllBurstsCollapsed
            _ = model.videoCount
            if let current = model.currentURL {
                _ = model.gridIndex(for: current)
            }
        }
        model.moveInGrid(.first)
        model.setCurrentInGrid(index: initialEntries.count - 1)
        model.moveInGrid(.previous)

        #expect(model.gridProjectionBuildCount == projBuildsBefore)
        #expect(model.visibleBuildCount == visBuildsBefore)
        #expect(model.videoCountBuildCount == videoBuildsAfterFirst)

        // Now enable a narrowing filter where all matching items stay matched while navigating.
        for photo in model.photos.prefix(3) {
            model.apply(.setRating(2), to: photo.url)
        }
        model.updateFilter { $0.stars = [2]; $0.isOn = true }
        _ = model.gridEntries
        let filteredProjBuilds = model.gridProjectionBuildCount
        let filteredVisBuilds = model.visibleBuildCount

        for _ in 0..<5 {
            model.moveInGrid(.next)
            _ = model.gridEntries
            _ = model.visibleLivePhotoStillURLs
            _ = model.areAllLivePhotosExpanded
        }
        for _ in 0..<5 {
            model.moveInGrid(.previous)
            _ = model.gridEntries
            _ = model.currentGridIndex
        }
        #expect(model.gridProjectionBuildCount == filteredProjBuilds)
        #expect(model.visibleBuildCount == filteredVisBuilds)
    }

    @Test func filteredViewStabilityKeepsEditedPhotoAndClearsOnMove() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try await makeMixedFixture(at: root.url)

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(root.url)
        await waitForLoaded(model)
        model.stopWatcher()

        let photo1 = model.photos[0].url
        let photo2 = model.photos[1].url
        let photo3 = model.photos[2].url
        model.apply(.setRating(2), to: photo1)
        model.apply(.setRating(2), to: photo2)
        model.apply(.setRating(2), to: photo3)
        model.updateFilter { $0.stars = [2]; $0.isOn = true }
        model.setCurrent(photo1)
        #expect(model.visible.map(\.url) == [photo1, photo2, photo3])

        let buildsBeforeCull = model.gridProjectionBuildCount
        // Demote photo1 out of the filter; ADR-006 keeps it visible while current.
        model.apply(.setRating(1), to: photo1)
        #expect(model.visible.map(\.url) == [photo1, photo2, photo3])
        #expect(model.gridEntries.contains { $0.photo.url == photo1 })
        #expect(model.gridProjectionBuildCount == buildsBeforeCull + 1)

        // Repeated reads reuse the cache.
        _ = model.gridEntries
        _ = model.visible
        #expect(model.gridProjectionBuildCount == buildsBeforeCull + 1)

        // Moving away drops photo1 from visible and gridEntries.
        model.moveInGrid(.next)
        #expect(model.currentURL == photo2)
        #expect(model.visible.map(\.url) == [photo2, photo3])
        #expect(!model.gridEntries.contains { $0.photo.url == photo1 })
        #expect(model.gridProjectionBuildCount == buildsBeforeCull + 2)

        // Moving between matching photos performs zero rebuilds.
        model.moveInGrid(.next)
        #expect(model.currentURL == photo3)
        #expect(model.gridProjectionBuildCount == buildsBeforeCull + 2)

        // Undo restores photo1 and makes it current again.
        model.undo()
        #expect(model.currentURL == photo1)
        #expect(model.visible.map(\.url) == [photo1, photo2, photo3])

        // Demoting and promoting the same current photo back into the filter clears effectiveKeeping cleanly.
        model.apply(.setRating(1), to: photo1)
        #expect(model.visible.map(\.url) == [photo1, photo2, photo3])
        model.apply(.setRating(2), to: photo1)
        _ = model.gridProjection
        let buildsAfterPromote = model.gridProjectionBuildCount
        model.moveInGrid(.next)
        #expect(model.currentURL == photo2)
        #expect(model.visible.map(\.url) == [photo1, photo2, photo3])
        #expect(model.gridProjectionBuildCount == buildsAfterPromote)
    }

    @Test func collapsedBurstCoverAndMediaActionPolicyMatchUncachedResults() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try await makeMixedFixture(at: root.url)

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(root.url)
        await waitForLoaded(model)
        model.stopWatcher()

        model.stackRule = .defaultRule
        model.burstExpansion.setAll(.collapsed)

        let firstBurstMember = model.photos[0].url
        let hiddenBurstMember = model.photos[1].url
        let beforeEntries = model.gridEntries
        #expect(beforeEntries[0].photo.url == firstBurstMember)
        #expect(model.gridIndex(for: hiddenBurstMember) == 0)

        // Star the hidden frame so it becomes the collapsed stack cover.
        model.apply(.setRating(4), to: hiddenBurstMember)
        let afterEntries = model.gridEntries
        #expect(afterEntries[0].photo.url == hiddenBurstMember)
        #expect(model.gridIndex(for: firstBurstMember) == 0)
        #expect(model.gridIndex(for: hiddenBurstMember) == 0)

        // MediaActionPolicy fast overloads match uncached behavior.
        let videoURL = try #require(model.photos.first(where: { $0.isVideo })).url
        let photoURL = try #require(model.photos.first(where: { !$0.isVideo })).url
        #expect(MediaActionPolicy.allowsExport(targets: [videoURL]) { model.photo(for: $0) }
                == MediaActionPolicy.allowsExport(targets: [videoURL], in: model.photos))
        #expect(MediaActionPolicy.allowsExport(targets: [videoURL, photoURL]) { model.photo(for: $0) }
                == MediaActionPolicy.allowsExport(targets: [videoURL, photoURL], in: model.photos))
        #expect(MediaActionPolicy.canEnterCompare(
            inGrid: true,
            current: model.photo(for: photoURL),
            selection: [],
            visible: model.visible,
            hasAtLeastTwoPhotos: model.photos.count - model.videoCount >= 2
        ) == MediaActionPolicy.canEnterCompare(
            inGrid: true,
            current: model.photo(for: photoURL),
            selection: [],
            visible: model.visible
        ))
        #expect(model.photo(for: URL(fileURLWithPath: "/nonexistent/IMG.ARW")) == nil)
    }

    @Test func livePhotoExpansionFastPathsMatchReference() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try await makeMixedFixture(at: root.url)

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(root.url)
        await waitForLoaded(model)
        model.stopWatcher()

        let base = model.photos.map { BurstGridEntry(photo: $0, burst: nil) }
        for defaultMode in [LivePhotoExpansionState.DefaultMode.collapsed, .expanded] {
            for allowVideo in [false, true] {
                let expansion = LivePhotoExpansionState(defaultMode: defaultMode)
                let trusted = LivePhotoGridProjection.expand(
                    entries: base,
                    pairs: model.livePhotoPairs,
                    expansion: expansion,
                    allowExpandedVideo: allowVideo,
                    trustPhotoLivePhotoFlag: true
                )
                let untrusted = LivePhotoGridProjection.expand(
                    entries: base,
                    pairs: model.livePhotoPairs,
                    expansion: expansion,
                    allowExpandedVideo: allowVideo,
                    trustPhotoLivePhotoFlag: false
                )
                #expect(trusted == untrusted)
            }
        }
    }

    @Test func seededSimulationMatchesReferenceAcrossFiltersStacksLivePhotosAndEdits() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try await makeMixedFixture(at: root.url)

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(root.url)
        await waitForLoaded(model)
        model.stopWatcher()

        let allPhotos = model.photos
        let allURLs = allPhotos.map(\.url) + model.livePhotoPairs.values.map(\.video.url)

        for seed in UInt64(1)...UInt64(16) {
            var rng = GridProjectionSeededRNG(seed: seed)
            model.updateFilter { $0 = PhotoFilter() }
            model.stackRule = .defaultRule
            model.burstExpansion.setAll(.expanded)
            model.livePhotoExpansion.setAll(.collapsed)

            for step in 0..<25 {
                let op = rng.int(in: 0..<10)
                switch op {
                case 0:
                    let nextStars: Set<Int> = switch rng.int(in: 0..<4) {
                    case 0: []
                    case 1: [0]
                    case 2: [2]
                    default: Set(1...5)
                    }
                    model.updateFilter { $0.stars = nextStars; $0.isOn = rng.bool() }
                case 1:
                    let media: MediaTypeFilter = switch rng.int(in: 0..<3) {
                    case 0: .all
                    case 1: .photos
                    default: .videos
                    }
                    model.updateFilter { $0.mediaType = media; $0.isOn = true }
                case 2:
                    let sort: SortKey = rng.bool() ? .captureTime : .filename
                    let asc = rng.bool()
                    model.updateFilter { $0.sortKey = sort; $0.ascending = asc }
                case 3:
                    model.stackRule = rng.bool() ? .defaultRule : .off
                case 4:
                    _ = model.toggleAllBursts()
                case 5:
                    _ = model.toggleAllLivePhotos()
                case 6:
                    let targets = allPhotos.map(\.url)
                    if let target = targets[safe: rng.int(in: 0..<targets.count)] {
                        if let still = model.livePhotoStillURL(for: target) {
                            model.toggleLivePhoto(still)
                        } else if let member = model.burstMember(for: target) {
                            model.toggleBurst(member.burstID)
                        }
                    }
                case 7:
                    if let target = allPhotos[safe: rng.int(in: 0..<allPhotos.count)] {
                        model.setCurrent(target.url)
                        let rating = rng.int(in: 0..<6)
                        model.apply(.setRating(rating), to: target.url)
                    }
                case 8:
                    if rng.bool() {
                        _ = model.undo()
                    } else {
                        _ = model.redo()
                    }
                default:
                    let move: FolderModel.Step = switch rng.int(in: 0..<4) {
                    case 0: .next
                    case 1: .previous
                    case 2: .first
                    default: .last
                    }
                    model.moveInGrid(move)
                }

                let expected = referenceProjection(for: model)
                let got = model.gridProjection
                if model.visible != expected.visible {
                    Issue.record("failing seed: \(seed) step \(step): visible mismatch")
                    return
                }
                if got.entries != expected.entries {
                    Issue.record("failing seed: \(seed) step \(step): gridEntries mismatch")
                    return
                }
                if got.visibleLivePhotoStillURLs != expected.visibleLivePhotoStillURLs {
                    Issue.record("failing seed: \(seed) step \(step): visibleLivePhotoStillURLs mismatch")
                    return
                }
                if got.areAllLivePhotosExpanded != expected.areAllLivePhotosExpanded {
                    Issue.record("failing seed: \(seed) step \(step): areAllLivePhotosExpanded mismatch")
                    return
                }
                if got.visibleBurstIDs != expected.visibleBurstIDs {
                    Issue.record("failing seed: \(seed) step \(step): visibleBurstIDs mismatch")
                    return
                }
                if got.areAllBurstsCollapsed != expected.areAllBurstsCollapsed {
                    Issue.record("failing seed: \(seed) step \(step): areAllBurstsCollapsed mismatch")
                    return
                }
                if model.videoCount != expected.videoCount {
                    Issue.record("failing seed: \(seed) step \(step): videoCount mismatch")
                    return
                }
                for url in allURLs {
                    let expectedIndex = expected.entries.firstIndex { $0.contains(url) }
                    if model.gridIndex(for: url) != expectedIndex {
                        Issue.record("failing seed: \(seed) step \(step): gridIndex mismatch for \(url.lastPathComponent)")
                        return
                    }
                }
                let expectedCurrentIndex = model.currentURL.flatMap { cur in expected.visible.firstIndex { $0.url == cur } }
                if model.currentIndex != expectedCurrentIndex {
                    Issue.record("failing seed: \(seed) step \(step): currentIndex mismatch")
                    return
                }
            }
        }
    }

    @Test func currentGridBurstTracksOnlyFocusedVisibleMultiFrameStack() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        try writeGridTestStill(at: root.url.appendingPathComponent("A1.heic"), captureTime: base)
        try writeGridTestStill(at: root.url.appendingPathComponent("A2.heic"), captureTime: base.addingTimeInterval(0.3))
        try writeGridTestStill(at: root.url.appendingPathComponent("SOLO.heic"), captureTime: base.addingTimeInterval(20))
        try writeGridTestStill(at: root.url.appendingPathComponent("B1.heic"), captureTime: base.addingTimeInterval(40))
        try writeGridTestStill(at: root.url.appendingPathComponent("B2.heic"), captureTime: base.addingTimeInterval(40.3))

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(root.url)
        await waitForLoaded(model)
        model.stopWatcher()

        let byName = Dictionary(uniqueKeysWithValues: model.photos.map { ($0.name, $0.url) })
        let stackA1 = try #require(byName["A1.heic"])
        let stackA2 = try #require(byName["A2.heic"])
        let solo = try #require(byName["SOLO.heic"])
        let stackB1 = try #require(byName["B1.heic"])

        model.stackRule = .defaultRule
        model.burstExpansion.setAll(.collapsed)

        model.setCurrent(solo)
        #expect(model.currentGridBurst == nil)

        model.setCurrent(stackA1)
        let burstA = try #require(model.currentGridBurst)
        #expect(burstA.isCollapsed)
        #expect(model.gridProjection.burst(for: stackA1) == burstA)

        model.setCurrent(stackB1)
        let burstB = try #require(model.currentGridBurst)
        #expect(burstB.isCollapsed)
        #expect(burstB.burstID != burstA.burstID)

        // Toggle only stack A and confirm stack B stays collapsed.
        model.setCurrent(stackA1)
        model.toggleBurst(burstA.burstID)
        let expandedA = try #require(model.currentGridBurst)
        #expect(!expandedA.isCollapsed)
        #expect(expandedA.burstID == burstA.burstID)
        #expect(model.gridProjection.burst(for: stackB1)?.isCollapsed == true)

        // Non-cover member of an expanded stack reports the stack state.
        model.setCurrent(stackA2)
        #expect(model.currentGridBurst?.burstID == burstA.burstID)
        #expect(model.currentGridBurst?.isCollapsed == false)

        // Filtering a stack down to one visible photo clears currentGridBurst.
        model.setCurrent(stackA1)
        model.apply(.setRating(3), to: stackA1)
        model.updateFilter { $0.setMinimumStars(3); $0.isOn = true }
        #expect(model.currentGridBurst == nil)
        model.updateFilter { $0 = PhotoFilter() }
        #expect(model.currentGridBurst != nil)

        // Sorting by filename or disabling stacking clears currentGridBurst.
        model.updateFilter { $0.sortKey = .filename }
        #expect(model.currentGridBurst == nil)
        model.updateFilter { $0.sortKey = .captureTime }
        model.stackRule = .off
        #expect(model.currentGridBurst == nil)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
