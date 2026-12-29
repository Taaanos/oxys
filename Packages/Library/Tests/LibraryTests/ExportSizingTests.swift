import CoreGraphics
import Foundation
import ImageIO
import Imaging
import Testing
@testable import Library

private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }
}

private func makeNoisyCGImage(width: Int, height: Int, seed: UInt64 = 0xCAFE_BABE) -> CGImage {
    var rng = SplitMix64(seed: seed)
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let noise = UInt8(rng.next() & 0x3F)
            pixels[i] = UInt8((x * 255 / max(1, width - 1)) ^ Int(noise))
            pixels[i + 1] = UInt8((y * 255 / max(1, height - 1)) ^ Int(noise))
            pixels[i + 2] = UInt8(((x ^ y) & 0xFF) ^ Int(noise))
            pixels[i + 3] = 255
        }
    }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )!
}

@Test func sizeCappedSolverFindsHighestFittingQuality() throws {
    // Non-linear monotonic curve: size(p) = 500_000 + p * p * 800 (range 500 KB at 0% to 8.5 MB at 100%).
    let curve: (Double) -> Data = { q in
        let p = Int((q * 100.0).rounded())
        return Data(count: 500_000 + p * p * 800)
    }
    let cap = 4_000_000
    let result = try SizeCappedSolver.solve(maxBytes: cap, toleranceFraction: 0.0) { curve($0) }
    #expect(!result.hitFloor)
    #expect(result.data.count <= cap)
    #expect(result.probes <= 8)
    // p=66 -> 500_000 + 4356*800 = 3_984_800 <= 4_000_000; p=67 -> 4_091_200 > 4_000_000
    #expect(Int((result.quality * 100.0).rounded()) == 66)

    // Generous cap takes 1 probe at 100%.
    let generous = try SizeCappedSolver.solve(maxBytes: 10_000_000) { curve($0) }
    #expect(!generous.hitFloor)
    #expect(generous.probes == 1)
    #expect(generous.quality == 1.0)
}

@Test func sizeCappedSolverHitsFloorWhenCapUnreachable() throws {
    let curve: (Double) -> Data = { q in
        let p = Int((q * 100.0).rounded())
        return Data(count: 2_000_000 + p * 50_000)
    }
    let result = try SizeCappedSolver.solve(maxBytes: 1_000_000) { curve($0) }
    #expect(result.hitFloor)
    #expect(result.quality == 0.0)
    #expect(result.data.count == 2_000_000)
    #expect(result.probes <= 8)
}

@Test func sizeCappedSolverHonorsCancellation() throws {
    var calls = 0
    #expect(throws: CancellationError.self) {
        _ = try SizeCappedSolver.solve(maxBytes: 1_000_000, isCancelled: { calls >= 2 }) { _ in
            calls += 1
            return Data(count: 5_000_000)
        }
    }
    #expect(calls == 2)
}

@Test func sampleSelectorExtrapolationAndIntegerFormatting() {
    let mixed = [
        URL(fileURLWithPath: "/tmp/A.jpg"),
        URL(fileURLWithPath: "/tmp/B.heic"),
        URL(fileURLWithPath: "/tmp/C.ARW"),
        URL(fileURLWithPath: "/tmp/D.NEF"),
        URL(fileURLWithPath: "/tmp/E.CR3"),
        URL(fileURLWithPath: "/tmp/F.DNG"),
        URL(fileURLWithPath: "/tmp/G.RAF"),
    ]
    let selected = ExportSampleSelector.select(from: mixed, maxSamples: 3)
    #expect(selected.rawCount == 5)
    #expect(selected.samples.map(\.lastPathComponent) == ["C.ARW", "E.CR3", "G.RAF"])

    let small = ExportSampleSelector.select(from: Array(mixed.suffix(2)), maxSamples: 3)
    #expect(small.rawCount == 2)
    #expect(small.samples.map(\.lastPathComponent) == ["F.DNG", "G.RAF"])

    #expect(ExportSampleSelector.extrapolateTotal(sampleBytes: [1_000_000, 2_000_000, 3_000_000], totalCount: 10) == 20_000_000)
    #expect(ExportSampleSelector.extrapolateTotal(sampleBytes: [], totalCount: 10) == nil)

    let single = ExportSampleSelector.extrapolate(sampleBytes: [800_000], totalCount: 1)
    #expect(single == ExportSizeEstimate(totalBytes: 800_000, averageBytes: 800_000, photoCount: 1))
    #expect(single.map(ExportSizeFormatter.formatEstimate) == "~800 KB")

    let batch = ExportSampleSelector.extrapolate(sampleBytes: [780_000, 800_000, 820_000], totalCount: 7)
    #expect(batch == ExportSizeEstimate(totalBytes: 5_600_000, averageBytes: 800_000, photoCount: 7))
    #expect(batch.map(ExportSizeFormatter.formatEstimate) == "~800 KB per photo (~6 MB total, 7 photos)")

    #expect(ExportSizeFormatter.formatEstimate(bytes: 320) == "<1 KB")
    #expect(ExportSizeFormatter.formatEstimate(bytes: 420_400) == "~420 KB")
    #expect(ExportSizeFormatter.formatEstimate(bytes: 999_800) == "~1 MB")
    #expect(ExportSizeFormatter.formatEstimate(bytes: 4_390_000) == "~4 MB")
    #expect(ExportSizeFormatter.formatEstimate(bytes: 1_850_000_000) == "~2 GB")
}

