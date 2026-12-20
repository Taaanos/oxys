import Foundation
import Testing
@testable import Library

@Suite struct SimilarityFilterSyncTests {
    @Test func photoFilterChangesFilteredInputOnlyWhenEffectiveSetChanges() {
        let base = PhotoFilter()

        var sortOnly = base
        sortOnly.sortKey = .filename
        sortOnly.ascending = false
        #expect(!base.changesFilteredInput(to: sortOnly))

        var whitespaceSearch = base
        whitespaceSearch.search = "   "
        #expect(!base.changesFilteredInput(to: whitespaceSearch))

        var toggleOffWithoutCriteria = base
        toggleOffWithoutCriteria.isOn = false
        #expect(!base.changesFilteredInput(to: toggleOffWithoutCriteria))

        var starred = base
        starred.setMinimumStars(3)
        #expect(base.changesFilteredInput(to: starred))

        var sameStarsDifferentAnchor = starred
        sameStarsDifferentAnchor.clickStar(3, toggle: true)
        sameStarsDifferentAnchor.clickStar(3, toggle: true)
        sameStarsDifferentAnchor.clickStar(4, toggle: true)
        sameStarsDifferentAnchor.clickStar(4, toggle: true)
        #expect(!starred.changesFilteredInput(to: sameStarsDifferentAnchor))

        var starredOff = starred
        starredOff.isOn = false
        #expect(starred.changesFilteredInput(to: starredOff))
        #expect(!base.changesFilteredInput(to: starredOff))

        var labeled = base
        labeled.labels = [.red]
        #expect(base.changesFilteredInput(to: labeled))

        var noLabel = base
        noLabel.noLabel = true
        #expect(base.changesFilteredInput(to: noLabel))

        var rejects = base
        rejects.rejects = .hideRejected
        #expect(base.changesFilteredInput(to: rejects))

        var search = base
        search.search = "IMG_01"
        #expect(base.changesFilteredInput(to: search))

        var folders = base
        folders.folders = [URL(fileURLWithPath: "/shoot/a")]
        #expect(base.changesFilteredInput(to: folders))

        var media = base
        media.mediaType = .photos
        #expect(base.changesFilteredInput(to: media))

        var cleared = starred
        cleared.clearCriteria()
        #expect(starred.changesFilteredInput(to: cleared))
        #expect(!base.changesFilteredInput(to: cleared))
    }

    @Test func syncTracksDeduplicatesCancelsAndFiresRebuild() {
        var sync = SimilarityFilterSync()
        var filter = PhotoFilter()

        let inactiveChange = sync.filterChanged(to: filter)
        #expect(inactiveChange == .none)
        let inactiveFired = sync.debounceFired(currentFilter: filter)
        #expect(!inactiveFired)

        sync.beginSession(filter: filter)
        #expect(!sync.isPendingRebuild)

        // Sort-only changes do not schedule a rebuild.
        filter.sortKey = .filename
        let sortChange = sync.filterChanged(to: filter)
        #expect(sortChange == .none)
        #expect(!sync.isPendingRebuild)

        // First criteria edit schedules rebuild; duplicate notification for same criteria is ignored.
        filter.setMinimumStars(4)
        let firstChange = sync.filterChanged(to: filter)
        #expect(firstChange == .scheduleRebuild)
        #expect(sync.isPendingRebuild)
        let dupChange = sync.filterChanged(to: filter)
        #expect(dupChange == .none)

        // Further criteria edit reschedules rebuild.
        filter.labels = [.green]
        let secondChange = sync.filterChanged(to: filter)
        #expect(secondChange == .scheduleRebuild)
        #expect(sync.isPendingRebuild)

        // Reverting back to snapshot criteria cancels the pending rebuild.
        filter.clearCriteria()
        let revertChange = sync.filterChanged(to: filter)
        #expect(revertChange == .cancelPendingRebuild)
        #expect(!sync.isPendingRebuild)
        let revertFired = sync.debounceFired(currentFilter: filter)
        #expect(!revertFired)

        // Firing debounce after a new change returns true and clears pending state.
        filter.rejects = .hideRejected
        let rejectChange = sync.filterChanged(to: filter)
        #expect(rejectChange == .scheduleRebuild)
        let rejectFired = sync.debounceFired(currentFilter: filter)
        #expect(rejectFired)
        #expect(!sync.isPendingRebuild)

        // Ending the session suppresses late debounce callbacks.
        filter.labels = [.blue]
        let labelChange = sync.filterChanged(to: filter)
        #expect(labelChange == .scheduleRebuild)
        sync.endSession()
        #expect(!sync.isPendingRebuild)
        let endedFired = sync.debounceFired(currentFilter: filter)
        #expect(!endedFired)
    }

