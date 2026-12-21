import Foundation
import Testing
@testable import Library

@Suite struct FolderModelCachesTests {
    private func makePhoto(
        _ name: String,
        folder: String = "/shoot",
        format: PhotoFormat = .arw,
        captureTime: Date? = nil,
        fileSize: Int = 1000,
        modified: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> Photo {
        Photo(
            url: URL(fileURLWithPath: "\(folder)/\(name)"),
            format: format,
            fileSize: fileSize,
            modificationDate: modified,
            captureTime: captureTime
        )
    }

    @Test func photoCatalogCacheSeparatesBurstAndListInvalidation() {
        var cache = PhotoCatalogCache()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let p1 = makePhoto("IMG_001.ARW", captureTime: base)
        let p2 = makePhoto("IMG_002.ARW", captureTime: base.addingTimeInterval(0.3))
        let v1 = makePhoto("CLIP_001.MOV", format: .mov, captureTime: base.addingTimeInterval(5))
        let photos = [p1, p2, v1]

        let initialEpoch = cache.listEpoch
        #expect(cache.position(of: p2.url, in: photos) == 1)
        #expect(cache.videoCount(in: photos) == 1)
        #expect(cache.videoCountBuildCount == 1)
        #expect(cache.videoCount(in: photos) == 1)
        #expect(cache.videoCountBuildCount == 1)

        let rule = StackRule.gap(value: 1, unit: .seconds)
        let members1 = cache.burstMembers(in: photos, rule: rule, scope: .acrossFolders)
        #expect(members1.count == 2)
        #expect(cache.burstMembers(in: photos, rule: rule, scope: .acrossFolders) == members1)

        // Burst-only invalidation keeps listEpoch and videoCount cache intact.
        cache.invalidateBursts()
        #expect(cache.listEpoch == initialEpoch)
        #expect(cache.videoCount(in: photos) == 1)
        #expect(cache.videoCountBuildCount == 1)
        #expect(cache.burstMembers(in: photos, rule: rule, scope: .acrossFolders) == members1)

        // List invalidation bumps listEpoch and clears video count, position, and bursts.
        cache.invalidateForListChange()
        #expect(cache.listEpoch == initialEpoch + 1)
        let reordered = [v1, p1, p2]
        #expect(cache.position(of: p2.url, in: reordered) == 2)
        #expect(cache.videoCount(in: reordered) == 1)
        #expect(cache.videoCountBuildCount == 2)
    }

    @Test func visiblePhotosCacheTracksKeyAndLazyIndex() {
        var cache = VisiblePhotosCache()
        let p1 = makePhoto("IMG_001.ARW")
        let p2 = makePhoto("IMG_002.ARW")

        let first = cache.photos(keeping: nil, isSimilarity: false) { [p1, p2] }
        #expect(first.map(\.url) == [p1.url, p2.url])
        #expect(cache.buildCount == 1)

        // Exact key hit does not rebuild.
        let hit = cache.photos(keeping: nil, isSimilarity: false) { [p1] }
        #expect(hit.map(\.url) == [p1.url, p2.url])
        #expect(cache.buildCount == 1)

        // Lazy URL index lookup resolves against cached entries.
        #expect(cache.cachedIndex(of: p2.url) == 1)
        #expect(cache.cachedIndex(of: URL(fileURLWithPath: "/shoot/MISSING.ARW")) == nil)

        // Changing keeping or isSimilarity misses without bumping version.
        let withKeeping = cache.photos(keeping: p1.url, isSimilarity: false) { [p1] }
        #expect(withKeeping.map(\.url) == [p1.url])
        #expect(cache.buildCount == 2)

        let similarity = cache.photos(keeping: p1.url, isSimilarity: true) { [p2] }
        #expect(similarity.map(\.url) == [p2.url])
        #expect(cache.buildCount == 3)

        // Explicit invalidation bumps version and drops cached entry.
        let versionBefore = cache.version
        cache.invalidate()
        #expect(cache.version == versionBefore + 1)
        #expect(cache.cachedIndex(of: p2.url) == nil)
    }

    @Test func activeSimilarityAndGridProjectionCachesInvalidateExplicitly() {
        var simCache = ActiveSimilarityGroupsCache()
        let p1 = makePhoto("IMG_001.ARW")
        let p2 = makePhoto("IMG_002.ARW")
        let group = SimilarityGroup(id: 0, anchorURL: p1.url, memberURLs: [p1.url, p2.url], minSimilarity: 0.9)

        let present = Set([p1.url, p2.url])
        let active1 = simCache.groups(from: [group], listEpoch: 0, containsURL: { present.contains($0) })
        #expect(active1?.count == 1)

        // List epoch change recomputes against updated membership.
        let active2 = simCache.groups(from: [group], listEpoch: 1, containsURL: { $0 == p2.url })
        #expect(active2?.first?.memberURLs == [p2.url])
        #expect(active2?.first?.anchorURL == p2.url)

        let simEpochBefore = simCache.similarityEpoch
        simCache.invalidateForSimilarityChange()
        #expect(simCache.similarityEpoch == simEpochBefore + 1)

        var gridCache = GridProjectionCache()
        var revisions: [Int] = []
        func fetch() -> GridProjectionSnapshot {
            gridCache.snapshot(
                listEpoch: 1,
                visibleVersion: 2,
                effectiveKeeping: nil,
                stackRule: .defaultRule,
                burstScope: .acrossFolders,
                similarityEpoch: simCache.similarityEpoch
            ) { revision in
                revisions.append(revision)
                return GridProjectionSnapshot.build(
                    revision: revision,
                    shown: [p1, p2],
                    canCollapseBursts: false,
                    burstMembers: [:],
                    burstExpansion: BurstExpansionState(),
                    livePhotoPairs: [:],
                    livePhotoExpansion: LivePhotoExpansionState(),
                    allowExpandedVideo: true,
                    trustPhotoLivePhotoFlag: true
                )
            }
        }

        _ = fetch()
        _ = fetch()
        #expect(gridCache.buildCount == 1)
        #expect(revisions == [1])

        gridCache.invalidateForBurstExpansion()
        _ = fetch()
        #expect(gridCache.buildCount == 2)

        gridCache.invalidateForLivePhotoPairs()
        _ = fetch()
        #expect(gridCache.buildCount == 3)

        gridCache.invalidateForLivePhotoExpansion()
        _ = fetch()
        #expect(gridCache.buildCount == 4)

        gridCache.invalidate()
        _ = fetch()
        #expect(gridCache.buildCount == 5)
        #expect(revisions == [1, 2, 3, 4, 5])
    }

    @Test func livePhotoDerivedCacheAndFolderLabelCache() throws {
        var lpCache = LivePhotoDerivedCache()
        let still = makePhoto("IMG_001.HEIC", format: .heic)
        let mov = makePhoto("IMG_001.MOV", format: .mov)
        let other = makePhoto("IMG_002.MOV", format: .mov)
        let id = try #require(ContentIdentifier("ABC-123"))

        let firstPartition = lpCache.partitionCandidates([still, mov, mov, other])
        #expect(firstPartition.identifiers.isEmpty)
        #expect(firstPartition.uncached.count == 3)

        let stillKey = LivePhotoDerivedCache.ContentIDKey(
            url: still.url,
            fileSize: still.fileSize,
            modificationDate: still.modificationDate
        )
        let movKey = LivePhotoDerivedCache.ContentIDKey(
            url: mov.url,
            fileSize: mov.fileSize,
            modificationDate: mov.modificationDate
        )
        let otherKey = LivePhotoDerivedCache.ContentIDKey(
            url: other.url,
            fileSize: other.fileSize,
            modificationDate: other.modificationDate
        )
        lpCache.storeContentIdentifiers([(stillKey, id), (movKey, id), (otherKey, nil)])

        let paired = LivePhotoPairing.pair([still, mov], identifiers: [still.url: id, mov.url: id])
        lpCache.updatePairs(from: paired)
        #expect(lpCache.stillURL(forVideoURL: mov.url) == still.url)
        #expect(lpCache.canonicalURL(for: mov.url) == still.url)

        // invalidatePairs clears reverse maps but keeps resolved content identifiers (including negative nil hits).
        lpCache.invalidatePairs()
        #expect(lpCache.stillURL(forVideoURL: mov.url) == nil)
        let secondPartition = lpCache.partitionCandidates([still, mov, other])
        #expect(secondPartition.uncached.isEmpty)
        #expect(secondPartition.identifiers[still.url] == id)
        #expect(secondPartition.identifiers[mov.url] == id)
        #expect(secondPartition.identifiers[other.url] == nil)

        // invalidateAll clears content identifiers too.
        lpCache.invalidateAll()
        let thirdPartition = lpCache.partitionCandidates([still, mov, other])
        #expect(thirdPartition.uncached.count == 3)

        final class Token {}
        let tokenA = Token()
        let tokenB = Token()
        let descA = FolderLabelCache.SourceDescriptor(
            id: ObjectIdentifier(tokenA),
            url: URL(fileURLWithPath: "/trip/day1", isDirectory: true),
            canonicalURL: URL(fileURLWithPath: "/trip/day1", isDirectory: true),
            firstPhotoDirectory: nil
        )
        let descB = FolderLabelCache.SourceDescriptor(
            id: ObjectIdentifier(tokenB),
            url: URL(fileURLWithPath: "/trip/day2", isDirectory: true),
            canonicalURL: URL(fileURLWithPath: "/trip/day2", isDirectory: true),
            firstPhotoDirectory: nil
        )

        var labelCache = FolderLabelCache()
        let labels1 = labelCache.labels(for: [descA]) { FolderLabelCache.buildLabels(for: [descA]) }
        #expect(labels1[descA.url] == "day1")
        #expect(labelCache.buildCount == 1)

        // Matching IDs preserve cache.
        labelCache.invalidateIfSourcesChanged(ids: [descA.id])
        _ = labelCache.labels(for: [descA]) { FolderLabelCache.buildLabels(for: [descA]) }
        #expect(labelCache.buildCount == 1)

        // Changing IDs invalidates cache.
        labelCache.invalidateIfSourcesChanged(ids: [descA.id, descB.id])
        let labels2 = labelCache.labels(for: [descA, descB]) { FolderLabelCache.buildLabels(for: [descA, descB]) }
        #expect(labels2[descB.url] == "day2")
        #expect(labelCache.buildCount == 2)

        // Reordered descriptors rebuild without prior manual invalidation.
        let labels3 = labelCache.labels(for: [descB, descA]) { FolderLabelCache.buildLabels(for: [descB, descA]) }
        #expect(labels3[descA.url] == "day1")
        #expect(labels3[descB.url] == "day2")
        #expect(labelCache.buildCount == 3)

        // Changed descriptor set rebuilds without prior manual invalidation.
        let labels4 = labelCache.labels(for: [descB]) { FolderLabelCache.buildLabels(for: [descB]) }
        #expect(labels4[descB.url] == "day2")
        #expect(labelCache.buildCount == 4)

        // Empty descriptors invalidate cached entry.
        let emptyDescriptors: [FolderLabelCache.SourceDescriptor] = []
        let emptyLabels = labelCache.labels(for: emptyDescriptors) { FolderLabelCache.buildLabels(for: emptyDescriptors) }
        #expect(emptyLabels.isEmpty)
        let labels5 = labelCache.labels(for: [descB]) { FolderLabelCache.buildLabels(for: [descB]) }
        #expect(labels5[descB.url] == "day2")
        #expect(labelCache.buildCount == 5)
    }

    @MainActor
    private func waitForPhotos(_ source: FolderSource, timeout: Duration = .seconds(3)) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !(source.state == .photos && !source.photos.isEmpty), clock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return source.state == .photos && !source.photos.isEmpty
    }

