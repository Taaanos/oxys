import Foundation

/// Time units for rolling consecutive-gap stacking.
public enum StackTimeUnit: String, Sendable, Hashable, CaseIterable, Codable {
    case milliseconds = "ms"
    case seconds = "s"
    case minutes = "min"
    case hours = "hr"
    case days = "days"

    public static let minimumSeconds: TimeInterval = 0.001
    public static let maximumSeconds: TimeInterval = 365 * 86_400

    public var secondsMultiplier: TimeInterval {
        switch self {
        case .milliseconds: 0.001
        case .seconds: 1
        case .minutes: 60
        case .hours: 3_600
        case .days: 86_400
        }
    }

    public var pickerTitle: String {
        switch self {
        case .milliseconds: "ms"
        case .seconds: "s"
        case .minutes: "min"
        case .hours: "hr"
        case .days: "days"
        }
    }

    public var minimumValue: Double { Self.minimumSeconds / secondsMultiplier }
    public var maximumValue: Double { Self.maximumSeconds / secondsMultiplier }

    /// Clamps a user-entered value to a finite positive duration in `[1 ms, 365 days]`.
    public func clampedValue(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 1 }
        return min(max(value, minimumValue), maximumValue)
    }

    public func clampedSeconds(for value: Double) -> TimeInterval {
        clampedValue(value) * secondsMultiplier
    }

    public func formattedTitle(for value: Double) -> String {
        let clamped = clampedValue(value)
        let number = Self.formatNumber(clamped)
        let unitLabel = (self == .days && clamped == 1) ? "day" : pickerTitle
        return "\(number) \(unitLabel)"
    }

    private static func formatNumber(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return String(Int(rounded))
        }
        var text = String(format: "%.3f", rounded)
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        return text
    }
}

/// Explicit state machine for how photos are grouped into stacks.
///
/// The default is 1 second because cameras that omit EXIF sub-seconds (for example Leica) write whole-second
/// timestamps only; any shorter default splits every burst from those bodies.
public enum StackRule: Sendable, Hashable, Codable {
    case off
    case gap(value: Double, unit: StackTimeUnit)
    case calendarDay

    public static let defaultRule: StackRule = .gap(value: 1, unit: .seconds)

    public enum Preset: String, Sendable, Hashable, CaseIterable {
        case off
        case halfSecond
        case oneSecond
        case twoSeconds
        case fiveSeconds
        case calendarDay
        case custom

        public var title: String {
            switch self {
            case .off: "Off"
            case .halfSecond: "0.5 s"
            case .oneSecond: "1 s"
            case .twoSeconds: "2 s"
            case .fiveSeconds: "5 s"
            case .calendarDay: "Calendar Day"
            case .custom: "Custom…"
            }
        }
    }

    public var isEnabled: Bool {
        if case .off = self { false } else { true }
    }

    /// Rolling gap threshold in seconds, or nil for `.off` and `.calendarDay`.
    public var gapSeconds: TimeInterval? {
        switch self {
        case .off, .calendarDay: nil
        case .gap(let value, let unit): unit.clampedSeconds(for: value)
        }
    }

    public var preset: Preset {
        switch self {
        case .off: return .off
        case .calendarDay: return .calendarDay
        case .gap(let value, let unit):
            if unit == .seconds {
                switch value {
                case 0.5: return .halfSecond
                case 1: return .oneSecond
                case 2: return .twoSeconds
                case 5: return .fiveSeconds
                default: return .custom
                }
            }
            return .custom
        }
    }

    public static func from(preset: Preset, customValue: Double, customUnit: StackTimeUnit) -> StackRule {
        switch preset {
        case .off: .off
        case .halfSecond: .gap(value: 0.5, unit: .seconds)
        case .oneSecond: .gap(value: 1, unit: .seconds)
        case .twoSeconds: .gap(value: 2, unit: .seconds)
        case .fiveSeconds: .gap(value: 5, unit: .seconds)
        case .calendarDay: .calendarDay
        case .custom: .gap(value: customUnit.clampedValue(customValue), unit: customUnit)
        }
    }

