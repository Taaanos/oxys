import Foundation

/// Relative pan offset in normalized canvas coordinates used by screenshot specs (B-69).
public struct ScreenshotPanOffset: Sendable, Codable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }
}

/// Optional XMP metadata applied strictly to the temporary cloned folder before capture (B-69).
public struct ScreenshotRatingSpec: Sendable, Codable, Equatable {
    public var stars: Int?
    public var rejected: Bool?
    public var label: String?

    public init(stars: Int? = nil, rejected: Bool? = nil, label: String? = nil) {
        self.stars = stars
        self.rejected = rejected
        self.label = label
    }
}

public struct ScreenshotGridSpec: Sendable, Codable, Equatable {
    public var photo: String?
    public var thumbnailStep: Int?
    public var showFilterBar: Bool?
    public var showInspector: Bool?
    public var showFolderHeaders: Bool?

    public init(
        photo: String? = nil,
        thumbnailStep: Int? = nil,
        showFilterBar: Bool? = nil,
        showInspector: Bool? = nil,
        showFolderHeaders: Bool? = nil
    ) {
        self.photo = photo
        self.thumbnailStep = thumbnailStep
        self.showFilterBar = showFilterBar
        self.showInspector = showInspector
        self.showFolderHeaders = showFolderHeaders
    }
}

public struct ScreenshotLoupeSpec: Sendable, Codable, Equatable {
    public var photo: String?
    public var infoLevel: String?
    public var showFilmStrip: Bool?
    public var showHistogram: Bool?
    public var showInspector: Bool?

    public init(
        photo: String? = nil,
        infoLevel: String? = nil,
        showFilmStrip: Bool? = nil,
        showHistogram: Bool? = nil,
        showInspector: Bool? = nil
    ) {
        self.photo = photo
        self.infoLevel = infoLevel
        self.showFilmStrip = showFilmStrip
        self.showHistogram = showHistogram
        self.showInspector = showInspector
    }
}

public struct ScreenshotInspectSpec: Sendable, Codable, Equatable {
    public var photo: String?
    public var developRaw: Bool?
    public var zoomActual: Bool?
    public var focusPeaking: Bool?
    public var focusPoints: Bool?
    public var showHistogram: Bool?
    public var infoLevel: String?
    public var showFilmStrip: Bool?
    public var pan: ScreenshotPanOffset?

    public init(
        photo: String? = nil,
        developRaw: Bool? = nil,
        zoomActual: Bool? = nil,
        focusPeaking: Bool? = nil,
        focusPoints: Bool? = nil,
        showHistogram: Bool? = nil,
        infoLevel: String? = nil,
        showFilmStrip: Bool? = nil,
        pan: ScreenshotPanOffset? = nil
    ) {
        self.photo = photo
        self.developRaw = developRaw
        self.zoomActual = zoomActual
        self.focusPeaking = focusPeaking
        self.focusPoints = focusPoints
        self.showHistogram = showHistogram
        self.infoLevel = infoLevel
        self.showFilmStrip = showFilmStrip
        self.pan = pan
    }
}

public struct ScreenshotCompareSpec: Sendable, Codable, Equatable {
    public var select: String?
    public var candidate: String?
    public var developRaw: Bool?
    public var zoomActual: Bool?
    public var infoLevel: String?
    public var unlink: Bool?
    public var selectPan: ScreenshotPanOffset?
    public var candidatePan: ScreenshotPanOffset?

    public init(
        select: String? = nil,
        candidate: String? = nil,
        developRaw: Bool? = nil,
        zoomActual: Bool? = nil,
        infoLevel: String? = nil,
        unlink: Bool? = nil,
        selectPan: ScreenshotPanOffset? = nil,
        candidatePan: ScreenshotPanOffset? = nil
    ) {
        self.select = select
        self.candidate = candidate
        self.developRaw = developRaw
        self.zoomActual = zoomActual
        self.infoLevel = infoLevel
        self.unlink = unlink
        self.selectPan = selectPan
        self.candidatePan = candidatePan
    }
}

public struct ScreenshotSimilarSpec: Sendable, Codable, Equatable {
    public var threshold: Double?
    public var matchMode: String?
    public var hideResolved: Bool?
    public var thumbnailStep: Int?

    public init(
        threshold: Double? = nil,
        matchMode: String? = nil,
        hideResolved: Bool? = nil,
        thumbnailStep: Int? = nil
    ) {
        self.threshold = threshold
        self.matchMode = matchMode
        self.hideResolved = hideResolved
        self.thumbnailStep = thumbnailStep
    }
}

public struct ScreenshotLightTableSpec: Sendable, Codable, Equatable {
    public var photos: [String]?
    public var columns: String?

