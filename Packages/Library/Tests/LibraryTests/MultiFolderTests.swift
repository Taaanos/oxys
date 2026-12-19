import Foundation
import Sidecar
import Testing
@testable import Library

private struct SeededRNG {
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
}

@Suite struct FolderLabelerTests {
    @Test func stripsSharedPrefixAndSuffixForIdenticalLeaves() {
        let a = URL(fileURLWithPath: "/Users/shoot/2026/02026/a7c/photos/raw")
        let b = URL(fileURLWithPath: "/Users/shoot/2026/02026/zv1/photos/raw")
        let labels = FolderLabeler.labels(for: [a, b])
        #expect(labels[a] == "a7c")
        #expect(labels[b] == "zv1")
    }

    @Test func singleFolderUsesLeafName() {
        let a = URL(fileURLWithPath: "/Users/shoot/2026/02026/a7c/photos/raw")
        let labels = FolderLabeler.labels(for: [a])
        #expect(labels[a] == "raw")
    }

    @Test func multiSegmentDifferencesPreserveInnerPath() {
        let a = URL(fileURLWithPath: "/shoot/day1/a7c/raw")
        let b = URL(fileURLWithPath: "/shoot/day2/zv1/raw")
        let labels = FolderLabeler.labels(for: [a, b])
        #expect(labels[a] == "day1/a7c")
        #expect(labels[b] == "day2/zv1")
    }

    @Test func nestedAncestorAndDescendantRemainDistinctAndNonEmpty() {
        let parent = URL(fileURLWithPath: "/shoot/event")
        let child = URL(fileURLWithPath: "/shoot/event/raw")
        let labels = FolderLabeler.labels(for: [parent, child])
        #expect(labels[parent] == "event")
        #expect(labels[child] == "event/raw")

        let suffixParent = URL(fileURLWithPath: "/shoot/a/raw")
        let suffixChild = URL(fileURLWithPath: "/shoot/a/b/raw")
        let suffixLabels = FolderLabeler.labels(for: [suffixParent, suffixChild])
        #expect(suffixLabels[suffixParent] == "raw")
        #expect(suffixLabels[suffixChild] == "b/raw")
    }

    @Test func seededPropertyUniqueNonEmptyLabels() {
        let prefixes = ["2026", "02026", "events", "trip"]
        let cameras = ["a7c", "zv1", "fuji", "gr3", "leica"]
        let suffixes = ["photos", "raw", "selects"]

        for seed in UInt64(1)...UInt64(64) {
            var rng = SeededRNG(seed: seed)
            let sharedPrefixCount = rng.int(in: 0..<3)
            let sharedPrefix = (0..<sharedPrefixCount).map { prefixes[$0 % prefixes.count] }
            let sharedSuffixCount = rng.int(in: 0..<3)
            let sharedSuffix = (0..<sharedSuffixCount).map { suffixes[$0 % suffixes.count] }
            let folderCount = rng.int(in: 1..<8)

            var urls: [URL] = []
            for _ in 0..<folderCount {
                var segments = ["tmp"] + sharedPrefix
                let midCount = rng.int(in: 1..<4)
                for _ in 0..<midCount {
                    segments.append(cameras[rng.int(in: 0..<cameras.count)])
                }
                segments.append(contentsOf: sharedSuffix)
                let path = "/" + segments.joined(separator: "/")
                urls.append(URL(fileURLWithPath: path, isDirectory: rng.int(in: 0..<2) == 0))
            }

            let labels = FolderLabeler.labels(for: urls)
            var byPath: [String: String] = [:]
            for url in urls {
                guard let label = labels[url], !label.isEmpty else {
                    Issue.record("failing seed: \(seed) produced empty or missing label for \(url.path)")
                    return
                }
                let path = url.standardizedFileURL.path
                if let existing = byPath[path], existing != label {
                    Issue.record("failing seed: \(seed) inconsistent label for \(path): \(existing) vs \(label)")
                    return
                }
                byPath[path] = label
            }

            let uniqueLabels = Set(byPath.values)
            if uniqueLabels.count != byPath.count {
                Issue.record("failing seed: \(seed) duplicate labels across distinct folders: \(byPath)")
                return
            }
        }
    }
}

