import Foundation

/// Immutable snapshot of the projected Grid cells and their derived lookup tables (B-53).
public struct GridProjectionSnapshot: Sendable, Equatable {
    public let revision: Int
    public let entries: [BurstGridEntry]
    /// Maps every displayed cell URL and every hidden member URL of a collapsed burst to its cell index in `entries`.
    public let indexByURL: [URL: Int]
    /// Distinct Live Photo still URLs visible as expandable Grid cells (excludes collapsed burst covers).
    public let visibleLivePhotoStillURLs: Set<URL>
    /// Multi-frame burst IDs currently visible in Grid (`[]` when `canCollapseBursts` is false).
    public let visibleBurstIDs: Set<Int>
    public let areAllLivePhotosExpanded: Bool
    public let areAllBurstsCollapsed: Bool

    public init(
        revision: Int,
        entries: [BurstGridEntry],
        indexByURL: [URL: Int],
        visibleLivePhotoStillURLs: Set<URL>,
        visibleBurstIDs: Set<Int>,
        areAllLivePhotosExpanded: Bool,
        areAllBurstsCollapsed: Bool
    ) {
        self.revision = revision
        self.entries = entries
        self.indexByURL = indexByURL
        self.visibleLivePhotoStillURLs = visibleLivePhotoStillURLs
        self.visibleBurstIDs = visibleBurstIDs
        self.areAllLivePhotosExpanded = areAllLivePhotosExpanded
        self.areAllBurstsCollapsed = areAllBurstsCollapsed
    }

    public func index(for url: URL) -> Int? {
        indexByURL[url]
    }

    /// Returns the visible Grid stack state for `url`, or nil when `url` is not in a visible multi-frame stack.
    public func burst(for url: URL) -> BurstCellState? {
        guard let index = indexByURL[url], entries.indices.contains(index) else { return nil }
        return entries[index].burst
    }

    /// Resolves target URLs to visible Grid cell cover photos, deduplicating collapsed stack members.
    public func coverPhotos(for urls: [URL], lookup: (URL) -> Photo?) -> [Photo] {
        var result: [Photo] = []
        var seen = Set<URL>()
        for url in urls {
            if let index = indexByURL[url], entries.indices.contains(index) {
                let cover = entries[index].photo
                if seen.insert(cover.url).inserted { result.append(cover) }
            } else if let photo = lookup(url), seen.insert(photo.url).inserted {
                result.append(photo)
            }
        }
        return result
    }

    public static func build(
        revision: Int,
        shown: [Photo],
        canCollapseBursts: Bool,
        burstMembers: [URL: BurstMember],
        burstExpansion: BurstExpansionState,
        livePhotoPairs: [URL: LivePhotoPair],
        livePhotoExpansion: LivePhotoExpansionState,
        allowExpandedVideo: Bool,
        trustPhotoLivePhotoFlag: Bool = false
    ) -> GridProjectionSnapshot {
        let base = canCollapseBursts
            ? BurstGrouping.gridEntries(from: shown, members: burstMembers, expansion: burstExpansion)
            : shown.map { BurstGridEntry(photo: $0, burst: nil) }
        let entries = LivePhotoGridProjection.expand(
            entries: base,
            pairs: livePhotoPairs,
            expansion: livePhotoExpansion,
            allowExpandedVideo: allowExpandedVideo,
            trustPhotoLivePhotoFlag: trustPhotoLivePhotoFlag
        )

        var indexByURL: [URL: Int] = [:]
        indexByURL.reserveCapacity(entries.count)
        var visibleLivePhotoStillURLs = Set<URL>()
        var visibleBurstIDs = Set<Int>()

        for (index, entry) in entries.enumerated() {
            if indexByURL[entry.photo.url] == nil {
                indexByURL[entry.photo.url] = index
            }
            if let burst = entry.burst {
                if canCollapseBursts {
                    visibleBurstIDs.insert(burst.burstID)
                }
                if case .collapsed(_, _, let memberURLs) = burst {
                    for memberURL in memberURLs where indexByURL[memberURL] == nil {
                        indexByURL[memberURL] = index
                    }
                }
            }
            if entry.burst?.isCollapsed != true, let livePhoto = entry.livePhoto {
                visibleLivePhotoStillURLs.insert(livePhoto.stillURL)
            }
        }

        return GridProjectionSnapshot(
            revision: revision,
            entries: entries,
            indexByURL: indexByURL,
            visibleLivePhotoStillURLs: visibleLivePhotoStillURLs,
            visibleBurstIDs: visibleBurstIDs,
            areAllLivePhotosExpanded: livePhotoExpansion.areAllExpanded(in: visibleLivePhotoStillURLs),
            areAllBurstsCollapsed: burstExpansion.areAllCollapsed(in: visibleBurstIDs)
        )
    }
}
