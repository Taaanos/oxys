import Foundation
import Imaging
import Synchronization
import Testing
@testable import Library

private struct SimilarityTestRNG {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unitFloat() -> Float {
        Float(Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0))
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool() -> Bool { (next() & 1) == 1 }

    mutating func shuffle<T>(_ items: inout [T]) {
        guard items.count > 1 else { return }
        for i in stride(from: items.count - 1, through: 1, by: -1) {
            let j = Int(next() % UInt64(i + 1))
            items.swapAt(i, j)
        }
    }
}

private func hexSeed(_ seed: UInt64) -> String {
    "0x" + String(seed, radix: 16, uppercase: true)
}

private func makeItem(
    _ name: String,
    folder: String = "/shoot/a",
    captureOffset: TimeInterval? = nil,
    modOffset: TimeInterval = 0
) -> SimilarityItem {
    let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)
    return SimilarityItem(
        url: URL(fileURLWithPath: "\(folder)/\(name)"),
        captureTime: captureOffset.map { epoch.addingTimeInterval($0) },
        modificationDate: epoch.addingTimeInterval(modOffset)
    )
}

private func makePhoto(
    _ name: String,
    format: PhotoFormat = .arw,
    folder: String = "/shoot/a",
    captureOffset: TimeInterval? = nil,
    rating: Int = 0,
    label: ColorLabel? = nil
) -> Photo {
    let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var photo = Photo(
        url: URL(fileURLWithPath: "\(folder)/\(name)"),
        format: format,
        fileSize: 1024,
        modificationDate: epoch,
        captureTime: captureOffset.map { epoch.addingTimeInterval($0) }
    )
    photo.decision = Decision(rating: rating, label: label)
    return photo
}

private func edge(_ a: Int, _ b: Int, _ sim: Float) -> SimilarityEdge {
    SimilarityEdge(a: UInt32(a), b: UInt32(b), similarity: Float16(sim))
}

// MARK: - Threshold & MatchMode

@Suite struct SimilarityThresholdTests {
    @Test func clampsBoundsAndNonFiniteValues() {
        #expect(SimilarityThreshold(0.10).rawValue == SimilarityThreshold.minimum)
        #expect(SimilarityThreshold(1.50).rawValue == SimilarityThreshold.maximum)
        #expect(SimilarityThreshold(.nan).rawValue == SimilarityThreshold.balanced.rawValue)
        #expect(SimilarityThreshold(.infinity).rawValue == SimilarityThreshold.balanced.rawValue)
        #expect(SimilarityThreshold.tight.preset == .tight)
        #expect(SimilarityThreshold.tight.percentage == 90)
        #expect(SimilarityThreshold.tight.title == "Tight · 90%")
        #expect(SimilarityThreshold.balanced.preset == .balanced)
        #expect(SimilarityThreshold.balanced.percentage == 84)
        #expect(SimilarityThreshold.balanced.title == "Balanced · 84%")
        #expect(SimilarityThreshold.loose.preset == .loose)
        #expect(SimilarityThreshold.loose.percentage == 78)
        #expect(SimilarityThreshold.loose.title == "Loose · 78%")
        #expect(SimilarityThreshold.custom(0.81).preset == .custom)
        #expect(SimilarityThreshold.custom(0.81).percentage == 81)
        #expect(SimilarityThreshold.custom(0.81).title == "81%")
    }

    @Test func sliderRangeTitlesAlwaysIncludePercentage() {
        for pct in 72...96 {
            let threshold = SimilarityThreshold(Float(pct) / 100.0)
            #expect(threshold.percentage == pct)
            switch pct {
            case 78:
                #expect(threshold.title == "Loose · 78%")
            case 84:
                #expect(threshold.title == "Balanced · 84%")
            case 90:
                #expect(threshold.title == "Tight · 90%")
            default:
                #expect(threshold.title == "\(pct)%")
            }
        }
    }

    @Test func codableClampsDecodedValues() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let encoded = try encoder.encode(SimilarityThreshold.tight)
        let decoded = try decoder.decode(SimilarityThreshold.self, from: encoded)
        #expect(decoded == .tight)

        let low = try decoder.decode(SimilarityThreshold.self, from: Data("0.2".utf8))
        #expect(low.rawValue == SimilarityThreshold.minimum)

        let high = try decoder.decode(SimilarityThreshold.self, from: Data("1.2".utf8))
        #expect(high.rawValue == SimilarityThreshold.maximum)
    }

    @Test func halfValueMatchesExactPresetEdge() {
        let items = [
            makeItem("A.ARW", captureOffset: 0),
            makeItem("B.ARW", captureOffset: 1),
        ]
        // Float16(0.84) rounds down to 0.83984375 < Float(0.84); comparing in Float16 must retain the edge.
        let groups = SimilarityClustering.cluster(
            items: items,
            edges: [edge(0, 1, 0.84)],
            threshold: .balanced
        )
        #expect(groups.count == 1)
        #expect(groups[0].memberURLs.count == 2)
    }

    @Test func matchModeMetadata() {
        #expect(SimilarityMatchMode.anywhere.windowSeconds == nil)
        #expect(SimilarityMatchMode.anywhere.title == "Anywhere")
        #expect(SimilarityMatchMode.defaultNearby.windowSeconds == 300)
        #expect(SimilarityMatchMode.defaultNearby.title == "Nearby")
    }
}

// MARK: - Clustering

