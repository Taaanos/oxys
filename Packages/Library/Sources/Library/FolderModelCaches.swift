import Foundation

/// Cached diff-token labels for open `FolderSource` instances, keyed by source identity, count, and order.
struct FolderLabelCache: Sendable {
    struct SourceDescriptor: Sendable {
        let id: ObjectIdentifier
        let url: URL
        let canonicalURL: URL
        let firstPhotoDirectory: URL?
    }

    private struct Entry: Sendable {
        let ids: [ObjectIdentifier]
        var labels: [URL: String]
    }

    private var cached: Entry?
    private(set) var buildCount = 0

    mutating func invalidate() {
        cached = nil
    }

    mutating func invalidateIfSourcesChanged(ids: [ObjectIdentifier]) {
        guard let cached else { return }
        if cached.ids != ids {
            invalidate()
        }
    }

    private static func matches(_ cachedIDs: [ObjectIdentifier], descriptors: [SourceDescriptor]) -> Bool {
        guard cachedIDs.count == descriptors.count else { return false }
        for index in descriptors.indices where descriptors[index].id != cachedIDs[index] {
            return false
        }
        return true
    }

    @MainActor
    private static func matches(_ cachedIDs: [ObjectIdentifier], sources: [FolderSource]) -> Bool {
        guard cachedIDs.count == sources.count else { return false }
        for index in sources.indices where ObjectIdentifier(sources[index]) != cachedIDs[index] {
            return false
        }
        return true
    }

    @MainActor
    mutating func invalidateIfSourcesChanged(_ sources: [FolderSource]) {
        guard let cached else { return }
        if !Self.matches(cached.ids, sources: sources) {
            invalidate()
        }
    }

    mutating func labels(for descriptors: [SourceDescriptor], build: () -> [URL: String]) -> [URL: String] {
        guard !descriptors.isEmpty else {
            invalidate()
            return [:]
        }
        if let cached, Self.matches(cached.ids, descriptors: descriptors) {
            return cached.labels
        }
        let mapped = build()
        buildCount &+= 1
        cached = Entry(ids: descriptors.map(\.id), labels: mapped)
        return mapped
    }

    @MainActor
    mutating func labels(for sources: [FolderSource], measure: (() -> [URL: String]) -> [URL: String]) -> [URL: String] {
        guard !sources.isEmpty else {
            invalidate()
            return [:]
        }
        if let cached, Self.matches(cached.ids, sources: sources) {
            return cached.labels
        }
        let mapped = measure {
            Self.buildLabels(for: sources)
        }
        buildCount &+= 1
        cached = Entry(ids: sources.map(ObjectIdentifier.init), labels: mapped)
        return mapped
    }

    static func buildLabels(for descriptors: [SourceDescriptor]) -> [URL: String] {
        let base = FolderLabeler.labels(for: descriptors.map(\.canonicalURL))
        var mapped = base
        mapped.reserveCapacity(base.count + descriptors.count * 4)
        for descriptor in descriptors {
            let label = base[descriptor.canonicalURL] ?? descriptor.url.lastPathComponent
            mapped[descriptor.url] = label
            let standardized = descriptor.url.standardizedFileURL
            if standardized != descriptor.url {
                mapped[standardized] = label
            }
            mapped[URL(fileURLWithPath: standardized.path, isDirectory: !standardized.hasDirectoryPath)] = label
            if let rawDir = descriptor.firstPhotoDirectory {
                mapped[rawDir] = label
                let standardizedDir = rawDir.standardizedFileURL
                if standardizedDir != rawDir {
                    mapped[standardizedDir] = label
                }
            }
        }
        return mapped
    }

    @MainActor
    static func buildLabels(for sources: [FolderSource]) -> [URL: String] {
        let base = FolderLabeler.labels(for: sources.map(\.canonicalURL))
        var mapped = base
        mapped.reserveCapacity(base.count + sources.count * 4)
        for source in sources {
            let label = base[source.canonicalURL] ?? source.url.lastPathComponent
            mapped[source.url] = label
            let standardized = source.url.standardizedFileURL
            if standardized != source.url {
                mapped[standardized] = label
            }
            mapped[URL(fileURLWithPath: standardized.path, isDirectory: !standardized.hasDirectoryPath)] = label
            if let firstPhoto = source.photos.first {
                let rawDir = firstPhoto.url.deletingLastPathComponent()
                mapped[rawDir] = label
                let standardizedDir = rawDir.standardizedFileURL
                if standardizedDir != rawDir {
                    mapped[standardizedDir] = label
                }
            }
        }
        return mapped
    }

    @MainActor
    mutating func registerScannedFolderAliases(for sources: [FolderSource]) {
        guard var entry = cached, Self.matches(entry.ids, sources: sources) else { return }
        var updated = false
        for source in sources {
            guard let firstPhoto = source.photos.first else { continue }
            let rawDir = firstPhoto.url.deletingLastPathComponent()
            guard entry.labels[rawDir] == nil else { continue }
            let label = entry.labels[source.canonicalURL] ?? source.url.lastPathComponent
            entry.labels[rawDir] = label
            let standardizedDir = rawDir.standardizedFileURL
            if standardizedDir != rawDir {
                entry.labels[standardizedDir] = label
            }
            updated = true
        }
        if updated {
            cached = entry
        }
    }
}