@Test func realImageIOEncoderSizeCapAndFloorForJPEGAndHEIC() throws {
    let image = makeNoisyCGImage(width: 512, height: 512)
    for format in DevelopedFormat.allCases {
        guard DevelopedRenderer.isSupported(format) else { continue }
        let minData = try DevelopedRenderer.encode(image, as: format, quality: 0.0)
        let maxData = try DevelopedRenderer.encode(image, as: format, quality: 1.0)
        #expect(minData.count < maxData.count)

        // 1. Generous cap takes 1 probe at 100%.
        let generous = try SizeCappedSolver.solve(maxBytes: maxData.count + 100_000) {
            try DevelopedRenderer.encode(image, as: format, quality: $0)
        }
        #expect(!generous.hitFloor)
        #expect(generous.probes == 1)
        #expect(generous.quality == 1.0)

        // 2. Reachable mid-range cap produces a valid image <= cap.
        let midCap = (minData.count + maxData.count) / 2
        let mid = try SizeCappedSolver.solve(maxBytes: midCap) {
            try DevelopedRenderer.encode(image, as: format, quality: $0)
        }
        #expect(!mid.hitFloor)
        #expect(mid.data.count <= midCap)
        #expect(mid.probes <= 8)
        let midSource = CGImageSourceCreateWithData(mid.data as CFData, nil)
        let midDecoded = midSource.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(midDecoded?.width == 512 && midDecoded?.height == 512)

        // 3. Unreachable tiny cap falls back to minimum achievable size and stays decodable.
        let floor = try SizeCappedSolver.solve(maxBytes: 100) {
            try DevelopedRenderer.encode(image, as: format, quality: $0)
        }
        #expect(floor.hitFloor)
        #expect(floor.data.count > 100)
        let floorSource = CGImageSourceCreateWithData(floor.data as CFData, nil)
        let floorDecoded = floorSource.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(floorDecoded?.width == 512 && floorDecoded?.height == 512)
    }
}

