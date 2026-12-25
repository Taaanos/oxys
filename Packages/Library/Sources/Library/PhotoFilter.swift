import Diagnostics
import Foundation

/// Filters the timeline by media kind (ADR-017).
public enum MediaTypeFilter: String, Sendable, CaseIterable, Codable {
    case all, photos, videos

    public var title: String {
        switch self {
        case .all: "All"
        case .photos: "Photos"
        case .videos: "Videos"
        }
    }

    public func matches(_ kind: MediaKind) -> Bool {
        switch (self, kind) {
        case (.all, _): true
        case (.photos, .photo): true
        case (.videos, .video): true
        case (.photos, .video), (.videos, .photo): false
        }
    }
}

/// How rejects are treated by the filter (M-20).
public enum RejectFilter: String, Sendable, CaseIterable, Codable {
    case showAll, hideRejected, onlyRejected

    public var title: String {
        switch self {
        case .showAll: "Show Rejected"
        case .hideRejected: "Hide Rejected"
        case .onlyRejected: "Only Rejected"
        }
    }
}

public enum SortKey: String, Sendable, CaseIterable, Codable {
    case captureTime, filename, folder, folderThenCaptureTime, duration

    public var title: String {
        switch self {
        case .captureTime: "Capture Time"
        case .filename: "Filename"
        case .folder: "Folder"
        case .folderThenCaptureTime: "Folder, then Capture Time"
        case .duration: "Duration"
        }
    }

    public static func cases(multiFolder: Bool, videosOnly: Bool = false) -> [SortKey] {
        var result: [SortKey] = multiFolder
            ? [.captureTime, .filename, .folder, .folderThenCaptureTime]
            : [.captureTime, .filename]
        if videosOnly {
            result.append(.duration)
        }
        return result
    }

    /// True when sorting orders photos by their folder diff-token label.
    public var usesFolderLabels: Bool {
        switch self {
        case .captureTime, .filename, .duration: false
        case .folder, .folderThenCaptureTime: true
        }
    }
}

