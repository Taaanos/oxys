import Foundation

/// Tri-state selection state for a folder row in the nested-directory selector (B-28).
public enum FolderCheckState: Equatable, Sendable {
    case unchecked
    case mixed
    case checked
}

/// Parsed include and exclude tokens from the subfolder filter field.
/// Space-separated tokens starting with `-` exclude matching folder names; other tokens must match the folder path.
public struct FolderTreeFilterQuery: Equatable, Sendable {
    public let includeTerms: [String]
    public let excludeTerms: [String]

    public var isEmpty: Bool { includeTerms.isEmpty && excludeTerms.isEmpty }

    public init(_ rawQuery: String) {
        var includes: [String] = []
        var excludes: [String] = []
        for token in rawQuery.split(whereSeparator: \.isWhitespace) {
            let text = String(token)
            if text.hasPrefix("-") {
                let term = String(text.dropFirst()).lowercased()
                if !term.isEmpty {
                    excludes.append(term)
                }
            } else {
                includes.append(text.lowercased())
            }
        }
        self.includeTerms = includes
        self.excludeTerms = excludes
    }
}

/// Pure tri-state selection, `RAW only` filtering, and folder-name filtering for `FolderTreeNode` trees.
public struct FolderTreeSelectorState: Equatable, Sendable {
    public var rawOnly: Bool = false
    public var searchQuery: String = ""
    public var uncheckedURLs: Set<URL> = []

    public init(rawOnly: Bool = false, searchQuery: String = "", uncheckedURLs: Set<URL> = []) {
        self.rawOnly = rawOnly
        self.searchQuery = searchQuery
        self.uncheckedURLs = Set(uncheckedURLs.map(\.standardizedFileURL))
    }

    /// Filters `roots` by `rawOnly` and `searchQuery`, pruning non-matching and empty subtrees.
    public func filteredNodes(from roots: [FolderTreeNode]) -> [FolderTreeNode] {
        let query = FolderTreeFilterQuery(searchQuery)
        return roots.compactMap { filterNode($0, ancestorPath: "", query: query) }
    }

    /// Returns all selectable folder URLs in `node`'s subtree in depth-first tree order.
    public func selectableURLs(in node: FolderTreeNode) -> [URL] {
        var urls: [URL] = []
        collectSelectableURLs(in: node, into: &urls)
        return urls
    }

    /// Returns all selectable folder URLs across `roots` in depth-first tree order.
    public func selectableURLs(in roots: [FolderTreeNode]) -> [URL] {
        var urls: [URL] = []
        for root in roots {
            collectSelectableURLs(in: root, into: &urls)
        }
        return urls
    }

    /// Computes the tri-state checkbox value for `node` across all selectable folders in its subtree.
    public func checkState(for node: FolderTreeNode) -> FolderCheckState {
        let targets = selectableURLs(in: node)
        guard !targets.isEmpty else { return .unchecked }
        var checkedCount = 0
        for url in targets where !uncheckedURLs.contains(url) {
            checkedCount += 1
        }
        if checkedCount == 0 { return .unchecked }
        if checkedCount == targets.count { return .checked }
        return .mixed
    }

    /// Toggles `node` and all selectable folders in its subtree: `.checked` becomes `.unchecked`; otherwise `.checked`.
    public mutating func toggle(_ node: FolderTreeNode) {
        let targets = selectableURLs(in: node)
        guard !targets.isEmpty else { return }
        if checkState(for: node) == .checked {
            uncheckedURLs.formUnion(targets)
        } else {
            uncheckedURLs.subtract(targets)
        }
    }

    /// Checks every selectable folder in `roots`.
    public mutating func selectAll(in roots: [FolderTreeNode]) {
        uncheckedURLs.subtract(selectableURLs(in: roots))
    }

    /// Unchecks every selectable folder in `roots`.
    public mutating func selectNone(in roots: [FolderTreeNode]) {
        uncheckedURLs.formUnion(selectableURLs(in: roots))
    }

    /// Checked selectable folder URLs within `roots`, in display order.
    public func selectedFolders(in roots: [FolderTreeNode]) -> [URL] {
        selectableURLs(in: roots).filter { !uncheckedURLs.contains($0) }
    }

    /// Aggregate checked folder, RAW, non-RAW photo, and video counts across `roots`.
    public func selectedCounts(in roots: [FolderTreeNode]) -> (folders: Int, raw: Int, nonRaw: Int, video: Int) {
        var folders = 0
        var raw = 0
        var nonRaw = 0
        var video = 0
        accumulateSelectedCounts(in: roots, folders: &folders, raw: &raw, nonRaw: &nonRaw, video: &video)
        return (folders, raw, nonRaw, video)
    }

    // MARK: - Private helpers

    private func filterNode(
        _ node: FolderTreeNode,
        ancestorPath: String,
        query: FolderTreeFilterQuery
    ) -> FolderTreeNode? {
        let lowerName = node.name.lowercased()
        if query.excludeTerms.contains(where: { lowerName.contains($0) }) {
            return nil
        }

        let relativePath = ancestorPath.isEmpty ? node.name : "\(ancestorPath)/\(node.name)"
        let keptChildren = (node.children ?? []).compactMap {
            filterNode($0, ancestorPath: relativePath, query: query)
        }

        let lowerPath = relativePath.lowercased()
        let matchesInclude = query.includeTerms.allSatisfy { lowerPath.contains($0) }
        let directRaw = matchesInclude ? node.directRawCount : 0
        let directNonRaw = (matchesInclude && !rawOnly) ? node.directNonRawCount : 0
        let directVideo = (matchesInclude && !rawOnly) ? node.directVideoCount : 0
        let hasMatchingDirectMedia = (directRaw + directNonRaw + directVideo) > 0

        guard !keptChildren.isEmpty || hasMatchingDirectMedia else {
            return nil
        }

        return FolderTreeNode(
            url: node.url,
            name: node.name,
            directRawCount: directRaw,
            directNonRawCount: directNonRaw,
            directVideoCount: directVideo,
            children: keptChildren
        )
    }

    private func collectSelectableURLs(in node: FolderTreeNode, into urls: inout [URL]) {
        if node.directCount(rawOnly: rawOnly) > 0 {
            urls.append(node.url)
        }
        if let children = node.children {
            for child in children {
                collectSelectableURLs(in: child, into: &urls)
            }
        }
    }

    private func accumulateSelectedCounts(
        in nodes: [FolderTreeNode],
        folders: inout Int,
        raw: inout Int,
        nonRaw: inout Int,
        video: inout Int
    ) {
        for node in nodes {
            if node.directCount(rawOnly: rawOnly) > 0, !uncheckedURLs.contains(node.url) {
                folders += 1
                raw += node.directRawCount
                nonRaw += rawOnly ? 0 : node.directNonRawCount
                video += rawOnly ? 0 : node.directVideoCount
            }
            if let children = node.children {
                accumulateSelectedCounts(in: children, folders: &folders, raw: &raw, nonRaw: &nonRaw, video: &video)
            }
        }
    }
}