@Suite struct MultiFolderFilterAndBurstTests {
    private func makePhoto(_ folder: String, _ name: String, offset: TimeInterval) -> Photo {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let url = URL(fileURLWithPath: "\(folder)/\(name)")
        return Photo(
            url: url,
            format: .arw,
            fileSize: 100,
            modificationDate: base.addingTimeInterval(offset),
            captureTime: base.addingTimeInterval(offset)
        )
    }

    @Test func filterBySourceFolderAndSortByFolder() {
        let dirA = URL(fileURLWithPath: "/shoot/2026/a7c/raw")
        let dirB = URL(fileURLWithPath: "/shoot/2026/zv1/raw")
        let labels = FolderLabeler.labels(for: [dirA, dirB])

        let pA2 = makePhoto(dirA.path, "IMG_0002.ARW", offset: 2)
        let pB1 = makePhoto(dirB.path, "IMG_0001.ARW", offset: 1)
        let pA1 = makePhoto(dirA.path, "IMG_0001.ARW", offset: 3)
        let all = [pB1, pA2, pA1].sorted(by: Photo.isOrderedBefore)

        var filter = PhotoFilter()
        filter.folders = [dirB]
        #expect(filter.isNarrowing)
        #expect(filter.apply(to: all, folderLabels: labels).map(\.url) == [pB1.url])

        filter.folders = []
        filter.sortKey = .folder
        filter.ascending = true
        #expect(filter.apply(to: all, folderLabels: labels).map(\.url) == [pA1.url, pA2.url, pB1.url])

        filter.sortKey = .folderThenCaptureTime
        filter.ascending = true
        #expect(filter.apply(to: all, folderLabels: labels).map(\.url) == [pA2.url, pA1.url, pB1.url])

        filter.ascending = false
        #expect(filter.apply(to: all, folderLabels: labels).map(\.url) == [pB1.url, pA1.url, pA2.url])
    }

    @Test func photoFilterCodableBackwardCompatibilityAndFolderRoundTrip() throws {
        let legacyJSON = Data("""
        {
          "isOn": true,
          "stars": [4, 5],
          "labels": ["red"],
          "rejects": "hideRejected",
          "search": "IMG",
          "sortKey": "captureTime",
          "ascending": true
        }
        """.utf8)
        let legacy = try JSONDecoder().decode(PhotoFilter.self, from: legacyJSON)
        #expect(legacy.folders.isEmpty)
        #expect(legacy.stars == [4, 5])

        var current = PhotoFilter()
        let dir = URL(fileURLWithPath: "/tmp/a7c")
        current.folders = [dir]
        current.sortKey = .folderThenCaptureTime
        let data = try JSONEncoder().encode(current)
        let decoded = try JSONDecoder().decode(PhotoFilter.self, from: data)
        #expect(decoded == current)
    }

