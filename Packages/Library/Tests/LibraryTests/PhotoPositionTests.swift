import Foundation
import Testing
@testable import Library

@Suite @MainActor struct PhotoPositionTests {
    private func open(_ folder: TempFolder) async -> FolderModel {
        let model = FolderModel()
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return model
    }

    @Test func valueValidationAndFormatting() {
        #expect(PhotoPosition(index: 1, total: 0) == nil)
        #expect(PhotoPosition(index: 0, total: 3) == nil)
        #expect(PhotoPosition(index: 4, total: 3) == nil)
        #expect(PhotoPosition(zeroBasedIndex: -1, total: 3) == nil)
        #expect(PhotoPosition(zeroBasedIndex: 3, total: 3) == nil)

        let first = PhotoPosition(index: 1, total: 12)
        #expect(first?.badgeText == "1 / 12")
        #expect(first?.spokenSummary == "photo 1 of 12")

        let zeroBased = PhotoPosition(zeroBasedIndex: 0, total: 5)
        #expect(zeroBased == PhotoPosition(index: 1, total: 5))
    }

    @Test func visiblePositionTracksSteppingFilteringAndDeletion() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        for name in ["a", "b", "c", "d", "e"] { try folder.add("\(name).ARW") }
        let model = await open(folder)

        for (i, photo) in model.photos.enumerated() {
            model.setCurrent(photo.url)
            model.apply(.setRating(i + 1))
        }
        let urls = model.photos.map(\.url)
        model.setCurrent(urls[0])

        #expect(model.visiblePosition(for: urls[0]) == PhotoPosition(index: 1, total: 5))
        #expect(model.visiblePosition(for: urls[3]) == PhotoPosition(index: 4, total: 5))

        model.move(.next)
        #expect(model.currentURL == urls[1])
        #expect(model.currentURL.flatMap { model.visiblePosition(for: $0) } == PhotoPosition(index: 2, total: 5))

        // Narrow to ratings 3, 4, 5 (urls[2], urls[3], urls[4]).
        model.updateFilter { $0.stars = [3, 4, 5] }
        #expect(model.visiblePosition(for: urls[0]) == nil)
        #expect(model.visiblePosition(for: urls[2]) == PhotoPosition(index: 1, total: 3))
        #expect(model.visiblePosition(for: urls[4]) == PhotoPosition(index: 3, total: 3))

        // Removing a trashed photo updates both index and total immediately.
        model.removeTrashedURLs([urls[2]])
        #expect(model.visiblePosition(for: urls[2]) == nil)
        #expect(model.visiblePosition(for: urls[3]) == PhotoPosition(index: 1, total: 2))
        #expect(model.visiblePosition(for: urls[4]) == PhotoPosition(index: 2, total: 2))

        // Unknown URL returns nil.
        let unknown = folder.url.appendingPathComponent("missing.ARW")
        #expect(model.visiblePosition(for: unknown) == nil)
    }
}
