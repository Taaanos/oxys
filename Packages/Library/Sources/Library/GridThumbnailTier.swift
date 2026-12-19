import CoreGraphics

/// Pixel long-edge tiers for Grid thumbnails, keeping Retina step 3 (320 pt, 640 px) out of the 1024 px tier.
public enum GridThumbnailTier: Int, CaseIterable, Hashable, Sendable, Comparable {
    case standard = 512
    case medium = 640
    case large = 1024

    public var longEdge: Int { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Selects the smallest tier that covers `itemSize * backingScale` physical pixels without upscaling.
    public static func forDisplay(itemSize: CGFloat, backingScale: CGFloat) -> GridThumbnailTier {
        let scale = max(backingScale, 1)
        let pixels = Int((itemSize * scale).rounded(.up))
        if pixels <= Self.standard.longEdge { return .standard }
        if pixels <= Self.medium.longEdge { return .medium }
        return .large
    }

    /// Alternate tiers to display while the primary tier loads, preferring sharper cached bitmaps first.
    public var fallbackTiers: [GridThumbnailTier] {
        switch self {
        case .standard: [.medium, .large]
        case .medium: [.large, .standard]
        case .large: [.medium, .standard]
        }
    }
}
