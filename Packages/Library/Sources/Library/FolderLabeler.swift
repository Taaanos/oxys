import Foundation

/// Computes short, unique labels for a set of folders by stripping shared prefix and suffix path segments.
public enum FolderLabeler {
    /// Returns a map from each folder URL (and its standardized URL) to its shortest distinguishing label.
    public static func labels(for folders: [URL]) -> [URL: String] {
        guard !folders.isEmpty else { return [:] }

        struct Entry {
            let url: URL
            let standardized: URL
            let path: String
            let segments: [Substring]
        }

        var entries: [Entry] = []
        entries.reserveCapacity(folders.count)
        var uniqueSegments: [[Substring]] = []
        var seenSegments = Set<[Substring]>()

        for url in folders {
            let standardized = url.standardizedFileURL
            let path = standardized.path
            let segs = pathSegments(for: path)
            entries.append(Entry(url: url, standardized: standardized, path: path, segments: segs))
            if seenSegments.insert(segs).inserted {
                uniqueSegments.append(segs)
            }
        }

        let labelBySegments: [[Substring]: String]
        if uniqueSegments.count == 1, let only = uniqueSegments.first {
            labelBySegments = [only: String(only.last ?? "/")]
        } else {
            let minCount = uniqueSegments.map(\.count).min() ?? 0
            var prefixLen = 0
            while prefixLen < minCount {
                let candidate = uniqueSegments[0][prefixLen]
                if uniqueSegments.allSatisfy({ $0[prefixLen] == candidate }) {
                    prefixLen += 1
                } else {
                    break
                }
            }

            var suffixLen = 0
            while suffixLen < minCount - prefixLen {
                let candidate = uniqueSegments[0][uniqueSegments[0].count - 1 - suffixLen]
                if uniqueSegments.allSatisfy({ $0[$0.count - 1 - suffixLen] == candidate }) {
                    suffixLen += 1
                } else {
                    break
                }
            }

            // Preserve at least one distinguishing segment when one folder is an ancestor of another.
            if minCount > 0, prefixLen + suffixLen == minCount {
                if suffixLen > 0 {
                    suffixLen -= 1
                } else if prefixLen > 0 {
                    prefixLen -= 1
                }
            }

            var computed: [[Substring]: String] = [:]
            for segs in uniqueSegments {
                let end = segs.count - suffixLen
                if prefixLen < end {
                    computed[segs] = segs[prefixLen..<end].joined(separator: "/")
                } else {
                    computed[segs] = String(segs.last ?? "/")
                }
            }
            labelBySegments = computed
        }

        var result: [URL: String] = [:]
        result.reserveCapacity(entries.count * 3)
        for entry in entries {
            if let label = labelBySegments[entry.segments] {
                result[entry.url] = label
                if entry.standardized != entry.url {
                    result[entry.standardized] = label
                }
                let alternate = URL(fileURLWithPath: entry.path, isDirectory: !entry.standardized.hasDirectoryPath)
                result[alternate] = label
            }
        }
        return result
    }

    /// Looks up a folder label across raw, standardized, and non-directory URL forms, falling back to `lastPathComponent`.
    public static func label(for folderURL: URL, in labels: [URL: String]) -> String {
        if let hit = labels[folderURL] { return hit }
        let standardized = folderURL.standardizedFileURL
        if let hit = labels[standardized] { return hit }
        let nonDir = URL(fileURLWithPath: standardized.path, isDirectory: false)
        return labels[nonDir] ?? standardized.lastPathComponent
    }

    private static func pathSegments(for path: String) -> [Substring] {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        return components.isEmpty ? ["/"] : components
    }
}
