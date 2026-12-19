import Foundation
import Testing
@testable import Imaging

private struct SimilarityRNG {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unitFloat() -> Float {
        Float(Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0))
    }

    mutating func gaussian() -> Float {
        let u1 = max(unitFloat(), 1e-7)
        let u2 = unitFloat()
        return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func shuffle<T>(_ items: inout [T]) {
        guard items.count > 1 else { return }
        for i in stride(from: items.count - 1, through: 1, by: -1) {
            let j = Int(next() % UInt64(i + 1))
            items.swapAt(i, j)
        }
    }
}

private func hexSeed(_ seed: UInt64) -> String { "0x" + String(seed, radix: 16, uppercase: true) }

private func makeVector(dimension: Int = 64, rng: inout SimilarityRNG) -> FeatureVector {
    var raw = [Float](repeating: 0, count: dimension)
    for d in 0..<dimension { raw[d] = rng.gaussian() }
    // Ensure non-zero vector deterministically.
    if raw.allSatisfy({ $0 == 0 }) { raw[0] = 1.0 }
    return FeatureVector(normalizing: raw) ?? FeatureVector(normalizing: [1.0] + Array(repeating: 0.0, count: max(0, dimension - 1)))!
}

private func makeSyntheticVectorSet(count: Int, dimension: Int, seed: UInt64) -> [FeatureVector] {
    var rng = SimilarityRNG(seed: seed)
    let clusterCount = max(1, count / 10)
    let clusterSize = 4
    var bases: [[Float]] = []
    bases.reserveCapacity(clusterCount)
    for _ in 0..<clusterCount {
        var base = [Float](repeating: 0, count: dimension)
        for d in 0..<dimension { base[d] = rng.gaussian() }
        if base.allSatisfy({ $0 == 0 }) { base[0] = 1.0 }
        let norm = sqrt(base.reduce(0) { $0 + $1 * $1 })
        bases.append(base.map { $0 / norm })
    }

    var vectors: [FeatureVector] = []
    vectors.reserveCapacity(count)
    let clusteredTotal = min(count, clusterCount * clusterSize)
    for i in 0..<count {
        var raw = [Float](repeating: 0, count: dimension)
        if i < clusteredTotal {
            let base = bases[i / clusterSize]
            let noiseScale: Float = (i % clusterSize == 0) ? 0.0 : (0.15 + 0.55 * rng.unitFloat())
            let invSqrtDim = noiseScale / sqrt(Float(dimension))
            for d in 0..<dimension {
                raw[d] = base[d] + invSqrtDim * rng.gaussian()
            }
        } else {
            for d in 0..<dimension {
                raw[d] = rng.gaussian()
            }
        }
        if let vec = FeatureVector(normalizing: raw) {
            vectors.append(vec)
        }
    }
    return vectors
}

private func naiveCandidateEdges(
    vectors: [FeatureVector],
    minSimilarity: Float,
    captureTimes: [Date?]? = nil,
    maxTimeDelta: TimeInterval? = nil
) -> [SimilarityEdge] {
    let timeEpsilon: TimeInterval = 1e-4
    var edges: [SimilarityEdge] = []
    for i in 0..<vectors.count {
        for j in (i + 1)..<vectors.count {
            let sim = vectors[i].cosineSimilarity(to: vectors[j])
            guard sim >= minSimilarity else { continue }
            if let maxTimeDelta, let captureTimes {
                guard let ta = captureTimes[i], let tb = captureTimes[j],
                      abs(ta.timeIntervalSince(tb)) <= maxTimeDelta + timeEpsilon
                else { continue }
            }
            edges.append(SimilarityEdge(a: UInt32(i), b: UInt32(j), similarity: Float16(sim)))
        }
    }
    return edges
}

// MARK: - FeatureVector Unit Tests

@Suite struct FeatureVectorTests {
    @Test func normalizesAndRoundTripsRawFloat16Data() throws {
        let vec = try #require(FeatureVector(normalizing: [3.0, 4.0, 0.0, 0.0]))
        let same = vec.cosineSimilarity(to: vec)
        #expect(abs(same - 1.0) < 0.002)

        let ortho = try #require(FeatureVector(normalizing: [0.0, 0.0, 1.0, 0.0]))
        #expect(abs(vec.cosineSimilarity(to: ortho)) < 0.001)

        let encoded = vec.rawFloat16Data()
        #expect(encoded.count == vec.dimension * MemoryLayout<Float16>.size)
        let decoded = try #require(FeatureVector(rawFloat16Data: encoded))
        #expect(decoded == vec)
    }

