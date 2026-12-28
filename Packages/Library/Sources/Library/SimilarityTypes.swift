import Foundation

/// Clamped cosine similarity threshold with calibrated presets from B-58 (`ADR-020`).
public struct SimilarityThreshold: Hashable, Comparable, Sendable, Codable {
    public static let minimum: Float = 0.65
    public static let maximum: Float = 0.99

    public static let tight = SimilarityThreshold(0.90)
    public static let balanced = SimilarityThreshold(0.84)
    public static let loose = SimilarityThreshold(0.78)
    public static let `default`: SimilarityThreshold = .balanced

    public enum Preset: String, CaseIterable, Hashable, Sendable, Codable {
        case tight
        case balanced
        case loose
        case custom

        public var title: String {
            switch self {
            case .tight: "Tight"
            case .balanced: "Balanced"
            case .loose: "Loose"
            case .custom: "Custom"
            }
        }
    }

    public let rawValue: Float

    public init(_ rawValue: Float) {
        self.rawValue = Self.clamp(rawValue)
    }

    public static func custom(_ value: Float) -> SimilarityThreshold {
        SimilarityThreshold(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(Float.self)
        self.init(raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Quantized `Float16` threshold for exact comparisons against `SimilarityEdge.similarity`.
    public var halfValue: Float16 { Float16(rawValue) }

    public var preset: Preset {
        let epsilon: Float = 1e-4
        if abs(rawValue - Self.tight.rawValue) <= epsilon { return .tight }
        if abs(rawValue - Self.balanced.rawValue) <= epsilon { return .balanced }
        if abs(rawValue - Self.loose.rawValue) <= epsilon { return .loose }
        return .custom
    }

    public var percentage: Int {
        Int((rawValue * 100).rounded())
    }

    public var title: String {
        switch preset {
        case .tight, .balanced, .loose: "\(preset.title) · \(percentage)%"
        case .custom: "\(percentage)%"
        }
    }

    public static func < (lhs: SimilarityThreshold, rhs: SimilarityThreshold) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    private static func clamp(_ value: Float) -> Float {
        guard value.isFinite else { return balanced.rawValue }
        return min(max(value, minimum), maximum)
    }
}

/// Controls whether similarity matching considers all pairs or only pairs inside a capture-time window.
public enum SimilarityMatchMode: Hashable, Sendable, Codable {
    case anywhere
    case nearby(windowSeconds: TimeInterval)

    public static let defaultNearbyWindowSeconds: TimeInterval = 300
    public static let defaultNearby: SimilarityMatchMode = .nearby(windowSeconds: defaultNearbyWindowSeconds)

    public var windowSeconds: TimeInterval? {
        switch self {
        case .anywhere: nil
        case .nearby(let windowSeconds): windowSeconds
        }
    }

    public var title: String {
        switch self {
        case .anywhere: "Anywhere"
        case .nearby: "Nearby"
        }
    }
}

/// Minimal immutable photo identity and timestamp snapshot used for deterministic similarity clustering.
public struct SimilarityItem: Hashable, Sendable {
    public let url: URL
    public let captureTime: Date?
    public let modificationDate: Date

    public var name: String { url.lastPathComponent }
    public var sortDate: Date { captureTime ?? modificationDate }

    public init(url: URL, captureTime: Date?, modificationDate: Date) {
        self.url = url
        self.captureTime = captureTime
        self.modificationDate = modificationDate
    }

    public init(photo: Photo) {
        self.init(
            url: photo.url,
            captureTime: photo.captureTime,
            modificationDate: photo.modificationDate
        )
    }

    /// Mirrors `Photo.isOrderedBefore`: capture/sort date, numeric filename, then full path.
    public static func isOrderedBefore(_ a: SimilarityItem, _ b: SimilarityItem) -> Bool {
        if a.sortDate != b.sortDate { return a.sortDate < b.sortDate }
        let nameOrder = a.name.localizedStandardCompare(b.name)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
    }
}

/// One non-chaining visual similarity group anchored by its earliest capture-time member.
public struct SimilarityGroup: Identifiable, Hashable, Sendable {
    public let id: Int
    public let anchorURL: URL
    public let memberURLs: [URL]
    public let minSimilarity: Float

    public init(id: Int, anchorURL: URL, memberURLs: [URL], minSimilarity: Float) {
        self.id = id
        self.anchorURL = anchorURL
        self.memberURLs = memberURLs
        self.minSimilarity = minSimilarity
    }
}