    public var title: String {
        switch self {
        case .off: "Off"
        case .calendarDay: "Calendar Day"
        case .gap(let value, let unit): unit.formattedTitle(for: value)
        }
    }

    /// Compact string encoding for UserDefaults. Decodes both the current format and legacy `BurstGap` values.
    public var storageValue: String {
        switch self {
        case .off: "off"
        case .calendarDay: "calendarDay"
        case .gap(let value, let unit): "gap:\(unit.clampedValue(value)):\(unit.rawValue)"
        }
    }

    public init?(storageValue: String) {
        switch storageValue {
        case "off":
            self = .off
        case "calendarDay":
            self = .calendarDay
        case "0.5":
            self = .gap(value: 0.5, unit: .seconds)
        case "1":
            self = .gap(value: 1, unit: .seconds)
        case "2":
            self = .gap(value: 2, unit: .seconds)
        default:
            let parts = storageValue.split(separator: ":")
            guard parts.count == 3, parts[0] == "gap",
                  let rawValue = Double(parts[1]), rawValue.isFinite, rawValue > 0,
                  let unit = StackTimeUnit(rawValue: String(parts[2])) else { return nil }
            self = .gap(value: unit.clampedValue(rawValue), unit: unit)
        }
    }
}

/// One photo's place inside a multi-frame burst (two or more frames).
public struct BurstMember: Sendable, Hashable {
    /// Zero-based identifier of the burst in capture-time order.
    public let burstID: Int
    /// Zero-based position of this frame inside its burst.
    public let position: Int
    /// Total frames in this burst (always at least 2).
    public let count: Int

    public init(burstID: Int, position: Int, count: Int) {
        self.burstID = burstID
        self.position = position
        self.count = count
    }

    /// Compact label for the info strip: "Stack 3/7".
    public var badgeText: String { "Stack \(position + 1)/\(count)" }

    /// VoiceOver phrasing: "stack 3 of 7".
    public var spokenSummary: String { "stack \(position + 1) of \(count)" }
}

/// Visual connection information for one displayed cell in a chronological list (Film Strip or Grid).
public struct BurstMark: Sendable, Equatable {
    public let burstID: Int
    /// True when the immediately preceding visible cell belongs to the same burst.
    public let connectsPrevious: Bool
    /// True when the immediately following visible cell belongs to the same burst.
    public let connectsNext: Bool
    public let position: Int
    public let count: Int

    public init(burstID: Int, connectsPrevious: Bool, connectsNext: Bool, position: Int, count: Int) {
        self.burstID = burstID
        self.connectsPrevious = connectsPrevious
        self.connectsNext = connectsNext
        self.position = position
        self.count = count
    }

    /// A connecting band only draws when at least two members of the burst are adjacent in the visible list.
    public var isConnected: Bool { connectsPrevious || connectsNext }
}

/// Explicit state machine for collapsed and expanded bursts in Grid.
public struct BurstExpansionState: Sendable, Equatable {
    public enum DefaultMode: String, Sendable, Equatable, Codable {
        case expanded
        case collapsed
    }

    private var storage: ExpansionState<Int>

    public var defaultMode: DefaultMode { storage.defaultExpanded ? .expanded : .collapsed }
    /// Burst IDs whose state differs from `defaultMode`.
    public var overrides: Set<Int> { storage.overrides }

    public init(defaultMode: DefaultMode = .expanded, overrides: Set<Int> = []) {
        self.storage = ExpansionState(defaultExpanded: defaultMode == .expanded, overrides: overrides)
    }

    public func isCollapsed(_ burstID: Int) -> Bool {
        storage.isCollapsed(burstID)
    }

    public func areAllCollapsed(in burstIDs: Set<Int>) -> Bool {
        storage.areAllCollapsed(in: burstIDs)
    }

    public mutating func toggle(_ burstID: Int) {
        storage.toggle(burstID)
    }

    public mutating func setExpanded(_ burstID: Int) {
        storage.setExpanded(burstID)
    }