@Suite struct SimilarityClusteringTests {
    @Test func anchorRadiusNeverChains() {
        let a = makeItem("IMG_1.ARW", captureOffset: 0)
        let b = makeItem("IMG_2.ARW", captureOffset: 1)
        let c = makeItem("IMG_3.ARW", captureOffset: 2)
        let d = makeItem("IMG_4.ARW", captureOffset: 3)

        // A ≈ B ≈ C without A ≈ C must keep only {A, B}; C stays ungrouped.
        let triple = SimilarityClustering.cluster(
            items: [a, b, c],
            edges: [edge(0, 1, 0.92), edge(1, 2, 0.92)],
            threshold: .balanced
        )
        #expect(triple.count == 1)
        #expect(triple[0].anchorURL == a.url)
        #expect(triple[0].memberURLs == [a.url, b.url])
        #expect(abs(triple[0].minSimilarity - Float(Float16(0.92))) < 1e-4)

        // Chain A — B — C — D forms two disjoint pairs {A, B} and {C, D}.
        let quad = SimilarityClustering.cluster(
            items: [a, b, c, d],
            edges: [edge(0, 1, 0.90), edge(1, 2, 0.95), edge(2, 3, 0.88)],
            threshold: .balanced
        )
        #expect(quad.count == 2)
        #expect(quad[0].memberURLs == [a.url, b.url])
        #expect(quad[1].memberURLs == [c.url, d.url])
    }

    @Test func deterministicOrderRegardlessOfInputPermutation() {
        let a = makeItem("IMG_1.ARW", captureOffset: 10)
        let b = makeItem("IMG_2.ARW", captureOffset: 20)
        let c = makeItem("IMG_3.ARW", captureOffset: 30)
        let d = makeItem("IMG_4.ARW", captureOffset: 40)

        let baseline = SimilarityClustering.cluster(
            items: [a, b, c, d],
            edges: [edge(0, 2, 0.86), edge(0, 3, 0.91), edge(1, 2, 0.89)],
            threshold: .balanced
        )

        // Reverse item order and flip edge endpoint directions.
        let reversed = SimilarityClustering.cluster(
            items: [d, c, b, a],
            edges: [edge(1, 3, 0.86), edge(0, 3, 0.91), edge(2, 1, 0.89)],
            threshold: .balanced
        )

        #expect(reversed == baseline)
        #expect(baseline.count == 1)
        #expect(baseline[0].anchorURL == a.url)
        #expect(baseline[0].memberURLs == [a.url, c.url, d.url])
    }

    @Test func nearbyWindowFiltersTimeAndExcludesNilCaptureTimes() {
        let a = makeItem("IMG_1.ARW", captureOffset: 0)
        let b = makeItem("IMG_2.ARW", captureOffset: 60)
        let c = makeItem("IMG_3.ARW", captureOffset: 61)
        let noTime = makeItem("SCAN.JPG", captureOffset: nil)

        let edges = [edge(0, 1, 0.92), edge(0, 2, 0.92), edge(0, 3, 0.99)]

        let nearby = SimilarityClustering.cluster(
            items: [a, b, c, noTime],
            edges: edges,
            threshold: .balanced,
            matchMode: .nearby(windowSeconds: 60)
        )
        #expect(nearby.count == 1)
        #expect(nearby[0].memberURLs == [a.url, b.url])

        let invalid = SimilarityClustering.cluster(
            items: [a, b],
            edges: [edge(0, 1, 0.95)],
            threshold: .balanced,
            matchMode: .nearby(windowSeconds: -1)
        )
        #expect(invalid.isEmpty)

        let anywhere = SimilarityClustering.cluster(
            items: [a, b, c, noTime],
            edges: edges,
            threshold: .balanced,
            matchMode: .anywhere
        )
        #expect(anywhere.count == 1)
        #expect(anywhere[0].memberURLs.count == 4)
    }

    @Test func prepareInputsSkipsVideosAndKeepsLivePhotoStills() throws {
        let still = makePhoto("IMG_1.ARW", format: .arw, rating: 2)
        var live = makePhoto("IMG_2.HEIC", format: .heic, rating: 1)
        live.livePhotoVideo = Photo.LivePhotoVideo(
            url: URL(fileURLWithPath: "/shoot/a/IMG_2.MOV"),
            format: .mov,
            fileSize: 2048,
            modificationDate: live.modificationDate,
            captureTime: live.captureTime,
            contentIdentifier: try #require(ContentIdentifier("LIVE-1"))
        )
        let video = makePhoto("CLIP.MOV", format: .mov)
        let mp4 = makePhoto("CLIP2.MP4", format: .mp4)

        let prepared = SimilarityClustering.prepareInputs(from: [still, live, video, mp4])
        #expect(prepared.items.map(\.url) == [still.url, live.url])
        #expect(prepared.skippedVideoCount == 2)
        #expect(prepared.initialDecisions[still.url]?.stars == 2)
        #expect(prepared.initialDecisions[live.url]?.stars == 1)
        #expect(prepared.initialDecisions[video.url] == nil)
    }
}

// MARK: - Session State Machine & Snapshot

