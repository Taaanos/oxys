import Foundation

/// Formats the window subtitle for single-media and mixed-media timelines (ADR-017).
public enum TimelineSubtitle {
    public struct Counts: Sendable, Equatable {
        public let totalPhotos: Int
        public let totalVideos: Int
        public let shownCount: Int
        public let isNarrowing: Bool
        public let selectedCount: Int
        public let newFileCount: Int

        public var totalCount: Int { totalPhotos + totalVideos }

        public init(
            totalPhotos: Int,
            totalVideos: Int,
            shownCount: Int,
            isNarrowing: Bool,
            selectedCount: Int,
            newFileCount: Int
        ) {
            self.totalPhotos = totalPhotos
            self.totalVideos = totalVideos
            self.shownCount = shownCount
            self.isNarrowing = isNarrowing
            self.selectedCount = selectedCount
            self.newFileCount = newFileCount
        }
    }

    public static func format(_ counts: Counts, reloadKey: String) -> String {
        let base: String
        if counts.isNarrowing && counts.shownCount < counts.totalCount {
            base = "\(counts.shownCount.formatted()) of \(counts.totalCount.formatted()) shown"
        } else if counts.totalPhotos > 0 && counts.totalVideos > 0 {
            base = "\(photoLabel(counts.totalPhotos)), \(videoLabel(counts.totalVideos))"
        } else if counts.totalVideos > 0 {
            base = videoLabel(counts.totalVideos)
        } else {
            base = photoLabel(counts.totalPhotos)
        }

        let head = counts.selectedCount > 0 ? "\(base) · \(counts.selectedCount.formatted()) selected" : base
        let new = counts.newFileCount
        guard new > 0 else { return head }
        let newLabel = new == 1 ? "1 new file" : "\(new.formatted()) new files"
        let action = reloadKey.isEmpty ? "reload from the File menu" : "\(reloadKey) to reload"
        return "\(head) · \(newLabel) (\(action))"
    }

    private static func photoLabel(_ count: Int) -> String {
        count == 1 ? "1 photo" : "\(count.formatted()) photos"
    }

    private static func videoLabel(_ count: Int) -> String {
        count == 1 ? "1 video" : "\(count.formatted()) videos"
    }
}