    public init(photos: [String]? = nil, columns: String? = nil) {
        self.photos = photos
        self.columns = columns
    }
}

/// Optional JSON specification driving deterministic screenshot capture (B-69).
/// Keeping filenames in an external spec keeps private shoot names out of the repository.
public struct ScreenshotSpec: Sendable, Codable, Equatable {
    public var tabs: [String]?
    public var mergedTabs: [String]?
    public var stackRule: String?
    public var collapseAllStacks: Bool?
    public var collapsedStacks: [String]?
    public var expandedStacks: [String]?
    public var ratings: [String: ScreenshotRatingSpec]?
    public var grid: ScreenshotGridSpec?
    public var loupe: ScreenshotLoupeSpec?
    public var inspect: ScreenshotInspectSpec?
    public var compare: ScreenshotCompareSpec?
    public var similar: ScreenshotSimilarSpec?
    public var lightTable: ScreenshotLightTableSpec?

    public static let empty = ScreenshotSpec()

    public init(
        tabs: [String]? = nil,
        mergedTabs: [String]? = nil,
        stackRule: String? = nil,
        collapseAllStacks: Bool? = nil,
        collapsedStacks: [String]? = nil,
        expandedStacks: [String]? = nil,
        ratings: [String: ScreenshotRatingSpec]? = nil,
        grid: ScreenshotGridSpec? = nil,
        loupe: ScreenshotLoupeSpec? = nil,
        inspect: ScreenshotInspectSpec? = nil,
        compare: ScreenshotCompareSpec? = nil,
        similar: ScreenshotSimilarSpec? = nil,
        lightTable: ScreenshotLightTableSpec? = nil
    ) {
        self.tabs = tabs
        self.mergedTabs = mergedTabs
        self.stackRule = stackRule
        self.collapseAllStacks = collapseAllStacks
        self.collapsedStacks = collapsedStacks
        self.expandedStacks = expandedStacks
        self.ratings = ratings
        self.grid = grid
        self.loupe = loupe
        self.inspect = inspect
        self.compare = compare
        self.similar = similar
        self.lightTable = lightTable
    }

    public static func decode(from data: Data) throws -> ScreenshotSpec {
        try JSONDecoder().decode(ScreenshotSpec.self, from: data)
    }
}

/// Pure rectangle value in screen points returned by `ScreenshotWindowGeometry`.
public struct ScreenshotWindowRect: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Computes the largest centered `1600:941` window frame fitting a display's visible frame (B-69).
public enum ScreenshotWindowGeometry: Sendable {
    public static let targetWidth = 1600
    public static let targetHeight = 941

    public static func fittingFrame(
        visibleX: Double,
        visibleY: Double,
        visibleWidth: Double,
        visibleHeight: Double
    ) -> ScreenshotWindowRect {
        let maxW = max(1, floor(visibleWidth))
        let maxH = max(1, floor(visibleHeight))
        let width: Double
        let height: Double
        if maxW * Double(targetHeight) > maxH * Double(targetWidth) {
            height = maxH
            width = min(maxW, (height * Double(targetWidth) / Double(targetHeight)).rounded())
        } else {
            width = maxW
            height = min(maxH, (width * Double(targetHeight) / Double(targetWidth)).rounded())
        }
        let x = visibleX + floor((visibleWidth - width) / 2)
        let y = visibleY + floor((visibleHeight - height) / 2)
        return ScreenshotWindowRect(x: x, y: y, width: width, height: height)
    }
}