@Suite struct SimilaritySessionStateTests {
    @Test func stateMachineTransitionsAndIgnoresStaleEvents() {
        let a = makeItem("A.ARW", captureOffset: 0)
        let b = makeItem("B.ARW", captureOffset: 1)
        let snapshot = SimilaritySnapshot(
            items: [a, b],
            edges: [edge(0, 1, 0.88)],
            initialDecisions: [a.url: .none, b.url: .none],
            threshold: .balanced
        )

        var state: SimilaritySessionState = .inactive
        #expect(!state.isActive)

        // Stale events while inactive are ignored.
        state.apply(.finishIndexing(snapshot))
        #expect(state == .inactive)
        state.apply(.setThreshold(.tight))
        #expect(state == .inactive)

        state.apply(.startIndexing(total: 10, skippedVideoCount: 2))
        #expect(state.isActive)
        #expect(state.progress?.total == 10)
        #expect(state.progress?.skippedVideoCount == 2)
        #expect(state.progress?.phase == .scanningCache)

        let mid = IndexingProgress(completed: 5, total: 10, cacheHits: 3, skippedVideoCount: 2, phase: .extracting)
        state.apply(.updateProgress(mid))
        #expect(state.progress == mid)
        #expect(mid.fraction == 0.5)
        #expect(mid.remaining == 5)

        state.apply(.finishIndexing(snapshot))
        #expect(state.snapshot?.groups.count == 1)

        // Raising threshold to .tight drops the 0.88 edge using cached sparse edges.
        state.apply(.setThreshold(.tight))
        #expect(state.snapshot?.groups.isEmpty == true)
        state.apply(.setThreshold(.loose))
        #expect(state.snapshot?.groups.count == 1)

        // Shedding buffers resets to inactive.
        state.apply(.shedBuffers)
        #expect(state == .inactive)

        // Cancel during indexing returns to inactive; fail moves to failed.
        state.apply(.startIndexing(total: 4))
        state.apply(.cancel)
        #expect(state == .inactive)

        state.apply(.startIndexing(total: 4))
        state.apply(.fail("Vision failed"))
        #expect(state.failureMessage == "Vision failed")
        state.apply(.exit)
        #expect(state == .inactive)
    }

    @Test func snapshotMembershipStaysStableAcrossCullChanges() {
        let a = makeItem("A.ARW", captureOffset: 0)
        let b = makeItem("B.ARW", captureOffset: 1)
        let c = makeItem("C.ARW", captureOffset: 2)

        let snapshot = SimilaritySnapshot(
            items: [a, b, c],
            edges: [edge(0, 1, 0.90), edge(0, 2, 0.86)],
            initialDecisions: [
                a.url: Decision(rating: 2),
                b.url: Decision(rating: 2),
                c.url: Decision(rating: 2),
            ],
            threshold: .balanced,
            hideResolved: false
        )

        let groupsBefore = snapshot.groups
        let updatedDecisions: [URL: Decision] = [
            a.url: Decision(rating: 3),
            b.url: Decision(rating: .rejected),
            c.url: Decision(rating: 1),
        ]

        #expect(snapshot.groups == groupsBefore)
        #expect(snapshot.resolvedGroupCount(currentDecisions: updatedDecisions) == 1)
        #expect(snapshot.visibleGroups(currentDecisions: updatedDecisions).count == 1)

        let hiding = snapshot.withHideResolved(true)
        #expect(hiding.groups == groupsBefore)
        #expect(hiding.visibleGroups(currentDecisions: updatedDecisions).isEmpty)
        #expect(hiding.visibleGroups(currentDecisions: updatedDecisions, keepingGroupID: 0).map(\.id) == [0])
        #expect(hiding.visibleGroups(currentDecisions: updatedDecisions, keepingGroupID: 99).isEmpty)
    }
}

@Suite struct SimilarityFolderModelTests {
    @MainActor
    private func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @MainActor
    @Test func similarityGroupsFreezeFilteredSnapshotAndStayStableAcrossCullsAndUndo() async throws {
        let folder = try TempFolder()
        defer { folder.remove() }
        let names = ["a.ARW", "b.ARW", "c.ARW", "d.ARW"]
        let urls = names.map { folder.url.appendingPathComponent($0) }
        for (idx, url) in urls.enumerated() {
            try Data("photo-\(idx)".utf8).write(to: url)
        }

        let model = FolderModel()
        model.open(folder.url)
        let ready = await waitUntil { model.content == .photos && model.photos.count == 4 && !model.isReadingSidecars }
        #expect(ready)
        let photoURLs = model.photos.map(\.url)

        // Rate a, b, c to 2 stars; keep d unrated.
        _ = model.apply(.setRating(2), toAll: [photoURLs[0], photoURLs[1], photoURLs[2]])
        model.updateFilter { $0.setMinimumStars(2); $0.isOn = true }
        #expect(model.filteredVisible.count == 3)

        let group = SimilarityGroup(id: 0, anchorURL: photoURLs[2], memberURLs: [photoURLs[2], photoURLs[0]], minSimilarity: 0.90)
        model.setSimilarityGroups([group])
        #expect(model.isSimilarityActive)
        #expect(model.visible.map(\.url) == [photoURLs[2], photoURLs[0]])
        #expect(model.gridEntries.map(\.photo.url) == [photoURLs[2], photoURLs[0]])
        #expect(!model.canCollapseBursts)
        #expect(model.burstMarks(for: model.visible).allSatisfy { $0 == nil })

        // Rejecting keeps the member in place and preserves group order.
        model.setCurrent(photoURLs[2])
        _ = model.apply(.toggleReject, to: photoURLs[0])
        #expect(model.visible.map(\.url) == [photoURLs[2], photoURLs[0]])
        #expect(model.decision(for: photoURLs[0])?.isReject == true)

        // filteredVisible still reflects the underlying filter for Refresh.
        #expect(model.filteredVisible.map(\.url).contains(photoURLs[1]))
        #expect(!model.filteredVisible.map(\.url).contains(photoURLs[0]))

        // Undo restores the decision in place without moving group members.
        _ = model.undo()
        #expect(model.visible.map(\.url) == [photoURLs[2], photoURLs[0]])
        #expect(model.decision(for: photoURLs[0])?.stars == 2)

        // Exiting similarity restores the underlying filtered view.
        model.setSimilarityGroups(nil)
        #expect(!model.isSimilarityActive)
        #expect(model.visible.count == 3)
    }

