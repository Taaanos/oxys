import Foundation

extension FolderModel {
    // MARK: Live Photos

    /// Distinct Live Photo still URLs currently visible as expandable cells in Grid (excludes collapsed burst covers).
    public var visibleLivePhotoStillURLs: Set<URL> {
        gridProjection.visibleLivePhotoStillURLs
    }

    /// True when every visible Live Photo in Grid is expanded (or default mode is expanded when none are visible).
    public var areAllLivePhotosExpanded: Bool {
        gridProjection.areAllLivePhotosExpanded
    }

    /// Toggles a single Live Photo pair between collapsed (1 cell) and expanded (2 cells) in Grid.
    public func toggleLivePhoto(_ stillURL: URL) {
        livePhotoExpansion.toggle(stillURL)
        normalizeSelectionForCollapsedLivePhotos()
    }

    /// Expands or collapses the given Live Photo pairs together in Grid.
    public func toggleLivePhotos(_ stillURLs: Set<URL>) {
        guard !stillURLs.isEmpty else { return }
        let allExpanded = stillURLs.allSatisfy { livePhotoExpansion.isExpanded($0) }
        for stillURL in stillURLs {
            if allExpanded {
                livePhotoExpansion.setCollapsed(stillURL)
            } else {
                livePhotoExpansion.setExpanded(stillURL)
            }
        }
        normalizeSelectionForCollapsedLivePhotos()
    }

    /// Switches all Live Photo pairs between collapsed and expanded, returning the new default mode.
    @discardableResult
    public func toggleAllLivePhotos() -> LivePhotoExpansionState.DefaultMode {
        let mode = livePhotoExpansion.toggleAll(in: visibleLivePhotoStillURLs)
        normalizeSelectionForCollapsedLivePhotos()
        return mode
    }

    /// Applies a new global default Live Photo Grid expansion mode.
    public func setLivePhotoDefaultExpansionMode(_ mode: LivePhotoExpansionState.DefaultMode) {
        livePhotoExpansion.setAll(mode)
        normalizeSelectionForCollapsedLivePhotos()
    }

    /// Paired Live Photo still URLs among `targets` that can be split into separate items.
    public func splittableLivePhotoStillURLs(for targets: [URL]) -> Set<URL> {
        Set(targets.compactMap { livePhotoStillURL(for: $0) })
    }

    /// Split Live Photo still URLs among `targets` that can be rejoined into pairs.
    public func rejoinableLivePhotoStillURLs(for targets: [URL]) -> Set<URL> {
        Set(targets.compactMap { splitLivePhotoStillURL(for: $0) })
    }

    /// Splits paired Live Photos into separate still and MOV items in the current session,
    /// copying existing metadata to both sidecars without modifying original files (ADR-018, B-36).
    @discardableResult
    public func splitLivePhotos(_ stillURLs: Set<URL>) -> Int {
        var splitCount = 0
        for stillURL in stillURLs {
            guard let pair = livePhotoPairs[stillURL],
                  let still = photo(for: stillURL) else { continue }
            let shouldCopyMetadata = !still.decision.isUndecided
                || still.sidecar.file != nil
                || still.sidecar.labelPreservation != .managed
            if shouldCopyMetadata {
                applyDecisionDirectly(
                    still.decision,
                    labelPreservation: still.sidecar.labelPreservation,
                    to: still.url
                )
                applyDecisionDirectly(
                    still.decision,
                    labelPreservation: still.sidecar.labelPreservation,
                    to: pair.video.url
                )
            }
            insertSplitLivePhotoStill(stillURL)
            livePhotoExpansion.removeOverride(stillURL)
            splitCount += 1
        }
        guard splitCount > 0 else { return 0 }
        forceFlushListRebuild()
        return splitCount
    }

    /// Rejoins previously split Live Photo pairs in the current session (ADR-018, B-36).
    @discardableResult
    public func rejoinLivePhotos(_ stillURLs: Set<URL>) -> Int {
        var rejoinedCount = 0
        for stillURL in stillURLs {
            if removeSplitLivePhotoStill(stillURL) {
                rejoinedCount += 1
            }
        }
        guard rejoinedCount > 0 else { return 0 }
        forceFlushListRebuild()
        return rejoinedCount
    }

    /// Builds a trash plan for `targets`, keeping paired Live Photo files together (ADR-018, B-36).
    public func trashPlan(for targets: [URL]) -> LivePhotoTrashPlan {
        buildLivePhotoTrashPlan(for: targets)
    }

    /// Removes files that were moved to the Trash from their owning folder sources.
    public func removeTrashedURLs(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        for source in sources {
            source.removeTrashed(urls)
        }
    }

    private func normalizeSelectionForCollapsedLivePhotos() {
        let entries = gridEntries
        let shownPhotos = entries.map(\.photo)
        let shownURLs = Set(shownPhotos.map(\.url))
        if let currentURL, !shownURLs.contains(currentURL),
           let stillURL = livePhotoStillURL(for: currentURL),
           shownURLs.contains(stillURL) {
            assignCurrentURL(stillURL)
        }
        mutateSelection { selection in
            remapSelection(&selection) { url in
                if !shownURLs.contains(url), let stillURL = livePhotoStillURL(for: url) { return stillURL }
                return url
            }
            selection.retain(shownPhotos)
        }
        let visiblePhotos = visible
        let visibleURLs = Set(visiblePhotos.map(\.url))
        mutateLoupeSelection { loupeSelection in
            remapSelection(&loupeSelection) { url in
                if !visibleURLs.contains(url), let stillURL = livePhotoStillURL(for: url) { return stillURL }
                return url
            }
            loupeSelection.retain(visiblePhotos)
        }
    }
}
