import Foundation

/// How much metadata sits on the image in Loupe and Compare (M-18). The histogram is independent (`⇧I`).
public enum InfoLevel: Int, CaseIterable, Comparable, Sendable {
    case off = 0
    case name = 1
    case exif = 2

    public static let defaultLevel: InfoLevel = .name

    /// Restores a stored raw value, matching legacy UserDefaults behavior: missing -> `.name`, out-of-range -> `.exif`.
    public static func fromStoredRawValue(_ rawValue: Int?) -> InfoLevel {
        guard let rawValue else { return .defaultLevel }
        return InfoLevel(rawValue: rawValue) ?? .exif
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var next: Self { Self(rawValue: rawValue + 1) ?? .off }
    public var showsInfoStrip: Bool { self != .off }
    public var showsExif: Bool { self >= .exif }

    public var title: String {
        switch self {
        case .off: "Off"
        case .name: "Filename"
        case .exif: "EXIF"
        }
    }

    public var spoken: String {
        switch self {
        case .off: "Info off"
        case .name: "Filename and rating"
        case .exif: "Filename, rating, and EXIF"
        }
    }
}

/// Which pixel buffer an overlay analyzes.
public enum OverlayPixelSource: Equatable, CaseIterable, Sendable {
    case file
    case cameraJPEG
    case preview
    case raw

    public init(showsRaw: Bool, isPair: Bool, developed: Bool) {
        if !showsRaw {
            self = isPair ? .cameraJPEG : .file
        } else {
            self = developed ? .raw : .preview
        }
    }

    public var title: String {
        switch self {
        case .file: "File"
        case .cameraJPEG: "Camera JPEG"
        case .preview: "Preview"
        case .raw: "RAW"
        }
    }
}

/// Focus peaking overlay state (V-06).
public enum PeakingState: Equatable, Sendable {
    case off(mode: PeakingMode)
    case on(mode: PeakingMode)

    public var isOn: Bool {
        switch self {
        case .off: false
        case .on: true
        }
    }

    public var mode: PeakingMode {
        switch self {
        case .off(let mode), .on(let mode): mode
        }
    }
}

/// What the focus peaking badge over the canvas says: the mode and which pixels were analyzed.
public struct PeakingLabel: Equatable, Sendable {
    public let mode: PeakingMode
    public let source: OverlayPixelSource

    public init(mode: PeakingMode, source: OverlayPixelSource) {
        self.mode = mode
        self.source = source
    }

    public var text: String { "Peaking: \(mode.title) · \(source.title)" }
    public var spoken: String { "Focus peaking, \(mode.title), on the \(source.title.lowercased())" }
}

/// What the clipping readout over the canvas says: one row per active clipping overlay and which pixels were analyzed.
public struct ClippingLabel: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let title: String
        public let value: String
        public let symbol: String

        public init(title: String, value: String, symbol: String) {
            self.title = title
            self.value = value
            self.symbol = symbol
        }
    }

    public let rows: [Row]
    public let source: OverlayPixelSource

    public init(rows: [Row], source: OverlayPixelSource) {
        self.rows = rows
        self.source = source
    }

    public var spoken: String {
        "Clipping, " + rows.map { "\($0.title) \($0.value)" }.joined(separator: ", ") + ", on the \(source.title.lowercased())"
    }
}

/// Pure presentation state and label builders for Loupe and Compare overlays (V-06, V-07, M-18).
public struct LoupeOverlayState: Equatable, Sendable {
    public private(set) var infoLevel: InfoLevel
    public private(set) var peaking: PeakingState
    public private(set) var clippingMarks: ClippingMarks

    public init(
        infoLevel: InfoLevel = .defaultLevel,
        peaking: PeakingState = .off(mode: .edges),
        clippingMarks: ClippingMarks = []
    ) {
        self.infoLevel = infoLevel
        self.peaking = peaking
        self.clippingMarks = clippingMarks
    }

    // MARK: Info level