    @Test func rejectsEmptyZeroAndNonFiniteInputs() {
        #expect(FeatureVector(normalizing: []) == nil)
        #expect(FeatureVector(normalizing: [0.0, 0.0, 0.0]) == nil)
        #expect(FeatureVector(normalizing: [1.0, .nan, 0.0]) == nil)
        #expect(FeatureVector(normalizing: [1.0, .infinity, 0.0]) == nil)
        #expect(FeatureVector(rawFloat16Data: Data()) == nil)
        #expect(FeatureVector(rawFloat16Data: Data([0x01, 0x02, 0x03])) == nil)
        #expect(FeatureVector(rawFloat16Data: Data([0x00, 0x00, 0x00, 0x00])) == nil)
    }
}

// MARK: - FeaturePrintCache Unit Tests

@Suite struct FeaturePrintCacheTests {
    private func makeTempDir(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-fp-cache-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeKey(_ name: String, size: Int = 1024, modifiedOffset: TimeInterval = 0, revision: Int = 2) -> FeaturePrintKey {
        FeaturePrintKey(
            path: "/photos/\(name).ARW",
            fileSize: size,
            modified: Date(timeIntervalSince1970: 1_800_000_000 + modifiedOffset),
            visionRevision: revision
        )
    }

    @Test func bulkLookupSeparatesHitsAndMissesAcrossReopen() throws {
        let dir = makeTempDir("lookup")
        defer { try? FileManager.default.removeItem(at: dir) }

        var rng = SimilarityRNG(seed: 0xB59_001)
        let k1 = makeKey("IMG_001")
        let k2 = makeKey("IMG_002")
        let k3 = makeKey("IMG_003")
        let v1 = makeVector(dimension: 64, rng: &rng)
        let v2 = makeVector(dimension: 64, rng: &rng)

        let cache = FeaturePrintCache(directory: dir)
        cache.store([(k1, v1), (k2, v2)])

        let warm = cache.lookup(keys: [k1, k3, k2, k3])
        #expect(warm.hits == [k1: v1, k2: v2])
        #expect(warm.misses == [k3])

        // Reopen a brand new instance from disk to verify packfile persistence.
        let reopened = FeaturePrintCache(directory: dir)
        let cold = reopened.lookup(keys: [k3, k2, k1])
        #expect(cold.hits == [k1: v1, k2: v2])
        #expect(cold.misses == [k3])
        #expect(reopened.entryCount == 2)
    }

    @Test func invalidatesOnRevisionSizeAndModificationChanges() throws {
        let dir = makeTempDir("invalidate")
        defer { try? FileManager.default.removeItem(at: dir) }

        var rng = SimilarityRNG(seed: 0xB59_002)
        let base = makeKey("IMG_100", size: 5000, modifiedOffset: 0, revision: 1)
        let diffSize = makeKey("IMG_100", size: 5001, modifiedOffset: 0, revision: 1)
        let diffDate = makeKey("IMG_100", size: 5000, modifiedOffset: 1, revision: 1)
        let diffRev = makeKey("IMG_100", size: 5000, modifiedOffset: 0, revision: 2)
        let v1 = makeVector(dimension: 32, rng: &rng)
        let v2 = makeVector(dimension: 32, rng: &rng)

        let cache = FeaturePrintCache(directory: dir)
        cache.store(v1, for: base)

        let check = cache.lookup(keys: [base, diffSize, diffDate, diffRev])
        #expect(check.hits == [base: v1])
        #expect(Set(check.misses) == [diffSize, diffDate, diffRev])

        // Storing a newer Vision revision purges old-revision entries from the packfile.
        cache.store(v2, for: diffRev)
        let afterRevBump = cache.lookup(keys: [base, diffRev])
        #expect(afterRevBump.hits == [diffRev: v2])
        #expect(afterRevBump.misses == [base])
        #expect(cache.entryCount == 1)
    }

    @Test func lruCompactionEvictsLeastRecentlyUsedEntry() throws {
        let dir = makeTempDir("lru")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Header(32) + Footer(48) = 80; each dim=32 entry = 64 payload + 56 index = 120 B.
        // Cap fits exactly 3 entries: 80 + 3 * 120 = 440 B.
        let cap = 80 + 3 * (32 * 2 + 56)
        let cache = FeaturePrintCache(directory: dir, byteCap: cap)

        var rng = SimilarityRNG(seed: 0xB59_003)
        let kA = makeKey("A")
        let kB = makeKey("B")
        let kC = makeKey("C")
        let kD = makeKey("D")
        let vA = makeVector(dimension: 32, rng: &rng)
        let vB = makeVector(dimension: 32, rng: &rng)
        let vC = makeVector(dimension: 32, rng: &rng)
        let vD = makeVector(dimension: 32, rng: &rng)

        cache.store([(kA, vA), (kB, vB), (kC, vC)])
        #expect(cache.entryCount == 3)

        // Touch A so B becomes the least recently used entry.
        let touch = cache.lookup(keys: [kA])
        #expect(touch.hits == [kA: vA])

        cache.store(vD, for: kD)
        #expect(cache.totalBytes <= cap)

        let reopened = FeaturePrintCache(directory: dir, byteCap: cap)
        let res = reopened.lookup(keys: [kA, kB, kC, kD])
        #expect(res.hits == [kA: vA, kC: vC, kD: vD])
        #expect(res.misses == [kB])
    }

    @Test func recoversFromCorruptPackfileAndClearsBytes() throws {
        let dir = makeTempDir("corrupt")
        defer { try? FileManager.default.removeItem(at: dir) }

        var rng = SimilarityRNG(seed: 0xB59_004)
        let k = makeKey("CORRUPT")
        let v = makeVector(dimension: 32, rng: &rng)

        let cache = FeaturePrintCache(directory: dir)
        cache.store(v, for: k)
        #expect(cache.totalBytes > 0)

        // Corrupt the footer magic and verify safe miss fallback.
        try Data("bad-packfile-bytes".utf8).write(to: cache.packfileURL)
        let corruptRead = FeaturePrintCache(directory: dir).lookup(keys: [k])
        #expect(corruptRead.hits.isEmpty)
        #expect(corruptRead.misses == [k])

        // Storing recovers cleanly and clear() frees bytes.
        cache.store(v, for: k)
        #expect(cache.lookup(keys: [k]).hits == [k: v])
        let freed = cache.clear()
        #expect(freed > 0)
        #expect(cache.totalBytes == 0)
        #expect(cache.entryCount == 0)
    }
}

// MARK: - SimilarityMatrix Unit Tests

@Suite struct SimilarityMatrixTests {
    @Test func tiledMatchesNaiveAndDrainsDenseVectors() throws {
        let vectors = makeSyntheticVectorSet(count: 80, dimension: 128, seed: 0xB59_100)
        let naive = naiveCandidateEdges(vectors: vectors, minSimilarity: 0.70)

        for tileSize in [16, 64, 1024] {
            let tiled = SimilarityMatrix.candidateEdges(vectors: vectors, minSimilarity: 0.70, tileSize: tileSize)
            #expect(tiled == naive, "Mismatch for tileSize=\(tileSize)")
        }

        var drainable = vectors
        let drainedEdges = SimilarityMatrix.candidateEdges(draining: &drainable, minSimilarity: 0.70, tileSize: 32)
        #expect(drainable.isEmpty)
        #expect(drainedEdges == naive)
    }