    @Test func syncSeededPropertySimulation() {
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

        for seed in UInt64(1)...UInt64(60) {
            var rng = SeededRNG(state: seed)
            var sync = SimilarityFilterSync()
            var filter = PhotoFilter()
            var active = false
            var snapshotCriteria: PhotoFilter.NarrowingCriteria?
            var pending = false

            for step in 0..<100 {
                switch rng.nextInt(10) {
                case 0:
                    sync.beginSession(filter: filter)
                    active = true
                    snapshotCriteria = filter.effectiveNarrowing
                    pending = false
                case 1:
                    sync.endSession()
                    active = false
                    snapshotCriteria = nil
                    pending = false
                case 2:
                    let fired = sync.debounceFired(currentFilter: filter)
                    let expected = active && pending && (filter.effectiveNarrowing != snapshotCriteria)
                    #expect(fired == expected, "seed=\(seed) step=\(step) fired=\(fired) expected=\(expected)")
                    if fired {
                        sync.beginSession(filter: filter)
                        snapshotCriteria = filter.effectiveNarrowing
                    }
                    pending = false
                    #expect(!sync.isPendingRebuild, "seed=\(seed) step=\(step)")
                case 3, 4:
                    // Sort-only or whitespace-only change must never schedule or cancel.
                    filter.sortKey = rng.nextInt(2) == 0 ? .captureTime : .filename
                    filter.ascending.toggle()
                    if filter.search.trimmingCharacters(in: .whitespaces).isEmpty {
                        filter.search = rng.nextInt(2) == 0 ? "" : "   "
                    }
                    let action = sync.filterChanged(to: filter)
                    #expect(action == .none, "seed=\(seed) step=\(step) action=\(action)")
                    #expect(sync.isPendingRebuild == pending, "seed=\(seed) step=\(step)")
                default:
                    // Random criteria mutation.
                    switch rng.nextInt(4) {
                    case 0: filter.setMinimumStars(rng.nextInt(6))
                    case 1: filter.isOn.toggle()
                    case 2: filter.rejects = RejectFilter.allCases[rng.nextInt(RejectFilter.allCases.count)]
                    default: filter.mediaType = MediaTypeFilter.allCases[rng.nextInt(MediaTypeFilter.allCases.count)]
                    }
                    let action = sync.filterChanged(to: filter)
                    if !active {
                        #expect(action == .none, "seed=\(seed) step=\(step) inactive action=\(action)")
                        pending = false
                    } else if filter.effectiveNarrowing == snapshotCriteria {
                        let expected: SimilarityFilterSync.Action = pending ? .cancelPendingRebuild : .none
                        #expect(action == expected, "seed=\(seed) step=\(step) revert action=\(action)")
                        pending = false
                    } else {
                        #expect(action == .scheduleRebuild || action == .none, "seed=\(seed) step=\(step) action=\(action)")
                        pending = true
                    }
                    #expect(sync.isPendingRebuild == pending, "seed=\(seed) step=\(step)")
                }
            }
        }
    }

