import Foundation

/// How `FilterBar` renders folder filtering for the current merged view.
public enum FolderFilterDisplayMode: Equatable, Sendable {
    case hidden
    case inlinePills
    case compactPopover

    /// Maximum open folder count that keeps inline pills before switching to the searchable popover.
    public static let defaultInlinePillLimit = 12

    public static func resolve(folderCount: Int, inlinePillLimit: Int = defaultInlinePillLimit) -> FolderFilterDisplayMode {
        if folderCount < 2 {
            return .hidden
        }
        if folderCount <= inlinePillLimit {
            return .inlinePills
        }
        return .compactPopover
    }
}

/// Filters rows inside the searchable folder picker popover.
public enum FolderFilterScope: String, CaseIterable, Equatable, Sendable {
    case all
    case selected

    public var title: String {
        switch self {
        case .all: "All"
        case .selected: "Selected"
        }
    }
}

/// Lightweight value representation of an open folder source for pure filtering logic.
public struct FolderFilterSource: Equatable, Sendable {
    public let url: URL
    public let canonicalURL: URL

    public init(url: URL, canonicalURL: URL) {
        self.url = url
        self.canonicalURL = canonicalURL
    }
}

/// One folder entry rendered in inline pills or the searchable popover.
public struct FolderFilterItem: Identifiable, Equatable, Sendable {
    public let url: URL
    public let canonicalURL: URL
    public let label: String
    public let path: String
    public let isSelected: Bool

    public var id: URL { canonicalURL }

    public init(url: URL, canonicalURL: URL, label: String, path: String, isSelected: Bool) {
        self.url = url
        self.canonicalURL = canonicalURL
        self.label = label
        self.path = path
        self.isSelected = isSelected
    }
}

/// Compact summary of the active folder filter for trigger controls and VoiceOver.
public struct FolderFilterSelectionSummary: Equatable, Sendable {
    public let totalCount: Int
    public let selectedCount: Int
    public let hasActiveFilter: Bool
    public let selectedSingleLabel: String?

    public init(totalCount: Int, selectedCount: Int, hasActiveFilter: Bool, selectedSingleLabel: String?) {
        self.totalCount = totalCount
        self.selectedCount = selectedCount
        self.hasActiveFilter = hasActiveFilter
        self.selectedSingleLabel = selectedSingleLabel
    }

    public var buttonTitle: String {
        if !hasActiveFilter {
            return "Folders: All"
        }
        if selectedCount == 1 {
            return "Folders: 1 selected"
        }
        return "Folders: \(selectedCount.formatted()) selected"
    }

    public var inlineCaption: String {
        if !hasActiveFilter {
            return "\(totalCount.formatted()) open"
        }
        if selectedCount == 1, let selectedSingleLabel {
            return selectedSingleLabel
        }
        return "\(selectedCount.formatted()) of \(totalCount.formatted())"
    }

    public var popoverSubtitle: String {
        if !hasActiveFilter {
            return "\(totalCount.formatted()) open"
        }
        return "\(selectedCount.formatted()) of \(totalCount.formatted()) selected"
    }

    public var accessibilityValue: String {
        if !hasActiveFilter {
            return "All \(totalCount) folders"
        }
        if selectedCount == 1, let selectedSingleLabel {
            return "1 of \(totalCount) folders selected, \(selectedSingleLabel)"
        }
        if selectedCount == 1 {
            return "1 of \(totalCount) folders selected"
        }
        return "\(selectedCount) of \(totalCount) folders selected"
    }

    public var helpText: String {
        if !hasActiveFilter {
            return "Filter by folder (\(totalCount.formatted()) open)"
        }
        if selectedCount == 1, let selectedSingleLabel {
            return "Filtering to \(selectedSingleLabel). Click to choose folders."
        }
        return "Filtering to \(selectedCount.formatted()) of \(totalCount.formatted()) folders. Click to choose folders."
    }
}

/// Pure helpers for scalable folder filtering, canonical URL matching, and keyboard highlight stability.
public enum FolderFilterControl {
    public static func canonicalSelectedURLs(
        from selectedFolders: Set<URL>,
        knownCanonicalByURL: [URL: URL] = [:],
        canonicalizer: (URL) -> URL = FolderSourceRegistry.canonicalURL(for:)
    ) -> Set<URL> {
        guard !selectedFolders.isEmpty else { return [] }
        var resolved: Set<URL> = []
        resolved.reserveCapacity(selectedFolders.count)
        for url in selectedFolders {
            if let hit = knownCanonicalByURL[url] ?? knownCanonicalByURL[url.standardizedFileURL] {
                resolved.insert(hit)
            } else {
                resolved.insert(canonicalizer(url))
            }
        }
        return resolved
    }

