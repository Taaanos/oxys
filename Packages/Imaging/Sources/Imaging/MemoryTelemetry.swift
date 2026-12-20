import Foundation

/// Decoded thumbnail bytes held by a single tab or window.
public struct TabThumbnailMemory: Sendable, Equatable {
    public let gridBytes: Int
    public let videoBytes: Int
    public let filmStripBytes: Int

    public init(gridBytes: Int, videoBytes: Int, filmStripBytes: Int = 0) {
        self.gridBytes = max(0, gridBytes)
        self.videoBytes = max(0, videoBytes)
        self.filmStripBytes = max(0, filmStripBytes)
    }

    public var totalBytes: Int { gridBytes + videoBytes + filmStripBytes }
}

/// Combined memory usage snapshot across the shared image budget and all open tabs' thumbnail caches.
public struct MemoryTelemetrySnapshot: Sendable, Equatable {
    public static let bytesPerMiB: Double = 1_048_576

    public let budgetBytes: Int
    public let framesBytes: Int
    public let rawBytes: Int
    public let overlaysBytes: Int
    public let gridThumbnailsBytes: Int
    public let videoThumbnailsBytes: Int
    public let filmStripThumbnailsBytes: Int
    public let tabCount: Int

    public init(
        budget: MemoryBudget.Snapshot,
        framesBytes: Int? = nil,
        rawBytes: Int? = nil,
        tabs: [TabThumbnailMemory]
    ) {
        self.budgetBytes = max(0, budget.total)
        self.framesBytes = max(0, framesBytes ?? budget.frames)
        self.rawBytes = max(0, rawBytes ?? budget.raw)
        self.overlaysBytes = max(0, budget.overlays)
        var grid = 0
        var video = 0
        var strip = 0
        for tab in tabs {
            grid += tab.gridBytes
            video += tab.videoBytes
            strip += tab.filmStripBytes
        }
        self.gridThumbnailsBytes = grid
        self.videoThumbnailsBytes = video
        self.filmStripThumbnailsBytes = strip
        self.tabCount = tabs.count
    }

    public var thumbnailsBytes: Int { gridThumbnailsBytes + videoThumbnailsBytes + filmStripThumbnailsBytes }
    public var totalCachedBytes: Int { framesBytes + rawBytes + overlaysBytes + thumbnailsBytes }

    public var budgetMB: Double { Double(budgetBytes) / Self.bytesPerMiB }
    public var framesMB: Double { Double(framesBytes) / Self.bytesPerMiB }
    public var rawMB: Double { Double(rawBytes) / Self.bytesPerMiB }
    public var overlaysMB: Double { Double(overlaysBytes) / Self.bytesPerMiB }
    public var gridThumbnailsMB: Double { Double(gridThumbnailsBytes) / Self.bytesPerMiB }
    public var videoThumbnailsMB: Double { Double(videoThumbnailsBytes) / Self.bytesPerMiB }
    public var filmStripThumbnailsMB: Double { Double(filmStripThumbnailsBytes) / Self.bytesPerMiB }
    public var totalCachedMB: Double { Double(totalCachedBytes) / Self.bytesPerMiB }

    public var logSummary: String {
        let budget = Self.formatMB(budgetMB)
        let frames = Self.formatMB(framesMB)
        let raw = Self.formatMB(rawMB)
        let overlays = Self.formatMB(overlaysMB)
        let grid = Self.formatMB(gridThumbnailsMB)
        let video = Self.formatMB(videoThumbnailsMB)
        let strip = Self.formatMB(filmStripThumbnailsMB)
        let total = Self.formatMB(totalCachedMB)
        return "budget=\(budget)MB frames=\(frames)MB raw=\(raw)MB overlays=\(overlays)MB gridThumbs=\(grid)MB videoThumbs=\(video)MB stripThumbs=\(strip)MB total=\(total)MB tabs=\(tabCount)"
    }

    private static func formatMB(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }
}

/// Guidance classification for the user's configured Loupe frame cache budget.
public enum FrameCacheBudgetGuidance: Sendable, Equatable {
    case automatic
    case withinTypicalRange
    case aboveTypicalCullingBenefit
    case exceedsHalfPhysicalMemory

    public static let typicalCullingFloorMB = 2048
    public static let typicalCullingCeilingMB = 4096

    public static func automaticBudgetBytes(physicalMemoryBytes: UInt64) -> Int {
        Int(min(UInt64(2) << 30, physicalMemoryBytes / 4))
    }

    public static func classify(configuredMB: Int, physicalMemoryBytes: UInt64) -> Self {
        if configuredMB <= 0 {
            return .automatic
        }
        let halfPhysicalMB = Int((physicalMemoryBytes >> 20) / 2)
        if halfPhysicalMB > 0 && configuredMB > halfPhysicalMB {
            return .exceedsHalfPhysicalMemory
        }
        if configuredMB > typicalCullingCeilingMB {
            return .aboveTypicalCullingBenefit
        }
        return .withinTypicalRange
    }
}

/// Dynamic RAM budget policy for decoded Grid thumbnails, scaled to physical memory and clamped.
public enum GridThumbnailBudget: Sendable {
    public static let minimumBytes = 128 << 20
    public static let maximumBytes = 1 << 30
    public static let physicalMemoryDivisor: UInt64 = 32

    public static func automaticBytes(physicalMemoryBytes: UInt64) -> Int {
        let scaled = physicalMemoryBytes / physicalMemoryDivisor
        let clamped = min(UInt64(maximumBytes), max(UInt64(minimumBytes), scaled))
        return Int(clamped)
    }
}
