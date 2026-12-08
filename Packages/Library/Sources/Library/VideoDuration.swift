import Foundation

/// Validated video duration value object for Grid badges and VoiceOver labels (ADR-017).
public struct VideoDuration: Sendable, Hashable, Comparable {
    public let seconds: Double
    public let totalSeconds: Int

    public init?(seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        self.seconds = seconds
        self.totalSeconds = Int(seconds.rounded())
    }

    public var badgeText: String {
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return "\(hours):\(Self.twoDigits(minutes)):\(Self.twoDigits(secs))"
        }
        return "\(minutes):\(Self.twoDigits(secs))"
    }

    public var spokenSummary: String {
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append(hours == 1 ? "1 hour" : "\(hours) hours")
        }
        if minutes > 0 {
            parts.append(minutes == 1 ? "1 minute" : "\(minutes) minutes")
        }
        if secs > 0 || parts.isEmpty {
            parts.append(secs == 1 ? "1 second" : "\(secs) seconds")
        }
        return parts.joined(separator: " ")
    }

    public static func < (lhs: VideoDuration, rhs: VideoDuration) -> Bool {
        lhs.seconds < rhs.seconds
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
