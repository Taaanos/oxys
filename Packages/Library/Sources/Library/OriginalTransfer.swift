import Foundation
import Sidecar

/// Resolves selected or active photo URLs into every on-disk file that belongs to them (original, RAW+JPEG companion,
/// Live Photo movie, and existing `.xmp` sidecars) for copy-only drag-and-drop and clipboard copy.
public enum OriginalTransfer {
    public struct TransferItem: Sendable, Equatable {
        public let primaryURL: URL
        public let companionURL: URL?
        public let livePhotoVideoURL: URL?

        public init(primaryURL: URL, companionURL: URL? = nil, livePhotoVideoURL: URL? = nil) {
            self.primaryURL = primaryURL
            self.companionURL = companionURL
            self.livePhotoVideoURL = livePhotoVideoURL
        }

        public init(photo: Photo) {
            self.init(
                primaryURL: photo.url,
                companionURL: photo.companion?.url,
                livePhotoVideoURL: photo.livePhotoVideo?.url
            )
        }

        public init(lightTableItem: LightTableItem) {
            self.init(
                primaryURL: lightTableItem.primaryURL,
                companionURL: lightTableItem.companionURL,
                livePhotoVideoURL: lightTableItem.livePhotoVideoURL
            )
        }
    }

    /// Expands `items` to include companions, Live Photo movies, and existing `.xmp` sidecars via `SidecarIndex`.
    public static func urls(
        for items: [TransferItem],
        sidecarIndexForFolder: (URL) -> SidecarIndex?,
        sidecarNaming: SidecarNaming,
        requireOnDisk: Bool = false,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [URL] {
        guard !items.isEmpty else { return [] }
        var result: [URL] = []
        var seen: Set<String> = []
        var cachedIndexes: [URL: SidecarIndex?] = [:]

        func appendUnique(_ url: URL) {
            if requireOnDisk && !fileExists(url) { return }
            if seen.insert(CanonicalURL.lowercaseKey(for: url)).inserted {
                result.append(url)
            }
        }

        func sidecarIndex(for fileURL: URL) -> SidecarIndex? {
            let folderKey = CanonicalURL.resolve(fileURL.deletingLastPathComponent())
            if let cached = cachedIndexes[folderKey] { return cached }
            let resolved = sidecarIndexForFolder(folderKey)
            cachedIndexes[folderKey] = resolved
            return resolved
        }

        func appendSidecars(for fileURL: URL) {
            guard let index = sidecarIndex(for: fileURL),
                  let found = index.files(for: fileURL, preferring: sidecarNaming) else { return }
            appendUnique(found.primary)
            if let alsoPresent = found.alsoPresent {
                appendUnique(alsoPresent)
            }
        }

        for item in items {
            appendUnique(item.primaryURL)
            if let companionURL = item.companionURL {
                appendUnique(companionURL)
            }
            if let livePhotoVideoURL = item.livePhotoVideoURL {
                appendUnique(livePhotoVideoURL)
            }
            appendSidecars(for: item.primaryURL)
            if let companionURL = item.companionURL {
                appendSidecars(for: companionURL)
            }
        }
        return result
    }

    public static func urls(
        for targets: [URL],
        photos: [Photo],
        sidecarIndex: SidecarIndex?,
        sidecarNaming: SidecarNaming
    ) -> [URL] {
        guard !targets.isEmpty else { return [] }
        let byURL = Dictionary(photos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let byCanonicalPath = Dictionary(
            photos.map { (CanonicalURL.lowercaseKey(for: $0.url), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [URL] = []
        var seen: Set<String> = []

        func appendUnique(_ url: URL) {
            if seen.insert(CanonicalURL.lowercaseKey(for: url)).inserted {
                result.append(url)
            }
        }

        for target in targets {
            if let photo = byURL[target] ?? byCanonicalPath[CanonicalURL.lowercaseKey(for: target)] {
                let expanded = urls(
                    for: [TransferItem(photo: photo)],
                    sidecarIndexForFolder: { _ in sidecarIndex },
                    sidecarNaming: sidecarNaming
                )
                for url in expanded {
                    appendUnique(url)
                }
            } else {
                appendUnique(target)
            }
        }
        return result
    }
}