    @MainActor
    @Test func folderLabelCacheRegisterScannedAliasesIgnoresMismatchedSources() async throws {
        let root = try TempFolder()
        defer { root.remove() }
        let fileA = try root.add("2026/a7c/raw/IMG_0001.ARW")
        let fileB = try root.add("2026/zv1/raw/IMG_0001.ARW")
        let dirA = fileA.deletingLastPathComponent()
        let dirB = fileB.deletingLastPathComponent()

        let sourceA = FolderSource(url: dirA)
        let sourceB = FolderSource(url: dirB)
        defer {
            sourceA.stopWatcher()
            sourceB.stopWatcher()
        }

        sourceB.openIfNeeded()
        #expect(await waitForPhotos(sourceB))
        let rawDirB = try #require(sourceB.photos.first).url.deletingLastPathComponent()

        var cache = FolderLabelCache()
        let before = cache.labels(for: [sourceA]) { $0() }
        #expect(cache.buildCount == 1)
        #expect(before[rawDirB] == nil)

        cache.registerScannedFolderAliases(for: [sourceB])
        let after = cache.labels(for: [sourceA]) { $0() }
        #expect(cache.buildCount == 1)
        #expect(after[rawDirB] == nil)
        #expect(after[rawDirB.standardizedFileURL] == nil)
        #expect(after == before)

        var emptyCache = FolderLabelCache()
        emptyCache.registerScannedFolderAliases(for: [sourceB])
        _ = emptyCache.labels(for: [sourceB]) { $0() }
        #expect(emptyCache.buildCount == 1)
    }

