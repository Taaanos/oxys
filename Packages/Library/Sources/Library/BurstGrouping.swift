import Foundation

/// How close in capture time consecutive frames must be to form a burst.
///
/// The default is 1 second because cameras that omit EXIF sub-seconds (for example Leica) write whole-second
/// timestamps only; any shorter default splits every burst from those bodies.
public enum BurstGap: String, Sendable, Hashable, CaseIterable, Codable {
    case off
    case halfSecond = "0.5"
    case oneSecond = "1"
    case twoSeconds = "2"

    public static let defaultGap: BurstGap = .oneSecond

    /// Threshold in seconds, or nil when burst grouping is off.
    public var seconds: TimeInterval? {
        switch self {
        case .off: nil
        case .halfSecond: 0.5
        case .oneSecond: 1.0
        case .twoSeconds: 2.0
        }
    }

    public var isEnabled: Bool { seconds != nil }

    public var title: String {
        switch self {
        case .off: "Off"
        case .halfSecond: "0.5 s"
        case .oneSecond: "1 s"
        case .twoSeconds: "2 s"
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

    /// Compact label for the info strip: "Burst 3/7".
    public var badgeText: String { "Burst \(position + 1)/\(count)" }

    /// VoiceOver phrasing: "burst 3 of 7".
    public var spokenSummary: String { "burst \(position + 1) of \(count)" }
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

    /// Human-readable confirmation phrase for the HUD and VoiceOver.
    public var summary: String {
        if rejected.isEmpty {
            if keptStarredCount > 0 {
                return "No unstarred frames left in burst (\(keptStarredCount) starred kept)"
            }
            return "All other frames in burst already rejected"
        }
        let base = rejected.count == 1 ? "Rejected 1 frame in burst" : "Rejected \(rejected.count) frames in burst"
        return keptStarredCount > 0 ? "\(base) (\(keptStarredCount) starred kept)" : base
    }
}

/// Pure, zero-AI burst grouping over EXIF capture times.
public enum BurstGrouping {
    /// Sub-millisecond tolerance for `Date.timeIntervalSince`: IEEE 754 `Double` ULP at modern epoch (~8e8 s) is
    /// ~1.2e-7 s, so exact 1.000 s or 0.500 s gaps could otherwise measure slightly above the threshold.
    private static let timeEpsilon: TimeInterval = 1e-4

    /// Groups consecutive photos whose EXIF `captureTime` values are at most `gapSeconds` apart.
    ///
    /// Photos without an EXIF `captureTime` are never grouped (file modification times are never used, because
    /// bulk copies share timestamps). Only bursts of two or more frames are returned.
    public static func members(in photos: [Photo], gapSeconds: TimeInterval) -> [URL: BurstMember] {
        guard gapSeconds > 0, photos.count >= 2 else { return [:] }
        let stamped = photos.filter { $0.captureTime != nil }.sorted(by: Photo.isOrderedBefore)
        guard stamped.count >= 2 else { return [:] }

        var groups: [[URL]] = []
        var current: [URL] = [stamped[0].url]
        var previousTime = stamped[0].captureTime!

        for photo in stamped.dropFirst() {
            let time = photo.captureTime!
            let delta = time.timeIntervalSince(previousTime)
            if delta >= -timeEpsilon, delta <= gapSeconds + timeEpsilon {
                current.append(photo.url)
            } else {
                if current.count >= 2 { groups.append(current) }
                current = [photo.url]
            }
            previousTime = time
        }
        if current.count >= 2 { groups.append(current) }

        var result: [URL: BurstMember] = [:]
        for (burstID, urls) in groups.enumerated() {
            for (position, url) in urls.enumerated() {
                result[url] = BurstMember(burstID: burstID, position: position, count: urls.count)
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