    public mutating func setCollapsed(_ burstID: Int) {
        storage.setCollapsed(burstID)
    }

    public mutating func setAll(_ mode: DefaultMode) {
        storage.setAll(expanded: mode == .expanded)
    }

    @discardableResult
    public mutating func toggleAll(in burstIDs: Set<Int>) -> DefaultMode {
        let next: DefaultMode = areAllCollapsed(in: burstIDs) ? .expanded : .collapsed
        setAll(next)
        return next
    }

    public mutating func resetOverrides() {
        storage.resetOverrides()
    }
}

/// How a Grid cell participates in a multi-frame burst.
public enum BurstCellState: Sendable, Equatable {
    /// One stacked tile representing `count` frames (always at least 2) of `burstID`.
    case collapsed(burstID: Int, count: Int, memberURLs: [URL])
    /// One frame inside an expanded multi-frame burst run.
    case expanded(burstID: Int, count: Int, isFirst: Bool, isLast: Bool)

    public var burstID: Int {
        switch self {
        case .collapsed(let id, _, _), .expanded(let id, _, _, _): id
        }
    }

    public var count: Int {
        switch self {
        case .collapsed(_, let count, _), .expanded(_, let count, _, _): count
        }
    }

    public var isCollapsed: Bool {
        if case .collapsed = self { true } else { false }
    }
}

/// One cell shown in Grid after folding collapsed bursts into their cover photo.
public struct BurstGridEntry: Sendable, Equatable {
    public let photo: Photo
    public let burst: BurstCellState?
    public let livePhoto: LivePhotoCellState?

    public init(photo: Photo, burst: BurstCellState?, livePhoto: LivePhotoCellState? = nil) {
        self.photo = photo
        self.burst = burst
        self.livePhoto = livePhoto
    }

    public func contains(_ url: URL) -> Bool {
        if photo.url == url { return true }
        if case .collapsed(_, _, let memberURLs) = burst {
            return memberURLs.contains(url)
        }
        return false
    }
}

/// One horizontal connecting band segment behind adjacent burst thumbnails, in collection-view document coordinates.
public struct BurstBandSegment: Sendable, Equatable {
    public let rect: CGRect
    public let roundLeading: Bool
    public let roundTrailing: Bool
    public let dimmed: Bool
    public let radius: CGFloat

    public init(rect: CGRect, roundLeading: Bool, roundTrailing: Bool, dimmed: Bool, radius: CGFloat) {
        self.rect = rect
        self.roundLeading = roundLeading
        self.roundTrailing = roundTrailing
        self.dimmed = dimmed
        self.radius = radius
    }
}

/// Outcome of deciding which sibling frames to reject when keeping one or more photos in a burst.
public struct RejectRestResult: Sendable, Equatable {
    /// Sibling URLs that were unstarred and unrejected, ready to be rejected.
    public let rejected: [URL]
    /// Sibling frames preserved because they already carry a star rating (1–5).
    public let keptStarredCount: Int
    /// Sibling frames that were already rejected.
    public let alreadyRejectedCount: Int

    public static let empty = RejectRestResult(rejected: [], keptStarredCount: 0, alreadyRejectedCount: 0)

    public init(rejected: [URL], keptStarredCount: Int, alreadyRejectedCount: Int) {
        self.rejected = rejected
        self.keptStarredCount = keptStarredCount
        self.alreadyRejectedCount = alreadyRejectedCount
    }

    /// Unstarred sibling count at or above which the UI asks for confirmation before rejecting.
    public static let confirmationThreshold = 25

    public var requiresConfirmation: Bool { rejected.count >= Self.confirmationThreshold }

    /// Human-readable confirmation phrase for the HUD and VoiceOver.
    public var summary: String {
        if rejected.isEmpty {
            if keptStarredCount > 0 {
                return "No unstarred frames left in stack (\(keptStarredCount) starred kept)"
            }
            return "All other frames in stack already rejected"
        }
        let base = rejected.count == 1 ? "Rejected 1 frame in stack" : "Rejected \(rejected.count) frames in stack"
        return keptStarredCount > 0 ? "\(base) (\(keptStarredCount) starred kept)" : base
    }
}