    @Test func captureTimeWindowFiltersPairsAndSkipsNilTimes() throws {
        let base = try #require(FeatureVector(normalizing: [1.0, 0.0, 0.0, 0.0]))
        let vectors = [base, base, base, base]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let times: [Date?] = [
            t0,
            t0.addingTimeInterval(10),
            t0.addingTimeInterval(100),
            nil,
        ]

        let edges = SimilarityMatrix.candidateEdges(
            vectors: vectors,
            minSimilarity: 0.90,
            tileSize: 2,
            captureTimes: times,
            maxTimeDelta: 10
        )
        #expect(edges.map { SIMD2($0.a, $0.b) } == [SIMD2(0, 1)])
    }
}

// MARK: - SimilarityMatrix Seeded Property Tests

@Suite struct SimilarityMatrixPropertyTests {
    @Test(arguments: [UInt64(0xB59_A01), 0xB59_A02, 0xB59_A03, 0xB59_A04])
    func symmetryTileInvarianceAndTimeFiltering(seed: UInt64) {
        var rng = SimilarityRNG(seed: seed)
        let count = rng.int(in: 24...64)
        let dimension = [32, 64, 96][rng.int(in: 0...2)]
        let threshold: Float = 0.70
        let vectors = makeSyntheticVectorSet(count: count, dimension: dimension, seed: seed)

        // 1. Tile-size invariance and equivalence with naive pairwise cosine similarity.
        let naive = naiveCandidateEdges(vectors: vectors, minSimilarity: threshold)
        for tileSize in [7, 19, 64, 1024] {
            let tiled = SimilarityMatrix.candidateEdges(vectors: vectors, minSimilarity: threshold, tileSize: tileSize)
            #expect(tiled.count == naive.count,
                    "seed=\(hexSeed(seed)) tile=\(tileSize): edge count mismatch tiled=\(tiled.count) naive=\(naive.count)")
            for (lhs, rhs) in zip(tiled, naive) {
                #expect(lhs.a == rhs.a && lhs.b == rhs.b,
                        "seed=\(hexSeed(seed)) tile=\(tileSize): pair mismatch (\(lhs.a),\(lhs.b)) vs (\(rhs.a),\(rhs.b))")
                let diff = abs(Float(lhs.similarity) - Float(rhs.similarity))
                #expect(diff <= 2e-3,
                        "seed=\(hexSeed(seed)) tile=\(tileSize): sim diff \(diff) exceeded tolerance")
            }
        }

        // 2. Cosine symmetry under random input permutation.
        var permutation = Array(0..<count)
        rng.shuffle(&permutation)
        let shuffledVectors = permutation.map { vectors[$0] }
        let shuffledEdges = SimilarityMatrix.candidateEdges(vectors: shuffledVectors, minSimilarity: threshold, tileSize: 13)

        struct PairKey: Hashable { let lo: Int; let hi: Int }
        let canonicalOriginal = Dictionary(uniqueKeysWithValues: naive.map {
            (PairKey(lo: Int($0.a), hi: Int($0.b)), Float($0.similarity))
        })
        let canonicalShuffled = Dictionary(uniqueKeysWithValues: shuffledEdges.map { edge -> (PairKey, Float) in
            let origA = permutation[Int(edge.a)]
            let origB = permutation[Int(edge.b)]
            return (PairKey(lo: min(origA, origB), hi: max(origA, origB)), Float(edge.similarity))
        })

        #expect(Set(canonicalOriginal.keys) == Set(canonicalShuffled.keys),
                "seed=\(hexSeed(seed)): permutation changed undirected edge set")
        for (pair, sim) in canonicalOriginal {
            if let shuffledSim = canonicalShuffled[pair] {
                #expect(abs(sim - shuffledSim) <= 2e-3,
                        "seed=\(hexSeed(seed)): symmetry diff for (\(pair.lo),\(pair.hi))")
            }
        }

        // 3. Time-window filtering equivalence with naive reference (~20% nil capture times).
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let captureTimes: [Date?] = (0..<count).map { _ in
            if rng.int(in: 0...4) == 0 { return nil }
            return baseDate.addingTimeInterval(Double(rng.int(in: 0...120)))
        }
        let maxDelta = TimeInterval(rng.int(in: 5...45))
        let naiveTimed = naiveCandidateEdges(
            vectors: vectors,
            minSimilarity: threshold,
            captureTimes: captureTimes,
            maxTimeDelta: maxDelta
        )
        let tiledTimed = SimilarityMatrix.candidateEdges(
            vectors: vectors,
            minSimilarity: threshold,
            tileSize: 11,
            captureTimes: captureTimes,
            maxTimeDelta: maxDelta
        )
        #expect(tiledTimed.map { SIMD2($0.a, $0.b) } == naiveTimed.map { SIMD2($0.a, $0.b) },
                "seed=\(hexSeed(seed)): time-filtered edges mismatch")
    }
}