    @MainActor
    @Test func exitingSimilarityAdjustsCurrentURLWhenFilteredOut() async throws {
        let folder = try TempFolder()
        defer { folder.remove() }
        let urls = ["a.ARW", "b.ARW", "c.ARW"].map { folder.url.appendingPathComponent($0) }
        for (idx, url) in urls.enumerated() {
            try Data("photo-\(idx)".utf8).write(to: url)
        }

        let model = FolderModel()
        model.open(folder.url)
        let ready = await waitUntil { model.content == .photos && model.photos.count == 3 && !model.isReadingSidecars }
        #expect(ready)
        let photoURLs = model.photos.map(\.url)

        _ = model.apply(.setRating(3), to: photoURLs[1])
        model.updateFilter { $0.setMinimumStars(3); $0.isOn = true }
        #expect(model.visible.map(\.url) == [photoURLs[1]])

        let group = SimilarityGroup(id: 0, anchorURL: photoURLs[0], memberURLs: [photoURLs[0], photoURLs[2]], minSimilarity: 0.86)
        model.setSimilarityGroups([group])
        #expect(model.currentURL == photoURLs[0])

        model.setSimilarityGroups(nil)
        #expect(model.currentURL == photoURLs[1])
    }

    @MainActor
    @Test func folderModelMovesGroupsAndAppliesUndoableSiblingActions() async throws {
        let folder = try TempFolder()
        defer { folder.remove() }
        let names = ["a0.ARW", "a1.ARW", "a2.ARW", "b0.ARW", "b1.ARW"]
        for (idx, name) in names.enumerated() {
            try Data("photo-\(idx)".utf8).write(to: folder.url.appendingPathComponent(name))
        }

        let model = FolderModel()
        model.open(folder.url)
        let ready = await waitUntil { model.content == .photos && model.photos.count == 5 && !model.isReadingSidecars }
        #expect(ready)
        let urls = Dictionary(uniqueKeysWithValues: model.photos.map { ($0.name, $0.url) })
        let a0 = try #require(urls["a0.ARW"])
        let a1 = try #require(urls["a1.ARW"])
        let a2 = try #require(urls["a2.ARW"])
        let b0 = try #require(urls["b0.ARW"])
        let b1 = try #require(urls["b1.ARW"])

        let groupA = SimilarityGroup(id: 0, anchorURL: a0, memberURLs: [a0, a1, a2], minSimilarity: 0.88)
        let groupB = SimilarityGroup(id: 1, anchorURL: b0, memberURLs: [b0, b1], minSimilarity: 0.86)
        model.setSimilarityGroups([groupA, groupB])
        model.setCurrent(a0)

        #expect(model.hasActiveSimilarityGroup(for: [a0]))
        #expect(model.moveSimilarityGroup(direction: 1))
        #expect(model.currentURL == b0)
        model.setCurrent(b1)
        #expect(model.moveSimilarityGroup(direction: -1))
        #expect(model.currentURL == b0)
        #expect(model.moveSimilarityGroup(direction: -1))
        #expect(model.currentURL == a0)
        #expect(!model.moveSimilarityGroup(direction: -1))

        // Set up ratings and labels in group A.
        _ = model.apply(.toggleLabel(.red), to: a1)
        _ = model.apply(.setRating(3), to: a2)
        _ = model.apply(.toggleLabel(.green), to: a2)

        let rejectResult = model.applySimilarityAction(.reject, keeping: [a0])
        #expect(rejectResult.targets == [a1])
        #expect(rejectResult.keptStarredCount == 1)
        #expect(model.decision(for: a1) == Decision(rating: .rejected, label: .red))
        #expect(model.undoName == "Reject Rest of Group")
        _ = model.undo()
        #expect(model.decision(for: a1) == Decision(rating: 0, label: .red))
        _ = model.redo()
        #expect(model.decision(for: a1) == Decision(rating: .rejected, label: .red))

        let demoteResult = model.applySimilarityAction(.demoteOneStar, keeping: [a0])
        #expect(demoteResult.targets == [a2])
        #expect(model.decision(for: a2) == Decision(rating: 2, label: .green))
        #expect(model.undoName == "Demote Rest by 1 Star")
        _ = model.undo()
        #expect(model.decision(for: a2) == Decision(rating: 3, label: .green))
        _ = model.redo()
        #expect(model.decision(for: a2) == Decision(rating: 2, label: .green))

        let clearResult = model.applySimilarityAction(.clearStars, keeping: [a0])
        #expect(clearResult.targets == [a2])
        #expect(model.decision(for: a2) == Decision(rating: 0, label: .green))
        #expect(model.undoName == "Clear Stars on Rest of Group")
        _ = model.undo()
        #expect(model.decision(for: a2) == Decision(rating: 2, label: .green))

        let plan = model.planSimilarityAction(.clearStars, keeping: [a0])
        #expect(plan.targets == [a2])
    }

