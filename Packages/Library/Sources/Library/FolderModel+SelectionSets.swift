import Foundation

extension FolderModel {
    /// Counts how many photos in the open folder(s) belong to each selection set.
    public func selectionSetCounts() -> [SelectionSet: Int] {
        SelectionSetRules.counts(in: photos)
    }

    /// Sorted unique selection sets across the open folder(s), active target, and known recent sets.
    public func availableSelectionSets(activeTarget: SelectionSet, knownSets: [SelectionSet]) -> [SelectionSet] {
        SelectionSetRules.availableSets(in: photos, activeTarget: activeTarget, knownSets: knownSets)
    }

    /// Resolves whether toggling `target` on `urls` should add or remove membership.
    public func selectionSetAction(for urls: [URL], target: SelectionSet) -> CullAction {
        var seen = Set<URL>()
        var decisions: [Decision] = []
        decisions.reserveCapacity(urls.count)
        for rawURL in urls {
            let url = livePhotoStillURL(for: rawURL) ?? rawURL
            guard seen.insert(url).inserted, let decision = decision(for: url) else { continue }
            decisions.append(decision)
        }
        return SelectionSetRules.toggleAction(for: decisions, target: target)
    }
}