/// Whether stacks in a multi-folder view group photos across all folders or stay within each folder.
public enum BurstScope: String, Sendable, Hashable, CaseIterable, Codable {
    case acrossFolders
    case perFolder

    public var title: String {
        switch self {
        case .acrossFolders: "Across Merged Folders"
        case .perFolder: "Within Each Folder"
        }
    }
}

/// Pure, zero-AI burst grouping over EXIF capture times.
public enum BurstGrouping {
    /// Sub-millisecond tolerance for `Date.timeIntervalSince`: IEEE 754 `Double` ULP at modern epoch (~8e8 s) is
    /// ~1.2e-7 s, so exact 1.000 s or 0.500 s gaps could otherwise measure slightly above the threshold.
    private static let timeEpsilon: TimeInterval = 1e-4

    /// Groups photos according to `rule` and `scope`. Only stacks of two or more frames are returned.
    ///
    /// Photos without an EXIF `captureTime` are never grouped (file modification times are never used, because
    /// bulk copies share timestamps).
    public static func members(
        in photos: [Photo],
        rule: StackRule,
        scope: BurstScope = .acrossFolders,
        calendar: Calendar = .current
    ) -> [URL: BurstMember] {
        switch rule {
        case .off:
            return [:]
        case .gap(let value, let unit):
            return members(in: photos, gapSeconds: unit.clampedSeconds(for: value), scope: scope)
        case .calendarDay:
            return calendarDayMembers(in: photos, scope: scope, calendar: calendar)
        }
    }

    /// Groups photos that share the same calendar day in `calendar`, ordered by EXIF capture time.
    private static func calendarDayMembers(
        in photos: [Photo],
        scope: BurstScope,
        calendar: Calendar
    ) -> [URL: BurstMember] {
        func dayKey(_ date: Date) -> DateComponents {
            calendar.dateComponents([.era, .year, .month, .day], from: date)
        }

        return groupPartitions(in: photos, scope: scope) { stamped in
            var groups: [[Photo]] = []
            var current: [Photo] = [stamped[0].photo]
            var currentDay = dayKey(stamped[0].time)

            for item in stamped.dropFirst() {
                let day = dayKey(item.time)
                if day == currentDay {
                    current.append(item.photo)
                } else {
                    if current.count >= 2 { groups.append(current) }
                    current = [item.photo]
                    currentDay = day
                }
            }
            if current.count >= 2 { groups.append(current) }
            return groups
        }
    }

    /// Groups consecutive photos whose EXIF `captureTime` values are at most `gapSeconds` apart.
    ///
    /// Photos without an EXIF `captureTime` are never grouped (file modification times are never used, because
    /// bulk copies share timestamps). Only bursts of two or more frames are returned.
    public static func members(
        in photos: [Photo],
        gapSeconds: TimeInterval,
        scope: BurstScope = .acrossFolders
    ) -> [URL: BurstMember] {
        guard gapSeconds > 0 else { return [:] }
        return groupPartitions(in: photos, scope: scope) { stamped in
            var groups: [[Photo]] = []
            var current: [Photo] = [stamped[0].photo]
            var previousTime = stamped[0].time

            for item in stamped.dropFirst() {
                let delta = item.time.timeIntervalSince(previousTime)
                if delta >= -timeEpsilon, delta <= gapSeconds + timeEpsilon {
                    current.append(item.photo)
                } else {
                    if current.count >= 2 { groups.append(current) }
                    current = [item.photo]
                }
                previousTime = item.time
            }
            if current.count >= 2 { groups.append(current) }
            return groups
        }
    }

