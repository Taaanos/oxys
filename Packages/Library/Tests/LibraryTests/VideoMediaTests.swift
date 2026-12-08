import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Metadata
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

private struct VideoSeededRNG {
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

private func writeSyntheticMov(at url: URL, creationDate: String, modified: Date? = nil) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let item = AVMutableMetadataItem()
    item.identifier = .quickTimeMetadataCreationDate
    item.dataType = kCMMetadataBaseDataType_UTF8 as String
    item.value = creationDate as NSString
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

    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

private func writeSyntheticJPEG(at url: URL, dateTimeOriginal: String, offset: String? = nil, modified: Date? = nil) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal]
    if let offset {
        exif["OffsetTimeOriginal" as CFString] = offset
    }
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

@Suite struct VideoPairingAndFilterTests {
    @Test func rawJpegPairingNeverPairsVideosWithRawsOrJpegs() throws {
        let now = Date(timeIntervalSince1970: 1_790_777_100)
        let items = [
            Photo(url: URL(fileURLWithPath: "/tmp/CLIP_01.ARW"), format: .arw, fileSize: 100, modificationDate: now),
            Photo(url: URL(fileURLWithPath: "/tmp/CLIP_01.MOV"), format: .mov, fileSize: 200, modificationDate: now),
            Photo(url: URL(fileURLWithPath: "/tmp/CLIP_01.JPG"), format: .jpeg, fileSize: 50, modificationDate: now),
            Photo(url: URL(fileURLWithPath: "/tmp/CLIP_02.MP4"), format: .mp4, fileSize: 300, modificationDate: now),
            Photo(url: URL(fileURLWithPath: "/tmp/CLIP_02.m4v"), format: .m4v, fileSize: 300, modificationDate: now),
        ]
        let paired = RawJpegPairing.pair(items)
        #expect(paired.count == 4)
        #expect(paired.first { $0.name == "CLIP_01.ARW" }?.companion?.format == .jpeg)
        #expect(paired.contains { $0.name == "CLIP_01.MOV" && !$0.isPair })
        #expect(paired.contains { $0.name == "CLIP_02.MP4" && !$0.isPair })
        #expect(paired.contains { $0.name == "CLIP_02.m4v" && !$0.isPair })
    }

    @Test func mediaTypeFilterMatchesAndPreservesSessionCompatibility() throws {
        let now = Date(timeIntervalSince1970: 1_790_777_100)
        let photo = Photo(url: URL(fileURLWithPath: "/tmp/IMG_1.ARW"), format: .arw, fileSize: 1, modificationDate: now, captureTime: now)
        let video = Photo(url: URL(fileURLWithPath: "/tmp/CLIP_1.MOV"), format: .mov, fileSize: 1, modificationDate: now, captureTime: now.addingTimeInterval(5))
        let list = [photo, video]

        var filter = PhotoFilter()
        #expect(!filter.hasCriteria)
        #expect(filter.apply(to: list).map(\.name) == ["IMG_1.ARW", "CLIP_1.MOV"])

        filter.mediaType = .photos
        #expect(filter.hasCriteria)
        #expect(filter.summary == "photos only")
        #expect(filter.apply(to: list).map(\.name) == ["IMG_1.ARW"])

        filter.mediaType = .videos
        #expect(filter.summary == "videos only")
        #expect(filter.apply(to: list).map(\.name) == ["CLIP_1.MOV"])

        filter.isOn = false
        #expect(filter.apply(to: list).count == 2)

        let legacyJSON = #"{"isOn":true,"stars":[],"labels":[],"rejects":"showAll","search":"","sortKey":"captureTime","ascending":true}"#
        let decodedLegacy = try JSONDecoder().decode(PhotoFilter.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.mediaType == .all)

        let roundTripped = try JSONDecoder().decode(PhotoFilter.self, from: JSONEncoder().encode(filter))
        #expect(roundTripped == filter)
    }