/// Pure shot selection, stack matching, and rule parsing helpers for `ScreenshotHarness` (B-69).
public enum ScreenshotShotSelector: Sendable {
    public static func parseStackRule(_ raw: String?) -> StackRule? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        switch trimmed.lowercased() {
        case "off":
            return .off
        case "0.5s":
            return .gap(value: 0.5, unit: .seconds)
        case "1s":
            return .gap(value: 1, unit: .seconds)
        case "2s":
            return .gap(value: 2, unit: .seconds)
        case "5s":
            return .gap(value: 5, unit: .seconds)
        case "calendarday", "calendar_day", "calendar-day", "calendar day":
            return .calendarDay
        default:
            return StackRule(storageValue: trimmed)
        }
    }

    public static func photo(named filename: String?, in photos: [Photo]) -> Photo? {
        guard let filename, !filename.isEmpty else { return nil }
        if let exact = photos.first(where: { $0.name == filename || $0.url.lastPathComponent == filename }) {
            return exact
        }
        let lowered = filename.lowercased()
        return photos.first { $0.name.lowercased() == lowered || $0.url.lastPathComponent.lowercased() == lowered }
    }

    public static func defaultGridPhoto(in photos: [Photo]) -> Photo? {
        let nonRejected = photos.filter { !$0.decision.isReject }
        if let top = nonRejected.max(by: { $0.decision.stars < $1.decision.stars }), top.decision.stars > 0 {
            return top
        }
        return nonRejected.first ?? photos.first
    }

    public static func defaultLoupePhoto(in photos: [Photo]) -> Photo? {
        let nonRejected = photos.filter { !$0.decision.isReject && !$0.isVideo }
        let rawCandidates = nonRejected.filter(\.showsRaw)
        if let topRaw = rawCandidates.max(by: { $0.decision.stars < $1.decision.stars }), topRaw.decision.stars > 0 {
            return topRaw
        }
        if let topAny = nonRejected.max(by: { $0.decision.stars < $1.decision.stars }), topAny.decision.stars > 0 {
            return topAny
        }
        return rawCandidates.first ?? nonRejected.first ?? photos.first
    }

    public static func defaultInspectPhoto(in photos: [Photo]) -> Photo? {
        let stills = photos.filter { !$0.isVideo && !$0.decision.isReject }
        return stills.first { $0.showsRaw && $0.decision.stars > 0 }
            ?? stills.first(where: \.showsRaw)
            ?? stills.first
            ?? photos.first(where: { !$0.isVideo })
            ?? photos.first
    }

    public static func defaultComparePair(
        in photos: [Photo],
        members: [URL: BurstMember]
    ) -> (select: Photo, candidate: Photo)? {
        let stills = photos.filter { !$0.isVideo }
        guard stills.count >= 2 else { return nil }
        let rawStills = stills.filter(\.showsRaw)

        var rawsByBurst: [Int: [Photo]] = [:]
        for photo in rawStills {
            if let burstID = members[photo.url]?.burstID {
                rawsByBurst[burstID, default: []].append(photo)
            }
        }
        if let burstID = rawsByBurst.keys.sorted().first(where: { (rawsByBurst[$0]?.count ?? 0) >= 2 }),
           let pair = rawsByBurst[burstID], pair.count >= 2 {
            return (select: pair[0], candidate: pair[1])
        }
        if rawStills.count >= 2 {
            return (select: rawStills[0], candidate: rawStills[1])
        }
        return (select: stills[0], candidate: stills[1])
    }

    public static func defaultLightTablePhotos(in photos: [Photo], limit: Int = 9) -> [Photo] {
        guard limit > 0 else { return [] }
        let nonRejected = photos.filter { !$0.decision.isReject }
        let rated = nonRejected.enumerated()
            .filter { $0.element.decision.stars > 0 }
            .sorted { lhs, rhs in
                if lhs.element.decision.stars != rhs.element.decision.stars {
                    return lhs.element.decision.stars > rhs.element.decision.stars
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        if rated.count >= limit {
            return Array(rated.prefix(limit))
        }
        let seen = Set(rated.map(\.url))
        let remainder = nonRejected.filter { !seen.contains($0.url) }
        return Array((rated + remainder).prefix(limit))
    }

    /// Matches stack identifiers given as integer `burstID`, `"YYYY-MM-DD"` calendar day, or member filename.
    public static func matchingBurstIDs(
        identifiers: [String],
        in photos: [Photo],
        members: [URL: BurstMember],
        timeZone: TimeZone = .current
    ) -> Set<Int> {
        guard !identifiers.isEmpty, !members.isEmpty else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let presentIDs = Set(members.values.map(\.burstID))
        var result = Set<Int>()

        for raw in identifiers {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let numericID = Int(trimmed), presentIDs.contains(numericID) {
                result.insert(numericID)
                continue
            }

            if isCalendarDateToken(trimmed) {
                for photo in photos {
                    guard let member = members[photo.url],
                          let captureTime = photo.captureTime else { continue }
                    let parts = calendar.dateComponents([.year, .month, .day], from: captureTime)
                    guard let year = parts.year, let month = parts.month, let day = parts.day else { continue }
                    let token = String(format: "%04d-%02d-%02d", year, month, day)
                    if token == trimmed {
                        result.insert(member.burstID)
                    }
                }
                continue
            }

            let lowered = trimmed.lowercased()
            for photo in photos where photo.name == trimmed
                || photo.url.lastPathComponent == trimmed
                || photo.name.lowercased() == lowered {
                if let member = members[photo.url] {
                    result.insert(member.burstID)
                }
            }
        }
        return result
    }

    private static func isCalendarDateToken(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return false }
        for index in bytes.indices where index != 4 && index != 7 {
            if bytes[index] < 48 || bytes[index] > 57 { return false }
        }
        return true
    }
}