/// What the filter and sort bar holds (M-20). `isOn` is ⌘L: turning it off keeps the settings.
public struct PhotoFilter: Sendable, Equatable, Codable {
    public var isOn = true
    /// Which star ratings pass (0 is "no stars", 1 to 5 the stars); empty means any. Rejects never pass a non-empty set.
    public var stars: Set<Int> = []
    /// Where a `⇧` range starts: the last star clicked.
    public private(set) var starAnchor: Int?
    /// Any of these labels; empty means any photo (unless `noLabel` is on).
    public var labels: Set<ColorLabel> = []
    /// Also pass photos without a label. Alone it shows only the unlabeled photos.
    public var noLabel = false
    /// Any photo belonging to at least one of these sets passes; empty means any photo.
    public var sets: Set<SelectionSet> = []
    public var rejects: RejectFilter = .showAll
    /// Filename search (⌘F); a case- and diacritic-insensitive substring. ⌘L turns it off with the rest.
    public var search = ""
    /// Source folders to include in merged views; empty includes all folders.
    public var folders: Set<URL> = []
    public var mediaType: MediaTypeFilter = .all
    public var sortKey: SortKey = .captureTime
    public var ascending = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case isOn, stars, starAnchor, labels, noLabel, sets, rejects, search, folders, mediaType, sortKey, ascending
    }

    /// Sessions saved before `noLabel`, `sets`, `folders`, or `mediaType` existed have no key for them.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try c.decode(Bool.self, forKey: .isOn)
        stars = try c.decode(Set<Int>.self, forKey: .stars)
        starAnchor = try c.decodeIfPresent(Int.self, forKey: .starAnchor)
        labels = try c.decode(Set<ColorLabel>.self, forKey: .labels)
        noLabel = try c.decodeIfPresent(Bool.self, forKey: .noLabel) ?? false
        sets = try c.decodeIfPresent(Set<SelectionSet>.self, forKey: .sets) ?? []
        rejects = try c.decode(RejectFilter.self, forKey: .rejects)
        search = try c.decode(String.self, forKey: .search)
        folders = try c.decodeIfPresent(Set<URL>.self, forKey: .folders) ?? []
        mediaType = try c.decodeIfPresent(MediaTypeFilter.self, forKey: .mediaType) ?? .all
        sortKey = try c.decode(SortKey.self, forKey: .sortKey)
        ascending = try c.decode(Bool.self, forKey: .ascending)
    }

    /// Snapshot of criteria that narrow the filtered photo set. Excludes sort order and `starAnchor`.
    public struct NarrowingCriteria: Equatable, Sendable {
        public let stars: Set<Int>
        public let labels: Set<ColorLabel>
        public let noLabel: Bool
        public let sets: Set<SelectionSet>
        public let rejects: RejectFilter
        public let trimmedSearch: String
        public let folders: Set<URL>
        public let mediaType: MediaTypeFilter

        public init(
            stars: Set<Int> = [],
            labels: Set<ColorLabel> = [],
            noLabel: Bool = false,
            sets: Set<SelectionSet> = [],
            rejects: RejectFilter = .showAll,
            trimmedSearch: String = "",
            folders: Set<URL> = [],
            mediaType: MediaTypeFilter = .all
        ) {
            self.stars = stars
            self.labels = labels
            self.noLabel = noLabel
            self.sets = sets
            self.rejects = rejects
            self.trimmedSearch = trimmedSearch
            self.folders = folders
            self.mediaType = mediaType
        }
    }

    /// True when some filter setting would hide photos.
    public var hasCriteria: Bool {
        !stars.isEmpty || !labels.isEmpty || noLabel || !sets.isEmpty || rejects != .showAll || !trimmedSearch.isEmpty || !folders.isEmpty || mediaType != .all
    }

    /// True when the list is being narrowed right now.
    public var isNarrowing: Bool { isOn && hasCriteria }

    /// The active narrowing criteria, or `nil` when filtering is off or has no criteria.
    public var effectiveNarrowing: NarrowingCriteria? {
        guard isNarrowing else { return nil }
        return NarrowingCriteria(
            stars: stars,
            labels: labels,
            noLabel: noLabel,
            sets: sets,
            rejects: rejects,
            trimmedSearch: trimmedSearch,
            folders: folders,
            mediaType: mediaType
        )
    }

    /// True when changing from `self` to `other` alters which photos enter the filtered input set.
    public func changesFilteredInput(to other: PhotoFilter) -> Bool {
        effectiveNarrowing != other.effectiveNarrowing
    }

    /// A click on star `n` in the bar: exactly that many stars. `⌘` adds or removes it (1 star and 3 stars), `⇧` makes
    /// a range from the last star clicked, `⌥` is `n` or more. A click on the only lit star clears the row.
    public mutating func clickStar(_ n: Int, extend: Bool = false, toggle: Bool = false, orMore: Bool = false) {
        if n == 0, !toggle, !extend {
            stars = stars == [0] ? [] : [0]
        } else if toggle {
            if !stars.insert(n).inserted { stars.remove(n) }
        } else if extend, let anchor = starAnchor {
            stars = Set(min(anchor, n)...max(anchor, n))
            return
        } else if orMore, n > 0 {
            stars = Set(n...5)
        } else if stars == [n] {
            stars = []
        } else {
            stars = [n]
        }
        starAnchor = stars.isEmpty ? nil : n
    }

    /// `⌥⌘N`: `n` stars or more; 0 clears.
    public mutating func setMinimumStars(_ n: Int) {
        stars = n > 0 ? Set(n...5) : []
        starAnchor = n > 0 ? n : nil
    }

    /// Clears all narrowing criteria while preserving sort order and `isOn`.
    public mutating func clearCriteria() {
        setMinimumStars(0)
        labels = []
        noLabel = false
        sets = []
        rejects = .showAll
        search = ""
        folders = []
        mediaType = .all
    }

    private var starsSummary: String { Self.summary(of: stars) }

    private static func summary(of stars: Set<Int>) -> String {
        let sorted = stars.sorted()
        guard let first = sorted.first, let last = sorted.last else { return "" }
        if sorted == [0] { return "no stars" }
        let contiguous = sorted.count == last - first + 1
        if first == 0 { return "no stars and " + summary(of: Set(sorted.dropFirst())) }
        if sorted.count == 1 { return first == 1 ? "1 star" : "\(first) stars" }
        if contiguous { return last == 5 ? "\(first) stars or more" : "\(first) to \(last) stars" }
        return sorted.dropLast().map(String.init).joined(separator: ", ") + " and \(last) stars"
    }

    public var isDefaultSort: Bool { sortKey == .captureTime && ascending }

    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespaces) }

    public func matches(_ photo: Photo) -> Bool {
        guard isNarrowing else { return true }
        if !mediaType.matches(photo.mediaKind) { return false }
        let d = photo.decision
        if !stars.isEmpty, d.isReject || !stars.contains(d.stars) { return false }
        if !labels.isEmpty || noLabel {
            let passes = d.label.map(labels.contains) ?? noLabel
            if !passes { return false }
        }
        if !sets.isEmpty, d.sets.isDisjoint(with: sets) { return false }
        switch rejects {
        case .showAll: break
        case .hideRejected: if d.isReject { return false }
        case .onlyRejected: if !d.isReject { return false }
        }
        let query = trimmedSearch
        if !query.isEmpty, photo.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
            return false
        }
        if !folders.isEmpty && !matchesFolder(photo) {
            return false
        }
        return true
    }

    private func matchesFolder(_ photo: Photo) -> Bool {
        let photoFolder = photo.folderURL
        if folders.contains(photoFolder) { return true }
        let photoCanonical = Self.canonicalFolderPath(photoFolder)
        return folders.contains {
            $0.standardizedFileURL == photoFolder || Self.canonicalFolderPath($0) == photoCanonical
        }
    }

    private static func canonicalFolderPath(_ url: URL) -> String {
        if let real = realpath(url.path, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        return url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// `photos` is in capture-time order. Returns the photos to show, in display order. `keeping` stays in the
    /// list even when it no longer matches, so a decision never makes the current photo vanish (G-6).
    public func apply(to photos: [Photo], keeping: URL? = nil, folderLabels: [URL: String] = [:]) -> [Photo] {
        Perf.measure(.filterApply) {
            var result = photos
            if isNarrowing { result = photos.filter { matches($0) || $0.url == keeping } }
            func folderLabel(for photo: Photo) -> String {
                let dir = photo.url.deletingLastPathComponent()
                if let hit = folderLabels[dir] { return hit }
                let standardized = dir.standardizedFileURL
                if let hit = folderLabels[standardized] { return hit }
                let nonDir = URL(fileURLWithPath: standardized.path, isDirectory: false)
                return folderLabels[nonDir] ?? standardized.lastPathComponent
            }
            func isBeforeByFolder(_ a: Photo, _ b: Photo) -> Bool {
                let folderOrder = folderLabel(for: a).localizedStandardCompare(folderLabel(for: b))
                if folderOrder != .orderedSame { return folderOrder == .orderedAscending }
                let nameOrder = a.name.localizedStandardCompare(b.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
            }
            func isBeforeByFolderThenCaptureTime(_ a: Photo, _ b: Photo) -> Bool {
                let folderOrder = folderLabel(for: a).localizedStandardCompare(folderLabel(for: b))
                if folderOrder != .orderedSame { return folderOrder == .orderedAscending }
                return Photo.isOrderedBefore(a, b)
            }
            func isBeforeByDuration(_ a: Photo, _ b: Photo, ascending up: Bool) -> Bool {
                switch (a.videoDuration, b.videoDuration) {
                case let (da?, db?) where da != db:
                    return up ? da < db : da > db
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.some, .some), (.none, .none):
                    return Photo.isOrderedBefore(a, b)
                }
            }
            switch (sortKey, ascending) {
            case (.captureTime, true): break
            case (.captureTime, false): result.reverse()
            case (.filename, let up):
                result.sort {
                    let order = $0.name.localizedStandardCompare($1.name)
                    if order != .orderedSame { return up ? order == .orderedAscending : order == .orderedDescending }
                    let pathOrder = $0.url.path.localizedStandardCompare($1.url.path)
                    return up ? pathOrder == .orderedAscending : pathOrder == .orderedDescending
                }
            case (.folder, let up):
                result.sort { up ? isBeforeByFolder($0, $1) : isBeforeByFolder($1, $0) }
            case (.folderThenCaptureTime, let up):
                result.sort { up ? isBeforeByFolderThenCaptureTime($0, $1) : isBeforeByFolderThenCaptureTime($1, $0) }
            case (.duration, let up):
                result.sort { isBeforeByDuration($0, $1, ascending: up) }
            }
            return result
        }
    }

    /// "≥3 stars, red or yellow, no rejects, “IMG”", for VoiceOver and the bar.
    public var summary: String {
        var parts: [String] = []
        if !stars.isEmpty { parts.append(starsSummary) }
        if !labels.isEmpty || noLabel {
            let names = ColorLabel.allCases.filter(labels.contains).map { $0.name.lowercased() } + (noLabel ? ["no label"] : [])
            parts.append(names.joined(separator: " or "))
        }
        if !sets.isEmpty {
            let names = sets.sorted().map(\.name)
            parts.append("in " + names.joined(separator: " or "))
        }
        switch rejects {
        case .showAll: break
        case .hideRejected: parts.append("no rejects")
        case .onlyRejected: parts.append("only rejects")
        }
        if !trimmedSearch.isEmpty { parts.append("name contains “\(trimmedSearch)”") }
        if !folders.isEmpty { parts.append(folders.count == 1 ? "1 folder" : "\(folders.count) folders") }
        switch mediaType {
        case .all: break
        case .photos: parts.append("photos only")
        case .videos: parts.append("videos only")
        }
        return parts.isEmpty ? "no filter" : parts.joined(separator: ", ")
    }
}