    @Test func seededMixedMediaTimelineSortingAndFilteringInvariants() {
        let formats: [PhotoFormat] = [.arw, .jpeg, .heic, .mov, .mp4, .m4v]
        let folders = ["/shoot/camA", "/shoot/camB", "/shoot/drone"]

        for seed in UInt64(1)...UInt64(64) {
            var rng = VideoSeededRNG(seed: seed)
            var items: [Photo] = []
            let count = rng.int(in: 8..<25)

            for i in 0..<count {
                let format = formats[rng.int(in: 0..<formats.count)]
                let folder = folders[rng.int(in: 0..<folders.count)]
                let name = "item_\(rng.int(in: 1..<15))_\(i).\(format.rawValue)"
                let url = URL(fileURLWithPath: "\(folder)/\(name)")
                let mod = Date(timeIntervalSince1970: 1_790_000_000 + Double(rng.int(in: 0..<500)))
                let capture: Date? = rng.bool()
                    ? Date(timeIntervalSince1970: 1_790_000_000 + Double(rng.int(in: 0..<300)) + Double(rng.int(in: 0..<4)) * 0.25)
                    : nil
                var item = Photo(url: url, format: format, fileSize: 100, modificationDate: mod, captureTime: capture)
                let rating = rng.int(in: -1..<6)
                let label: ColorLabel? = rng.bool() ? ColorLabel.allCases[rng.int(in: 0..<ColorLabel.allCases.count)] : nil
                item.decision = Decision(rating: rating, label: label)
                items.append(item)
            }

            // Strict weak ordering check on Photo.isOrderedBefore.
            for i in items.indices {
                if Photo.isOrderedBefore(items[i], items[i]) {
                    Issue.record("failing seed: \(seed) irreflexivity violated at \(i)")
                    return
                }
                for j in items.indices where i != j {
                    let ab = Photo.isOrderedBefore(items[i], items[j])
                    let ba = Photo.isOrderedBefore(items[j], items[i])
                    if ab && ba {
                        Issue.record("failing seed: \(seed) antisymmetry violated for \(i),\(j)")
                        return
                    }
                }
            }

            let sorted = items.sorted(by: Photo.isOrderedBefore)
            for idx in 1..<sorted.count {
                if sorted[idx - 1].sortDate > sorted[idx].sortDate {
                    Issue.record("failing seed: \(seed) sortDate out of order at \(idx)")
                    return
                }
            }

            var baseFilter = PhotoFilter()
            baseFilter.isOn = true
            baseFilter.rejects = RejectFilter.allCases[rng.int(in: 0..<RejectFilter.allCases.count)]
            if rng.bool() {
                baseFilter.setMinimumStars(rng.int(in: 0..<5))
            }
            if rng.bool() {
                baseFilter.labels = [ColorLabel.allCases[rng.int(in: 0..<ColorLabel.allCases.count)]]
            }
            baseFilter.sortKey = SortKey.allCases[rng.int(in: 0..<SortKey.allCases.count)]
            baseFilter.ascending = rng.bool()

            var allFilter = baseFilter; allFilter.mediaType = .all
            var photoFilter = baseFilter; photoFilter.mediaType = .photos
            var videoFilter = baseFilter; videoFilter.mediaType = .videos

            let allOut = allFilter.apply(to: sorted)
            let photoOut = photoFilter.apply(to: sorted)
            let videoOut = videoFilter.apply(to: sorted)

            if photoOut.contains(where: \.isVideo) {
                Issue.record("failing seed: \(seed) photos filter returned video")
                return
            }
            if videoOut.contains(where: { !$0.isVideo }) {
                Issue.record("failing seed: \(seed) videos filter returned photo")
                return
            }
            if Set(photoOut.map(\.url)).intersection(Set(videoOut.map(\.url))).isEmpty == false {
                Issue.record("failing seed: \(seed) photo and video sets overlap")
                return
            }
            if Set(allOut.map(\.url)) != Set(photoOut.map(\.url) + videoOut.map(\.url)) {
                Issue.record("failing seed: \(seed) partition mismatch")
                return
            }

            if let keeping = sorted.first?.url {
                let keptOut = videoFilter.apply(to: sorted, keeping: keeping)
                if !keptOut.contains(where: { $0.url == keeping }) {
                    Issue.record("failing seed: \(seed) keeping invariant violated")
                    return
                }
            }
        }
    }
}