    @MainActor
    @Test func folderLabelCacheRegisterScannedAliasesChecksOrderAndCountBeforeRegistering() async throws {
        let root = try TempFolder()
        defer { root.remove() }
        let fileA = try root.add("2026/a7c/raw/IMG_0001.ARW")
        let fileB = try root.add("2026/zv1/raw/IMG_0001.ARW")
        let dirA = fileA.deletingLastPathComponent()
        let dirB = fileB.deletingLastPathComponent()

        let canonicalA = URL(fileURLWithPath: "/canonical/2026/a7c/raw", isDirectory: true)
        let canonicalB = URL(fileURLWithPath: "/canonical/2026/zv1/raw", isDirectory: true)
        let sourceA = FolderSource(url: dirA, canonicalURL: canonicalA)
        let sourceB = FolderSource(url: dirB, canonicalURL: canonicalB)
        defer {
            sourceA.stopWatcher()
            sourceB.stopWatcher()
        }

        sourceA.openIfNeeded()
        sourceB.openIfNeeded()
        #expect(await waitForPhotos(sourceA))
        #expect(await waitForPhotos(sourceB))
        let rawDirA = try #require(sourceA.photos.first).url.deletingLastPathComponent()
        let rawDirB = try #require(sourceB.photos.first).url.deletingLastPathComponent()

        var cache = FolderLabelCache()
        let seeded = cache.labels(for: [sourceA, sourceB]) { _ in
            [sourceA.canonicalURL: "a7c", sourceB.canonicalURL: "zv1"]
        }
        #expect(cache.buildCount == 1)
        #expect(seeded[rawDirA] == nil)
        #expect(seeded[rawDirB] == nil)

        cache.registerScannedFolderAliases(for: [sourceB, sourceA])
        cache.registerScannedFolderAliases(for: [sourceA])
        let afterMismatch = cache.labels(for: [sourceA, sourceB]) { _ in [:] }
        #expect(cache.buildCount == 1)
        #expect(afterMismatch[rawDirA] == nil)
        #expect(afterMismatch[rawDirB] == nil)

        cache.registerScannedFolderAliases(for: [sourceA, sourceB])
        let afterMatch = cache.labels(for: [sourceA, sourceB]) { _ in [:] }
        #expect(cache.buildCount == 1)
        #expect(afterMatch[rawDirA] == "a7c")
        #expect(afterMatch[rawDirB] == "zv1")
    }
}
