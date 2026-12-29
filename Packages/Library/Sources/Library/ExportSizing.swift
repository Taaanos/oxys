import Foundation

/// Whether developed export targets a fixed quality slider value or a per-photo maximum file size (V-39).
public enum ExportSizingMode: String, Sendable, CaseIterable {
    case quality
    case maxFileSize
}

/// How compression is chosen when developing a RAW to JPEG or HEIC (V-39).
public enum ExportSizing: Sendable, Equatable {
    case quality(Double)
    case maxFileSize(bytes: Int)

    public static let bytesPerMB = 1_000_000
    public static let defaultMaxFileSizeMB = 4.0
    public static let minMaxFileSizeMB = 0.1
    public static let maxMaxFileSizeMB = 100.0
    public static let minQuality = 0.50
    public static let maxQuality = 1.0

    public static func clampQuality(_ value: Double, default fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, minQuality), maxQuality)
    }

    public static func clampMaxFileSizeMB(_ mb: Double) -> Double {
        guard mb.isFinite else { return defaultMaxFileSizeMB }
        return min(max(mb, minMaxFileSizeMB), maxMaxFileSizeMB)
    }

    public static func bytes(fromMB mb: Double) -> Int {
        Int((clampMaxFileSizeMB(mb) * Double(bytesPerMB)).rounded())
    }
}

/// Batch estimate holding extrapolated total, per-photo average, and RAW photo count (V-39).
public struct ExportSizeEstimate: Sendable, Equatable {
    public let totalBytes: Int
    public let averageBytes: Int
    public let photoCount: Int

    public init(totalBytes: Int, averageBytes: Int, photoCount: Int) {
        self.totalBytes = totalBytes
        self.averageBytes = averageBytes
        self.photoCount = photoCount
    }
}

/// Live state of the export panel's file size estimator (V-39).
public enum ExportEstimateState: Sendable, Equatable {
    case idle
    case estimating(previous: ExportSizeEstimate?)
    case estimated(ExportSizeEstimate)
    case noRawFiles
    case unavailable
}

/// Decimal byte formatting matching Finder (`1 MB = 1,000,000 B`) for estimates, targets, and floor notices (V-39).
public enum ExportSizeFormatter {
    /// Single-integer estimate string (`<1 KB`, `~640 KB`, `~4 MB`, `~2 GB`).
    public static func formatEstimate(bytes: Int) -> String {
        let clamped = max(0, bytes)
        if clamped < 500 {
            return "<1 KB"
        } else if clamped < 999_500 {
            let kb = max(1, Int((Double(clamped) / 1_000.0).rounded()))
            return "~\(kb) KB"
        } else if clamped < 999_500_000 {
            let mb = Int((Double(clamped) / 1_000_000.0).rounded())
            return "~\(mb) MB"
        } else {
            let gb = Int((Double(clamped) / 1_000_000_000.0).rounded())
            return "~\(gb) GB"
        }
    }

    /// Formats an estimate for display: `"~800 KB"` for one photo, or `"~800 KB per photo (~6 MB total, 7 photos)"` for a batch.
    public static func formatEstimate(_ estimate: ExportSizeEstimate) -> String {
        guard estimate.photoCount > 1 else {
            return formatEstimate(bytes: estimate.totalBytes)
        }
        let each = formatEstimate(bytes: estimate.averageBytes)
        let total = formatEstimate(bytes: estimate.totalBytes)
        return "\(each) per photo (\(total) total, \(estimate.photoCount.formatted()) photos)"
    }

    /// Clean target label without `~` (e.g. `4 MB`, `1.5 MB`, `500 KB`).
    public static func formatTarget(bytes: Int) -> String {
        let clamped = max(0, bytes)
        if clamped < 1_000 {
            return "\(clamped) B"
        } else if clamped < 1_000_000 {
            let kb = max(1, Int((Double(clamped) / 1_000.0).rounded()))
            return "\(kb) KB"
        } else {
            let mb = Double(clamped) / 1_000_000.0
            let rounded = mb.rounded()
            if abs(mb - rounded) < 0.05 {
                return "\(Int(rounded)) MB"
            }
            return String(format: "%.1f MB", mb)
        }
    }

    /// Actual file size for floor notices (e.g. `4.6 MB`, `640 KB`).
    public static func formatActual(bytes: Int) -> String {
        let clamped = max(0, bytes)
        if clamped >= 1_000_000 {
            return String(format: "%.1f MB", Double(clamped) / 1_000_000.0)
        } else if clamped >= 1_000 {
            let kb = max(1, Int((Double(clamped) / 1_000.0).rounded()))
            return "\(kb) KB"
        } else {
            return "\(clamped) B"
        }
    }
}

/// Output of ``SizeCappedSolver/solve(maxBytes:minPercent:maxPercent:toleranceFraction:isCancelled:encode:)``.
public struct SizeCappedResult: Sendable, Equatable {
    public let data: Data
    public let quality: Double
    public let hitFloor: Bool
    public let probes: Int

    public init(data: Data, quality: Double, hitFloor: Bool, probes: Int) {
        self.data = data
        self.quality = quality
        self.hitFloor = hitFloor
        self.probes = probes
    }
}

/// Finds the highest integer-percent quality whose encoded output fits within `maxBytes` via binary search (V-39).
/// Falls back to the smallest encoded output seen when even the lowest quality exceeds `maxBytes`.
public enum SizeCappedSolver {
    public static func solve(
        maxBytes: Int,
        minPercent: Int = 0,
        maxPercent: Int = 100,
        toleranceFraction: Double = 0.02,
        isCancelled: () -> Bool = { false },
        encode: (Double) throws -> Data
    ) throws -> SizeCappedResult {
        let target = max(1, maxBytes)
        let lowBound = min(max(0, minPercent), 100)
        let highBound = max(lowBound, min(100, maxPercent))

        if isCancelled() { throw CancellationError() }

        let topData = try encode(Double(highBound) / 100.0)
        var probes = 1
        if topData.count <= target {
            return SizeCappedResult(data: topData, quality: Double(highBound) / 100.0, hitFloor: false, probes: probes)
        }

        var smallest: (percent: Int, data: Data) = (highBound, topData)
        var bestFit: (percent: Int, data: Data)?
        let earlyStopFloor = Int((Double(target) * (1.0 - max(0, toleranceFraction))).rounded(.down))

        var lo = lowBound
        var hi = highBound - 1
        while lo <= hi {
            if isCancelled() { throw CancellationError() }
            let mid = lo + (hi - lo) / 2
            let data = try encode(Double(mid) / 100.0)
            probes += 1

            if data.count < smallest.data.count || (data.count == smallest.data.count && mid > smallest.percent) {
                smallest = (mid, data)
            }

            if data.count <= target {
                if bestFit == nil || mid > bestFit!.percent {
                    bestFit = (mid, data)
                }
                if data.count >= earlyStopFloor {
                    break
                }
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }

        if let fit = bestFit {
            return SizeCappedResult(data: fit.data, quality: Double(fit.percent) / 100.0, hitFloor: false, probes: probes)
        }
        return SizeCappedResult(data: smallest.data, quality: Double(smallest.percent) / 100.0, hitFloor: true, probes: probes)
    }
}