    public static func items(
        sources: [FolderFilterSource],
        labels: [URL: String],
        selectedFolders: Set<URL>,
        canonicalizer: (URL) -> URL = FolderSourceRegistry.canonicalURL(for:)
    ) -> [FolderFilterItem] {
        var knownCanonicalByURL: [URL: URL] = [:]
        if !selectedFolders.isEmpty {
            knownCanonicalByURL.reserveCapacity(sources.count * 2)
            for source in sources {
                knownCanonicalByURL[source.url] = source.canonicalURL
                knownCanonicalByURL[source.url.standardizedFileURL] = source.canonicalURL
            }
        }
        let canonicalSelected = canonicalSelectedURLs(
            from: selectedFolders,
            knownCanonicalByURL: knownCanonicalByURL,
            canonicalizer: canonicalizer
        )
        return sources.map { source in
            let label = labels[source.url] ?? labels[source.canonicalURL] ?? source.url.lastPathComponent
            return FolderFilterItem(
                url: source.url,
                canonicalURL: source.canonicalURL,
                label: label,
                path: source.url.path,
                isSelected: canonicalSelected.contains(source.canonicalURL)
            )
        }
    }

    public static func summary(
        sources: [FolderFilterSource],
        selectedFolders: Set<URL>,
        labels: () -> [URL: String],
        canonicalizer: (URL) -> URL = FolderSourceRegistry.canonicalURL(for:)
    ) -> FolderFilterSelectionSummary {
        guard !selectedFolders.isEmpty else {
            return FolderFilterSelectionSummary(
                totalCount: sources.count,
                selectedCount: 0,
                hasActiveFilter: false,
                selectedSingleLabel: nil
            )
        }
        var knownCanonicalByURL: [URL: URL] = [:]
        knownCanonicalByURL.reserveCapacity(sources.count * 2)
        for source in sources {
            knownCanonicalByURL[source.url] = source.canonicalURL
            knownCanonicalByURL[source.url.standardizedFileURL] = source.canonicalURL
        }
        let canonicalSelected = canonicalSelectedURLs(
            from: selectedFolders,
            knownCanonicalByURL: knownCanonicalByURL,
            canonicalizer: canonicalizer
        )
        var matchedCount = 0
        var singleMatch: FolderFilterSource?
        for source in sources where canonicalSelected.contains(source.canonicalURL) {
            matchedCount += 1
            if matchedCount == 1 {
                singleMatch = source
            } else {
                singleMatch = nil
            }
        }
        if matchedCount == 0 {
            return FolderFilterSelectionSummary(
                totalCount: sources.count,
                selectedCount: max(1, canonicalSelected.count),
                hasActiveFilter: true,
                selectedSingleLabel: nil
            )
        }
        let singleLabel: String?
        if matchedCount == 1, let singleMatch {
            let resolvedLabels = labels()
            singleLabel = resolvedLabels[singleMatch.url]
                ?? resolvedLabels[singleMatch.canonicalURL]
                ?? singleMatch.url.lastPathComponent
        } else {
            singleLabel = nil
        }
        return FolderFilterSelectionSummary(
            totalCount: sources.count,
            selectedCount: matchedCount,
            hasActiveFilter: true,
            selectedSingleLabel: singleLabel
        )
    }

    @MainActor
    public static func items(
        sources: [FolderSource],
        labels: [URL: String],
        selectedFolders: Set<URL>
    ) -> [FolderFilterItem] {
        // Avoid reading source.photos so SwiftUI does not observe decision edits across all open sources.
        let descriptors = sources.map { FolderFilterSource(url: $0.url, canonicalURL: $0.canonicalURL) }
        return items(sources: descriptors, labels: labels, selectedFolders: selectedFolders)
    }

    @MainActor
    public static func summary(
        sources: [FolderSource],
        selectedFolders: Set<URL>,
        labels: () -> [URL: String]
    ) -> FolderFilterSelectionSummary {
        guard !selectedFolders.isEmpty else {
            return FolderFilterSelectionSummary(
                totalCount: sources.count,
                selectedCount: 0,
                hasActiveFilter: false,
                selectedSingleLabel: nil
            )
        }
        let descriptors = sources.map { FolderFilterSource(url: $0.url, canonicalURL: $0.canonicalURL) }
        return summary(sources: descriptors, selectedFolders: selectedFolders, labels: labels)
    }

    public static func filterItems(
        _ items: [FolderFilterItem],
        query: String,
        scope: FolderFilterScope
    ) -> [FolderFilterItem] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return items.filter { item in
            switch scope {
            case .all: break
            case .selected:
                if !item.isSelected { return false }
            }
            guard !tokens.isEmpty else { return true }
            return tokens.allSatisfy { token in
                item.label.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || item.path.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    public static func toggle(
        url: URL,
        canonicalURL: URL,
        in selectedFolders: inout Set<URL>,
        canonicalizer: (URL) -> URL = FolderSourceRegistry.canonicalURL(for:)
    ) {
        let matches = selectedFolders.filter { canonicalizer($0) == canonicalURL }
        if !matches.isEmpty {
            selectedFolders.subtract(matches)
        } else {
            selectedFolders.insert(url)
        }
    }

    public static func reconciledHighlight(
        current: URL?,
        in visibleItems: [FolderFilterItem]
    ) -> URL? {
        if let current, visibleItems.contains(where: { $0.id == current }) {
            return current
        }
        return visibleItems.first?.id
    }
}