@Test func sizeCappedSolverSeededPropertyTest() throws {
    let seed: UInt64 = 0x5EED_3901
    var rng = SplitMix64(seed: seed)

    for trial in 0..<200 {
        var sizes = [Int](repeating: 0, count: 101)
        var current = rng.nextInt(in: 20_000...500_000)
        for p in 0...100 {
            let step = rng.nextInt(in: 1_000...60_000)
            current += step
            sizes[p] = current
        }

        // Inject realistic minor non-monotonicity into half the trials.
        if trial % 2 == 1 {
            let bumps = rng.nextInt(in: 1...8)
            for _ in 0..<bumps {
                let p = rng.nextInt(in: 1...99)
                sizes[p] = max(1_000, sizes[p] - rng.nextInt(in: 1...15_000))
            }
        }

        let cap: Int
        switch trial % 4 {
        case 0: cap = sizes.min()! - rng.nextInt(in: 1...15_000)       // unreachable floor
        case 1: cap = sizes.max()! + rng.nextInt(in: 0...50_000)       // generous 100%
        default: cap = rng.nextInt(in: sizes.min()!...sizes.max()!)    // mid-curve
        }

        let result = try SizeCappedSolver.solve(maxBytes: cap, toleranceFraction: 0.0) { q in
            let p = Int((q * 100.0).rounded())
            return Data(count: sizes[p])
        }

        #expect(result.probes <= 8, "seed=\(seed) trial=\(trial) probes=\(result.probes)")
        let trueMin = sizes.min()!
        if trueMin > cap {
            #expect(result.hitFloor, "seed=\(seed) trial=\(trial) expected hitFloor")
            #expect(result.data.count == trueMin, "seed=\(seed) trial=\(trial) expected trueMin \(trueMin), got \(result.data.count)")
        } else {
            #expect(!result.hitFloor, "seed=\(seed) trial=\(trial) unexpected hitFloor")
            #expect(result.data.count <= cap, "seed=\(seed) trial=\(trial) exceeded cap \(cap) with \(result.data.count)")
        }
    }
}

private let exportCorpusDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("TestData")

@Suite struct ExportSizingCorpusTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: exportCorpusDir.path)))
    func exportSizeEstimatorMatchesDevelopedExportOnRealRAW() async throws {
        let candidates = ["DSC00170.ARW", "DSC00204.dng", "DSC01014.ARW", "IMG_8248.DNG", "Canon - EOS 7D - RAW (3_2).CR2", "Fujifilm - X-M1 - 12bit 12bit uncompressed (3_2).RAF"]
        let existing = candidates.map { exportCorpusDir.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        try #require(!existing.isEmpty)

        let xmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).xmp")
        try Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4" xmp:Label="Red"/>\
        </rdf:RDF></x:xmpmeta>
        """.utf8).write(to: xmpURL)
        defer { try? FileManager.default.removeItem(at: xmpURL) }

        let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("export-est-match-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outDir) }

        let renderer = DevelopedRenderer()
        for raw in existing {
            let estimator = ExportSizeEstimator(sources: [raw], sidecars: [raw: xmpURL])
            for (format, quality) in [(DevelopedFormat.jpeg, 0.90), (.heic, 0.78)] {
                let outcome = try await estimator.estimateOutcome(format: format, quality: quality, removePrivate: true)
                let exported = try DevelopedExporter.export(raw, into: outDir, as: format, sizing: .quality(quality), sidecar: xmpURL, removePrivate: true, renderer: renderer)
                let diskSize = (try FileManager.default.attributesOfItem(atPath: exported.output.path)[.size] as? Int) ?? -1
                #expect(diskSize > 100_000, "\(format.rawValue) export too small for \(raw.lastPathComponent)")
                #expect(
                    outcome == .estimated(ExportSizeEstimate(totalBytes: diskSize, averageBytes: diskSize, photoCount: 1)),
                    "\(format.rawValue) estimate mismatch for \(raw.lastPathComponent)"
                )
            }
            await estimator.reset()
        }
    }
}

@Test func exportSizingClampQualityAndFormatNoun() {
    #expect(ExportSizing.clampQuality(0.10, default: 0.80) == ExportSizing.minQuality)
    #expect(ExportSizing.clampQuality(1.50, default: 0.80) == ExportSizing.maxQuality)
    #expect(ExportSizing.clampQuality(.nan, default: 0.80) == 0.80)
    #expect(ExportSizing.clampQuality(.infinity, default: 0.92) == 0.92)
    #expect(ExportSizing.clampQuality(0.73, default: 0.80) == 0.73)

    #expect(ExportFormat.developedHEIC.noun(plural: false) == "HEIC")
    #expect(ExportFormat.developedHEIC.noun(plural: true) == "HEICs")
    #expect(ExportFormat.developedJPEG.noun(plural: false) == "JPEG")
    #expect(ExportFormat.developedJPEG.noun(plural: true) == "JPEGs")
    #expect(ExportFormat.embeddedJPEG.noun(plural: false) == "JPEG")
    #expect(ExportFormat.embeddedJPEG.noun(plural: true) == "JPEGs")
}
