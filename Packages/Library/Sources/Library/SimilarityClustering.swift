import Diagnostics
import Foundation
import Imaging

/// Prepared still-photo snapshot and initial cull decisions for a similarity session.
public struct SimilarityPreparedInputs: Equatable, Sendable {
    public let items: [SimilarityItem]
    public let initialDecisions: [URL: Decision]
    public let skippedVideoCount: Int

    public init(items: [SimilarityItem], initialDecisions: [URL: Decision], skippedVideoCount: Int) {
        self.items = items
        self.initialDecisions = initialDecisions
        self.skippedVideoCount = skippedVideoCount
    }
}

/// Deterministic, non-chaining anchor-radius clustering over sparse cosine similarity edges (`ADR-020`).
public enum SimilarityClustering: Sendable {
    /// Sub-millisecond tolerance for `Date.timeIntervalSince`, matching `SimilarityMatrix` and `BurstGrouping`.
    private static let timeEpsilon: TimeInterval = 1e-4

    private struct Neighbor: Sendable {
        let index: Int
        let similarity: Float16
    }

    /// Freezes still photos and Live Photo stills into similarity inputs while counting skipped plain videos.
    public static func prepareInputs(from photos: [Photo]) -> SimilarityPreparedInputs {
        var items: [SimilarityItem] = []
        items.reserveCapacity(photos.count)
        var initialDecisions: [URL: Decision] = [:]
        initialDecisions.reserveCapacity(photos.count)
        var skippedVideos = 0

        for photo in photos {
            if photo.isVideo {
                skippedVideos += 1
                continue
            }
            items.append(SimilarityItem(photo: photo))
            initialDecisions[photo.url] = photo.decision
        }

        return SimilarityPreparedInputs(
            items: items,
            initialDecisions: initialDecisions,
            skippedVideoCount: skippedVideos
        )
    }

    /// Convenience wrapper clustering `Photo` values directly.
    public static func cluster(
        photos: [Photo],
        edges: [SimilarityEdge],
        threshold: SimilarityThreshold = .balanced,
        matchMode: SimilarityMatchMode = .anywhere
    ) -> [SimilarityGroup] {
        cluster(
            items: photos.map(SimilarityItem.init(photo:)),
            edges: edges,
            threshold: threshold,
            matchMode: matchMode
        )
    }

    /// Clusters `items` using greedy capture-time anchor-radius grouping so every member matches `anchorURL` directly.
    public static func cluster(
        items: [SimilarityItem],
        edges: [SimilarityEdge],
        threshold: SimilarityThreshold = .balanced,
        matchMode: SimilarityMatchMode = .anywhere
    ) -> [SimilarityGroup] {
        Perf.measure(.similarityCluster) {
            let count = items.count
            guard count >= 2, !edges.isEmpty else { return [] }

            let windowSeconds: TimeInterval?
            switch matchMode {
            case .anywhere:
                windowSeconds = nil
            case .nearby(let window):
                guard window.isFinite, window >= 0 else { return [] }
                windowSeconds = window
            }

            let minHalf = threshold.halfValue
            var adjacency = [[Neighbor]](repeating: [], count: count)

            for edge in edges {
                let a = Int(edge.a)
                let b = Int(edge.b)
                guard a != b, a >= 0, a < count, b >= 0, b < count else { continue }
                guard edge.similarity.isFinite, edge.similarity >= minHalf else { continue }

                if let windowSeconds {
                    guard let ta = items[a].captureTime,
                          let tb = items[b].captureTime,
                          abs(ta.timeIntervalSince(tb)) <= windowSeconds + timeEpsilon
                    else { continue }
                }

                adjacency[a].append(Neighbor(index: b, similarity: edge.similarity))
                adjacency[b].append(Neighbor(index: a, similarity: edge.similarity))
            }

            let sortedIndices = Array(0..<count).sorted { lhs, rhs in
                if SimilarityItem.isOrderedBefore(items[lhs], items[rhs]) { return true }
                if SimilarityItem.isOrderedBefore(items[rhs], items[lhs]) { return false }
                return lhs < rhs
            }

            var rank = [Int](repeating: 0, count: count)
            for (position, itemIndex) in sortedIndices.enumerated() {
                rank[itemIndex] = position
            }

            // Deduplicate repeated edges to the same neighbor (keeping max similarity) and sort by deterministic rank.
            for idx in 0..<count {
                guard adjacency[idx].count > 1 else { continue }
                let sorted = adjacency[idx].sorted { lhs, rhs in
                    let rankL = rank[lhs.index]
                    let rankR = rank[rhs.index]
                    if rankL != rankR { return rankL < rankR }
                    return lhs.similarity > rhs.similarity
                }
                var deduped: [Neighbor] = []
                deduped.reserveCapacity(sorted.count)
                for neighbor in sorted {
                    if let last = deduped.last, last.index == neighbor.index {
                        continue
                    }
                    deduped.append(neighbor)
                }
                adjacency[idx] = deduped
            }

            var assigned = [Bool](repeating: false, count: count)
            var groups: [SimilarityGroup] = []

            for anchorIdx in sortedIndices {
                if assigned[anchorIdx] { continue }

                var members: [Neighbor] = []
                for neighbor in adjacency[anchorIdx] where !assigned[neighbor.index] {
                    members.append(neighbor)
                }
                guard !members.isEmpty else { continue }

                assigned[anchorIdx] = true
                var memberURLs: [URL] = []
                memberURLs.reserveCapacity(members.count + 1)
                memberURLs.append(items[anchorIdx].url)

                var minSim = Float.infinity
                for neighbor in members {
                    assigned[neighbor.index] = true
                    memberURLs.append(items[neighbor.index].url)
                    let sim = Float(neighbor.similarity)
                    if sim < minSim { minSim = sim }
                }

                groups.append(SimilarityGroup(
                    id: groups.count,
                    anchorURL: items[anchorIdx].url,
                    memberURLs: memberURLs,
                    minSimilarity: minSim
                ))
            }

            return groups
        }
    }
}