/// Groups derived caches keyed on `listEpoch`: URL position index, video count, and burst membership.
struct PhotoCatalogCache: Sendable {
    private struct BurstEntry: Sendable {
        let epoch: Int
        let rule: StackRule
        let scope: BurstScope
        let members: [URL: BurstMember]
    }

    private struct VideoCountEntry: Sendable {
        let epoch: Int
        let count: Int
    }

    private(set) var listEpoch = 0
    private var positionByURL: [URL: Int] = [:]
    private var positionEpoch = -1
    private var videoCountEntry: VideoCountEntry?
    private(set) var videoCountBuildCount = 0
    private var burstEntry: BurstEntry?

    mutating func invalidateForListChange() {
        listEpoch &+= 1
        positionByURL.removeAll(keepingCapacity: true)
        positionEpoch = -1
        videoCountEntry = nil
        burstEntry = nil
    }

    mutating func invalidateBursts() {
        burstEntry = nil
    }

    mutating func position(of url: URL, in photos: [Photo]) -> Int? {
        if positionEpoch != listEpoch {
            positionByURL.removeAll(keepingCapacity: true)
            positionByURL.reserveCapacity(photos.count)
            for (index, photo) in photos.enumerated() where positionByURL[photo.url] == nil {
                positionByURL[photo.url] = index
            }
            positionEpoch = listEpoch
        }
        return positionByURL[url]
    }

    mutating func videoCount(in photos: [Photo]) -> Int {
        if let videoCountEntry, videoCountEntry.epoch == listEpoch {
            return videoCountEntry.count
        }
        let count = photos.reduce(0) { $0 + ($1.isVideo ? 1 : 0) }
        videoCountEntry = VideoCountEntry(epoch: listEpoch, count: count)
        videoCountBuildCount &+= 1
        return count
    }

    mutating func burstMembers(in photos: [Photo], rule: StackRule, scope: BurstScope) -> [URL: BurstMember] {
        guard rule.isEnabled else { return [:] }
        if let burstEntry, burstEntry.epoch == listEpoch, burstEntry.rule == rule, burstEntry.scope == scope {
            return burstEntry.members
        }
        let computed = BurstGrouping.members(in: photos, rule: rule, scope: scope)
        burstEntry = BurstEntry(epoch: listEpoch, rule: rule, scope: scope, members: computed)
        return computed
    }
}

/// Caches active similarity groups filtered to photos currently present in the catalog.
struct ActiveSimilarityGroupsCache: Sendable {
    private struct Entry: Sendable {
        let listEpoch: Int
        let similarityEpoch: Int
        let groups: [SimilarityGroup]
    }

    private(set) var similarityEpoch = 0
    private var entry: Entry?

    mutating func invalidateForSimilarityChange() {
        similarityEpoch &+= 1
        entry = nil
    }

    mutating func invalidateForListChange() {
        entry = nil
    }

    mutating func groups(
        from rawGroups: [SimilarityGroup]?,
        listEpoch: Int,
        containsURL: (URL) -> Bool
    ) -> [SimilarityGroup]? {
        guard let rawGroups else { return nil }
        if let entry, entry.listEpoch == listEpoch, entry.similarityEpoch == similarityEpoch {
            return entry.groups
        }
        let filtered: [SimilarityGroup] = rawGroups.compactMap { group in
            let present = group.memberURLs.filter(containsURL)
            guard !present.isEmpty else { return nil }
            if present.count == group.memberURLs.count { return group }
            return SimilarityGroup(
                id: group.id,
                anchorURL: present.contains(group.anchorURL) ? group.anchorURL : present[0],
                memberURLs: present,
                minSimilarity: group.minSimilarity
            )
        }
        entry = Entry(listEpoch: listEpoch, similarityEpoch: similarityEpoch, groups: filtered)
        return filtered
    }
}

/// Caches the projected `visible` photo array and its lazy URL-to-index lookup map.
struct VisiblePhotosCache: Sendable {
    private struct Entry: Sendable {
        let version: Int
        let keeping: URL?
        let isSimilarity: Bool
        let photos: [Photo]
        var indexByURL: [URL: Int]?
    }

    private(set) var version = 0
    private var entry: Entry?
    private(set) var buildCount = 0

    mutating func invalidate() {
        version &+= 1
        entry = nil
    }

    mutating func photos(keeping: URL?, isSimilarity: Bool, build: () -> [Photo]) -> [Photo] {
        if let entry,
           entry.version == version,
           entry.keeping == keeping,
           entry.isSimilarity == isSimilarity {
            return entry.photos
        }
        let result = build()
        entry = Entry(version: version, keeping: keeping, isSimilarity: isSimilarity, photos: result, indexByURL: nil)
        buildCount &+= 1
        return result
    }

