// B-58 spike tool: Vision FeaturePrint throughput, tiled BLAS matrix latency, and threshold calibration.
//   SimilaritySpike info <folder>
//   SimilaritySpike throughput <folder> [--limit N]
//   SimilaritySpike matrix [--dim D]
//   SimilaritySpike calibrate <folder>

import Accelerate
import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO
import Imaging
import Synchronization
import UniformTypeIdentifiers
import Vision

// SAFETY: `CGImage` is immutable once constructed.
struct SendableImage: @unchecked Sendable {
    let image: CGImage
    let orientation: CGImagePropertyOrientation
}

// SAFETY: `VNFeaturePrintObservation` is immutable after Vision completes its request.
struct SendableObservation: @unchecked Sendable {
    let observation: VNFeaturePrintObservation
}

struct PhotoEntry: Sendable {
    let url: URL
    let name: String
    let isRaw: Bool
    let fileSize: Int
    let modified: Date
}

struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextUnitFloat() -> Float {
        Float(Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0))
    }

    mutating func nextGaussian() -> Float {
        let u1 = max(nextUnitFloat(), 1e-7)
        let u2 = nextUnitFloat()
        return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
    }
}

struct SparseEdge: Sendable, Hashable {
    let a: UInt32
    let b: UInt32
    let similarity: Float16
}

struct MatrixBenchmarkResult {
    let count: Int
    let dimension: Int
    let tileSize: Int
    let vectorStorageMB: Double
    let elapsedMs: Double
    let edgeCount: Int
    let footprintBeforeMB: Double
    let footprintPeakMB: Double
    let footprintAfterDropMB: Double
}