    @MainActor
    @Test func visibleObservationFiresOnInPlaceDecisionUpdateInSimilarityMode() async throws {
        let folder = try TempFolder()
        defer { folder.remove() }
        for (idx, name) in ["p0.ARW", "p1.ARW"].enumerated() {
            try Data("photo-\(idx)".utf8).write(to: folder.url.appendingPathComponent(name))
        }

        let model = FolderModel()
        model.open(folder.url)
        let ready = await waitUntil { model.content == .photos && model.photos.count == 2 && !model.isReadingSidecars }
        #expect(ready)
        let urls = model.photos.map(\.url)

        let group = SimilarityGroup(id: 0, anchorURL: urls[0], memberURLs: [urls[0], urls[1]], minSimilarity: 0.90)
        model.setSimilarityGroups([group])
        // Warm visibleCache so the next read takes the cached similarity branch.
        #expect(model.visible.count == 2)

        let observedChange = Mutex(false)
        withObservationTracking {
            _ = model.visible
        } onChange: {
            observedChange.withLock { $0 = true }
        }

        _ = model.apply(.setRating(3), to: urls[0])
        #expect(observedChange.withLock { $0 })
        #expect(model.decision(for: urls[0])?.stars == 3)
    }
}

// MARK: - Resolved Groups & Sibling Actions

@Suite struct SimilarityActionsTests {
    @Test func resolvedGroupUsesInitialMinimumStars() {
        let a = URL(fileURLWithPath: "/shoot/A.ARW")
        let b = URL(fileURLWithPath: "/shoot/B.ARW")
        let c = URL(fileURLWithPath: "/shoot/C.ARW")
        let group = SimilarityGroup(id: 0, anchorURL: a, memberURLs: [a, b, c], minSimilarity: 0.88)

        // Filtered 2-star view with one pre-rejected photo -> initial min stars = 2.
        let initial: [URL: Decision] = [
            a: Decision(rating: 2),
            b: Decision(rating: 3),
            c: Decision(rating: .rejected),
        ]
        #expect(SimilarityActions.initialMinStars(for: group, initialDecisions: initial) == 2)
        #expect(!SimilarityActions.isResolved(group: group, initialDecisions: initial, currentDecisions: initial))

        // Demoting A to 1 star leaves only B >= 2 stars -> resolved.
        var demoted = initial
        demoted[a] = Decision(rating: 1)
        #expect(SimilarityActions.isResolved(group: group, initialDecisions: initial, currentDecisions: demoted))

        // Rejecting B leaves only A >= 2 stars -> resolved.
        var rejected = initial
        rejected[b] = Decision(rating: .rejected)
        #expect(SimilarityActions.isResolved(group: group, initialDecisions: initial, currentDecisions: rejected))
    }

    @Test func siblingActionsPreserveRulesAndLabels() {
        let a = URL(fileURLWithPath: "/shoot/A.ARW")
        let b = URL(fileURLWithPath: "/shoot/B.ARW")
        let c = URL(fileURLWithPath: "/shoot/C.ARW")
        let d = URL(fileURLWithPath: "/shoot/D.ARW")
        let group = SimilarityGroup(id: 0, anchorURL: a, memberURLs: [a, b, c, d], minSimilarity: 0.85)
        let decisions: [URL: Decision] = [
            a: Decision(rating: 3),
            b: Decision(rating: 0, label: .red),
            c: Decision(rating: 2, label: .green),
            d: Decision(rating: .rejected),
        ]

        let reject = SimilarityActions.siblingTargets(for: .reject, keeping: a, in: [group], decisions: decisions)
        #expect(reject.targets == [b])
        #expect(reject.changes[0].to == Decision(rating: .rejected, label: .red))
        #expect(reject.keptStarredCount == 1)
        #expect(reject.alreadyRejectedCount == 1)

        let cleared = SimilarityActions.siblingTargets(for: .clearStars, keeping: a, in: [group], decisions: decisions)
        #expect(cleared.targets == [c])
        #expect(cleared.changes[0].to == Decision(rating: 0, label: .green))
        #expect(cleared.alreadyRejectedCount == 1)
        #expect(cleared.unaffectedCount == 1)

        let demoted = SimilarityActions.siblingTargets(for: .demoteOneStar, keeping: a, in: [group], decisions: decisions)
        #expect(demoted.targets == [c])
        #expect(demoted.changes[0].to == Decision(rating: 1, label: .green))
    }

    @Test func rejectSiblingActionPreservesSelectionSets() throws {
        let a = URL(fileURLWithPath: "/shoot/A.ARW")
        let b = URL(fileURLWithPath: "/shoot/B.ARW")
        let group = SimilarityGroup(id: 0, anchorURL: a, memberURLs: [a, b], minSimilarity: 0.90)
        let heroSet = try #require(SelectionSet("Hero"))
        let decisions: [URL: Decision] = [
            a: Decision(rating: 3),
            b: Decision(rating: 0, label: .blue, sets: [heroSet]),
        ]

        let reject = SimilarityActions.siblingTargets(for: .reject, keeping: a, in: [group], decisions: decisions)
        #expect(reject.targets == [b])
        #expect(reject.changes[0].to == Decision(rating: .rejected, label: .blue, sets: [heroSet]))
    }

    @Test func rejectConfirmationThresholdBoundary() {
        let keeper = URL(fileURLWithPath: "/shoot/KEEP.ARW")
        let siblings24 = (0..<24).map { URL(fileURLWithPath: "/shoot/S\($0).ARW") }
        let group24 = SimilarityGroup(id: 0, anchorURL: keeper, memberURLs: [keeper] + siblings24, minSimilarity: 0.90)
        let res24 = SimilarityActions.siblingTargets(for: .reject, keeping: keeper, in: [group24], decisions: [:])
        #expect(!res24.requiresConfirmation)

        let extra = URL(fileURLWithPath: "/shoot/S24.ARW")
        let group25 = SimilarityGroup(id: 0, anchorURL: keeper, memberURLs: [keeper] + siblings24 + [extra], minSimilarity: 0.90)
        let res25 = SimilarityActions.siblingTargets(for: .reject, keeping: keeper, in: [group25], decisions: [:])
        #expect(res25.requiresConfirmation)
    }

