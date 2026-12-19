import Accelerate
import Diagnostics
import Foundation
import os

/// One sparse undirected similarity edge with `a < b` (B-59, ADR-020).
public struct SimilarityEdge: Hashable, Sendable {
    public let a: UInt32
    public let b: UInt32
    public let similarity: Float16

    public init(a: UInt32, b: UInt32, similarity: Float16) {
        self.a = a
        self.b = b
        self.similarity = similarity
    }
}

/// Tiled Accelerate cosine similarity matcher over L2-normalized `FeatureVector` arrays (B-59, ADR-020).
public enum SimilarityMatrix: Sendable {
    public static let defaultTileSize = 1_024
    public static let defaultMinSimilarity: Float = 0.70

    /// Sub-millisecond tolerance for `Date.timeIntervalSinceReferenceDate` comparisons, matching `BurstGrouping`.
    private static let timeEpsilon: TimeInterval = 1e-4

    private struct TimeBounds: Sendable {
        let minTime: Double
        let maxTime: Double
    }

    /// Computes upper-triangular sparse similarity edges using tiled `cblas_sgemm`.
    /// When `maxTimeDelta` is set, only pairs where both capture times exist and are within `maxTimeDelta` are kept.
    public static func candidateEdges(
        vectors: [FeatureVector],
        minSimilarity: Float = defaultMinSimilarity,
        tileSize: Int = defaultTileSize,
        captureTimes: [Date?]? = nil,
        maxTimeDelta: TimeInterval? = nil
    ) -> [SimilarityEdge] {
        Perf.measure(.similarityMatrix) {
            let count = vectors.count
            guard count >= 2 else { return [] }

            let dimension = vectors[0].dimension
            guard dimension > 0, vectors.allSatisfy({ $0.dimension == dimension }) else {
                OxysLog.similarity.warning("SimilarityMatrix skipped: mismatched feature vector dimensions.")
                return []
            }

            let timeSeconds: [Double?]?
            if let maxTimeDelta {
                guard maxTimeDelta.isFinite, maxTimeDelta >= 0,
                      let captureTimes, captureTimes.count == count
                else {
                    OxysLog.similarity.warning("SimilarityMatrix skipped: invalid capture-time window parameters.")
                    return []
                }
                timeSeconds = captureTimes.map { $0?.timeIntervalSinceReferenceDate }
            } else {
                timeSeconds = nil
            }

            let effectiveTile = min(max(1, tileSize), count)
            let tileBounds = timeSeconds.map { computeTileBounds(timeSeconds: $0, tileSize: effectiveTile) }

            var edges: [SimilarityEdge] = []
            var tileA = [Float](repeating: 0, count: effectiveTile * dimension)
            var tileB = [Float](repeating: 0, count: effectiveTile * dimension)
            var tileOut = [Float](repeating: 0, count: effectiveTile * effectiveTile)

            var rowStart = 0
            var rowTileIndex = 0
            while rowStart < count {
                let m = min(effectiveTile, count - rowStart)

                if maxTimeDelta != nil, let tileBounds, tileBounds[rowTileIndex] == nil {
                    rowStart += effectiveTile
                    rowTileIndex += 1
                    continue
                }

                // Pack tileA row-by-row as Float32.
                for r in 0..<m {
                    let src = vectors[rowStart + r].values
                    let dstOffset = r * dimension
                    for d in 0..<dimension {
                        tileA[dstOffset + d] = Float(src[d])
                    }
                }

                var colStart = rowStart
                var colTileIndex = rowTileIndex
                while colStart < count {
                    let n = min(effectiveTile, count - colStart)

                    if let maxTimeDelta, let tileBounds {
                        guard let boundsA = tileBounds[rowTileIndex],
                              let boundsB = tileBounds[colTileIndex]
                        else {
                            colStart += effectiveTile
                            colTileIndex += 1
                            continue
                        }
                        if boundsA.maxTime + maxTimeDelta + timeEpsilon < boundsB.minTime
                            || boundsB.maxTime + maxTimeDelta + timeEpsilon < boundsA.minTime {
                            colStart += effectiveTile
                            colTileIndex += 1
                            continue
                        }
                    }

                    if colStart == rowStart {
                        cblas_sgemm(
                            CblasRowMajor,
                            CblasNoTrans,
                            CblasTrans,
                            Int32(m),
                            Int32(n),
                            Int32(dimension),
                            1.0,
                            tileA,
                            Int32(dimension),
                            tileA,
                            Int32(dimension),
                            0.0,
                            &tileOut,
                            Int32(n)
                        )
                    } else {
                        for c in 0..<n {
                            let src = vectors[colStart + c].values
                            let dstOffset = c * dimension
                            for d in 0..<dimension {
                                tileB[dstOffset + d] = Float(src[d])
                            }
                        }
                        cblas_sgemm(
                            CblasRowMajor,
                            CblasNoTrans,
                            CblasTrans,
                            Int32(m),
                            Int32(n),
                            Int32(dimension),
                            1.0,
                            tileA,
                            Int32(dimension),
                            tileB,
                            Int32(dimension),
                            0.0,
                            &tileOut,
                            Int32(n)
                        )
                    }

                    for r in 0..<m {
                        let globalI = rowStart + r
                        let startC = (colStart == rowStart) ? (r + 1) : 0
                        let rowOffset = r * n
                        let ta = timeSeconds?[globalI]
                        if maxTimeDelta != nil && ta == nil { continue }

                        for c in startC..<n {
                            let sim = tileOut[rowOffset + c]
                            guard sim >= minSimilarity else { continue }
                            let globalJ = colStart + c
                            if let maxTimeDelta, let ta {
                                guard let tb = timeSeconds?[globalJ],
                                      abs(ta - tb) <= maxTimeDelta + timeEpsilon
                                else { continue }
                            }
                            edges.append(SimilarityEdge(a: UInt32(globalI), b: UInt32(globalJ), similarity: Float16(sim)))
                        }
                    }

                    colStart += effectiveTile
                    colTileIndex += 1
                }

                rowStart += effectiveTile
                rowTileIndex += 1
            }

            edges.sort { lhs, rhs in
                if lhs.a != rhs.a { return lhs.a < rhs.a }
                return lhs.b < rhs.b
            }
            return edges
        }
    }

    /// Computes sparse candidate edges and drops `vectors` immediately after extraction (ADR-020).
    public static func candidateEdges(
        draining vectors: inout [FeatureVector],
        minSimilarity: Float = defaultMinSimilarity,
        tileSize: Int = defaultTileSize,
        captureTimes: [Date?]? = nil,
        maxTimeDelta: TimeInterval? = nil
    ) -> [SimilarityEdge] {
        defer { vectors.removeAll(keepingCapacity: false) }
        return candidateEdges(
            vectors: vectors,
            minSimilarity: minSimilarity,
            tileSize: tileSize,
            captureTimes: captureTimes,
            maxTimeDelta: maxTimeDelta
        )
    }

    private static func computeTileBounds(timeSeconds: [Double?], tileSize: Int) -> [TimeBounds?] {
        var bounds: [TimeBounds?] = []
        var start = 0
        while start < timeSeconds.count {
            let end = min(start + tileSize, timeSeconds.count)
            var minT: Double?
            var maxT: Double?
            for i in start..<end {
                guard let t = timeSeconds[i] else { continue }
                minT = minT.map { min($0, t) } ?? t
                maxT = maxT.map { max($0, t) } ?? t
            }
            if let minT, let maxT {
                bounds.append(TimeBounds(minTime: minT, maxTime: maxT))
            } else {
                bounds.append(nil)
            }
            start = end
        }
        return bounds
    }
}
