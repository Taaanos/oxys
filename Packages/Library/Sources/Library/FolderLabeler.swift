import Foundation

/// Computes short, unique labels for a set of folders by stripping shared prefix and suffix path segments.
public enum FolderLabeler {
    /// Returns a map from each folder URL (and its standardized URL) to its shortest distinguishing label.
    public static func labels(for folders: [URL]) -> [URL: String] {
        guard !folders.isEmpty else { return [:] }

        var uniqueSegments: [[String]] = []
        var seenSegments = Set<[String]>()
        var segmentsByStandardized: [URL: [String]] = [:]

        for url in folders {
            let standardized = url.standardizedFileURL
            let segs = pathSegments(for: standardized)
            segmentsByStandardized[standardized] = segs
            if seenSegments.insert(segs).inserted {
                uniqueSegments.append(segs)
            }
        }

        let labelBySegments: [[String]: String]
        if uniqueSegments.count == 1, let only = uniqueSegments.first {
            labelBySegments = [only: only.last ?? "/"]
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

            var computed: [[String]: String] = [:]
            for segs in uniqueSegments {
                let end = segs.count - suffixLen
                let slice = prefixLen < end ? Array(segs[prefixLen..<end]) : [segs.last ?? "/"]
                computed[segs] = slice.joined(separator: "/")
            }
            labelBySegments = computed
        }

        var result: [URL: String] = [:]
        result.reserveCapacity(folders.count * 4)
        for url in folders {
            let standardized = url.standardizedFileURL
            if let segs = segmentsByStandardized[standardized], let label = labelBySegments[segs] {
                result[url] = label
                result[standardized] = label
                result[URL(fileURLWithPath: standardized.path, isDirectory: true)] = label
                result[URL(fileURLWithPath: standardized.path, isDirectory: false)] = label
            }
        }
        return result
    }

    private static func pathSegments(for standardizedURL: URL) -> [String] {
        let components = standardizedURL.pathComponents.filter { $0 != "/" }
        return components.isEmpty ? ["/"] : components
    }
}
