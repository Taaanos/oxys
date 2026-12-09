/// One-based position of a photo inside the visible list (B-44).
public struct PhotoPosition: Sendable, Hashable {
    public let index: Int
    public let total: Int

    public init?(index: Int, total: Int) {
        guard total >= 1, index >= 1, index <= total else { return nil }
        self.index = index
        self.total = total
    }

    public init?(zeroBasedIndex: Int, total: Int) {
        self.init(index: zeroBasedIndex + 1, total: total)
    }

    /// Compact counter for Loupe's info strip: "42 / 318".
    public var badgeText: String { "\(index) / \(total)" }

    /// VoiceOver phrasing: "photo 42 of 318".
    public var spokenSummary: String { "photo \(index) of \(total)" }
}