    @Test func filterAnnouncementAvoidsStaleCountsDuringSimilarityRebuild() {
        var filtered = PhotoFilter()
        filtered.setMinimumStars(5)
        let unfiltered = PhotoFilter()

        let indexing = SimilaritySessionState.indexing(
            IndexingProgress(completed: 1, total: 10, cacheHits: 0, skippedVideoCount: 0, phase: .extracting)
        )
        let ready = SimilaritySessionState.ready(
            SimilaritySnapshot(items: [], edges: [], initialDecisions: [:], threshold: .default, matchMode: .anywhere, hideResolved: false)
        )
        let failed = SimilaritySessionState.failed("boom")

        #expect(FilterAnnouncement.format(
            lead: nil, filter: filtered, shownCount: 99, totalCount: 100, similarityState: .inactive, willRebuildSimilarity: false
        ) == "99 of 100 shown, 5 stars")

        #expect(FilterAnnouncement.format(
            lead: "Filter cleared", filter: unfiltered, shownCount: 99, totalCount: 100, similarityState: .inactive, willRebuildSimilarity: false
        ) == "Filter cleared. 100 shown")

        let rebuildReady = FilterAnnouncement.format(
            lead: nil, filter: filtered, shownCount: 99, totalCount: 100, similarityState: ready, willRebuildSimilarity: true
        )
        #expect(rebuildReady == "Updating similar photos, 5 stars")
        #expect(!rebuildReady.contains("99"))

        let rebuildCleared = FilterAnnouncement.format(
            lead: "Filter cleared", filter: unfiltered, shownCount: 12, totalCount: 100, similarityState: indexing, willRebuildSimilarity: false
        )
        #expect(rebuildCleared == "Filter cleared. Updating similar photos…")
        #expect(!rebuildCleared.contains("12"))

        let rebuildFailed = FilterAnnouncement.format(
            lead: "Filter on", filter: filtered, shownCount: 4, totalCount: 100, similarityState: failed, willRebuildSimilarity: true
        )
        #expect(rebuildFailed == "Filter on. Updating similar photos, 5 stars")
        #expect(!rebuildFailed.contains("4"))

        #expect(FilterAnnouncement.format(
            lead: nil, filter: unfiltered, shownCount: 100, totalCount: 100, similarityState: ready, willRebuildSimilarity: false
        ) == "100 of 100 shown")

        #expect(FilterAnnouncement.format(
            lead: nil, filter: filtered, shownCount: 4, totalCount: 100, similarityState: failed, willRebuildSimilarity: false
        ) == "4 of 100 shown, 5 stars")
    }

    @MainActor
    @Test func folderModelExcludesNonMatchingCurrentURLAndClearsCurrentOnEmptyGroups() async throws {
        let folder = try TempFolder()
        defer { folder.remove() }
        for (idx, name) in ["a.ARW", "b.ARW", "c.ARW"].enumerated() {
            try Data("photo-\(idx)".utf8).write(to: folder.url.appendingPathComponent(name))
        }

        let model = FolderModel()
        model.open(folder.url)
        let loaded = await waitUntil { model.content == .photos && model.photos.count == 3 && !model.isReadingSidecars }
        #expect(loaded)
        let urls = model.photos.map(\.url)

        _ = model.apply(.setRating(5), to: urls[1])
        let group = SimilarityGroup(id: 0, anchorURL: urls[0], memberURLs: [urls[0], urls[2]], minSimilarity: 0.90)
        model.setSimilarityGroups([group])
        model.setCurrent(urls[0])

        // Filter excludes currentURL (urls[0]); filteredVisible must not keep it via G-6 while similarity is active.
        model.updateFilter { $0.setMinimumStars(5); $0.isOn = true }
        #expect(model.filteredVisible.map(\.url) == [urls[1]])

        // Empty similarity groups must clear currentURL instead of leaving a hidden frame in Loupe.
        model.setSimilarityGroups([])
        #expect(model.currentURL == nil)

        // Exiting similarity restores currentURL from the active filter.
        model.setSimilarityGroups(nil)
        #expect(model.currentURL == urls[1])

        // Restoring non-empty groups selects the first group member.
        model.setSimilarityGroups([group])
        #expect(model.currentURL == urls[0])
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
