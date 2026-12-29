import Foundation

/// A rule for "select by rating, label or reject" (⌥⌘A). Both parts must match; `nil` means any.
public struct SelectionCriteria: Sendable, Hashable {
    public enum Rating: Sendable, Hashable {
        case exactly(Int)
        case atLeast(Int)
        case atMost(Int)
        case unrated
        case rejected
    }

    public enum Label: Sendable, Hashable {
        case unlabeled
        case color(ColorLabel)
    }

    public var rating: Rating?
    public var label: Label?

    public init(rating: Rating? = nil, label: Label? = nil) {
        self.rating = rating
        self.label = label
    }

    public var isEmpty: Bool { rating == nil && label == nil }

    public func matches(_ decision: Decision) -> Bool {
        switch rating {
        case nil: break
        case .exactly(let n): if decision.isReject || decision.stars != n { return false }
        case .atLeast(let n): if decision.stars < n || decision.isReject { return false }
        case .atMost(let n): if decision.stars > n || decision.isReject { return false }
        case .unrated: if decision.rating != 0 { return false }
        case .rejected: if !decision.isReject { return false }
        }
        switch label {
        case nil: break
        case .unlabeled: if decision.label != nil { return false }
        case .color(let color): if decision.label != color { return false }
        }
        return true
    }

    /// "3 stars or more, red label", for the status line and VoiceOver.
    public var summary: String {
        var parts: [String] = []
        switch rating {
        case nil: break
        case .exactly(let n): parts.append(n == 1 ? "1 star" : "\(n) stars")
        case .atMost(let n): parts.append(n == 1 ? "1 star or fewer" : "\(n) stars or fewer")
        case .atLeast(let n): parts.append(n == 1 ? "1 star or more" : "\(n) stars or more")
        case .unrated: parts.append("unrated")
        case .rejected: parts.append("rejected")
        }
        switch label {
        case nil: break
        case .unlabeled: parts.append("no label")
        case .color(let color): parts.append("\(color.name.lowercased()) label")
        }
        return parts.isEmpty ? "all photos" : parts.joined(separator: ", ")
    }
}

/// Generic selection state with a range-selection anchor over an externally ordered list of IDs.
public struct OrderedSelection<ID: Hashable & Sendable>: Sendable, Equatable {
    public private(set) var ids: Set<ID> = []
    public private(set) var anchor: ID?

    public init(ids: Set<ID> = [], anchor: ID? = nil, pruneAnchor: Bool = true) {
        self.ids = ids
        if pruneAnchor {
            self.anchor = anchor.flatMap { ids.contains($0) ? $0 : nil }
        } else {
            self.anchor = anchor
        }
    }

    public var count: Int { ids.count }
    public var isEmpty: Bool { ids.isEmpty }
    public func contains(_ id: ID) -> Bool { ids.contains(id) }

    public mutating func removeAll() {
        ids = []
        anchor = nil
    }

    public mutating func selectAll(_ ordered: [ID]) {
        ids = Set(ordered)
    }

    public mutating func deselect(_ id: ID) {
        ids.remove(id)
    }

    public mutating func invert(_ ordered: [ID]) {
        ids = Set(ordered).subtracting(ids)
    }

    public mutating func replaceIDs(_ newIDs: Set<ID>) {
        ids = newIDs
    }

    /// `⌘`-click: flips one item and makes it the anchor.
    public mutating func toggle(_ id: ID) {
        if !ids.insert(id).inserted { ids.remove(id) }
        anchor = id
    }

    /// Plain click: only this item is selected.
    public mutating func select(only id: ID) {
        ids = [id]
        anchor = id
    }

    /// `⇧`-click or `⇧`-arrow: selects everything from the anchor (or `active`) to `target`.
    public mutating func extend(to target: ID, from active: ID?, in ordered: [ID], additive: Bool = false) {
        guard let end = ordered.firstIndex(of: target) else { return }
        let start = (anchor ?? active).flatMap { ordered.firstIndex(of: $0) } ?? end
        if anchor == nil { anchor = ordered[start] }
        let range = ordered[min(start, end)...max(start, end)]
        ids = additive ? ids.union(range) : Set(range)
    }

    /// Drops IDs no longer in `present`.
    public mutating func retain(_ present: Set<ID>) {
        guard !ids.isEmpty || anchor != nil else { return }
        ids.formIntersection(present)
        if let anchor, !present.contains(anchor) { self.anchor = nil }
    }
}

/// Which photos are selected, apart from the active one (M-19). Photos are named by URL so a re-sort cannot
/// change what is selected. The order of `photos` passed to each operation is the order on screen.
public struct Selection: Sendable, Equatable {
    private var storage: OrderedSelection<URL>

    public var urls: Set<URL> { storage.ids }
    /// Where a `⇧` range starts: the last photo that was clicked or toggled on.
    public var anchor: URL? { storage.anchor }

    public init() {
        self.storage = OrderedSelection()
    }

    public init(urls: Set<URL>, anchor: URL?) {
        self.storage = OrderedSelection(ids: urls, anchor: anchor)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public func contains(_ url: URL) -> Bool { storage.contains(url) }

    public mutating func removeAll() { storage.removeAll() }

    public mutating func selectAll(_ photos: [Photo]) { storage.selectAll(photos.map(\.url)) }

    public mutating func deselect(_ url: URL) { storage.deselect(url) }

    public mutating func invert(_ photos: [Photo]) { storage.invert(photos.map(\.url)) }

    public mutating func select(matching criteria: SelectionCriteria, in photos: [Photo]) {
        storage.replaceIDs(Set(photos.filter { criteria.matches($0.decision) }.map(\.url)))
    }

    /// `⌘`-click: flips one photo and makes it the anchor.
    public mutating func toggle(_ url: URL) { storage.toggle(url) }

    /// Plain click: only this photo is selected.
    public mutating func select(only url: URL) { storage.select(only: url) }

    /// `⇧`-click, or `⇧`-arrow: everything from the anchor to `url` is selected (and what was selected stays
    /// when `additive`). Without an anchor the range starts at `from`, the active photo.
    public mutating func extend(to url: URL, from active: URL?, in photos: [Photo], additive: Bool = false) {
        storage.extend(to: url, from: active, in: photos.map(\.url), additive: additive)
    }

    /// Drops what is no longer in the list (a folder reopened, a file deleted, a filter that hides it).
    public mutating func retain(_ photos: [Photo]) {
        storage.retain(Set(photos.map(\.url)))
    }
}
