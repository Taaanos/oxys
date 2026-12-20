import Foundation
import Testing
@testable import Library

@Suite struct TimelineSubtitleTests {
    @Test func similarityReadyShowsSubsetCountEvenWhenAllPhotosGrouped() {
        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 4, totalVideos: 0, shownCount: 4, filter: .all, similarity: .ready, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "4 of 4 shown")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 4, totalVideos: 0, shownCount: 0, filter: .all, similarity: .ready, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "0 of 4 shown")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 4, totalVideos: 2, shownCount: 4, filter: .all, similarity: .ready, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "4 of 6 shown")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 4, totalVideos: 0, shownCount: 4, filter: .all, similarity: .ready, selectedCount: 2, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "4 of 4 shown · 2 selected")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 0, totalVideos: 0, shownCount: 0, filter: .all, similarity: .ready, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "0 photos")
    }

    @Test func similarityIndexingAndFailedPreserveFilterAndAppendStatus() {
        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 100, totalVideos: 0, shownCount: 100, filter: .all, similarity: .indexing, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "100 photos · Indexing similar…")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 100, totalVideos: 0, shownCount: 20, filter: .filtered, similarity: .indexing, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "20 of 100 shown · Indexing similar…")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 100, totalVideos: 0, shownCount: 100, filter: .all, similarity: .failed, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "100 photos · Similar photos failed")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 100, totalVideos: 0, shownCount: 20, filter: .filtered, similarity: .failed, selectedCount: 3, newFileCount: 1),
            reloadKey: "⌥⌘R"
        ) == "20 of 100 shown · 3 selected · Similar photos failed · 1 new file (⌥⌘R to reload)")
    }

    @MainActor
    @Test func countsFromFolderModelTracksSimilarityLifecycle() async throws {
        let model = FolderModel()
        #expect(TimelineSubtitle.Counts(folder: model, similarityState: .inactive, selectedCount: 0) == nil)

        let folder = try TempFolder()
        defer { folder.remove() }
        for (idx, name) in ["a.ARW", "b.ARW"].enumerated() {
            try Data("photo-\(idx)".utf8).write(to: folder.url.appendingPathComponent(name))
        }

        model.open(folder.url)
        let loaded = await waitUntil { model.content == .photos && model.photos.count == 2 && !model.isReadingSidecars }
        #expect(loaded)
        let urls = model.photos.map(\.url)

        let inactiveCounts = try #require(TimelineSubtitle.Counts(folder: model, similarityState: .inactive, selectedCount: 0))
        #expect(TimelineSubtitle.format(inactiveCounts, reloadKey: "⌥⌘R") == "2 photos")

        let indexingState = SimilaritySessionState.indexing(
            IndexingProgress(completed: 1, total: 2, cacheHits: 0, skippedVideoCount: 0, phase: .extracting)
        )
        model.setSimilarityGroups(nil)
        let indexingCounts = try #require(TimelineSubtitle.Counts(folder: model, similarityState: indexingState, selectedCount: 0))
        #expect(TimelineSubtitle.format(indexingCounts, reloadKey: "⌥⌘R") == "2 photos · Indexing similar…")

        _ = model.apply(.setRating(5), to: urls[0])
        model.updateFilter { $0.setMinimumStars(5) }
        let filteredIndexingCounts = try #require(TimelineSubtitle.Counts(folder: model, similarityState: indexingState, selectedCount: 0))
        #expect(TimelineSubtitle.format(filteredIndexingCounts, reloadKey: "⌥⌘R") == "1 of 2 shown · Indexing similar…")

        model.updateFilter { $0.clearCriteria() }
        let group = SimilarityGroup(id: 0, anchorURL: urls[0], memberURLs: [urls[0], urls[1]], minSimilarity: 0.90)
        model.setSimilarityGroups([group])
        let snapshot = SimilaritySnapshot(
            items: [],
            edges: [],
            initialDecisions: [:],
            skippedVideoCount: 0,
            threshold: .default,
            matchMode: .anywhere,
            hideResolved: false
        )
        let readyCounts = try #require(TimelineSubtitle.Counts(folder: model, similarityState: .ready(snapshot), selectedCount: 0))
        #expect(TimelineSubtitle.format(readyCounts, reloadKey: "⌥⌘R") == "2 of 2 shown")

        model.setSimilarityGroups(nil)
        let failedCounts = try #require(TimelineSubtitle.Counts(folder: model, similarityState: .failed("boom"), selectedCount: 0))
        #expect(TimelineSubtitle.format(failedCounts, reloadKey: "⌥⌘R") == "2 photos · Similar photos failed")
    }

    @Test func timelineSubtitleSeededPropertyInvariants() {
        struct SeededRNG {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
            mutating func nextInt(_ upperBound: Int) -> Int {
                Int(next() % UInt64(upperBound))
            }
        }

        let filters: [TimelineSubtitle.FilterScope] = [.all, .filtered]
        let modes: [TimelineSubtitle.SimilarityMode] = [.inactive, .indexing, .ready, .failed]

        for seed in UInt64(1)...UInt64(100) {
            var rng = SeededRNG(state: seed)
            for iteration in 0..<50 {
                let totalPhotos = rng.nextInt(50)
                let totalVideos = rng.nextInt(20)
                let total = totalPhotos + totalVideos
                let shownCount = total == 0 ? 0 : rng.nextInt(total + 1)
                let filter = filters[rng.nextInt(filters.count)]
                let similarity = modes[rng.nextInt(modes.count)]
                let selectedCount = rng.nextInt(10)
                let newFileCount = rng.nextInt(5)

                let counts = TimelineSubtitle.Counts(
                    totalPhotos: totalPhotos,
                    totalVideos: totalVideos,
                    shownCount: shownCount,
                    filter: filter,
                    similarity: similarity,
                    selectedCount: selectedCount,
                    newFileCount: newFileCount
                )
                let output = TimelineSubtitle.format(counts, reloadKey: "⌥⌘R")

                if similarity == .ready && total > 0 {
                    #expect(output.hasPrefix("\(shownCount.formatted()) of \(total.formatted()) shown"), "seed=\(seed) iter=\(iteration) output=\(output)")
                } else if filter == .filtered && shownCount < total {
                    #expect(output.hasPrefix("\(shownCount.formatted()) of \(total.formatted()) shown"), "seed=\(seed) iter=\(iteration) output=\(output)")
                } else {
                    #expect(!output.contains(" of "), "seed=\(seed) iter=\(iteration) output=\(output)")
                }

                #expect(output.contains("Indexing similar…") == (similarity == .indexing), "seed=\(seed) iter=\(iteration) output=\(output)")
                #expect(output.contains("Similar photos failed") == (similarity == .failed), "seed=\(seed) iter=\(iteration) output=\(output)")
                #expect(output.contains("selected") == (selectedCount > 0), "seed=\(seed) iter=\(iteration) output=\(output)")
                #expect(output.contains("new file") == (newFileCount > 0), "seed=\(seed) iter=\(iteration) output=\(output)")
            }
        }
    }

    @MainActor
    private func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}
