import Foundation

extension FolderModel {
    // MARK: bursts

    /// True when photo stacking is turned on.
    public var isBurstGroupingEnabled: Bool { stackRule.isEnabled }

    /// The burst membership of `url`, or nil when burst grouping is off or the photo is not part of a multi-frame burst.
    public func burstMember(for url: URL) -> BurstMember? { burstMembers[url] }

    /// The active photo's burst membership, if any.
    public var currentBurstMember: BurstMember? { currentURL.flatMap { burstMember(for: $0) } }

    /// Visible Grid stack state under `currentURL`, or nil when stacks cannot collapse or the active photo is not in a visible multi-frame stack.
    public var currentGridBurst: BurstCellState? {
        guard canCollapseBursts, let currentURL else { return nil }
        return gridProjection.burst(for: currentURL)
    }

    /// Visual burst connection marks for `displayed`. Empty (all nil) when burst grouping is off or not sorted by capture time.
    public func burstMarks(for displayed: [Photo]) -> [BurstMark?] {
        guard !isSimilarityActive, stackRule.isEnabled, filter.sortKey == .captureTime else {
            return Array(repeating: nil, count: displayed.count)
        }
        var members = burstMembers
        if !livePhotoPairs.isEmpty {
            for (stillURL, pair) in livePhotoPairs {
                if let member = members[stillURL] {
                    members[pair.video.url] = member
                }
            }
        }
        return BurstGrouping.marks(for: displayed, members: members)
    }

    /// True when bursts can be grouped and collapsed in Grid.
    public var canCollapseBursts: Bool { !isSimilarityActive && stackRule.isEnabled && filter.sortKey == .captureTime }

    /// Multi-frame burst IDs currently visible in Grid.
    public var visibleBurstIDs: Set<Int> {
        gridProjection.visibleBurstIDs
    }

    /// True when every visible burst in Grid is collapsed (or default mode is collapsed when no bursts exist).
    public var areAllBurstsCollapsed: Bool {
        gridProjection.areAllBurstsCollapsed
    }

    /// Index in `gridEntries` for `url`, matching either a visible cell or a hidden frame inside a collapsed stack.
    public func gridIndex(for url: URL) -> Int? {
        gridProjection.index(for: url)
    }

    /// The active photo's cell index in Grid.
    public var currentGridIndex: Int? {
        currentURL.flatMap { gridProjection.index(for: $0) }
    }

    /// All visible photos in the active photo's burst, for Loupe's burst mini-filmstrip.
    public var currentBurstPhotos: [Photo] {
        guard canCollapseBursts, let currentURL else { return [] }
        return BurstGrouping.burstPhotos(for: currentURL, in: visible, members: burstMembers)
    }

    /// Returns collapsed burst IDs represented by any URL in `urls`.
    public func collapsedBurstIDs(for urls: [URL]) -> Set<Int> {
        guard canCollapseBursts, !urls.isEmpty else { return [] }
        let projection = gridProjection
        var ids = Set<Int>()
        for url in urls {
            guard let index = projection.index(for: url),
                  case .collapsed(let burstID, _, _) = projection.entries[index].burst else { continue }
            ids.insert(burstID)
        }
        return ids
    }

    /// Toggles a single burst between collapsed and expanded in Grid.
    public func toggleBurst(_ burstID: Int) {
        burstExpansion.toggle(burstID)
        normalizeSelectionForCollapsedBursts()
    }

    /// Expands the given burst IDs inline in Grid.
    public func expandBursts(_ burstIDs: Set<Int>) {
        guard !burstIDs.isEmpty else { return }
        for id in burstIDs { burstExpansion.setExpanded(id) }
    }

    /// Switches all bursts between collapsed and expanded, returning the new default mode.
    @discardableResult
    public func toggleAllBursts() -> BurstExpansionState.DefaultMode {
        let mode = burstExpansion.toggleAll(in: visibleBurstIDs)
        normalizeSelectionForCollapsedBursts()
        return mode
    }

    /// Synchronizes `currentURL` and Grid `selection` with visible Grid cells (B-40).
    /// Normalizes `currentURL` to the stack cover when it points to a hidden frame inside a collapsed stack.
    @discardableResult
    public func normalizeForGridEntry() -> Bool {
        let projection = gridProjection
        let shownPhotos = projection.entries.map(\.photo)
        mutateSelection { $0.retain(shownPhotos) }
        guard let currentURL,
              let index = projection.index(for: currentURL) else {
            return false
        }
        let resolved = projection.entries[index].photo.url
        guard resolved != currentURL else { return false }
        assignCurrentURL(resolved)
        return true
    }

    private func normalizeSelectionForCollapsedBursts() {
        let projection = gridProjection
        let shownPhotos = projection.entries.map(\.photo)
        let shownVisible = visible
        mutateSelection { $0.retain(shownPhotos) }
        mutateLoupeSelection { $0.retain(shownVisible) }
        if let currentURL, let index = projection.index(for: currentURL) {
            let resolved = projection.entries[index].photo.url
            if resolved != currentURL {
                assignCurrentURL(resolved)
            }
        }
    }