    @Test func stepNavigatesAcrossGroupsAndRespectsAvoiding() {
        let g0 = SimilarityGroup(
            id: 0,
            anchorURL: URL(fileURLWithPath: "/shoot/G0_0.ARW"),
            memberURLs: [
                URL(fileURLWithPath: "/shoot/G0_0.ARW"),
                URL(fileURLWithPath: "/shoot/G0_1.ARW"),
            ],
            minSimilarity: 0.88
        )
        let g1 = SimilarityGroup(
            id: 1,
            anchorURL: URL(fileURLWithPath: "/shoot/G1_0.ARW"),
            memberURLs: [
                URL(fileURLWithPath: "/shoot/G1_0.ARW"),
                URL(fileURLWithPath: "/shoot/G1_1.ARW"),
            ],
            minSimilarity: 0.86
        )
        let g2 = SimilarityGroup(
            id: 2,
            anchorURL: URL(fileURLWithPath: "/shoot/G2_0.ARW"),
            memberURLs: [
                URL(fileURLWithPath: "/shoot/G2_0.ARW"),
                URL(fileURLWithPath: "/shoot/G2_1.ARW"),
            ],
            minSimilarity: 0.84
        )
        let groups = [g0, g1, g2]

        #expect(SimilarityActions.step(in: [], currentURL: nil, direction: 1) == nil)
        #expect(SimilarityActions.step(in: groups, currentURL: g0.memberURLs[0], direction: 0) == nil)
        #expect(SimilarityActions.step(in: groups, currentURL: nil, direction: 1) == g0.memberURLs[0])
        #expect(SimilarityActions.step(in: groups, currentURL: URL(fileURLWithPath: "/shoot/OUT.ARW"), direction: 1) == g0.memberURLs[0])

        #expect(SimilarityActions.step(in: groups, currentURL: g0.memberURLs[0], direction: 1) == g1.memberURLs[0])
        #expect(SimilarityActions.step(in: groups, currentURL: g0.memberURLs[1], direction: 1) == g1.memberURLs[0])
        #expect(SimilarityActions.step(in: groups, currentURL: g2.memberURLs[0], direction: 1) == nil)

        // Backward from inside a group lands on the first member of that group first.
        #expect(SimilarityActions.step(in: groups, currentURL: g1.memberURLs[1], direction: -1) == g1.memberURLs[0])
        #expect(SimilarityActions.step(in: groups, currentURL: g1.memberURLs[0], direction: -1) == g0.memberURLs[0])
        #expect(SimilarityActions.step(in: groups, currentURL: g0.memberURLs[0], direction: -1) == nil)

        // Avoiding skips the blocked URL (e.g. Compare's other pane).
        #expect(SimilarityActions.step(in: groups, currentURL: g0.memberURLs[0], direction: 1, avoiding: g1.memberURLs[0]) == g1.memberURLs[1])
        #expect(SimilarityActions.step(in: groups, currentURL: g1.memberURLs[0], direction: -1, avoiding: g0.memberURLs[0]) == g0.memberURLs[1])
    }

    @Test func stepPropertyInvariantsAcrossRandomGroups() {
        for seed in UInt64(1)...UInt64(64) {
            var rng = SimilarityTestRNG(seed: seed)
            let groupCount = rng.int(in: 1...8)
            var groups: [SimilarityGroup] = []
            var groupIndexByURL: [URL: Int] = [:]
            var allURLs: [URL] = []

            for g in 0..<groupCount {
                let memberCount = rng.int(in: 2...5)
                let members = (0..<memberCount).map { m in
                    URL(fileURLWithPath: "/shoot/s\(seed)_g\(g)_m\(m).ARW")
                }
                for url in members {
                    groupIndexByURL[url] = g
                    allURLs.append(url)
                }
                groups.append(SimilarityGroup(id: g, anchorURL: members[0], memberURLs: members, minSimilarity: 0.85))
            }

            let current = allURLs[rng.int(in: 0...(allURLs.count - 1))]
            let avoiding: URL? = rng.bool() ? allURLs[rng.int(in: 0...(allURLs.count - 1))] : nil
            guard let currentGroup = groupIndexByURL[current] else {
                Issue.record("seed=\(hexSeed(seed)): missing current group")
                return
            }

            let fwd1 = SimilarityActions.step(in: groups, currentURL: current, direction: 1, avoiding: avoiding)
            let fwd2 = SimilarityActions.step(in: groups, currentURL: current, direction: 1, avoiding: avoiding)
            guard fwd1 == fwd2 else {
                Issue.record("seed=\(hexSeed(seed)): non-deterministic forward step")
                return
            }
            if let fwd = fwd1 {
                guard let targetGroup = groupIndexByURL[fwd] else {
                    Issue.record("seed=\(hexSeed(seed)): forward target not in groups")
                    return
                }
                guard fwd != avoiding else {
                    Issue.record("seed=\(hexSeed(seed)): forward target matched avoiding URL")
                    return
                }
                guard targetGroup > currentGroup else {
                    Issue.record("seed=\(hexSeed(seed)): forward target moved to \(targetGroup) from \(currentGroup)")
                    return
                }
            }

            let back1 = SimilarityActions.step(in: groups, currentURL: current, direction: -1, avoiding: avoiding)
            let back2 = SimilarityActions.step(in: groups, currentURL: current, direction: -1, avoiding: avoiding)
            guard back1 == back2 else {
                Issue.record("seed=\(hexSeed(seed)): non-deterministic backward step")
                return
            }
            if let back = back1 {
                guard let targetGroup = groupIndexByURL[back] else {
                    Issue.record("seed=\(hexSeed(seed)): backward target not in groups")
                    return
                }
                guard back != avoiding else {
                    Issue.record("seed=\(hexSeed(seed)): backward target matched avoiding URL")
                    return
                }
                guard targetGroup <= currentGroup else {
                    Issue.record("seed=\(hexSeed(seed)): backward target moved to \(targetGroup) from \(currentGroup)")
                    return
                }
            }
        }
    }
}

