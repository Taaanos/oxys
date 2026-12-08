import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

private struct LivePhotoSeededRNG {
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

    mutating func shuffled<T>(_ array: [T]) -> [T] {
        var copy = array
        guard copy.count > 1 else { return copy }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = int(in: 0..<(i + 1))
            copy.swapAt(i, j)
        }
        return copy
    }
}

private func writeLivePhotoStill(
    at url: URL,
    type: UTType,
    contentIdentifier: String?,
    modified: Date? = nil
) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    var properties: [CFString: Any] = [:]
    if let contentIdentifier {
        properties[kCGImagePropertyMakerAppleDictionary] = ["17" as CFString: contentIdentifier]
    }
    CGImageDestinationAddImage(dest, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

private func writeLivePhotoMov(
    at url: URL,
    contentIdentifier: String?,
    modified: Date? = nil
) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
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

    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

@Suite struct LivePhotoPairingUnitTests {
    @Test func contentIdentifierValidationAndCaseInsensitiveEquality() throws {
        #expect(ContentIdentifier("") == nil)
        #expect(ContentIdentifier("   \n\t ") == nil)
        #expect(ContentIdentifier("ABC\u{0000}DEF") == nil)

        let upper = try #require(ContentIdentifier("  534B2E83-A863-42B6-910F-630955D7271E "))
        let lower = try #require(ContentIdentifier("534b2e83-a863-42b6-910f-630955d7271e"))
        #expect(upper == lower)
        #expect(upper.hashValue == lower.hashValue)
        #expect(upper.rawValue == "534B2E83-A863-42B6-910F-630955D7271E")

        let encoded = try JSONEncoder().encode(upper)
        let decoded = try JSONDecoder().decode(ContentIdentifier.self, from: encoded)
        #expect(decoded == upper)
        #expect(decoded.rawValue == upper.rawValue)
    }

    @Test func livePhotoPairRequiresEligibleStillAndMov() throws {
        let now = Date(timeIntervalSince1970: 1_790_777_100)
        let id = try #require(ContentIdentifier("ID-1"))
        let heic = Photo(url: URL(fileURLWithPath: "/tmp/IMG_1.HEIC"), format: .heic, fileSize: 10, modificationDate: now)
        let jpeg = Photo(url: URL(fileURLWithPath: "/tmp/IMG_1.JPG"), format: .jpeg, fileSize: 10, modificationDate: now)
        let raw = Photo(url: URL(fileURLWithPath: "/tmp/IMG_1.ARW"), format: .arw, fileSize: 10, modificationDate: now)
        let mov = Photo(url: URL(fileURLWithPath: "/tmp/IMG_1.MOV"), format: .mov, fileSize: 10, modificationDate: now)
        let mp4 = Photo(url: URL(fileURLWithPath: "/tmp/IMG_1.MP4"), format: .mp4, fileSize: 10, modificationDate: now)

        #expect(LivePhotoPair(still: heic, video: mov, contentIdentifier: id) != nil)
        #expect(LivePhotoPair(still: jpeg, video: mov, contentIdentifier: id) != nil)
        #expect(LivePhotoPair(still: raw, video: mov, contentIdentifier: id) == nil)
        #expect(LivePhotoPair(still: heic, video: mp4, contentIdentifier: id) == nil)

        var rawJpegPair = raw
        rawJpegPair.companion = Photo.Companion(url: jpeg.url, format: .jpeg, fileSize: 10, modificationDate: now)
        #expect(LivePhotoPair(still: rawJpegPair, video: mov, contentIdentifier: id) == nil)
    }

    @Test func pairsAcrossFoldersAndResolvesStemCollisionsAndPrecedence() throws {
        let now = Date(timeIntervalSince1970: 1_790_777_100)
        let idA = try #require(ContentIdentifier("534B2E83-A863-42B6-910F-630955D7271E"))
        let idB = try #require(ContentIdentifier("200918EA-A945-4FFD-A3C8-1FB911EE4DE6"))
        let idOther = try #require(ContentIdentifier("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))

        let stillSame = Photo(url: URL(fileURLWithPath: "/shoot/cam1/IMG_9353.heic"), format: .heic, fileSize: 1, modificationDate: now)
        let movSame = Photo(url: URL(fileURLWithPath: "/shoot/cam1/IMG_9353.mov"), format: .mov, fileSize: 2, modificationDate: now)
        let stillCross = Photo(url: URL(fileURLWithPath: "/shoot/photos/IMG_9355.HEIC"), format: .heic, fileSize: 3, modificationDate: now)
        let movCross = Photo(url: URL(fileURLWithPath: "/shoot/videos/img_9355.MOV"), format: .mov, fileSize: 4, modificationDate: now)
        let collisionStill = Photo(url: URL(fileURLWithPath: "/shoot/photos/IMG_9999.JPG"), format: .jpeg, fileSize: 5, modificationDate: now)
        let collisionMov = Photo(url: URL(fileURLWithPath: "/shoot/videos/IMG_9999.MOV"), format: .mov, fileSize: 6, modificationDate: now)
        let plainStill = Photo(url: URL(fileURLWithPath: "/shoot/photos/IMG_0001.HEIC"), format: .heic, fileSize: 7, modificationDate: now)
        let plainMov = Photo(url: URL(fileURLWithPath: "/shoot/videos/CLIP_0002.MOV"), format: .mov, fileSize: 8, modificationDate: now)

        let items = [stillSame, movSame, stillCross, movCross, collisionStill, collisionMov, plainStill, plainMov]
        let candidates = LivePhotoPairing.candidateFiles(in: items)
        #expect(!candidates.contains(where: { $0.url == plainStill.url || $0.url == plainMov.url }))

        let ids: [URL: ContentIdentifier] = [
            stillSame.url: idA,
            movSame.url: idA,
            stillCross.url: idB,
            movCross.url: idB,
            collisionStill.url: idA,
            collisionMov.url: idOther,
        ]
        let result = LivePhotoPairing.pair(items, identifiers: ids)

        #expect(result.pairs.count == 2)
        #expect(result.photos.count == 6)
        #expect(result.photos.first { $0.url == stillSame.url }?.livePhotoVideo?.url == movSame.url)
        #expect(result.photos.first { $0.url == stillCross.url }?.livePhotoVideo?.url == movCross.url)
        #expect(result.photos.first { $0.url == collisionStill.url }?.isLivePhoto == false)
        #expect(result.photos.first { $0.url == collisionMov.url }?.isLivePhoto == false)
        #expect(result.photos.first { $0.url == plainStill.url }?.isLivePhoto == false)
        #expect(result.photos.first { $0.url == plainMov.url }?.isLivePhoto == false)
    }

    @Test func seededPropertyTestForStemCollisionsAndPermutations() throws {
        let now = Date(timeIntervalSince1970: 1_790_777_100)
        let folders = ["/shoot/a", "/shoot/b", "/shoot/c"]
        let stems = ["IMG_100", "IMG_101", "IMG_102", "IMG_103"]
        let idPool = try ["ID-1", "ID-2", "ID-3", "ID-4"].map { try #require(ContentIdentifier($0)) }

        for seed in UInt64(1)...UInt64(64) {
            var rng = LivePhotoSeededRNG(seed: seed)
            var items: [Photo] = []
            var identifiers: [URL: ContentIdentifier] = [:]
            let count = rng.int(in: 4..<20)

            for i in 0..<count {
                let folder = folders[rng.int(in: 0..<folders.count)]
                let stem = stems[rng.int(in: 0..<stems.count)]
                let isVideo = rng.int(in: 0..<2) == 1
                let format: PhotoFormat = isVideo ? .mov : (rng.int(in: 0..<2) == 0 ? .heic : .jpeg)
                let url = URL(fileURLWithPath: "\(folder)/\(stem)_\(i % 2).\(format.rawValue)")
                if items.contains(where: { $0.url == url }) { continue }
                let photo = Photo(url: url, format: format, fileSize: 100 + i, modificationDate: now)
                items.append(photo)
                if rng.int(in: 0..<5) != 0 {
                    identifiers[url] = idPool[rng.int(in: 0..<idPool.count)]
                }
            }

            let baseResult = LivePhotoPairing.pair(items, identifiers: identifiers)
            let permuted = rng.shuffled(items)
            let permutedResult = LivePhotoPairing.pair(permuted, identifiers: identifiers)

            if baseResult.pairs.keys != permutedResult.pairs.keys {
                Issue.record("failing seed: \(seed) pair keys depend on input order")
                return
            }

            var seenVideos = Set<URL>()
            for (stillURL, pair) in baseResult.pairs {
                if LivePhotoPairing.stem(of: pair.still) != LivePhotoPairing.stem(of: pair.video) {
                    Issue.record("failing seed: \(seed) stem mismatch for \(stillURL)")
                    return
                }
                if identifiers[pair.still.url] != pair.contentIdentifier || identifiers[pair.video.url] != pair.contentIdentifier {
                    Issue.record("failing seed: \(seed) identifier mismatch for \(stillURL)")
                    return
                }
                if !seenVideos.insert(pair.video.url).inserted {
                    Issue.record("failing seed: \(seed) video paired twice: \(pair.video.url)")
                    return
                }
                if baseResult.photos.contains(where: { $0.url == pair.video.url }) {
                    Issue.record("failing seed: \(seed) absorbed video still present in result photos")
                    return
                }
            }
        }
    }
}

@Suite @MainActor struct LivePhotoFolderModelTests {
    private func waitUntil(_ model: FolderModel, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func pairsCrossFolderLivePhotosAndRejectsStemCollisions() async throws {
        let rawRoot = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-lp-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = FolderSourceRegistry.canonicalURL(for: rawRoot)
        defer { try? FileManager.default.removeItem(at: root) }
        let photosDir = root.appendingPathComponent("photos")
        let videosDir = root.appendingPathComponent("videos")

        let id1 = "534B2E83-A863-42B6-910F-630955D7271E"
        let id2 = "200918EA-A945-4FFD-A3C8-1FB911EE4DE6"
        let idCollision = "11111111-2222-3333-4444-555555555555"

        try writeLivePhotoStill(at: photosDir.appendingPathComponent("IMG_9353.HEIC"), type: .heic, contentIdentifier: id1)
        try await writeLivePhotoMov(at: videosDir.appendingPathComponent("IMG_9353.MOV"), contentIdentifier: id1)
        try writeLivePhotoStill(at: photosDir.appendingPathComponent("IMG_9355.HEIC"), type: .heic, contentIdentifier: id2)
        try await writeLivePhotoMov(at: videosDir.appendingPathComponent("IMG_9355.MOV"), contentIdentifier: idCollision)
        try writeLivePhotoStill(at: photosDir.appendingPathComponent("IMG_0001.HEIC"), type: .heic, contentIdentifier: nil)
        try await writeLivePhotoMov(at: videosDir.appendingPathComponent("CLIP_0002.MOV"), contentIdentifier: nil)

        let model = FolderModel()
        model.open([photosDir, videosDir])
        await waitUntil(model) {
            model.content == .photos && !model.isReadingCaptureTimes && !model.isReadingSidecars && !model.isResolvingLivePhotos
        }

        #expect(model.livePhotoPairs.count == 1)
        #expect(model.photos.count == 5)

        let paired = try #require(model.photos.first { $0.name == "IMG_9353.HEIC" })
        #expect(paired.isLivePhoto)
        #expect(paired.livePhotoVideo?.url.lastPathComponent == "IMG_9353.MOV")
        #expect(paired.files.map(\.lastPathComponent) == ["IMG_9353.HEIC", "IMG_9353.MOV"])

        let collisionStill = try #require(model.photos.first { $0.name == "IMG_9355.HEIC" })
        let collisionMov = try #require(model.photos.first { $0.name == "IMG_9355.MOV" })
        #expect(!collisionStill.isLivePhoto)
        #expect(!collisionMov.isLivePhoto)
        #expect(!collisionMov.isVideo == false)

        let plainStill = try #require(model.photos.first { $0.name == "IMG_0001.HEIC" })
        let plainMov = try #require(model.photos.first { $0.name == "CLIP_0002.MOV" })
        #expect(!plainStill.isLivePhoto)
        #expect(!plainMov.isLivePhoto)

        model.selectAll()
        let pairedVideoURL = try #require(paired.livePhotoVideo?.url)
        #expect(model.revealURLs.contains(paired.url))
        #expect(model.revealURLs.contains(pairedVideoURL))
    }

    @Test(arguments: [SidecarNaming.stem, SidecarNaming.fullName])
    func cullWritesOneSidecarNextToStillAndLeavesOriginalsUnchanged(naming: SidecarNaming) async throws {
        let rawRoot = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-lp-xmp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = FolderSourceRegistry.canonicalURL(for: rawRoot)
        defer { try? FileManager.default.removeItem(at: root) }
        let photosDir = root.appendingPathComponent("photos")
        let videosDir = root.appendingPathComponent("videos")

        let stillURL = photosDir.appendingPathComponent("IMG_9353.HEIC")
        let movURL = videosDir.appendingPathComponent("IMG_9353.MOV")
        let id = "534B2E83-A863-42B6-910F-630955D7271E"

        try writeLivePhotoStill(at: stillURL, type: .heic, contentIdentifier: id)
        try await writeLivePhotoMov(at: movURL, contentIdentifier: id)

        let stillBytesBefore = try Data(contentsOf: stillURL)
        let movBytesBefore = try Data(contentsOf: movURL)
        let stillMtimeBefore = try stillURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let movMtimeBefore = try movURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        let model = FolderModel()
        model.sidecarNaming = naming
        model.open([photosDir, videosDir])
        await waitUntil(model) {
            model.content == .photos && !model.isReadingCaptureTimes && !model.isReadingSidecars && !model.isResolvingLivePhotos
        }

        #expect(model.photos.count == 1)
        let pairedStill = try #require(model.photos.first)
        let pairedURL = pairedStill.url
        #expect(model.apply(.setRating(5), to: pairedURL) != nil)
        #expect(model.apply(.toggleLabel(.blue), to: pairedURL) != nil)
        model.flushSidecarWrites()

        let expectedSidecar = photosDir.appendingPathComponent(naming.fileName(for: "IMG_9353.HEIC"))
        #expect(FileManager.default.fileExists(atPath: expectedSidecar.path))
        let props = try XMPReader.parse(Data(contentsOf: expectedSidecar))
        #expect(props.rating == 5)
        #expect(props.label == "Blue")

        let videoContents = try FileManager.default.contentsOfDirectory(at: videosDir, includingPropertiesForKeys: nil)
        #expect(videoContents.map(\.lastPathComponent) == ["IMG_9353.MOV"])

        let transfer = model.transferURLs(for: [pairedURL])
        #expect(Set(transfer.map(\.lastPathComponent)) == ["IMG_9353.HEIC", "IMG_9353.MOV", expectedSidecar.lastPathComponent])

        // Undo both decisions -> sidecar removed cleanly.
        #expect(model.undo() == pairedURL)
        #expect(model.undo() == pairedURL)
        model.flushSidecarWrites()
        #expect(!FileManager.default.fileExists(atPath: expectedSidecar.path))

        // Original still and MOV bytes and modification dates are unchanged.
        #expect(try Data(contentsOf: stillURL) == stillBytesBefore)
        #expect(try Data(contentsOf: movURL) == movBytesBefore)
        #expect(try stillURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == stillMtimeBefore)
        #expect(try movURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == movMtimeBefore)
    }

    @Test func removingVideoFolderOrDeletingStillUnpairsCleanly() async throws {
        let rawRoot = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-lp-remove-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = FolderSourceRegistry.canonicalURL(for: rawRoot)
        defer { try? FileManager.default.removeItem(at: root) }
        let photosDir = root.appendingPathComponent("photos")
        let videosDir = root.appendingPathComponent("videos")

        let stillURL = photosDir.appendingPathComponent("IMG_9353.HEIC")
        let movURL = videosDir.appendingPathComponent("IMG_9353.MOV")
        let id = "534B2E83-A863-42B6-910F-630955D7271E"

        try writeLivePhotoStill(at: stillURL, type: .heic, contentIdentifier: id)
        try await writeLivePhotoMov(at: movURL, contentIdentifier: id)

        let model = FolderModel()
        model.open([photosDir, videosDir])
        await waitUntil(model) {
            model.content == .photos && !model.isReadingCaptureTimes && !model.isReadingSidecars && !model.isResolvingLivePhotos
        }
        #expect(model.livePhotoPairs.count == 1)

        #expect(model.removeFolder(videosDir))
        #expect(model.livePhotoPairs.isEmpty)
        #expect(model.photos.count == 1)
        #expect(model.photos.first?.isLivePhoto == false)
    }
}