    mutating func cachedIndex(of url: URL) -> Int? {
        guard var current = entry else { return nil }
        if current.indexByURL == nil {
            var map: [URL: Int] = [:]
            map.reserveCapacity(current.photos.count)
            for (index, photo) in current.photos.enumerated() where map[photo.url] == nil {
                map[photo.url] = index
            }
            current.indexByURL = map
            entry = current
        }
        return current.indexByURL?[url]
    }
}

/// Caches the `GridProjectionSnapshot` and tracks the expansion/pairing epochs in its key.
struct GridProjectionCache: Sendable {
    struct Key: Equatable, Sendable {
        let listEpoch: Int
        let visibleVersion: Int
        let effectiveKeeping: URL?
        let stackRule: StackRule
        let burstScope: BurstScope
        let burstExpansionEpoch: Int
        let livePhotoPairsEpoch: Int
        let livePhotoExpansionEpoch: Int
        let similarityEpoch: Int
    }

    private struct Entry: Sendable {
        let key: Key
        let snapshot: GridProjectionSnapshot
    }

    private var burstExpansionEpoch = 0
    private var livePhotoPairsEpoch = 0
    private var livePhotoExpansionEpoch = 0
    private var nextRevision = 0
    private var entry: Entry?
    private(set) var buildCount = 0

    mutating func invalidate() {
        entry = nil
    }

    mutating func invalidateForBurstExpansion() {
        burstExpansionEpoch &+= 1
        entry = nil
    }

    mutating func invalidateForLivePhotoPairs() {
        livePhotoPairsEpoch &+= 1
        entry = nil
    }

    mutating func invalidateForLivePhotoExpansion() {
        livePhotoExpansionEpoch &+= 1
        entry = nil
    }

    mutating func snapshot(
        listEpoch: Int,
        visibleVersion: Int,
        effectiveKeeping: URL?,
        stackRule: StackRule,
        burstScope: BurstScope,
        similarityEpoch: Int,
        build: (_ revision: Int) -> GridProjectionSnapshot
    ) -> GridProjectionSnapshot {
        let key = Key(
            listEpoch: listEpoch,
            visibleVersion: visibleVersion,
            effectiveKeeping: effectiveKeeping,
            stackRule: stackRule,
            burstScope: burstScope,
            burstExpansionEpoch: burstExpansionEpoch,
            livePhotoPairsEpoch: livePhotoPairsEpoch,
            livePhotoExpansionEpoch: livePhotoExpansionEpoch,
            similarityEpoch: similarityEpoch
        )
        if let entry, entry.key == key {
            return entry.snapshot
        }
        nextRevision &+= 1
        let built = build(nextRevision)
        buildCount &+= 1
        entry = Entry(key: key, snapshot: built)
        return built
    }
}

/// Caches Live Photo Content Identifier lookups and video-to-still reverse maps.
struct LivePhotoDerivedCache: Sendable {
    struct ContentIDKey: Hashable, Sendable {
        let url: URL
        let fileSize: Int
        let modificationDate: Date
    }

    private var contentIdentifiers: [ContentIDKey: ContentIdentifier?] = [:]
    private var stillURLByVideoURL: [URL: URL] = [:]
    private var splitStillURLByVideoURL: [URL: URL] = [:]

    var videoToStillMap: [URL: URL] { stillURLByVideoURL }

    mutating func invalidatePairs() {
        stillURLByVideoURL = [:]
        splitStillURLByVideoURL = [:]
    }

    mutating func invalidateAll() {
        invalidatePairs()
        contentIdentifiers.removeAll(keepingCapacity: true)
    }

    mutating func updatePairs(from result: LivePhotoPairing.Result) {
        stillURLByVideoURL = result.stillByVideoURL
        splitStillURLByVideoURL = result.splitStillByVideoURL
    }

    mutating func storeContentIdentifiers(_ entries: [(ContentIDKey, ContentIdentifier?)]) {
        for (key, id) in entries {
            contentIdentifiers[key] = id
        }
    }

    func partitionCandidates(
        _ candidates: [Photo]
    ) -> (identifiers: [URL: ContentIdentifier], uncached: [(key: ContentIDKey, format: PhotoFormat)]) {
        var identifiers: [URL: ContentIdentifier] = [:]
        var uncached: [(key: ContentIDKey, format: PhotoFormat)] = []
        var seenUncached = Set<ContentIDKey>()

        for candidate in candidates {
            let cacheKey = ContentIDKey(
                url: candidate.url,
                fileSize: candidate.fileSize,
                modificationDate: candidate.modificationDate
            )
            if let cached = contentIdentifiers[cacheKey] {
                if let id = cached {
                    identifiers[candidate.url] = id
                }
            } else if seenUncached.insert(cacheKey).inserted {
                uncached.append((cacheKey, candidate.format))
            }
        }
        return (identifiers, uncached)
    }

    func stillURL(forVideoURL url: URL) -> URL? {
        stillURLByVideoURL[url]
    }

    func splitStillURL(forVideoURL url: URL) -> URL? {
        splitStillURLByVideoURL[url]
    }

    func canonicalURL(for url: URL) -> URL {
        stillURLByVideoURL[url] ?? url
    }
}