// MARK: - Generalized GridSectionGeometry

@Suite struct SimilarityGridSectionGeometryTests {
    @Test func similaritySectionsSupportNavigationAndVisibleSlicing() {
        let groups = (0..<500).map { g in
            let members = (0..<4).map { m in
                URL(fileURLWithPath: "/shoot/g\(g)_\(m).ARW")
            }
            return SimilarityGroup(id: g, anchorURL: members[0], memberURLs: members, minSimilarity: 0.86)
        }
        let inputs = GridSectionGeometry.buildSimilarityInputs(groups: groups)
        #expect(inputs.count == 500)
        #expect(inputs[0].id == .similarityGroup(0))
        #expect(inputs[0].title == "Group 1")
        #expect(inputs[0].itemRange == 0..<4)
        #expect(inputs[499].id == .similarityGroup(499))
        #expect(inputs[499].itemRange == 1996..<2000)

        let base = GridGeometry.grid(itemSize: 120, width: 640)
        let geo = GridSectionGeometry(base: base, inputs: inputs)
        #expect(geo.section(containing: 4)?.id == .similarityGroup(1))
        #expect(geo.section(containing: 5000) == nil)

        let midFrame = geo.frame(of: 1000)
        let viewport = CGRect(x: 0, y: midFrame.minY - 50, width: 640, height: 300)
        let visible = geo.indices(in: viewport, count: 2000)
        let headers = geo.headers(in: viewport)
        #expect(visible.count < 40)
        #expect(!headers.isEmpty && headers.count < 10)
        #expect(visible.contains(1000))
    }
}

// MARK: - Seeded Property Tests