@Suite @MainActor struct VideoTimelineAndSidecarTests {
    private func waitUntil(_ model: FolderModel, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func interleavesPhotosAndVideosChronologicallyAcrossMergedFolders() async throws {
        let folderA = try TempFolder(); defer { folderA.remove() }
        let folderB = try TempFolder(); defer { folderB.remove() }

        // Intentional misleading file mtimes so only normalized capture times establish order.
        let mtimeNewest = Date(timeIntervalSince1970: 1_795_000_300)
        let mtimeOldest = Date(timeIntervalSince1970: 1_795_000_100)

        try writeSyntheticJPEG(
            at: folderA.url.appendingPathComponent("A_photo_1.jpg"),
            dateTimeOriginal: "2026:09:30 14:05:00",
            offset: "+02:00",
            modified: mtimeNewest
        )
        try await writeSyntheticMov(
            at: folderB.url.appendingPathComponent("B_clip_2.mov"),
            creationDate: "2026-09-30T12:05:05Z", // 14:05:05+02:00
            modified: mtimeOldest
        )
        try writeSyntheticJPEG(
            at: folderA.url.appendingPathComponent("A_photo_3.jpg"),
            dateTimeOriginal: "2026:09:30 14:05:10",
            offset: "+02:00",
            modified: mtimeOldest
        )

        let model = FolderModel()
        model.open([folderA.url, folderB.url])
        await waitUntil(model) { model.content == .photos && !model.isReadingCaptureTimes && !model.isReadingSidecars }

        #expect(model.photos.map(\.name) == ["A_photo_1.jpg", "B_clip_2.mov", "A_photo_3.jpg"])
        #expect(model.photos.map(\.mediaKind) == [.photo, .video, .photo])

        model.updateFilter { $0.mediaType = .videos }
        #expect(model.visible.map(\.name) == ["B_clip_2.mov"])

        model.updateFilter { $0.mediaType = .photos }
        #expect(model.visible.map(\.name) == ["A_photo_1.jpg", "A_photo_3.jpg"])
    }

    @Test(arguments: [SidecarNaming.stem, SidecarNaming.fullName])
    func writesReadsAndUndoesVideoSidecarsWithoutTouchingOriginals(naming: SidecarNaming) async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let movURL = folder.url.appendingPathComponent("clip_001.mov")
        try await writeSyntheticMov(at: movURL, creationDate: "2026-09-30T14:05:09+02:00")
        let originalBytes = try Data(contentsOf: movURL)
        let originalMtime = try movURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        let model = FolderModel()
        model.sidecarNaming = naming
        model.open(folder.url)
        await waitUntil(model) { model.content == .photos && !model.isReadingCaptureTimes && !model.isReadingSidecars }

        #expect(model.photos.count == 1)
        let clip = try #require(model.photos.first)
        #expect(clip.isVideo)

        #expect(model.apply(.setRating(4), to: clip.url) != nil)
        #expect(model.apply(.toggleLabel(.green), to: clip.url) != nil)
        model.flushSidecarWrites()

        let expectedSidecar = folder.url.appendingPathComponent(naming.fileName(for: "clip_001.mov"))
        #expect(FileManager.default.fileExists(atPath: expectedSidecar.path))
        let xmpProps = try XMPReader.parse(Data(contentsOf: expectedSidecar))
        #expect(xmpProps.rating == 4)
        #expect(xmpProps.label == "Green")

        // Undo label, then undo rating back to undecided -> sidecar removed cleanly.
        #expect(model.undo() == clip.url)
        model.flushSidecarWrites()
        #expect(model.decision(for: clip.url) == Decision(rating: 4, label: nil))

        #expect(model.undo() == clip.url)
        model.flushSidecarWrites()
        #expect(model.decision(for: clip.url) == Decision.none)
        #expect(!FileManager.default.fileExists(atPath: expectedSidecar.path))

        // Redo both decisions and verify a fresh FolderModel reads the video sidecar back.
        #expect(model.redo() == clip.url)
        #expect(model.redo() == clip.url)
        model.flushSidecarWrites()
        #expect(FileManager.default.fileExists(atPath: expectedSidecar.path))

        let reloaded = FolderModel()
        reloaded.sidecarNaming = naming
        reloaded.open(folder.url)
        await waitUntil(reloaded) { reloaded.content == .photos && !reloaded.isReadingSidecars }
        #expect(reloaded.photos.first?.decision == Decision(rating: 4, label: .green))

        // Original video bytes and modification date must be untouched.
        let afterBytes = try Data(contentsOf: movURL)
        let afterMtime = try movURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(afterBytes == originalBytes)
        #expect(afterMtime == originalMtime)
    }
}