    private static func groupPartitions(
        in photos: [Photo],
        scope: BurstScope,
        buildGroups: ([(photo: Photo, time: Date)]) -> [[Photo]]
    ) -> [URL: BurstMember] {
        guard photos.count >= 2 else { return [:] }
        let stamped: [(photo: Photo, time: Date)] = photos.compactMap { photo in
            guard let time = photo.captureTime else { return nil }
            return (photo, time)
        }.sorted { Photo.isOrderedBefore($0.photo, $1.photo) }
        guard stamped.count >= 2 else { return [:] }

        let groups: [[Photo]]
        switch scope {
        case .acrossFolders:
            groups = buildGroups(stamped)
        case .perFolder:
            let byFolder = Dictionary(grouping: stamped, by: { $0.photo.folderURL })
            var perFolderGroups: [[Photo]] = []
            for items in byFolder.values where items.count >= 2 {
                perFolderGroups.append(contentsOf: buildGroups(items))
            }
            perFolderGroups.sort { lhs, rhs in
                guard let firstL = lhs.first, let firstR = rhs.first else { return false }
                return Photo.isOrderedBefore(firstL, firstR)
            }
            groups = perFolderGroups
        }

        var result: [URL: BurstMember] = [:]
        for (burstID, group) in groups.enumerated() {
            for (position, photo) in group.enumerated() {
                result[photo.url] = BurstMember(burstID: burstID, position: position, count: group.count)
            }
        }
        return result
    }

    /// Computes per-cell burst marks for `displayed` photos. Returns `nil` for cells outside a multi-frame burst.
    public static func marks(for displayed: [Photo], members: [URL: BurstMember]) -> [BurstMark?] {
        guard !displayed.isEmpty, !members.isEmpty else { return Array(repeating: nil, count: displayed.count) }
        return displayed.indices.map { i in
            guard let member = members[displayed[i].url] else { return nil }
            let prevSame = i > 0 && members[displayed[i - 1].url]?.burstID == member.burstID
            let nextSame = i + 1 < displayed.count && members[displayed[i + 1].url]?.burstID == member.burstID
            return BurstMark(burstID: member.burstID, connectsPrevious: prevSame, connectsNext: nextSame,
                             position: member.position, count: member.count)
        }
    }

    /// Selects the cover photo for a collapsed burst run: highest star rating first (earliest on ties),
    /// otherwise the first photo in the run.
    public static func coverPhoto(in run: ArraySlice<Photo>) -> Photo {
        var best = run[run.startIndex]
        var bestStars = best.decision.stars
        for photo in run.dropFirst() {
            let stars = photo.decision.stars
            if stars > bestStars {
                best = photo
                bestStars = stars
            }
        }
        return best
    }

    /// Projects `displayed` photos into Grid cells, folding each collapsed multi-frame burst run into its cover photo.
    /// Singletons and bursts narrowed to one visible frame remain plain cells with `burst == nil`.
    public static func gridEntries(from displayed: [Photo], members: [URL: BurstMember],
                                   expansion: BurstExpansionState) -> [BurstGridEntry] {
        guard !displayed.isEmpty else { return [] }
        guard !members.isEmpty else {
            return displayed.map { BurstGridEntry(photo: $0, burst: nil) }
        }
        var entries: [BurstGridEntry] = []
        entries.reserveCapacity(displayed.count)
        var i = 0
        while i < displayed.count {
            guard let member = members[displayed[i].url] else {
                entries.append(BurstGridEntry(photo: displayed[i], burst: nil))
                i += 1
                continue
            }
            let burstID = member.burstID
            var end = i
            while end + 1 < displayed.count, members[displayed[end + 1].url]?.burstID == burstID {
                end += 1
            }
            let runCount = end - i + 1
            if runCount == 1 {
                entries.append(BurstGridEntry(photo: displayed[i], burst: nil))
            } else if expansion.isCollapsed(burstID) {
                let slice = displayed[i...end]
                let cover = coverPhoto(in: slice)
                entries.append(BurstGridEntry(photo: cover,
                                              burst: .collapsed(burstID: burstID, count: runCount,
                                                                memberURLs: slice.map(\.url))))
            } else {
                for j in i...end {
                    entries.append(BurstGridEntry(photo: displayed[j],
                                                  burst: .expanded(burstID: burstID, count: runCount,
                                                                   isFirst: j == i, isLast: j == end)))
                }
            }
            i = end + 1
        }
        return entries
    }

