import Foundation
import Testing
@testable import Library

@Suite struct IncomingPhotoMergerTests {
    private let baseURL = URL(fileURLWithPath: "/tmp/oxys-merge-test", isDirectory: true)
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func photo(_ name: String, offset: TimeInterval = 0, size: Int = 100, rating: Int = 0) -> Photo {
        var p = Photo(
            url: baseURL.appendingPathComponent(name),
            format: PhotoFormat(pathExtension: (name as NSString).pathExtension) ?? .arw,
            fileSize: size,
            modificationDate: t0.addingTimeInterval(offset)
        )
        if rating != 0 { p.decision = Decision(rating: rating) }
        return p
    }

    @Test func lateJPEGAttachesToExistingRAWWithoutAddingFrame() {
        let existing = [photo("IMG_001.ARW", offset: 0, rating: 4)]
        let result = IncomingPhotoMerger.merge(
            existing: existing,
            incoming: [photo("IMG_001.JPG", offset: 1, size: 50)],
            pairsRawAndJpeg: true
        )
        #expect(!result.listChanged)
        #expect(result.insertedURLs.isEmpty)
        #expect(result.replacedURLs.isEmpty)
        #expect(result.photos.count == 1)
        #expect(result.photos[0].companion?.url.lastPathComponent == "IMG_001.JPG")
        #expect(result.photos[0].decision.rating == 4)
        #expect(result.updatedPhotos.count == 1)
    }

    @Test func lateRAWUpgradesStandaloneJPEGAndCarriesDecision() {
        var existing = [photo("IMG_002.JPG", offset: 0, size: 50, rating: 5)]
        existing[0].captureTime = t0.addingTimeInterval(-10)
        existing[0].sidecar.labelPreservation = .managed
        existing[0].sidecar.hasSelectionSets = true
        let raw = photo("IMG_002.ARW", offset: 1, size: 200)
        let result = IncomingPhotoMerger.merge(
            existing: existing,
            incoming: [raw],
            pairsRawAndJpeg: true
        )
        #expect(result.listChanged)
        #expect(result.photos.count == 1)
        #expect(result.photos[0].url == raw.url)
        #expect(result.photos[0].companion?.url == existing[0].url)
        #expect(result.photos[0].decision.rating == 5)
        #expect(result.photos[0].captureTime == existing[0].captureTime)
        #expect(result.photos[0].sidecar.hasSelectionSets)
        #expect(result.replacedURLs == [existing[0].url: raw.url])
        #expect(result.carriedDecisionURLs == [raw.url])
        #expect(result.updatedPhotos.map(\.url) == [raw.url])
    }

    @Test func lateJPEGBreaksHEICCompanionAndDemotesHEIC() {
        var raw = photo("IMG_003.ARW", offset: 0, size: 200)
        let heic = photo("IMG_003.HEIC", offset: 0, size: 80)
        raw.companion = Photo.Companion(url: heic.url, format: .heic, fileSize: 80, modificationDate: t0)
        let jpg = photo("IMG_003.JPG", offset: 1, size: 90)
        let result = IncomingPhotoMerger.merge(existing: [raw], incoming: [jpg], pairsRawAndJpeg: true)
        #expect(result.listChanged)
        #expect(result.photos.count == 2)
        let updatedRaw = result.photos.first { $0.url == raw.url }
        #expect(updatedRaw?.companion?.url == jpg.url)
        #expect(result.photos.contains { $0.url == heic.url })
    }

    @Test func inPlaceUpdateClearsPreviewAndPreservesDecision() {
        var existing = [photo("IMG_004.ARW", offset: 0, size: 100, rating: 3)]
        existing[0].preview = PreviewInfo(pixelWidth: 1000, pixelHeight: 600)
        let updated = photo("IMG_004.ARW", offset: 2, size: 500)
        let result = IncomingPhotoMerger.merge(existing: existing, incoming: [updated], pairsRawAndJpeg: true)
        #expect(result.photos.count == 1)
        #expect(result.photos[0].fileSize == 500)
        #expect(result.photos[0].preview == nil)
        #expect(result.photos[0].decision.rating == 3)
        #expect(result.metadataRefreshURLs == [existing[0].url])
    }

    @Test func ambiguousTwoRAWStemDoesNotPairIncomingJPEG() {
        let existing = [photo("IMG_005.ARW", offset: 0), photo("IMG_005.DNG", offset: 1)]
        let result = IncomingPhotoMerger.merge(
            existing: existing,
            incoming: [photo("IMG_005.JPG", offset: 2)],
            pairsRawAndJpeg: true
        )
        #expect(result.listChanged)
        #expect(result.photos.count == 3)
        #expect(result.photos.allSatisfy { $0.companion == nil })
    }

    @Test(arguments: [UInt64(0xC0801), 0xC0802, 0xC0803, 0xC0804])
    func seededIncrementalMergeMaintainsSortedUniqueInvariants(seed: UInt64) {
        struct RNG {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
            mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
        }

        var rng = RNG(state: seed)
        let extensions = ["ARW", "JPG", "HEIC", "MOV"]
        var photos: [Photo] = []

        for step in 0..<40 {
            let batchSize = rng.int(3) + 1
            var batch: [Photo] = []
            for _ in 0..<batchSize {
                let stemIdx = rng.int(10)
                let ext = extensions[rng.int(extensions.count)]
                let name = String(format: "SHOT_%02d.%@", stemIdx, ext)
                batch.append(photo(name, offset: TimeInterval(step), size: 100 + step))
            }
            let result = IncomingPhotoMerger.merge(existing: photos, incoming: batch, pairsRawAndJpeg: true)
            photos = result.photos

            let urls = photos.map(\.url)
            #expect(Set(urls).count == urls.count, "seed=\(seed) step=\(step): duplicate primary URLs")
            for i in 1..<photos.count {
                #expect(Photo.isOrderedBefore(photos[i - 1], photos[i]), "seed=\(seed) step=\(step): out of order")
            }
            let companionURLs = photos.compactMap { $0.companion?.url }
            #expect(Set(companionURLs).intersection(urls).isEmpty, "seed=\(seed) step=\(step): companion overlaps primary")
        }
    }
}