    /// Moves the active photo across `gridEntries` (skipping hidden frames inside collapsed stacks).
    @discardableResult
    public func moveInGrid(_ step: Step) -> Bool {
        let projection = gridProjection
        let entries = projection.entries
        guard !entries.isEmpty else { return false }
        let from = currentURL.flatMap { projection.index(for: $0) } ?? 0
        let to = switch step {
        case .next: min(from + 1, entries.count - 1)
        case .previous: max(from - 1, 0)
        case .first: 0
        case .last: entries.count - 1
        }
        let targetURL = entries[to].photo.url
        guard targetURL != currentURL else { return false }
        assignCurrentURL(targetURL)
        return true
    }

    /// Makes the Grid cell at `index` active.
    @discardableResult
    public func setCurrentInGrid(index: Int) -> Bool {
        let entries = gridProjection.entries
        guard entries.indices.contains(index) else { return false }
        let targetURL = entries[index].photo.url
        guard targetURL != currentURL else { return false }
        assignCurrentURL(targetURL)
        return true
    }

    /// Extends the Grid selection to `index` in `gridEntries`.
    public func extendSelectionInGrid(toIndex index: Int) {
        applyExtendSelection(toIndex: index, in: gridEntries.map(\.photo))
    }

    /// Handles a Grid click across `gridEntries` so range selection never selects hidden frames inside collapsed bursts.
    public func clickInGrid(_ url: URL, mode: ClickMode) {
        applyClick(url, mode: mode, in: gridEntries.map(\.photo))
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) burst in Grid, including collapsed stacks.
    @discardableResult
    public func moveBurstInGrid(direction: Int) -> Bool {
        guard canCollapseBursts else { return false }
        let projection = gridProjection
        let entries = projection.entries
        guard !entries.isEmpty else { return false }
        let from = currentURL.flatMap { projection.index(for: $0) } ?? 0
        let to = BurstGrouping.stepInGrid(entries: entries, current: from, direction: direction)
        let targetURL = entries[to].photo.url
        guard targetURL != currentURL else { return false }
        assignCurrentURL(targetURL)
        return true
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) burst run in `visible`.
    /// Returns whether the current photo changed.
    @discardableResult
    public func moveBurst(direction: Int) -> Bool {
        guard stackRule.isEnabled, filter.sortKey == .captureTime else { return false }
        let shown = visible
        guard !shown.isEmpty else { return false }
        let from = currentIndex ?? 0
        let to = BurstGrouping.step(in: shown, current: from, direction: direction, members: burstMembers)
        guard to != from || currentURL == nil else { return false }
        assignCurrentURL(shown[to].url)
        return true
    }

    /// Moves to the first photo after the current stack in `visible` without skipping singletons (B-47).
    @discardableResult
    public func moveAfterBurst() -> Bool {
        guard stackRule.isEnabled else { return false }
        let shown = visible
        guard let from = currentIndex,
              let to = BurstGrouping.indexAfterStack(in: shown, current: from, members: burstMembers) else { return false }
        assignCurrentURL(shown[to].url)
        return true
    }

    /// Moves to the first Grid cell after the current stack without skipping singletons (B-47).
    @discardableResult
    public func moveAfterBurstInGrid() -> Bool {
        guard canCollapseBursts else { return false }
        let projection = gridProjection
        let entries = projection.entries
        guard let currentURL,
              let from = projection.index(for: currentURL),
              let to = BurstGrouping.indexAfterStackInGrid(entries: entries, current: from) else { return false }
        assignCurrentURL(entries[to].photo.url)
        return true
    }

    /// Rejects every other unstarred, unrejected frame in the same burst as `url` (or `currentURL` when nil) as one
    /// atomic undo step. Existing star ratings (1–5) on sibling frames are preserved.
    @discardableResult
    public func rejectRestOfBurst(keeping url: URL? = nil) -> RejectRestResult {
        guard let keeper = url ?? currentURL else { return .empty }
        return rejectRestOfBurst(keeping: [keeper])
    }

    /// Computes what `rejectRestOfBurst(keeping:)` would reject without mutating decisions.
    public func planRejectRestOfBurst(keeping keepers: Set<URL>) -> RejectRestResult {
        guard stackRule.isEnabled, !keepers.isEmpty else { return .empty }
        return BurstGrouping.rejectRest(keeping: keepers, in: photos, members: burstMembers)
    }

    /// Rejects every other unstarred, unrejected frame in the stack(s) touched by `keepers` as one atomic undo step.
    /// Every photo in `keepers` and every sibling with a star rating (1–5) is preserved.
    @discardableResult
    public func rejectRestOfBurst(keeping keepers: Set<URL>) -> RejectRestResult {
        guard stackRule.isEnabled, !keepers.isEmpty else { return .empty }
        let result = BurstGrouping.rejectRest(keeping: keepers, in: photos, members: burstMembers)
        guard !result.rejected.isEmpty else { return result }
        let updates: [(url: URL, decision: Decision)] = result.rejected.compactMap { target in
            guard let existing = photo(for: target) else { return nil }
            return (url: target, decision: existing.decision.withRating(.rejected))
        }
        applyDecisionBatch(updates, undoStepName: "Reject Rest of Stack")
        return result
    }
}