    public var showExif: Bool { infoLevel.showsExif }
    public var showInfoStrip: Bool { infoLevel.showsInfoStrip }

    @discardableResult
    public mutating func cycleInfo() -> String {
        infoLevel = infoLevel.next
        return infoLevel.spoken
    }

    @discardableResult
    public mutating func setInfoLevel(_ level: InfoLevel) -> String {
        infoLevel = level
        return level.spoken
    }

    // MARK: Focus peaking

    public var peakingOn: Bool { peaking.isOn }
    public var peakingMode: PeakingMode { peaking.mode }

    @discardableResult
    public mutating func togglePeaking() -> String {
        switch peaking {
        case .off(let mode):
            peaking = .on(mode: mode)
            return "Focus peaking on, \(mode.title)"
        case .on(let mode):
            peaking = .off(mode: mode)
            return "Focus peaking off"
        }
    }

    @discardableResult
    public mutating func switchPeakingMode() -> String {
        setPeakingMode(peakingMode.other)
    }

    @discardableResult
    public mutating func setPeakingMode(_ mode: PeakingMode) -> String {
        peaking = .on(mode: mode)
        return "Focus peaking on, \(mode.title)"
    }

    public mutating func syncPeakingMode(_ mode: PeakingMode) {
        switch peaking {
        case .off: peaking = .off(mode: mode)
        case .on: peaking = .on(mode: mode)
        }
    }

    public func peakingStyle(configured: () -> PeakingStyle) -> PeakingStyle? {
        guard case .on(let mode) = peaking else { return nil }
        var style = configured()
        style.mode = mode
        return style
    }

    public func peakingLabel(for source: OverlayPixelSource?) -> PeakingLabel? {
        guard case .on(let mode) = peaking, let source else { return nil }
        return PeakingLabel(mode: mode, source: source)
    }

    // MARK: Clipping

    public var highlightsOn: Bool { clippingMarks.contains(.highlights) }
    public var shadowsOn: Bool { clippingMarks.contains(.shadows) }
    public var isClippingOn: Bool { !clippingMarks.isEmpty }

    public mutating func toggleHighlights() {
        if clippingMarks.contains(.highlights) {
            clippingMarks.remove(.highlights)
        } else {
            clippingMarks.insert(.highlights)
        }
    }

    public mutating func toggleShadows() {
        if clippingMarks.contains(.shadows) {
            clippingMarks.remove(.shadows)
        } else {
            clippingMarks.insert(.shadows)
        }
    }

    public func highlightsAnnouncement(stats: ClippingStats?) -> String {
        Self.clippingPhrase("Highlight clipping", on: highlightsOn, stats: stats?.highlightText)
    }

    public func shadowsAnnouncement(stats: ClippingStats?) -> String {
        Self.clippingPhrase("Shadow clipping", on: shadowsOn, stats: stats?.shadowText)
    }

    public func clippingStyle(thresholds: ClippingThresholds, pattern: Bool) -> ClippingStyle? {
        guard !clippingMarks.isEmpty else { return nil }
        return ClippingStyle(marks: clippingMarks, thresholds: thresholds, pattern: pattern)
    }

    public func clippingLabel(for source: OverlayPixelSource?, stats: ClippingStats?) -> ClippingLabel? {
        guard !clippingMarks.isEmpty, let source, let stats else { return nil }
        var rows: [ClippingLabel.Row] = []
        if highlightsOn {
            rows.append(.init(title: "Highlights", value: stats.highlightText, symbol: "sun.max.fill"))
        }
        if shadowsOn {
            rows.append(.init(title: "Shadows", value: stats.shadowText, symbol: "moon.fill"))
        }
        return ClippingLabel(rows: rows, source: source)
    }

    public static func clippingPhrase(_ name: String, on: Bool, stats: String?) -> String {
        on ? "\(name) on" + (stats.map { ", \($0) of the frame" } ?? "") : "\(name) off"
    }
}
