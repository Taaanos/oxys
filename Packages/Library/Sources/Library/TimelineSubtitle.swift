import Foundation

/// Formats the window subtitle for single-media and mixed-media timelines (ADR-017, ADR-020).
public enum TimelineSubtitle {
    public enum FilterScope: Sendable, Equatable {
        case all
        case filtered
    }

    public enum SimilarityMode: Sendable, Equatable {
        case inactive
        case indexing
        case ready
        case failed

        public init(_ state: SimilaritySessionState) {
            switch state {
            case .inactive: self = .inactive
            case .indexing: self = .indexing
            case .ready: self = .ready
            case .failed: self = .failed
            }
        }
    }

    public struct Counts: Sendable, Equatable {
        public let totalPhotos: Int
        public let totalVideos: Int
        public let shownCount: Int
        public let filter: FilterScope
        public let similarity: SimilarityMode
        public let selectedCount: Int
        public let newFileCount: Int

        public var totalCount: Int { totalPhotos + totalVideos }

        public init(
            totalPhotos: Int,
            totalVideos: Int,
            shownCount: Int,
            filter: FilterScope,
            similarity: SimilarityMode = .inactive,
            selectedCount: Int,
            newFileCount: Int
        ) {
            self.totalPhotos = totalPhotos
            self.totalVideos = totalVideos
            self.shownCount = shownCount
            self.filter = filter
            self.similarity = similarity
            self.selectedCount = selectedCount
            self.newFileCount = newFileCount
        }

        @MainActor
        public init?(
            folder: FolderModel,
            similarityState: SimilaritySessionState,
            selectedCount: Int
        ) {
            guard case .photos = folder.content else { return nil }
            let totalVideos = folder.videoCount
            let totalPhotos = folder.photos.count - totalVideos
            let similarity: SimilarityMode
            switch similarityState {
            case .inactive:
                similarity = folder.isSimilarityActive ? .ready : .inactive
            case .indexing:
                similarity = .indexing
            case .ready:
                similarity = .ready
            case .failed:
                similarity = .failed
            }
            let filter: FilterScope = folder.filter.isNarrowing ? .filtered : .all
            let shownCount = (filter == .filtered || similarity == .ready) ? folder.visible.count : folder.photos.count
            self.init(
                totalPhotos: totalPhotos,
                totalVideos: totalVideos,
                shownCount: shownCount,
                filter: filter,
                similarity: similarity,
                selectedCount: selectedCount,
                newFileCount: folder.newFileCount
            )
        }
    }

    public static func format(_ counts: Counts, reloadKey: String) -> String {
        let showsSubsetCount: Bool
        switch counts.similarity {
        case .ready:
            showsSubsetCount = counts.totalCount > 0
        case .inactive, .indexing, .failed:
            showsSubsetCount = counts.filter == .filtered && counts.shownCount < counts.totalCount
        }

        let base: String
        if showsSubsetCount {
            base = "\(counts.shownCount.formatted()) of \(counts.totalCount.formatted()) shown"
        } else if counts.totalPhotos > 0 && counts.totalVideos > 0 {
            base = "\(photoLabel(counts.totalPhotos)), \(videoLabel(counts.totalVideos))"
        } else if counts.totalVideos > 0 {
            base = videoLabel(counts.totalVideos)
        } else {
            base = photoLabel(counts.totalPhotos)
        }

        var parts = [base]
        if counts.selectedCount > 0 {
            parts.append("\(counts.selectedCount.formatted()) selected")
        }
        switch counts.similarity {
        case .inactive, .ready:
            break
        case .indexing:
            parts.append("Indexing similar…")
        case .failed:
            parts.append("Similar photos failed")
        }
        let new = counts.newFileCount
        if new > 0 {
            let newLabel = new == 1 ? "1 new file" : "\(new.formatted()) new files"
            let action = reloadKey.isEmpty ? "reload from the File menu" : "\(reloadKey) to reload"
            parts.append("\(newLabel) (\(action))")
        }
        return parts.joined(separator: " · ")
    }

    private static func photoLabel(_ count: Int) -> String {
        count == 1 ? "1 photo" : "\(count.formatted()) photos"
    }

    private static func videoLabel(_ count: Int) -> String {
        count == 1 ? "1 video" : "\(count.formatted()) videos"
    }
}