@main
struct SimilaritySpike {
    static let rawExtensions: Set<String> = [
        "arw", "cr2", "cr3", "dng", "nef", "raf", "orf", "rw2", "pef", "srw",
    ]
    static let imageExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "heic", "heif", "tif", "tiff", "png", "jxl",
    ])
    static let sparseFloor: Float = 0.70

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            usage()
            exit(2)
        }

        switch command {
        case "info":
            guard args.count >= 2 else {
                usage()
                exit(2)
            }
            runInfo(folder: URL(fileURLWithPath: args[1]))
        case "throughput":
            guard args.count >= 2 else {
                usage()
                exit(2)
            }
            let limit = parseIntFlag("--limit", in: args)
            runThroughput(folder: URL(fileURLWithPath: args[1]), limit: limit)
        case "matrix":
            let dim = parseIntFlag("--dim", in: args) ?? probeVisionDimension() ?? 768
            runMatrix(dimension: dim)
        case "calibrate":
            guard args.count >= 2 else {
                usage()
                exit(2)
            }
            runCalibrate(folder: URL(fileURLWithPath: args[1]))
        default:
            usage()
            exit(2)
        }
    }

    static func usage() {
        let text = """
        usage:
          SimilaritySpike info <folder>
          SimilaritySpike throughput <folder> [--limit N]
          SimilaritySpike matrix [--dim D]
          SimilaritySpike calibrate <folder>
        """
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func parseIntFlag(_ flag: String, in args: [String]) -> Int? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return Int(args[idx + 1])
    }

    // MARK: - Subcommand: info

    static func runInfo(folder: URL) {
        print("=== System ===")
        print("CPU: \(sysctlString("machdep.cpu.brand_string") ?? "unknown")")
        print("Logical CPUs: \(sysctlInt("hw.ncpu") ?? 0)")
        print("P-cores: \(sysctlInt("hw.perflevel0.physicalcpu") ?? 0)")
        print("E-cores: \(sysctlInt("hw.perflevel1.physicalcpu") ?? 0)")
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024 * 1024 * 1024)
        print(String(format: "Memory: %.1f GB", memGB))
        print("OS: \(ProcessInfo.processInfo.operatingSystemVersionString)")

        let revision = VNGenerateImageFeaturePrintRequest.currentRevision
        print("\n=== Vision ===")
        print("VNGenerateImageFeaturePrintRequest.currentRevision: \(revision)")
        print("Supported revisions: \(VNGenerateImageFeaturePrintRequest.supportedRevisions)")

        let photos = listPhotos(in: folder, limit: 1)
        guard let first = photos.first else {
            print("No photos found in \(folder.path)")
            return
        }

        guard let preview = try? PreviewSource.open(first.url, isRaw: first.isRaw).decodeGrid(longEdge: 512) else {
            print("Failed to decode \(first.name)")
            return
        }

        let coldStart = ContinuousClock.now
        let obsResult = extractObservation(image: preview.image, orientation: preview.orientation)
        let coldMs = elapsedMs(since: coldStart)

        switch obsResult {
        case .failure(let error):
            print("Cold Vision extraction failed: \(error)")
        case .success(let wrapped):
            let obs = wrapped.observation
            let elementBytes = elementByteSize(obs.elementType)
            let rawBytes = obs.elementCount * elementBytes
            let f16Bytes = obs.elementCount * MemoryLayout<Float16>.size
            print("Sample file: \(first.name)")
            print("elementCount: \(obs.elementCount)")
            print("elementType: \(elementTypeName(obs.elementType)) (\(elementBytes) bytes/element)")
            print("raw data.count: \(obs.data.count) bytes")
            print("Float32 size: \(rawBytes) bytes (\(String(format: "%.2f", Double(obs.elementCount * 4) / 1024.0)) KiB)")
            print("Float16 size: \(f16Bytes) bytes (\(String(format: "%.2f", Double(f16Bytes) / 1024.0)) KiB)")
            print("Float16 storage for 7,000 vectors: \(String(format: "%.2f", Double(7000 * f16Bytes) / (1024.0 * 1024.0))) MiB")
            print(String(format: "Cold first-request latency: %.2f ms", coldMs))
        }
    }

    // MARK: - Subcommand: throughput

    static func runThroughput(folder: URL, limit: Int?) {
        let photos = listPhotos(in: folder, limit: limit)
        guard !photos.isEmpty else {
            print("No photos found in \(folder.path)")
            return
        }

        print("=== Throughput Benchmark ===")
        print("Folder: \(folder.path)")
        print("Photo count: \(photos.count)")
        print("Vision revision: \(VNGenerateImageFeaturePrintRequest.currentRevision)")

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-similarity-spike-\(UUID().uuidString)", isDirectory: true)
        let cache = DiskThumbnailCache(directory: tempRoot, byteCap: 2 << 30)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        var decoded512: [SendableImage] = []
        decoded512.reserveCapacity(photos.count)
        var decode512Ms: [Double] = []
        var decode320Ms: [Double] = []
        var validPhotos: [PhotoEntry] = []

        // Decode 512 px once to pre-populate the temporary DiskThumbnailCache and in-memory buffer.
        for photo in photos {
            autoreleasepool {
                let t0 = ContinuousClock.now
                guard let source = try? PreviewSource.open(photo.url, isRaw: photo.isRaw),
                      let decoded = try? source.decodeGrid(longEdge: 512)
                else { return }
                let ms = elapsedMs(since: t0)
                decode512Ms.append(ms)
                validPhotos.append(photo)
                decoded512.append(SendableImage(image: decoded.image, orientation: decoded.orientation))
                cache.store(
                    decoded.image,
                    orientation: decoded.orientation,
                    path: photo.url.path,
                    size: photo.fileSize,
                    modified: photo.modified,
                    longEdge: 512
                )
            }
        }

        guard !validPhotos.isEmpty else {
            print("No decodable photos found.")
            return
        }

        // Measure DiskThumbnailCache hit decode cost.
        var cacheDecodeMs: [Double] = []
        cacheDecodeMs.reserveCapacity(validPhotos.count)
        for photo in validPhotos {
            autoreleasepool {
                let t0 = ContinuousClock.now
                guard cache.thumbnail(path: photo.url.path, size: photo.fileSize, modified: photo.modified, longEdge: 512) != nil else {
                    return
                }
                cacheDecodeMs.append(elapsedMs(since: t0))
            }
        }

        // Measure PreviewSource decodeGrid(longEdge: 320, sourceAtLeast: 320).
        for photo in validPhotos {
            autoreleasepool {
                let t0 = ContinuousClock.now
                guard let source = try? PreviewSource.open(photo.url, isRaw: photo.isRaw),
                      (try? source.decodeGrid(longEdge: 320, sourceAtLeast: 320)) != nil
                else { return }
                decode320Ms.append(elapsedMs(since: t0))
            }
        }

        print("\n--- Decode Cost (single-threaded) ---")
        printLatencyLine("DiskThumbnailCache 512px hit", samples: cacheDecodeMs)
        printLatencyLine("PreviewSource 320px fallback", samples: decode320Ms)
        printLatencyLine("PreviewSource 512px decode", samples: decode512Ms)

        // Check vector consistency across DiskThumbnailCache 512px, PreviewSource 512px, and PreviewSource 320px.
        let fidelityCount = min(20, validPhotos.count)
        var sim512CacheVsRaw: [Float] = []
        var sim512CacheVs320: [Float] = []
        var sim512RawVs320: [Float] = []
        for idx in 0..<fidelityCount {
            autoreleasepool {
                let photo = validPhotos[idx]
                let raw512 = decoded512[idx]
                guard let cached = cache.thumbnail(path: photo.url.path, size: photo.fileSize, modified: photo.modified, longEdge: 512),
                      let source = try? PreviewSource.open(photo.url, isRaw: photo.isRaw),
                      let raw320 = try? source.decodeGrid(longEdge: 320, sourceAtLeast: 320),
                      let vecCached = extractNormalizedFloat32(image: cached.image, orientation: cached.orientation),
                      let vecRaw512 = extractNormalizedFloat32(image: raw512.image, orientation: raw512.orientation),
                      let vecRaw320 = extractNormalizedFloat32(image: raw320.image, orientation: raw320.orientation)
                else { return }
                sim512CacheVsRaw.append(dot(vecCached, vecRaw512))
                sim512CacheVs320.append(dot(vecCached, vecRaw320))
                sim512RawVs320.append(dot(vecRaw512, vecRaw320))
            }
        }

        print("\n--- Cross-Source Vector Fidelity (n=\(sim512CacheVsRaw.count)) ---")
        printStatsLine("DiskCache512 vs Preview512", values: sim512CacheVsRaw)
        printStatsLine("DiskCache512 vs Preview320", values: sim512CacheVs320)
        printStatsLine("Preview512   vs Preview320", values: sim512RawVs320)

        // Warm up Vision before steady-state throughput runs.
        let warmupCount = min(5, decoded512.count)
        let coldStart = ContinuousClock.now
        _ = extractObservation(image: decoded512[0].image, orientation: decoded512[0].orientation)
        let coldFirstMs = elapsedMs(since: coldStart)
        for idx in 0..<warmupCount {
            autoreleasepool {
                _ = extractObservation(image: decoded512[idx].image, orientation: decoded512[idx].orientation)
            }
        }
        print(String(format: "\nWarmup: %d images (first request %.2f ms)", warmupCount, coldFirstMs))

        let imagesSnapshot = decoded512
        let photosSnapshot = validPhotos

        print("\n--- Vision-Only (pre-decoded 512px in memory) ---")
        printConcurrencyHeader()
        for concurrency in 1...4 {
            let result = benchmarkPool(count: imagesSnapshot.count, concurrency: concurrency) { idx in
                let item = imagesSnapshot[idx]
                return extractNormalizedFloat32(image: item.image, orientation: item.orientation) != nil
            }
            printConcurrencyRow(concurrency: concurrency, result: result)
        }

        print("\n--- End-to-End: DiskThumbnailCache 512px + Vision ---")
        printConcurrencyHeader()
        for concurrency in 1...4 {
            let result = benchmarkPool(count: photosSnapshot.count, concurrency: concurrency) { idx in
                let photo = photosSnapshot[idx]
                guard let hit = cache.thumbnail(path: photo.url.path, size: photo.fileSize, modified: photo.modified, longEdge: 512) else {
                    return false
                }
                return extractNormalizedFloat32(image: hit.image, orientation: hit.orientation) != nil
            }
            printConcurrencyRow(concurrency: concurrency, result: result)
        }

        print("\n--- End-to-End: PreviewSource 320px + Vision ---")
        printConcurrencyHeader()
        for concurrency in 1...4 {
            let result = benchmarkPool(count: photosSnapshot.count, concurrency: concurrency) { idx in
                let photo = photosSnapshot[idx]
                guard let source = try? PreviewSource.open(photo.url, isRaw: photo.isRaw),
                      let decoded = try? source.decodeGrid(longEdge: 320, sourceAtLeast: 320)
                else { return false }
                return extractNormalizedFloat32(image: decoded.image, orientation: decoded.orientation) != nil
            }
            printConcurrencyRow(concurrency: concurrency, result: result)
        }
    }

    struct PoolResult {
        let totalMs: Double
        let processed: Int
        let latenciesMs: [Double]
        let peakFootprintMB: Double
        let maxRssMB: Double
    }

    static func benchmarkPool(count: Int, concurrency: Int, work: @escaping @Sendable (Int) -> Bool) -> PoolResult {
        let nextIndex = Mutex(0)
        let processedCount = Mutex(0)
        let latencies = Mutex<[Double]>([])
        let peakFootprint = Mutex<Double>(currentFootprintMB())
        let group = DispatchGroup()
        let queue = DispatchQueue(
            label: "com.thanosam.Oxys.similarity-spike.pool",
            qos: .userInitiated,
            attributes: .concurrent
        )

        let start = ContinuousClock.now
        for _ in 0..<concurrency {
            group.enter()
            queue.async {
                defer { group.leave() }
                var localLatencies: [Double] = []
                var localOK = 0
                var localPeak = currentFootprintMB()
                while true {
                    let idx = nextIndex.withLock { current -> Int in
                        let value = current
                        current += 1
                        return value
                    }
                    if idx >= count { break }
                    let t0 = ContinuousClock.now
                    let ok = autoreleasepool { work(idx) }
                    let ms = elapsedMs(since: t0)
                    if ok {
                        localOK += 1
                        localLatencies.append(ms)
                    }
                    if idx % 16 == 0 {
                        localPeak = max(localPeak, currentFootprintMB())
                    }
                }
                localPeak = max(localPeak, currentFootprintMB())
                processedCount.withLock { $0 += localOK }
                latencies.withLock { $0.append(contentsOf: localLatencies) }
                peakFootprint.withLock { $0 = max($0, localPeak) }
            }
        }
        group.wait()
        let totalMs = elapsedMs(since: start)
        return PoolResult(
            totalMs: totalMs,
            processed: processedCount.withLock { $0 },
            latenciesMs: latencies.withLock { $0 },
            peakFootprintMB: peakFootprint.withLock { $0 },
            maxRssMB: processMaxRssMB()
        )
    }

    static func printConcurrencyHeader() {
        print("C | total ms | img/s | mean ms | p50 ms | p95 ms | phys_footprint MB | ru_maxrss MB")
    }

    static func printConcurrencyRow(concurrency: Int, result: PoolResult) {
        let sorted = result.latenciesMs.sorted()
        let imgPerSec = result.totalMs > 0 ? Double(result.processed) / (result.totalMs / 1000.0) : 0
        let mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        print(String(
            format: "%d | %8.1f | %5.1f | %7.2f | %6.2f | %6.2f | %17.1f | %12.1f",
            concurrency, result.totalMs, imgPerSec, mean, p50, p95, result.peakFootprintMB, result.maxRssMB
        ))
    }

    // MARK: - Subcommand: matrix

    static func runMatrix(dimension: Int) {
        print("=== Tiled cblas_sgemm Benchmark ===")
        print("Vector dimension: \(dimension)")
        print("Storage format: L2-normalized Float16")
        print("Sparse floor: >= \(String(format: "%.2f", sparseFloor))")

        // Verify tiled matching against naive pairwise dot products on 256 vectors.
        let verifyVectors = makeSyntheticVectors(count: 256, dimension: dimension, seed: 0xB58_0256)
        let naiveEdges = naiveEdges(vectors: verifyVectors, count: 256, dimension: dimension, threshold: sparseFloor)
        let tiledVerify = tiledMatch(vectors: verifyVectors, count: 256, dimension: dimension, tileSize: 64, threshold: sparseFloor)
        let naiveSet = Set(naiveEdges.map { "\($0.a)-\($0.b)" })
        let tiledSet = Set(tiledVerify.edges.map { "\($0.a)-\($0.b)" })
        var maxAbsDiff: Float = 0
        let tiledByPair = Dictionary(uniqueKeysWithValues: tiledVerify.edges.map { ("\($0.a)-\($0.b)", Float($0.similarity)) })
        for edge in naiveEdges {
            let key = "\(edge.a)-\(edge.b)"
            if let tv = tiledByPair[key] {
                maxAbsDiff = max(maxAbsDiff, abs(Float(edge.similarity) - tv))
            }
        }
        print(String(
            format: "Verification (N=256, tile=64 vs naive): naive=%d tiled=%d exactSet=%@ maxDiff=%.6f",
            naiveEdges.count, tiledVerify.edges.count, naiveSet == tiledSet ? "YES" : "NO", maxAbsDiff
        ))

        print("\nN     | tile | vec MiB | elapsed ms | edges | before MB | peak MB | after drop MB")
        let sizes = [1_000, 3_000, 7_000]
        let tileSizes = [1_024, 512]
        for tile in tileSizes {
            for n in sizes {
                let res = benchmarkMatrix(count: n, dimension: dimension, tileSize: tile)
                print(String(
                    format: "%5d | %4d | %7.2f | %10.2f | %5d | %9.1f | %7.1f | %13.1f",
                    res.count, res.tileSize, res.vectorStorageMB, res.elapsedMs,
                    res.edgeCount, res.footprintBeforeMB, res.footprintPeakMB, res.footprintAfterDropMB
                ))
            }
        }
    }

    static func benchmarkMatrix(count: Int, dimension: Int, tileSize: Int) -> MatrixBenchmarkResult {
        var vectors: [Float16]? = makeSyntheticVectors(count: count, dimension: dimension, seed: 0xB58_0000 ^ UInt64(count))
        let storageMB = Double((vectors?.count ?? 0) * MemoryLayout<Float16>.size) / (1024.0 * 1024.0)
        let beforeMB = currentFootprintMB()

        var peakMB = beforeMB
        var edgeCount = 0
        var elapsed = 0.0
        if let vecs = vectors {
            let t0 = ContinuousClock.now
            let result = tiledMatch(vectors: vecs, count: count, dimension: dimension, tileSize: tileSize, threshold: sparseFloor)
            elapsed = elapsedMs(since: t0)
            edgeCount = result.edges.count
            peakMB = max(beforeMB, result.peakFootprintMB)
        }
        // Drop dense vector storage immediately after extracting sparse edges.
        vectors = nil
        let afterDropMB = currentFootprintMB()

        return MatrixBenchmarkResult(
            count: count,
            dimension: dimension,
            tileSize: tileSize,
            vectorStorageMB: storageMB,
            elapsedMs: elapsed,
            edgeCount: edgeCount,
            footprintBeforeMB: beforeMB,
            footprintPeakMB: peakMB,
            footprintAfterDropMB: afterDropMB
        )
    }

    static func makeSyntheticVectors(count: Int, dimension: Int, seed: UInt64) -> [Float16] {
        var rng = SplitMix64(state: seed)
        var output = [Float16](repeating: 0, count: count * dimension)
        var temp = [Float](repeating: 0, count: dimension)

        // Create ~10% clustered near-duplicates (groups of 5) and the rest random unit vectors.
        let clusterCount = max(1, count / 50)
        let clusterSize = 5
        var bases: [[Float]] = []
        bases.reserveCapacity(clusterCount)
        for _ in 0..<clusterCount {
            var base = [Float](repeating: 0, count: dimension)
            for d in 0..<dimension { base[d] = rng.nextGaussian() }
            normalizeInPlace(&base)
            bases.append(base)
        }

        let clusteredTotal = min(count, clusterCount * clusterSize)
        for i in 0..<count {
            if i < clusteredTotal {
                let base = bases[i / clusterSize]
                // Unit-norm Gaussian noise scaled by 0.20...0.60 produces cosine ~0.85...0.98 against the cluster base.
                let noiseScale: Float = (i % clusterSize == 0) ? 0.0 : (0.20 + 0.40 * rng.nextUnitFloat())
                let invSqrtDim = noiseScale / sqrt(Float(dimension))
                for d in 0..<dimension {
                    temp[d] = base[d] + invSqrtDim * rng.nextGaussian()
                }
            } else {
                for d in 0..<dimension { temp[d] = rng.nextGaussian() }
            }
            normalizeInPlace(&temp)
            let offset = i * dimension
            for d in 0..<dimension {
                output[offset + d] = Float16(temp[d])
            }
        }
        return output
    }

    static func naiveEdges(vectors: [Float16], count: Int, dimension: Int, threshold: Float) -> [SparseEdge] {
        var f32 = [Float](repeating: 0, count: count * dimension)
        for i in 0..<vectors.count { f32[i] = Float(vectors[i]) }
        var edges: [SparseEdge] = []
        for i in 0..<count {
            for j in (i + 1)..<count {
                var sum: Float = 0
                let oi = i * dimension
                let oj = j * dimension
                for d in 0..<dimension {
                    sum += f32[oi + d] * f32[oj + d]
                }
                if sum >= threshold {
                    edges.append(SparseEdge(a: UInt32(i), b: UInt32(j), similarity: Float16(sum)))
                }
            }
        }
        return edges
    }

    struct TiledResult {
        let edges: [SparseEdge]
        let peakFootprintMB: Double
    }

    static func tiledMatch(vectors: [Float16], count: Int, dimension: Int, tileSize: Int, threshold: Float) -> TiledResult {
        var edges: [SparseEdge] = []
        var tileA = [Float](repeating: 0, count: tileSize * dimension)
        var tileB = [Float](repeating: 0, count: tileSize * dimension)
        var tileOut = [Float](repeating: 0, count: tileSize * tileSize)
        var peakMB = currentFootprintMB()

        var rowStart = 0
        while rowStart < count {
            let m = min(tileSize, count - rowStart)
            let srcAStart = rowStart * dimension
            let countA = m * dimension
            for idx in 0..<countA {
                tileA[idx] = Float(vectors[srcAStart + idx])
            }

            var colStart = rowStart
            while colStart < count {
                let n = min(tileSize, count - colStart)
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
                    let srcBStart = colStart * dimension
                    let countB = n * dimension
                    for idx in 0..<countB {
                        tileB[idx] = Float(vectors[srcBStart + idx])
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
                    for c in startC..<n {
                        let sim = tileOut[rowOffset + c]
                        if sim >= threshold {
                            edges.append(SparseEdge(a: UInt32(globalI), b: UInt32(colStart + c), similarity: Float16(sim)))
                        }
                    }
                }
                peakMB = max(peakMB, currentFootprintMB())
                colStart += tileSize
            }
            rowStart += tileSize
        }

        return TiledResult(edges: edges, peakFootprintMB: peakMB)
    }

    // MARK: - Subcommand: calibrate

    struct ExtractedPhoto {
        let entry: PhotoEntry
        let image: CGImage
        let orientation: CGImagePropertyOrientation
        let observation: VNFeaturePrintObservation
        let f32: [Float]
        let f16: [Float16]
    }

    static func runCalibrate(folder: URL) {
        let photos = listPhotos(in: folder, limit: nil)
        guard !photos.isEmpty else {
            print("No photos found in \(folder.path)")
            return
        }

        print("=== Similarity Calibration ===")
        print("Folder: \(folder.path)")
        print("Files scanned: \(photos.count)")
        print("Vision revision: \(VNGenerateImageFeaturePrintRequest.currentRevision)")

        var items: [ExtractedPhoto] = []
        items.reserveCapacity(photos.count)
        for photo in photos {
            autoreleasepool {
                guard let source = try? PreviewSource.open(photo.url, isRaw: photo.isRaw),
                      let decoded = try? source.decodeGrid(longEdge: 512),
                      case .success(let wrapped) = extractObservation(image: decoded.image, orientation: decoded.orientation),
                      let f32 = normalizedFloat32(from: wrapped.observation)
                else { return }
                let f16 = f32.map { Float16($0) }
                items.append(ExtractedPhoto(
                    entry: photo,
                    image: decoded.image,
                    orientation: decoded.orientation,
                    observation: wrapped.observation,
                    f32: f32,
                    f16: f16
                ))
            }
        }

        guard items.count >= 2 else {
            print("Need at least 2 decoded photos to calibrate.")
            return
        }

        print("Decoded & extracted: \(items.count) photos (dim=\(items[0].f32.count))")

        // Pairwise cosine similarity and Vision computeDistance across TestData/.
        struct PairMetric {
            let a: String
            let b: String
            let cos32: Float
            let cos16: Float
            let visionDist: Float
        }

        var pairs: [PairMetric] = []
        var quantErrors: [Float] = []
        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                let c32 = dot(items[i].f32, items[j].f32)
                let c16 = dotF16(items[i].f16, items[j].f16)
                var dist: Float = .nan
                try? items[i].observation.computeDistance(&dist, to: items[j].observation)
                pairs.append(PairMetric(a: items[i].entry.name, b: items[j].entry.name, cos32: c32, cos16: c16, visionDist: dist))
                quantErrors.append(abs(c32 - c16))
            }
        }

        let sortedErr = quantErrors.sorted()
        let meanErr = sortedErr.reduce(0, +) / Float(max(1, sortedErr.count))
        print(String(format: "\nFloat16 quantization |cos32 - cos16|: mean=%.6f p95=%.6f max=%.6f", meanErr, percentile(sortedErr, 0.95), sortedErr.last ?? 0))

        pairs.sort { $0.cos32 > $1.cos32 }
        print("\n--- Top 20 Real Pairs in \(folder.lastPathComponent) ---")
        for pair in pairs.prefix(20) {
            print(String(format: "cos=%.4f (f16=%.4f) dist=%.4f | %@  <->  %@", pair.cos32, pair.cos16, pair.visionDist, pair.a, pair.b))
        }

        let allCos = pairs.map(\.cos32).sorted()
        let allDist = pairs.map(\.visionDist).filter { !$0.isNaN }.sorted()
        print("\n--- All Real Pairs Distribution (n=\(pairs.count)) ---")
        printDistribution("Cosine (all)", values: allCos)
        printDistribution("VisionDist (all)", values: allDist)

        // Filter out pairs sharing the same camera prefix (e.g., Sony ILCE-7RM4 test variants) as unrelated baseline.
        let unrelated = pairs.filter { pair in
            let aLower = pair.a.lowercased()
            let bLower = pair.b.lowercased()
            let sameSonyR4 = aLower.contains("ilce-7rm4") && bLower.contains("ilce-7rm4")
            let sameSonyR5 = aLower.contains("ilce-7rm5") && bLower.contains("ilce-7rm5")
            return !sameSonyR4 && !sameSonyR5
        }
        print("\n--- Cross-Camera / Unrelated Pairs Distribution (n=\(unrelated.count)) ---")
        printDistribution("Cosine (unrelated)", values: unrelated.map(\.cos32).sorted())
        printDistribution("VisionDist (unrelated)", values: unrelated.map(\.visionDist).filter { !$0.isNaN }.sorted())

        // Controlled in-memory perturbation suite across up to 12 diverse photos.
        let sample = selectDiverseSample(from: items, maxCount: 12)
        let ciContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])

        struct CategoryStats {
            var cosines: [Float] = []
            var distances: [Float] = []
        }

        let categories: [(String, (CGImage, CIContext) -> CGImage?)] = [
            ("reencode_q85", { img, _ in reencodeJPEG(img, quality: 0.85) }),
            ("reencode_q60", { img, _ in reencodeJPEG(img, quality: 0.60) }),
            ("downscale_320", { img, _ in downscale(img, longEdge: 320) }),
            ("burst_tiny", { img, ctx in perturb(img, ctx: ctx, cropFraction: 0.015, shiftX: 0.01, shiftY: -0.01, ev: 0.15, degrees: 0.5) }),
            ("reframe_slight", { img, ctx in perturb(img, ctx: ctx, cropFraction: 0.08, shiftX: 0.03, shiftY: 0.02, ev: 0.35, degrees: 2.0) }),
            ("reframe_moderate", { img, ctx in perturb(img, ctx: ctx, cropFraction: 0.18, shiftX: -0.04, shiftY: 0.03, ev: -0.60, degrees: 4.0) }),
            ("crop_heavy_35pct", { img, ctx in perturb(img, ctx: ctx, cropFraction: 0.35, shiftX: 0.0, shiftY: 0.0, ev: 0.0, degrees: 0.0) }),
            ("horizontal_flip", { img, ctx in flipHorizontal(img, ctx: ctx) }),
        ]

        print("\n--- Controlled Perturbation Suite (n=\(sample.count) diverse photos) ---")
        var categoryResults: [String: CategoryStats] = [:]
        for (name, transform) in categories {
            var stats = CategoryStats()
            for item in sample {
                autoreleasepool {
                    guard let variant = transform(item.image, ciContext),
                          case .success(let wrapped) = extractObservation(image: variant, orientation: item.orientation),
                          let vec = normalizedFloat32(from: wrapped.observation)
                    else { return }
                    let cosVal = dot(item.f32, vec)
                    var dist: Float = .nan
                    try? item.observation.computeDistance(&dist, to: wrapped.observation)
                    stats.cosines.append(cosVal)
                    if !dist.isNaN { stats.distances.append(dist) }
                }
            }
            categoryResults[name] = stats
            printDistribution("\(name) [cos]", values: stats.cosines.sorted())
            printDistribution("\(name) [dist]", values: stats.distances.sorted())
        }

        // Summarize recommended presets from the measured distributions.
        let burstP10 = percentile((categoryResults["burst_tiny"]?.cosines ?? []).sorted(), 0.10)
        let slightP50 = percentile((categoryResults["reframe_slight"]?.cosines ?? []).sorted(), 0.50)
        let moderateP50 = percentile((categoryResults["reframe_moderate"]?.cosines ?? []).sorted(), 0.50)
        let unrelatedP95 = percentile(unrelated.map(\.cos32).sorted(), 0.95)
        let unrelatedMax = unrelated.map(\.cos32).max() ?? 0
        print("\n--- Calibration Summary ---")
        print(String(format: "burst_tiny p10=%.4f, reframe_slight p50=%.4f, reframe_moderate p50=%.4f", burstP10, slightP50, moderateP50))
        print(String(format: "unrelated p95=%.4f, unrelated max=%.4f", unrelatedP95, unrelatedMax))
    }

    static func selectDiverseSample(from items: [ExtractedPhoto], maxCount: Int) -> [ExtractedPhoto] {
        var chosen: [ExtractedPhoto] = []
        var seenFamilies: Set<String> = []
        for item in items {
            let family = item.entry.name.split(separator: "-").prefix(2).joined(separator: "-")
            if !seenFamilies.contains(family) {
                seenFamilies.insert(family)
                chosen.append(item)
            }
            if chosen.count >= maxCount { break }
        }
        return chosen
    }

    // MARK: - Vision Helpers

    static func probeVisionDimension() -> Int? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)
        guard let cs,
              let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let img = ctx.makeImage(),
              case .success(let wrapped) = extractObservation(image: img, orientation: .up)
        else { return nil }
        return wrapped.observation.elementCount
    }

    static func extractObservation(image: CGImage, orientation: CGImagePropertyOrientation) -> Result<SendableObservation, Error> {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first as? VNFeaturePrintObservation else {
                return .failure(NSError(domain: "SimilaritySpike", code: 1, userInfo: [NSLocalizedDescriptionKey: "No feature print returned"]))
            }
            return .success(SendableObservation(observation: observation))
        } catch {
            return .failure(error)
        }
    }

    static func extractNormalizedFloat32(image: CGImage, orientation: CGImagePropertyOrientation) -> [Float]? {
        guard case .success(let wrapped) = extractObservation(image: image, orientation: orientation) else {
            return nil
        }
        return normalizedFloat32(from: wrapped.observation)
    }

    static func normalizedFloat32(from observation: VNFeaturePrintObservation) -> [Float]? {
        guard observation.elementType == .float else { return nil }
        let count = observation.elementCount
        guard count > 0, observation.data.count >= count * MemoryLayout<Float>.size else { return nil }
        var values = [Float](repeating: 0, count: count)
        let copied = values.withUnsafeMutableBytes { dest in
            observation.data.copyBytes(to: dest, count: count * MemoryLayout<Float>.size)
        }
        guard copied == count * MemoryLayout<Float>.size else { return nil }
        normalizeInPlace(&values)
        return values
    }

    static func normalizeInPlace(_ values: inout [Float]) {
        var normSq: Float = 0
        vDSP_svesq(values, 1, &normSq, vDSP_Length(values.count))
        let norm = sqrt(normSq)
        guard norm > 0 else { return }
        var inv = 1.0 / norm
        vDSP_vsmul(values, 1, &inv, &values, 1, vDSP_Length(values.count))
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(min(a.count, b.count)))
        return result
    }

    static func dotF16(_ a: [Float16], _ b: [Float16]) -> Float {
        var result: Float = 0
        let count = min(a.count, b.count)
        for i in 0..<count {
            result += Float(a[i]) * Float(b[i])
        }
        return result
    }

    // MARK: - Image Perturbation Helpers

    static func reencodeJPEG(_ image: CGImage, quality: CGFloat) -> CGImage? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func downscale(_ image: CGImage, longEdge: Int) -> CGImage? {
        image.downscaled(longEdge: longEdge, preserveAlpha: false)
    }

    static func perturb(
        _ image: CGImage,
        ctx: CIContext,
        cropFraction: CGFloat,
        shiftX: CGFloat,
        shiftY: CGFloat,
        ev: Float,
        degrees: CGFloat
    ) -> CGImage? {
        var ci = CIImage(cgImage: image)
        let extent = ci.extent

        if degrees != 0 {
            let radians = degrees * .pi / 180.0
            let center = CGPoint(x: extent.midX, y: extent.midY)
            var t = CGAffineTransform(translationX: center.x, y: center.y)
            t = t.rotated(by: radians)
            t = t.translatedBy(x: -center.x, y: -center.y)
            ci = ci.transformed(by: t)
        }

        let insetW = extent.width * (cropFraction * 0.5)
        let insetH = extent.height * (cropFraction * 0.5)
        let dx = extent.width * shiftX
        let dy = extent.height * shiftY
        var cropRect = extent.insetBy(dx: insetW, dy: insetH).offsetBy(dx: dx, dy: dy)
        cropRect = cropRect.intersection(extent).integral
        guard cropRect.width >= 16, cropRect.height >= 16 else { return nil }
        ci = ci.cropped(to: cropRect)

        if ev != 0, let filter = CIFilter(name: "CIExposureAdjust") {
            filter.setValue(ci, forKey: kCIInputImageKey)
            filter.setValue(ev, forKey: kCIInputEVKey)
            if let out = filter.outputImage {
                ci = out
            }
        }

        return ctx.createCGImage(ci, from: cropRect)
    }

    static func flipHorizontal(_ image: CGImage, ctx: CIContext) -> CGImage? {
        let ci = CIImage(cgImage: image)
        let extent = ci.extent
        let flipped = ci.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -extent.width, y: 0))
        return ctx.createCGImage(flipped, from: extent)
    }

    // MARK: - Files & Metrics

    static func listPhotos(in folder: URL, limit: Int?) -> [PhotoEntry] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var entries: [PhotoEntry] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard imageExtensions.contains(ext),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true
            else { continue }
            entries.append(PhotoEntry(
                url: url,
                name: url.lastPathComponent,
                isRaw: rawExtensions.contains(ext),
                fileSize: values.fileSize ?? 0,
                modified: values.contentModificationDate ?? .distantPast
            ))
        }
        entries.sort { $0.name < $1.name }
        if let limit, limit < entries.count {
            return Array(entries.prefix(limit))
        }
        return entries
    }

    static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
    }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    static func percentile(_ sorted: [Float], _ p: Double) -> Float {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    static func printLatencyLine(_ label: String, samples: [Double]) {
        guard !samples.isEmpty else {
            print("\(label): n=0")
            return
        }
        let sorted = samples.sorted()
        let mean = sorted.reduce(0, +) / Double(sorted.count)
        print(String(
            format: "%-30@ n=%3d | mean=%6.2f ms | p50=%6.2f ms | p95=%6.2f ms | max=%6.2f ms",
            label, sorted.count, mean, percentile(sorted, 0.50), percentile(sorted, 0.95), sorted.last ?? 0
        ))
    }

    static func printStatsLine(_ label: String, values: [Float]) {
        guard !values.isEmpty else {
            print("\(label): n=0")
            return
        }
        let sorted = values.sorted()
        let mean = sorted.reduce(0, +) / Float(sorted.count)
        print(String(
            format: "%-28@ | min=%.4f | mean=%.4f | p50=%.4f | max=%.4f",
            label, sorted.first ?? 0, mean, percentile(sorted, 0.50), sorted.last ?? 0
        ))
    }

    static func printDistribution(_ label: String, values: [Float]) {
        guard !values.isEmpty else {
            print("\(label): n=0")
            return
        }
        print(String(
            format: "%-26@ n=%3d | min=%.4f p10=%.4f p50=%.4f p90=%.4f p95=%.4f max=%.4f",
            label,
            values.count,
            values.first ?? 0,
            percentile(values, 0.10),
            percentile(values, 0.50),
            percentile(values, 0.90),
            percentile(values, 0.95),
            values.last ?? 0
        ))
    }

    static func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    static func processMaxRssMB() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_maxrss) / (1024.0 * 1024.0)
    }

    static func elementByteSize(_ type: VNElementType) -> Int {
        switch type {
        case .float: return 4
        case .double: return 8
        case .unknown: return 0
        @unknown default: return 0
        }
    }

    static func elementTypeName(_ type: VNElementType) -> String {
        switch type {
        case .float: return "float"
        case .double: return "double"
        case .unknown: return "unknown"
        @unknown default: return "unknown(\(type.rawValue))"
        }
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