    @Test func burstScopeAcrossFoldersVsPerFolder() {
        let dirA = "/shoot/a7c"
        let dirB = "/shoot/zv1"
        let a1 = makePhoto(dirA, "A1.ARW", offset: 0.0)
        let b1 = makePhoto(dirB, "B1.ARW", offset: 0.2)
        let a2 = makePhoto(dirA, "A2.ARW", offset: 0.4)
        let b2 = makePhoto(dirB, "B2.ARW", offset: 5.0)
        let b3 = makePhoto(dirB, "B3.ARW", offset: 5.2)
        let photos = [a1, b1, a2, b2, b3]

        let across = BurstGrouping.members(in: photos, rule: .gap(value: 1, unit: .seconds), scope: .acrossFolders)
        #expect(across[a1.url]?.burstID == across[b1.url]?.burstID)
        #expect(across[a1.url]?.count == 3)
        #expect(across[b2.url]?.burstID == across[b3.url]?.burstID)
        #expect(across[b2.url]?.count == 2)

        let perFolder = BurstGrouping.members(in: photos, rule: .gap(value: 1, unit: .seconds), scope: .perFolder)
        #expect(perFolder[a1.url]?.burstID == perFolder[a2.url]?.burstID)
        #expect(perFolder[a1.url]?.count == 2)
        #expect(perFolder[b1.url] == nil)
        #expect(perFolder[b2.url]?.burstID == perFolder[b3.url]?.burstID)
        #expect(perFolder[b2.url]?.count == 2)

        let calendar = Calendar(identifier: .gregorian)
        let dayAcross = BurstGrouping.members(in: [a1, b1], rule: .calendarDay, scope: .acrossFolders, calendar: calendar)
        #expect(dayAcross.count == 2)
        let dayPerFolder = BurstGrouping.members(in: [a1, b1], rule: .calendarDay, scope: .perFolder, calendar: calendar)
        #expect(dayPerFolder.isEmpty)
    }
}

