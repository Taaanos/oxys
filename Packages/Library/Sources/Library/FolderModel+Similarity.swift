import Foundation

extension FolderModel {
    // MARK: similarity

    /// Activates or clears visual similarity group projection in Grid, Loupe, and Compare (`ADR-020`).
    public func setSimilarityGroups(_ groups: [SimilarityGroup]?) {
        assignSimilarityGroups(groups)
        if groups == nil {
            let currentFilter = filter
            let labels = currentFilter.sortKey.usesFolderLabels ? folderLabels : [:]
            let matching = (currentFilter.isNarrowing || !currentFilter.isDefaultSort)
                ? currentFilter.apply(to: photos, folderLabels: labels)
                : photos
            mutateSelection { $0.retain(matching) }
            mutateLoupeSelection { $0.retain(matching) }
            if let currentURL {
                if !matching.contains(where: { $0.url == currentURL }) {
                    assignCurrentURL(nearestShown(to: currentURL, in: matching))
                }
            } else {
                assignCurrentURL(matching.first?.url)
            }
            return
        }
        let shown = visible
        mutateSelection { $0.retain(shown) }
        mutateLoupeSelection { $0.retain(shown) }
        if let currentURL {
            if visibleIndex(of: currentURL) == nil {
                assignCurrentURL(shown.first?.url)
            }
        } else {
            assignCurrentURL(shown.first?.url)
        }
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) active similarity group.
    /// Returns whether the current photo changed.
    @discardableResult
    public func moveSimilarityGroup(direction: Int) -> Bool {
        guard let groups = activeSimilarityGroups,
              let target = SimilarityActions.step(in: groups, currentURL: currentURL, direction: direction),
              target != currentURL
        else { return false }
        assignCurrentURL(target)
        return true
    }

    /// True when any active multi-photo similarity group contains at least one canonicalized URL from `keepers`.
    public func hasActiveSimilarityGroup(for keepers: Set<URL>) -> Bool {
        guard let groups = activeSimilarityGroups, !keepers.isEmpty else { return false }
        let canonical = Set(keepers.map { livePhotoStillURL(for: $0) ?? $0 })
        return groups.contains { group in
            group.memberURLs.count >= 2 && group.memberURLs.contains { canonical.contains($0) }
        }
    }

    /// Computes what `applySimilarityAction(_:keeping:)` would change without mutating decisions.
    public func planSimilarityAction(_ action: SimilarityAction, keeping keepers: Set<URL>) -> SimilarityActionResult {
        guard let groups = activeSimilarityGroups, !keepers.isEmpty else { return .empty(for: action) }
        let canonical = Set(keepers.map { livePhotoStillURL(for: $0) ?? $0 })
        return SimilarityActions.siblingTargets(for: action, keeping: canonical, in: groups, photos: photos)
    }

    /// Applies a sibling action to the active similarity group(s) touched by `keepers` as one atomic undo step.
    @discardableResult
    public func applySimilarityAction(_ action: SimilarityAction, keeping keepers: Set<URL>) -> SimilarityActionResult {
        guard let groups = activeSimilarityGroups, !keepers.isEmpty else { return .empty(for: action) }
        let canonical = Set(keepers.map { livePhotoStillURL(for: $0) ?? $0 })
        let result = SimilarityActions.siblingTargets(for: action, keeping: canonical, in: groups, photos: photos)
        guard !result.changes.isEmpty else { return result }
        let updates = result.changes.map { (url: $0.url, decision: $0.to) }
        applyDecisionBatch(updates, undoStepName: action.undoStepName)
        return result
    }
}