@Suite struct SimilarityClusteringPropertyTests {
    @Test func randomGraphInvariantsAcrossThresholdsAndModes() {
        let thresholds: [SimilarityThreshold] = [
            .custom(0.65), .custom(0.72), .loose, .balanced, .tight, .custom(0.95), .custom(0.99),
        ]

        for seed in UInt64(1)...UInt64(64) {
            var rng = SimilarityTestRNG(seed: seed)
            let count = rng.int(in: 2...36)
            var items: [SimilarityItem] = []
            items.reserveCapacity(count)
            for i in 0..<count {
                let capture: TimeInterval? = rng.bool() ? TimeInterval(rng.int(in: 0...900)) : nil
                let mod = TimeInterval(rng.int(in: 0...900))
                items.append(makeItem("IMG_\(i).ARW", folder: "/shoot/f\(i % 3)", captureOffset: capture, modOffset: mod))
            }

            let edgeCount = rng.int(in: 0...(count * 3))
            var edges: [SimilarityEdge] = []
            edges.reserveCapacity(edgeCount)
            for _ in 0..<edgeCount {
                let a = rng.int(in: 0...(count - 1))
                let b = rng.int(in: 0...(count - 1))
                let sim = 0.60 + 0.39 * rng.unitFloat()
                edges.append(edge(a, b, sim))
            }

            // Build a deterministic permutation to verify permutation invariance.
            var perm = Array(0..<count)
            rng.shuffle(&perm)
            var invPerm = [Int](repeating: 0, count: count)
            for (newIdx, oldIdx) in perm.enumerated() {
                invPerm[oldIdx] = newIdx
            }
            let permutedItems = perm.map { items[$0] }
            let permutedEdges = edges.map { e in
                let na = invPerm[Int(e.a)]
                let nb = invPerm[Int(e.b)]
                return rng.bool()
                    ? SimilarityEdge(a: UInt32(nb), b: UInt32(na), similarity: e.similarity)
                    : SimilarityEdge(a: UInt32(na), b: UInt32(nb), similarity: e.similarity)
            }

            let modes: [SimilarityMatchMode] = [.anywhere, .nearby(windowSeconds: TimeInterval(rng.int(in: 0...300)))]
            let itemByURL = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.url, $0) })

            for mode in modes {
                for threshold in thresholds {
                    let groups = SimilarityClustering.cluster(
                        items: items,
                        edges: edges,
                        threshold: threshold,
                        matchMode: mode
                    )
                    let permutedGroups = SimilarityClustering.cluster(
                        items: permutedItems,
                        edges: permutedEdges,
                        threshold: threshold,
                        matchMode: mode
                    )

                    guard groups == permutedGroups else {
                        Issue.record("seed=\(hexSeed(seed)) mode=\(mode) t=\(threshold.rawValue): permutation mismatch")
                        return
                    }

                    // Helper: max qualifying edge similarity between item indices i and j.
                    var pairMax: [UInt64: Float16] = [:]
                    let minHalf = threshold.halfValue
                    for e in edges {
                        let a = Int(e.a)
                        let b = Int(e.b)
                        guard a != b, e.similarity.isFinite, e.similarity >= minHalf else { continue }
                        if case .nearby(let window) = mode {
                            guard let ta = items[a].captureTime,
                                  let tb = items[b].captureTime,
                                  abs(ta.timeIntervalSince(tb)) <= window + 1e-4
                            else { continue }
                        }
                        let lo = UInt64(min(a, b))
                        let hi = UInt64(max(a, b))
                        let key = (lo << 32) | hi
                        pairMax[key] = max(pairMax[key] ?? -.infinity, e.similarity)
                    }

                    func qualifyingSim(_ i: Int, _ j: Int) -> Float16? {
                        let lo = UInt64(min(i, j))
                        let hi = UInt64(max(i, j))
                        return pairMax[(lo << 32) | hi]
                    }

                    var seen: Set<URL> = []
                    for (expectedID, group) in groups.enumerated() {
                        guard group.id == expectedID else {
                            Issue.record("seed=\(hexSeed(seed)): non-sequential group id \(group.id)")
                            return
                        }
                        guard group.memberURLs.count >= 2, group.memberURLs.first == group.anchorURL else {
                            Issue.record("seed=\(hexSeed(seed)): invalid group shape \(group)")
                            return
                        }
                        guard let anchorIdx = itemByURL[group.anchorURL] else {
                            Issue.record("seed=\(hexSeed(seed)): missing anchor index")
                            return
                        }
                        var computedMin = Float.infinity
                        for (pos, url) in group.memberURLs.enumerated() {
                            guard seen.insert(url).inserted else {
                                Issue.record("seed=\(hexSeed(seed)): duplicate member \(url)")
                                return
                            }
                            guard let memberIdx = itemByURL[url] else {
                                Issue.record("seed=\(hexSeed(seed)): missing member index")
                                return
                            }
                            if pos > 0 {
                                guard let sim = qualifyingSim(anchorIdx, memberIdx) else {
                                    Issue.record("seed=\(hexSeed(seed)): chaining detected between \(anchorIdx) and \(memberIdx)")
                                    return
                                }
                                computedMin = min(computedMin, Float(sim))
                                let prevURL = group.memberURLs[pos - 1]
                                if let prevIdx = itemByURL[prevURL] {
                                    guard !SimilarityItem.isOrderedBefore(items[memberIdx], items[prevIdx]) else {
                                        Issue.record("seed=\(hexSeed(seed)): members not sorted in group \(group.id)")
                                        return
                                    }
                                }
                            }
                        }
                        guard abs(computedMin - group.minSimilarity) < 1e-4 else {
                            Issue.record("seed=\(hexSeed(seed)): minSimilarity mismatch \(group.minSimilarity) != \(computedMin)")
                            return
                        }
                    }

                    // Maximality: no two ungrouped items share a qualifying edge.
                    let ungrouped = (0..<count).filter { !seen.contains(items[$0].url) }
                    for i in 0..<ungrouped.count {
                        for j in (i + 1)..<ungrouped.count {
                            if qualifyingSim(ungrouped[i], ungrouped[j]) != nil {
                                Issue.record("seed=\(hexSeed(seed)): ungrouped pair (\(ungrouped[i]), \(ungrouped[j])) shares qualifying edge")
                                return
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func bulkActionConfirmationBuildsExpectedCopy() {
        let stackNone = BulkActionConfirmation.rejectRestOfStack(count: 4, keptStarred: 0)
        #expect(stackNone.title == "Reject 4 unstarred frames in this stack?")
        #expect(stackNone.message == "You can undo this with ⌘Z.")
        #expect(stackNone.confirmButtonTitle == "Reject 4 Frames")

        let stackOne = BulkActionConfirmation.rejectRestOfStack(count: 3, keptStarred: 1)
        #expect(stackOne.message == "1 starred frame will be kept. You can undo this with ⌘Z.")

        let stackMany = BulkActionConfirmation.rejectRestOfStack(count: 5, keptStarred: 2)
        #expect(stackMany.message == "2 starred frames will be kept. You can undo this with ⌘Z.")

        let simReject = BulkActionConfirmation.similarity(.reject, count: 6, keptStarred: 2)
        #expect(simReject.title == "Reject 6 unstarred frames in this group?")
        #expect(simReject.message == "2 starred frames will be kept. You can undo this with ⌘Z.")
        #expect(simReject.confirmButtonTitle == "Reject 6 Frames")

        let simClear = BulkActionConfirmation.similarity(.clearStars, count: 3, keptStarred: 0)
        #expect(simClear.title == "Clear stars on 3 frames in this group?")
        #expect(simClear.message == "You can undo this with ⌘Z.")
        #expect(simClear.confirmButtonTitle == "Clear Stars on 3 Frames")

        let simDemote = BulkActionConfirmation.similarity(.demoteOneStar, count: 2, keptStarred: 0)
        #expect(simDemote.title == "Demote 2 frames in this group by 1 star?")
        #expect(simDemote.message == "You can undo this with ⌘Z.")
        #expect(simDemote.confirmButtonTitle == "Demote 2 Frames")
    }

    @Test func previewSourceExtensionsMatchPhotoFormat() {
        let expectedRaw = Set(PhotoFormat.allCases.filter(\.isRaw).map(\.rawValue))
        #expect(PreviewSource.rawExtensions == expectedRaw)
        for ext in PreviewSource.rawExtensions {
            #expect(PhotoFormat(pathExtension: ext)?.isRaw == true)
        }

        let expectedPhotos = expectedRaw.union(["jpg", "jpeg", "heic", "tif", "tiff", "jxl"])
        #expect(PreviewSource.photoExtensions == expectedPhotos)
        for ext in PreviewSource.photoExtensions {
            #expect(PhotoFormat(pathExtension: ext)?.mediaKind == .photo)
        }

        for excluded in ["srw", "heif", "png", "mov", "mp4", "m4v"] {
            #expect(!PreviewSource.photoExtensions.contains(excluded))
        }
    }
}
