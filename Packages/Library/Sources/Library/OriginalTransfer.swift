import Foundation
import Sidecar

/// Resolves selected or active photo URLs into every on-disk file that belongs to them (original, RAW+JPEG companion,
/// and existing `.xmp` sidecars) for copy-only drag-and-drop and clipboard copy.
public enum OriginalTransfer {
    public static func urls(
        for targets: [URL],
        photos: [Photo],
        sidecarIndex: SidecarIndex?,
        sidecarNaming: SidecarNaming
    ) -> [URL] {
        guard !targets.isEmpty else { return [] }
        let byURL = Dictionary(photos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let byCanonicalPath = Dictionary(photos.map { (canonicalKey($0.url), $0) }, uniquingKeysWith: { first, _ in first })
        var result: [URL] = []
        var seen: Set<String> = []

        func appendUnique(_ url: URL) {
            if seen.insert(canonicalKey(url)).inserted {
                result.append(url)
            }
        }

        func appendSidecars(for fileURL: URL) {
            guard let sidecarIndex,
                  let found = sidecarIndex.files(for: fileURL, preferring: sidecarNaming) else { return }
            appendUnique(found.primary)
            if let alsoPresent = found.alsoPresent {
                appendUnique(alsoPresent)
            }
        }

        for target in targets {
            if let photo = byURL[target] ?? byCanonicalPath[canonicalKey(target)] {
                appendUnique(photo.url)
                if let companion = photo.companion {
                    appendUnique(companion.url)
                }
                if let livePhotoVideo = photo.livePhotoVideo {
                    appendUnique(livePhotoVideo.url)
                }
                appendSidecars(for: photo.url)
                if let companion = photo.companion {
                    appendSidecars(for: companion.url)
                }
            } else {
                appendUnique(target)
            }
        }
        return result
    }

    private static func canonicalKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }
}