    /// Resolves `currentURL` to the displayed Grid cell's photo URL when `currentURL` is a hidden frame
    /// inside a collapsed stack. Returns `currentURL` unchanged if it already matches a displayed cell or is absent.
    public static func gridCoverURL(for currentURL: URL?, in entries: [BurstGridEntry]) -> URL? {
        guard let currentURL else { return nil }
        guard let entry = entries.first(where: { $0.contains(currentURL) }) else { return currentURL }
        return entry.photo.url
    }

    /// Returns all visible frames belonging to the same burst as `url`, in `displayed` order,
    /// or an empty array when `url` is not in a multi-frame visible burst.
    public static func burstPhotos(for url: URL, in displayed: [Photo], members: [URL: BurstMember]) -> [Photo] {
        guard let member = members[url] else { return [] }
        let burstID = member.burstID
        let matching = displayed.filter { members[$0.url]?.burstID == burstID }
        return matching.count >= 2 ? matching : []
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) burst in `entries`,
    /// supporting both collapsed single-tile bursts and expanded multi-tile bursts.
    public static func stepInGrid(entries: [BurstGridEntry], current: Int, direction: Int) -> Int {
        guard !entries.isEmpty, direction != 0 else { return current }
        let clamped = min(max(current, 0), entries.count - 1)

        func burstRun(containing index: Int) -> ClosedRange<Int>? {
            guard let state = entries[index].burst else { return nil }
            let id = state.burstID
            var start = index
            while start > 0, entries[start - 1].burst?.burstID == id { start -= 1 }
            var end = index
            while end + 1 < entries.count, entries[end + 1].burst?.burstID == id { end += 1 }
            return start...end
        }

        if direction > 0 {
            var cursor = (burstRun(containing: clamped)?.upperBound ?? clamped) + 1
            while cursor < entries.count {
                if let run = burstRun(containing: cursor) { return run.lowerBound }
                cursor += 1
            }
            return clamped
        } else {
            var cursor: Int
            if let currentRun = burstRun(containing: clamped) {
                if currentRun.lowerBound < clamped { return currentRun.lowerBound }
                cursor = currentRun.lowerBound - 1
            } else {
                cursor = clamped - 1
            }
            while cursor >= 0 {
                if let run = burstRun(containing: cursor) { return run.lowerBound }
                cursor -= 1
            }
            return clamped
        }
    }

    /// Target index for jumping to the next (`direction > 0`) or previous (`direction < 0`) multi-frame burst in `displayed`.
    ///
    /// - Singletons (photos outside a burst, or bursts reduced by a filter to a single visible frame) are skipped.
    /// - Forward: skips any remaining frames of the current burst and any singletons, landing on the first frame of
    ///   the next visible multi-frame burst (or staying on `current` if there is no later burst).
    /// - Backward: jumps to the first frame of the current multi-frame burst if past it; otherwise skips preceding
    ///   singletons and lands on the first frame of the previous visible multi-frame burst (or stays on `current`).
    /// - `avoiding`: optional URL already shown on the other pane in Compare; never lands on that URL.
    public static func step(in displayed: [Photo], current: Int, direction: Int,
                            members: [URL: BurstMember], avoiding blockedURL: URL? = nil) -> Int {
        guard !displayed.isEmpty, direction != 0 else { return current }
        let clamped = min(max(current, 0), displayed.count - 1)

        func burstID(at index: Int) -> Int? {
            members[displayed[index].url]?.burstID
        }
        func burstRun(containing index: Int) -> ClosedRange<Int>? {
            guard let id = burstID(at: index) else { return nil }
            var start = index
            while start > 0, burstID(at: start - 1) == id { start -= 1 }
            var end = index
            while end + 1 < displayed.count, burstID(at: end + 1) == id { end += 1 }
            return end > start ? start...end : nil
        }
        func isBlocked(_ index: Int) -> Bool {
            blockedURL.map { displayed[index].url == $0 } ?? false
        }
        func firstUnblocked(in range: Range<Int>) -> Int? {
            for i in range where !isBlocked(i) { return i }
            return nil
        }

        if direction > 0 {
            var cursor = (burstRun(containing: clamped)?.upperBound ?? clamped) + 1
            while cursor < displayed.count {
                if let run = burstRun(containing: cursor) {
                    if let target = firstUnblocked(in: run.lowerBound..<(run.upperBound + 1)) {
                        return target
                    }
                    cursor = run.upperBound + 1
                } else {
                    cursor += 1
                }
            }
            return clamped
        } else {
            var cursor: Int
            if let currentRun = burstRun(containing: clamped) {
                if currentRun.lowerBound < clamped,
                   let target = firstUnblocked(in: currentRun.lowerBound..<clamped) {
                    return target
                }
                cursor = currentRun.lowerBound - 1
            } else {
                cursor = clamped - 1
            }
            while cursor >= 0 {
                if let run = burstRun(containing: cursor) {
                    if let target = firstUnblocked(in: run.lowerBound..<(run.upperBound + 1)) {
                        return target
                    }
                    cursor = run.lowerBound - 1
                } else {
                    cursor -= 1
                }
            }
            return clamped
        }
    }

