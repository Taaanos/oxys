import Foundation

/// Pure guards for photo-only actions on mixed photo/video timelines (ADR-017).
public enum MediaActionPolicy: Sendable {
    /// True when RAW develop, zoom/pan, focus peaking, clipping, or AF overlays apply.
    public static func allowsPhotoInspection(for item: Photo?) -> Bool {
        item?.isVideo == false
    }

    /// True when Compare mode can open from the current Grid selection or active Loupe item.
    public static func canEnterCompare(
        inGrid: Bool,
        current: Photo?,
        selection: Set<URL>,
        visible: [Photo],
        hasAtLeastTwoPhotos: Bool? = nil
    ) -> Bool {
        if let hasAtLeastTwoPhotos {
            guard hasAtLeastTwoPhotos else { return false }
        } else {
            var photoCount = 0
            for item in visible where !item.isVideo {
                photoCount += 1
                if photoCount >= 2 { break }
            }
            guard photoCount >= 2 else { return false }
        }
        if inGrid {
            if !selection.isEmpty {
                let selectedVisible = visible.filter { selection.contains($0.url) }
                guard !selectedVisible.isEmpty, !selectedVisible.contains(where: \.isVideo) else { return false }
                return true
            }
            return current?.isVideo == false
        }
        return current?.isVideo == false
    }

    /// Photo-only URLs eligible for Compare panes, preserving timeline order.
    public static func compareCandidateURLs(in visible: [Photo]) -> [URL] {
        visible.filter { !$0.isVideo }.map(\.url)
    }

    /// Filters export targets to photo items only, preserving order.
    public static func exportablePhotoURLs(from targets: [URL], in photos: [Photo]) -> [URL] {
        let byURL = Dictionary(photos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return targets.filter { url in
            guard let item = byURL[url] else { return false }
            return !item.isVideo
        }
    }

    /// True when at least one selected or active target can be exported as a still photo.
    public static func allowsExport(targets: [URL], in photos: [Photo]) -> Bool {
        !exportablePhotoURLs(from: targets, in: photos).isEmpty
    }

    /// True when at least one target resolves to a non-video photo via `lookup`.
    public static func allowsExport(targets: [URL], lookup: (URL) -> Photo?) -> Bool {
        targets.contains { url in
            guard let item = lookup(url) else { return false }
            return !item.isVideo
        }
    }
}
