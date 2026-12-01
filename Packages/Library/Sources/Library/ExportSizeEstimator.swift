import Containers
import Diagnostics
import Foundation
import ImageIO
import Imaging
import OSLog

/// Selects representative RAW samples and extrapolates batch output size (V-39).
public enum ExportSampleSelector {
    /// Filters `sources` to RAW files and selects up to `maxSamples` evenly spaced entries.
    public static func select(from sources: [URL], maxSamples: Int = 3) -> (rawCount: Int, samples: [URL]) {
        let raws = sources.filter { PhotoFormat(pathExtension: $0.pathExtension)?.isRaw ?? true }
        guard maxSamples > 0, !raws.isEmpty else { return (raws.count, []) }
        if raws.count <= maxSamples { return (raws.count, raws) }
        if maxSamples == 1 { return (raws.count, [raws[0]]) }
        let selected = (0..<maxSamples).map { i -> URL in
            let index = (i * (raws.count - 1)) / (maxSamples - 1)
            return raws[index]
        }
        return (raws.count, selected)
    }

    /// Extrapolates batch total and per-photo average bytes across `totalCount` files from `sampleBytes`.
    public static func extrapolate(sampleBytes: [Int], totalCount: Int) -> ExportSizeEstimate? {
        guard !sampleBytes.isEmpty, totalCount > 0 else { return nil }
        let sum = sampleBytes.reduce(0.0) { $0 + Double($1) }
        let mean = sum / Double(sampleBytes.count)
        return ExportSizeEstimate(
            totalBytes: Int((mean * Double(totalCount)).rounded()),
            averageBytes: Int(mean.rounded()),
            photoCount: totalCount
        )
    }

    /// Extrapolates total bytes across `totalCount` files from the mean of `sampleBytes`.
    public static func extrapolateTotal(sampleBytes: [Int], totalCount: Int) -> Int? {
        extrapolate(sampleBytes: sampleBytes, totalCount: totalCount)?.totalBytes
    }
}

/// Estimates developed JPEG/HEIC export size by caching developed sample frames for the active format
/// and running the exact `DevelopedExporter` encoding path in memory (V-39).
public actor ExportSizeEstimator {
    private static let logger = Logger(subsystem: "com.thanosam.Oxys", category: "Export")

    public enum Outcome: Sendable, Equatable {
        case estimated(ExportSizeEstimate)
        case noRawFiles
        case unavailable
    }

    private struct DevelopedSample {
        let rawData: Data
        let sourceProperties: [CFString: Any]
        let pixels: CGImage
        let pixelBytes: Int
    }

    private let rawCount: Int
    private let samples: [URL]
    private let sidecars: [URL: URL]
    private let renderer = DevelopedRenderer()
    private let maxCacheBytes = 600 * 1024 * 1024

    private var cachedFormat: DevelopedFormat?
    private var cache: [URL: DevelopedSample] = [:]
    private var cachedPixelBytes = 0
    private var failedSamples: Set<URL> = []

    public init(sources: [URL], sidecars: [URL: URL] = [:]) {
        let selection = ExportSampleSelector.select(from: sources, maxSamples: 3)
        self.rawCount = selection.rawCount
        self.samples = selection.samples
        self.sidecars = sidecars
    }

    /// Drops cached developed pixels so memory is freed as soon as the export panel closes or format changes.
    public func reset() {
        cachedFormat = nil
        cache.removeAll()
        cachedPixelBytes = 0
        failedSamples.removeAll()
    }

    /// Returns the extrapolated total size in bytes, or why an estimate is not available.
    public func estimateOutcome(format: DevelopedFormat, quality: Double, removePrivate: Bool) async throws -> Outcome {
        guard rawCount > 0, !samples.isEmpty else { return .noRawFiles }
        if cachedFormat != format {
            reset()
            cachedFormat = format
        }

        let token = Perf.begin(.exportEstimate)
        defer { Perf.end(token) }

        var sizes: [Int] = []
        for url in samples {
            try Task.checkCancellation()
            if failedSamples.contains(url) { continue }

            let sample: DevelopedSample
            if let cached = cache[url] {
                sample = cached
            } else {
                do {
                    sample = try developSample(url, format: format)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    Self.logger.error("Estimate develop failed for \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                    failedSamples.insert(url)
                    continue
                }
                if cachedPixelBytes + sample.pixelBytes <= maxCacheBytes {
                    cache[url] = sample
                    cachedPixelBytes += sample.pixelBytes
                }
            }

            try Task.checkCancellation()
            do {
                let encodedBytes = try encodeByteCount(sample: sample, url: url, format: format, quality: quality, removePrivate: removePrivate)
                sizes.append(encodedBytes)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Self.logger.error("Estimate encode failed for \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }

        guard let estimate = ExportSampleSelector.extrapolate(sampleBytes: sizes, totalCount: rawCount) else {
            return .unavailable
        }
        return .estimated(estimate)
    }

    /// Returns the extrapolated total size in bytes, or `nil` when no sample can be developed.
    public func estimate(format: DevelopedFormat, quality: Double, removePrivate: Bool) async throws -> Int? {
        if case .estimated(let estimate) = try await estimateOutcome(format: format, quality: quality, removePrivate: removePrivate) {
            return estimate.totalBytes
        }
        return nil
    }

    private func developSample(_ url: URL, format: DevelopedFormat) throws -> DevelopedSample {
        try autoreleasepool {
            let rawData = try Data(contentsOf: url, options: .alwaysMapped)
            let preview = PreviewLocator.locate(in: rawData)?.largest
            let minLongEdge = max(512, preview.map { max($0.width, $0.height) } ?? 0)
            let pixels = try renderer.render(try renderer.develop(url, minLongEdge: minLongEdge), as: format)
            let sourceProperties = CGImageSourceCreateWithURL(url as CFURL, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
            let bytesPerPixel = format == .jpeg ? 4 : 8
            let pixelBytes = pixels.width * pixels.height * bytesPerPixel
            return DevelopedSample(
                rawData: rawData,
                sourceProperties: sourceProperties,
                pixels: pixels,
                pixelBytes: pixelBytes
            )
        }
    }

    private func encodeByteCount(
        sample: DevelopedSample,
        url: URL,
        format: DevelopedFormat,
        quality: Double,
        removePrivate: Bool
    ) throws -> Int {
        try autoreleasepool {
            let metadata = DevelopedExporter.prepareMetadata(
                sourceData: sample.rawData,
                sourceProperties: sample.sourceProperties,
                width: sample.pixels.width,
                height: sample.pixels.height,
                sidecar: sidecars[url],
                removePrivate: removePrivate
            )
            let bytes = try DevelopedExporter.encodePrepared(
                pixels: sample.pixels,
                as: format,
                quality: quality,
                metadata: metadata
            )
            return bytes.count
        }
    }
}