    /// Index of the first photo after the contiguous stack run containing `current` in `displayed`.
    /// Never skips single non-stacked photos that follow the stack. Returns nil when `current` is
    /// in the final run (or no unblocked photo follows) (B-47).
    public static func indexAfterStack(
        in displayed: [Photo],
        current: Int,
        members: [URL: BurstMember],
        avoiding blockedURL: URL? = nil
    ) -> Int? {
        guard displayed.indices.contains(current) else { return nil }
        var end = current
        if let burstID = members[displayed[current].url]?.burstID {
            while end + 1 < displayed.count, members[displayed[end + 1].url]?.burstID == burstID {
                end += 1
            }
        }
        var cursor = end + 1
        while cursor < displayed.count {
            if displayed[cursor].url != blockedURL { return cursor }
            cursor += 1
        }
        return nil
    }

    /// Index of the first Grid entry after the stack containing `current` in `entries`.
    /// Works for both collapsed and expanded stacks, and never skips single non-stacked photos (B-47).
    public static func indexAfterStackInGrid(entries: [BurstGridEntry], current: Int) -> Int? {
        guard entries.indices.contains(current) else { return nil }
        var end = current
        if let burstID = entries[current].burst?.burstID {
            while end + 1 < entries.count, entries[end + 1].burst?.burstID == burstID {
                end += 1
            }
        }
        let next = end + 1
        return next < entries.count ? next : nil
    }

    /// Plans "Reject Rest of Burst" for a single keeper photo.
    public static func rejectRest(keeping keeperURL: URL, in photos: [Photo], members: [URL: BurstMember]) -> RejectRestResult {
        rejectRest(keeping: [keeperURL], in: photos, members: members)
    }

    /// Plans "Reject Rest of Burst" keeping every URL in `keepers`: rejects every other frame in the same burst(s)
    /// across `photos` that is neither already rejected nor carrying a star rating (`stars > 0`).
    public static func rejectRest(keeping keepers: Set<URL>, in photos: [Photo], members: [URL: BurstMember]) -> RejectRestResult {
        let burstIDs = Set(keepers.compactMap { members[$0]?.burstID })
        guard !burstIDs.isEmpty else { return .empty }
        var rejected: [URL] = []
        var keptStarred = 0
        var alreadyRejected = 0

        for photo in photos where !keepers.contains(photo.url) {
            guard let member = members[photo.url], burstIDs.contains(member.burstID) else { continue }
            if photo.decision.isReject {
                alreadyRejected += 1
            } else if photo.decision.stars > 0 {
                keptStarred += 1
            } else {
                rejected.append(photo.url)
            }
        }
        return RejectRestResult(rejected: rejected, keptStarredCount: keptStarred, alreadyRejectedCount: alreadyRejected)
    }