@Suite @MainActor struct MultiFolderSyncTests {
    private func waitUntil(_ timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition(), clock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func xmp(rating: Int) -> Data {
        Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="\(rating)"/>
        </rdf:RDF></x:xmpmeta>
        """.utf8)
    }

    @Test func sharedFolderSourceSyncsDecisionsAndExternalChangesAcrossModels() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let dirA = root.url.appendingPathComponent("2026/02026/a7c/photos/raw")
        let dirB = root.url.appendingPathComponent("2026/02026/zv1/photos/raw")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: dirA.appendingPathComponent("IMG_0001.ARW"))
        try Data("b".utf8).write(to: dirB.appendingPathComponent("IMG_0001.ARW"))

        let registry = FolderSourceRegistry()
        let singleTab = FolderModel(registry: registry)
        let mergedView = FolderModel(registry: registry)

        singleTab.open(dirA)
        mergedView.open([dirA, dirB])

        #expect(await waitUntil {
            singleTab.content == .photos && !singleTab.isReadingSidecars && !singleTab.isReadingCaptureTimes
                && mergedView.content == .photos && !mergedView.isReadingSidecars && !mergedView.isReadingCaptureTimes
        })
        singleTab.stopWatcher()
        mergedView.stopWatcher()

        // Shared live FolderSource instance for dirA.
        #expect(singleTab.sources.count == 1)
        #expect(mergedView.sources.count == 2)
        #expect(singleTab.sources[0] === mergedView.sources[0])

        // Identical filenames across folders stay distinct by URL and get diff-token labels.
        #expect(mergedView.photos.count == 2)
        let photoA = try #require(mergedView.photos.first { $0.url.path.contains("/a7c/") })
        let photoB = try #require(mergedView.photos.first { $0.url.path.contains("/zv1/") })
        #expect(photoA.id != photoB.id)
        #expect(mergedView.folderLabel(for: photoA) == "a7c")
        #expect(mergedView.folderLabel(for: photoB) == "zv1")
        #expect(mergedView.burstScope == .acrossFolders)

        // Decision in singleTab reflects immediately in mergedView (rating, label, reject).
        singleTab.apply(.setRating(4), to: photoA.url)
        singleTab.apply(.toggleLabel(.green), to: photoA.url)
        #expect(mergedView.decision(for: photoA.url) == Decision(rating: 4, label: .green))
        #expect(mergedView.undoName == nil)

        // Reject in mergedView reflects immediately in singleTab.
        mergedView.apply(.toggleReject, to: photoA.url)
        #expect(singleTab.decision(for: photoA.url)?.isReject == true)
        mergedView.flushSidecarWrites()

        // External XMP update in dirA updates both models.
        try xmp(rating: 5).write(to: dirA.appendingPathComponent("IMG_0001.xmp"))
        singleTab.handleChanges(["IMG_0001.xmp"])
        #expect(await waitUntil {
            singleTab.decision(for: photoA.url)?.rating == 5 && mergedView.decision(for: photoA.url)?.rating == 5
        })
    }
}

@Suite @MainActor struct FolderLabelCacheTests {
    private func waitUntil(_ timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition(), clock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func makeFixtureFolders(root: URL, paths: [String]) throws -> [URL] {
        var result: [URL] = []
        for relativePath in paths {
            let dir = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("img".utf8).write(to: dir.appendingPathComponent("IMG_0001.ARW"))
            try Data("img2".utf8).write(to: dir.appendingPathComponent("IMG_0002.ARW"))
            result.append(dir)
        }
        return result
    }

    @Test func nonFolderSortsAvoidBuildingLabelsAndLookupsReuseCache() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let dirs = try makeFixtureFolders(root: root.url, paths: [
            "2026/a7c/raw",
            "2026/zv1/raw",
        ])
        let model = FolderModel(registry: FolderSourceRegistry())
        model.open(dirs)
        #expect(await waitUntil {
            model.content == .photos && !model.isReadingSidecars && !model.isReadingCaptureTimes && model.photos.count == 4
        })
        model.stopWatcher()

        // Opening and scanning do not build folderLabels.
        #expect(model.folderLabelsBuildCount == 0)

        // Default sort, narrowing filter, and filename sort never build folderLabels.
        _ = model.visible
        model.updateFilter { $0.stars = [0]; $0.isOn = true }
        _ = model.visible
        model.updateFilter { $0.stars = []; $0.sortKey = .filename; $0.ascending = false }
        _ = model.visible
        #expect(model.folderLabelsBuildCount == 0)

        // Switching to folder sorts builds the cache exactly once.
        model.updateFilter { $0.sortKey = .folder; $0.ascending = true }
        _ = model.visible
        #expect(model.folderLabelsBuildCount == 1)

        model.updateFilter { $0.sortKey = .folderThenCaptureTime; $0.ascending = true }
        _ = model.visible
        _ = model.folderLabels
        for photo in model.photos {
            _ = model.folderLabel(for: photo)
        }
        #expect(model.displayTitle == "a7c + zv1")
        #expect(model.folderLabelsBuildCount == 1)

        // Navigation and cull decisions reuse the cached map.
        model.move(.next)
        model.move(.previous)
        model.apply(.setRating(3))
        for photo in model.photos {
            _ = model.folderLabel(for: photo)
        }
        #expect(model.folderLabelsBuildCount == 1)
    }

    @Test func cacheInvalidatesOnOpenAddReorderAndRemoveFolder() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let dirs = try makeFixtureFolders(root: root.url, paths: [
            "2026/a7c/raw",
            "2026/zv1/raw",
            "2026/gr3/raw",
        ])
        let dirA = dirs[0], dirB = dirs[1], dirC = dirs[2]

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open([dirA, dirB])
        #expect(await waitUntil {
            model.content == .photos && !model.isReadingSidecars && !model.isReadingCaptureTimes && model.photos.count == 4
        })
        model.stopWatcher()

        #expect(model.displayTitle == "a7c + zv1")
        #expect(model.folderLabelsBuildCount == 1)

        // Re-opening the same source instances in the same order keeps the cache.
        model.open([dirA, dirB])
        #expect(await waitUntil { model.photos.count == 4 })
        #expect(model.displayTitle == "a7c + zv1")
        #expect(model.folderLabelsBuildCount == 1)

        // Adding a folder invalidates and rebuilds once.
        model.open(model.folders + [dirC])
        #expect(await waitUntil { model.photos.count == 6 })
        #expect(model.displayTitle == "a7c, zv1 +1")
        #expect(model.folderLabelsBuildCount == 2)

        // Reordering sources invalidates and rebuilds once.
        model.open([dirC, dirA, dirB])
        #expect(await waitUntil { model.photos.count == 6 })
        #expect(model.displayTitle == "gr3, a7c +1")
        #expect(model.folderLabelsBuildCount == 3)

        // Removing a folder invalidates and rebuilds once, matching fresh FolderLabeler output.
        #expect(model.removeFolder(dirC))
        let fresh = FolderLabeler.labels(for: model.sources.map(\.canonicalURL))
        for photo in model.photos {
            #expect(model.folderLabel(for: photo) == fresh[photo.folderURL])
        }
        #expect(model.displayTitle == "a7c + zv1")
        #expect(model.folderLabelsBuildCount == 4)

        // Opening a single folder invalidates and rebuilds once.
        model.open(dirA)
        #expect(await waitUntil { model.photos.count == 2 })
        let photoA = try #require(model.photos.first)
        #expect(model.folderLabel(for: photoA) == "raw")
        #expect(model.displayTitle == "raw")
        #expect(model.folderLabelsBuildCount == 5)
    }

    @Test func seededDifferentialCacheMatchesFreshLabelerAcrossMutations() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let pool = try makeFixtureFolders(root: root.url, paths: [
            "shoot/day1/a7c/raw",
            "shoot/day1/zv1/raw",
            "shoot/day2/a7c/raw",
            "shoot/day2/fuji/selects",
            "shoot/day2/gr3/raw",
        ])

        for seed in UInt64(1)...UInt64(20) {
            var rng = SeededRNG(seed: seed)
            let model = FolderModel(registry: FolderSourceRegistry())
            var current = [pool[rng.int(in: 0..<pool.count)]]
            model.open(current)
            #expect(await waitUntil { model.content == .photos && model.photos.count >= 2 })

            for step in 0..<8 {
                let op = rng.int(in: 0..<4)
                switch op {
                case 0:
                    // Open a random non-empty subset.
                    var next: [URL] = []
                    for url in pool where rng.int(in: 0..<2) == 0 {
                        next.append(url)
                    }
                    if next.isEmpty { next = [pool[rng.int(in: 0..<pool.count)]] }
                    current = next
                    model.open(current)
                case 1:
                    // Add a folder not currently open.
                    let candidates = pool.filter { !current.contains($0) }
                    if let addition = candidates.isEmpty ? nil : candidates[rng.int(in: 0..<candidates.count)] {
                        current.append(addition)
                        model.open(current)
                    }
                case 2:
                    // Reorder current folders.
                    if current.count >= 2 {
                        let i = rng.int(in: 0..<current.count)
                        let j = rng.int(in: 0..<current.count)
                        current.swapAt(i, j)
                        model.open(current)
                    }
                default:
                    // Remove a folder if more than one is open.
                    if current.count >= 2 {
                        let idx = rng.int(in: 0..<current.count)
                        let target = current.remove(at: idx)
                        model.removeFolder(target)
                    }
                }

                #expect(await waitUntil { model.photos.count == current.count * 2 })
                let expected = FolderLabeler.labels(for: model.sources.map(\.canonicalURL))
                let buildsBefore = model.folderLabelsBuildCount
                for photo in model.photos {
                    let got = model.folderLabel(for: photo)
                    let want = expected[photo.folderURL] ?? photo.folderURL.lastPathComponent
                    if got != want {
                        Issue.record("failing seed: \(seed) step \(step): got \(got), expected \(want) for \(photo.url.path)")
                        model.stopWatcher()
                        return
                    }
                }
                let buildsAfterFirstPass = model.folderLabelsBuildCount
                for photo in model.photos {
                    _ = model.folderLabel(for: photo)
                }
                let buildsAfterSecondPass = model.folderLabelsBuildCount
                if buildsAfterFirstPass > buildsBefore + 1 || buildsAfterSecondPass != buildsAfterFirstPass {
                    Issue.record("failing seed: \(seed) step \(step): cache thrash \(buildsBefore) -> \(buildsAfterFirstPass) -> \(buildsAfterSecondPass)")
                    model.stopWatcher()
                    return
                }
            }
            model.stopWatcher()
        }
    }
}