    /// True when every photo in the full contiguous burst run containing `index` is rejected.
    /// Checking the full run rather than just the visible viewport prevents dimmed-state flicker while scrolling.
    private static func isWholeRunRejected(containing index: Int, burstID: Int, photos: [Photo], marks: [BurstMark?]) -> Bool {
        var lo = index
        while lo > 0, marks[lo - 1]?.burstID == burstID { lo -= 1 }
        var hi = index
        while hi + 1 < photos.count, marks[hi + 1]?.burstID == burstID { hi += 1 }
        return (lo...hi).allSatisfy { photos[$0].decision.isReject }
    }

    /// Computes horizontal burst band segments for the visible range of the Film Strip.
    public static func filmStripSegments(photos: [Photo], marks: [BurstMark?], visible: Range<Int>,
                                         geometry: FilmStripGeometry) -> [BurstBandSegment] {
        guard !photos.isEmpty, marks.count == photos.count, !visible.isEmpty else { return [] }
        let lower = max(visible.lowerBound - 1, 0)
        let upper = min(visible.upperBound + 1, photos.count)
        guard lower < upper else { return [] }

        var segments: [BurstBandSegment] = []
        var i = lower
        while i < upper {
            guard let mark = marks[i], mark.isConnected else { i += 1; continue }
            let burstID = mark.burstID
            let start = i
            var end = i
            while end + 1 < upper, let next = marks[end + 1], next.burstID == burstID { end += 1 }

            let x0 = geometry.origin(of: start, count: photos.count) - 2
            let x1 = geometry.origin(of: end, count: photos.count) + geometry.cellSize + 2
            let rect = CGRect(x: x0, y: FilmStripGeometry.verticalInset - 3,
                              width: x1 - x0, height: FilmStripGeometry.cellSize + 6)
            let roundLeading = !(marks[start]?.connectsPrevious ?? false)
            let roundTrailing = !(marks[end]?.connectsNext ?? false)
            let dimmed = isWholeRunRejected(containing: start, burstID: burstID, photos: photos, marks: marks)
            segments.append(BurstBandSegment(rect: rect, roundLeading: roundLeading, roundTrailing: roundTrailing,
                                             dimmed: dimmed, radius: 6))
            i = end + 1
        }
        return segments
    }

    /// Computes per-row burst band segments for the visible range of Grid (splitting cleanly at row wraps).
    public static func gridSegments(photos: [Photo], marks: [BurstMark?], visible: Range<Int>,
                                    geometry: GridGeometry) -> [BurstBandSegment] {
        guard !photos.isEmpty, marks.count == photos.count, !visible.isEmpty else { return [] }
        let columns = max(geometry.columns, 1)
        let lower = max(visible.lowerBound, 0)
        let upper = min(visible.upperBound, photos.count)
        guard lower < upper else { return [] }

        var segments: [BurstBandSegment] = []
        var i = lower
        while i < upper {
            guard let mark = marks[i], mark.isConnected else { i += 1; continue }
            let burstID = mark.burstID
            let row = i / columns
            let start = i
            var end = i
            while end + 1 < upper, (end + 1) / columns == row, let next = marks[end + 1], next.burstID == burstID {
                end += 1
            }

            let firstFrame = geometry.frame(of: start)
            let lastFrame = geometry.frame(of: end)
            let pad: CGFloat = 2.5
            let rect = CGRect(x: firstFrame.minX - pad, y: firstFrame.minY - pad,
                              width: lastFrame.maxX - firstFrame.minX + 2 * pad, height: firstFrame.height + 2 * pad)
            let roundLeading = !(marks[start]?.connectsPrevious ?? false)
            let roundTrailing = !(marks[end]?.connectsNext ?? false)
            let dimmed = isWholeRunRejected(containing: start, burstID: burstID, photos: photos, marks: marks)
            segments.append(BurstBandSegment(rect: rect, roundLeading: roundLeading, roundTrailing: roundTrailing,
                                             dimmed: dimmed, radius: 6))
            i = end + 1
        }
        return segments
    }
}
