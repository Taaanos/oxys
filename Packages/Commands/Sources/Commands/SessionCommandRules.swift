/// Direction for stepping between stacks or similarity groups.
public enum GroupStepDirection: Equatable, Sendable {
    case next
    case previous
}

/// Which view advances after a cull command runs.
public enum CullAdvanceTarget: Equatable, Sendable {
    case none
    case grid
    case loupe
}

/// Action taken by unmodified `Esc` in Loupe before falling through to `view.grid` (ADR-013, B-45).
public enum LoupeEscapeAction: Equatable, Sendable {
    case exitSlideshow
    case clearExifFocus
    case exitToGrid
}

/// Pure availability predicates, dynamic menu titles, and auto-advance rules for session commands.
public enum SessionCommandRules: Sendable {
    // MARK: Selection availability

    public static func canSelect(in mode: ViewMode, filmStripVisible: Bool) -> Bool {
        switch mode {
        case .grid: true
        case .loupe: filmStripVisible
        case .compare: false
        }
    }

    public static func canSelectNone(activeSelectionCount: Int) -> Bool {
        activeSelectionCount > 0
    }

    public static func canCancelGridSelection(hasGridSelection: Bool) -> Bool {
        hasGridSelection
    }

    public static func canDeselectActive(
        in mode: ViewMode,
        filmStripVisible: Bool,
        hasCurrentPhoto: Bool,
        isCurrentSelectedInGrid: Bool,
        isCurrentSelectedInLoupe: Bool
    ) -> Bool {
        guard canSelect(in: mode, filmStripVisible: filmStripVisible), hasCurrentPhoto else {
            return false
        }
        return switch mode {
        case .grid: isCurrentSelectedInGrid
        case .loupe: isCurrentSelectedInLoupe
        case .compare: false
        }
    }

    // MARK: Inspection, RAW, video, Live Photo, file availability

    public static func allowsPhotoInspection(in mode: ViewMode, currentItemAllowsInspection: Bool) -> Bool {
        mode == .compare || currentItemAllowsInspection
    }

    public static func allowsRawDevelop(
        in mode: ViewMode,
        currentItemAllowsInspection: Bool,
        canDevelop: Bool
    ) -> Bool {
        canDevelop && allowsPhotoInspection(in: mode, currentItemAllowsInspection: currentItemAllowsInspection)
    }

    public static func allowsVideoPlayback(
        in mode: ViewMode,
        isCurrentVideo: Bool,
        isVideoUnsupported: Bool
    ) -> Bool {
        mode == .loupe && isCurrentVideo && !isVideoUnsupported
    }

    public static func allowsLivePhotoReplay(
        in mode: ViewMode,
        isCurrentLivePhoto: Bool,
        isPresentedVideo: Bool,
        hasLoupeFailure: Bool
    ) -> Bool {
        mode == .loupe && isCurrentLivePhoto && !isPresentedVideo && !hasLoupeFailure
    }

    public static func allowsExport(isExportRunning: Bool, hasExportableTarget: Bool) -> Bool {
        !isExportRunning && hasExportableTarget
    }

    public static func allowsAirDrop(
        isAirDropRunning: Bool,
        hasFileTargets: Bool,
        isServiceAvailable: Bool
    ) -> Bool {
        !isAirDropRunning && hasFileTargets && isServiceAvailable
    }

    public static func allowsAirDropOriginals(
        hasFileTargets: Bool,
        isServiceAvailable: Bool
    ) -> Bool {
        hasFileTargets && isServiceAvailable
    }

    public static func allowsLocalSend(
        isShareRunning: Bool,
        hasFileTargets: Bool,
        isInstalled: Bool
    ) -> Bool {
        !isShareRunning && hasFileTargets && isInstalled
    }

    public static func allowsLocalSendOriginals(
        hasFileTargets: Bool,
        isInstalled: Bool
    ) -> Bool {
        hasFileTargets && isInstalled
    }

    public static func allowsExternalEdit(hasFileTargets: Bool, hasDefaultEditor: Bool) -> Bool {
        hasFileTargets && hasDefaultEditor
    }

    public static func allowsEditInChooser(hasFileTargets: Bool, hasInstalledEditor: Bool) -> Bool {
        hasFileTargets && hasInstalledEditor
    }

    public static func canSaveDecisions(unsavedCount: Int) -> Bool {
        unsavedCount > 0
    }

    // MARK: Stack and similarity group availability and titles

    public static func canStepGroup(
        isSimilarityActive: Bool,
        hasSimilarityGroups: Bool,
        isBurstGroupingEnabled: Bool,
        isSortedByCaptureTime: Bool
    ) -> Bool {
        if isSimilarityActive {
            return hasSimilarityGroups
        }
        return isBurstGroupingEnabled && isSortedByCaptureTime
    }

    public static func canToggleStack(canCollapseBursts: Bool, hasCurrentVisibleBurst: Bool) -> Bool {
        canCollapseBursts && hasCurrentVisibleBurst
    }

    public static func toggleStackTitle(isCollapsed: Bool) -> String {
        isCollapsed ? "Expand Stack" : "Collapse Stack"
    }

    public static func canCollapseAllStacks(canCollapseBursts: Bool, hasVisibleBursts: Bool) -> Bool {
        canCollapseBursts && hasVisibleBursts
    }

    public static func canRejectRest(
        isSimilarityActive: Bool,
        hasActiveSimilarityGroup: Bool,
        hasBurstMember: Bool
    ) -> Bool {
        if isSimilarityActive {
            return hasActiveSimilarityGroup
        }
        return hasBurstMember
    }

    public static func canRunSimilaritySiblingAction(
        isSimilarityActive: Bool,
        hasActiveSimilarityGroup: Bool
    ) -> Bool {
        isSimilarityActive && hasActiveSimilarityGroup
    }

    public static func groupStepTitle(direction: GroupStepDirection, isSimilarityActive: Bool) -> String {
        switch direction {
        case .next:
            isSimilarityActive ? "Next Group" : "Next Stack"
        case .previous:
            isSimilarityActive ? "Previous Group" : "Previous Stack"
        }
    }

    public static func collapseAllStacksTitle(allCollapsed: Bool) -> String {
        allCollapsed ? "Expand All Stacks" : "Collapse All Stacks"
    }

    public static func rejectRestTitle(isSimilarityActive: Bool) -> String {
        isSimilarityActive ? "Reject Rest of Group" : "Reject Rest of Stack"
    }

    // MARK: Info, EXIF, and Inspector availability

    public static func canStepExifField(exifVisible: Bool, inspectorActive: Bool) -> Bool {
        exifVisible && !inspectorActive
    }

    public static func canCopyInfo(hasInspectorValue: Bool, exifVisible: Bool, hasExif: Bool) -> Bool {
        hasInspectorValue || (exifVisible && hasExif)
    }

    public static func loupeEscapeAction(
        isSlideshowActive: Bool,
        exifVisible: Bool,
        hasFocusedExifField: Bool
    ) -> LoupeEscapeAction {
        if isSlideshowActive { return .exitSlideshow }
        if exifVisible && hasFocusedExifField { return .clearExifFocus }
        return .exitToGrid
    }

    // MARK: Multi-folder and Filter/Sort availability

    public static func canSeparateTabs(folderCount: Int) -> Bool {
        folderCount >= 2
    }

    public static func canSortByFolder(folderCount: Int) -> Bool {
        folderCount >= 2
    }

    public static func canSortByDuration(isVideoOnlyFilter: Bool) -> Bool {
        isVideoOnlyFilter
    }

    // MARK: Dynamic titles

    public static func editInDefaultTitle(editorName: String?) -> String {
        editorName.map { "Edit in \($0)" } ?? "Edit in External Editor"
    }

    public static func exportCancelTitle(isRunning: Bool) -> String {
        isRunning ? "Cancel Export" : "Close Export Summary"
    }

    public static func airDropTitle(formatTitle: String, hasRawTarget: Bool) -> String {
        hasRawTarget ? "AirDrop \(formatTitle)…" : "AirDrop…"
    }

    public static func localSendTitle(formatTitle: String, hasRawTarget: Bool) -> String {
        hasRawTarget ? "LocalSend \(formatTitle)…" : "LocalSend…"
    }

    public static func backgroundCancelTitle(
        isAirDropRunning: Bool,
        isAirDropShowing: Bool,
        shareDestinationName: String = "AirDrop",
        isExportRunning: Bool
    ) -> String {
        if isAirDropRunning {
            "Cancel \(shareDestinationName)"
        } else if isAirDropShowing {
            "Close \(shareDestinationName) Notice"
        } else if isExportRunning {
            "Cancel Export"
        } else {
            "Close Export Summary"
        }
    }

    public static func filmStripTitle(
        mode: ViewMode,
        filmStripVisible: Bool,
        savedShowFilmStrip: Bool
    ) -> String {
        (mode == .loupe ? filmStripVisible : savedShowFilmStrip) ? "Hide Film Strip" : "Show Film Strip"
    }

    public static func toolbarTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Toolbar" : "Show Toolbar"
    }

    public static func tabBarTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Tab Bar" : "Show Tab Bar"
    }

    public static func focusModeTitle(isOn: Bool) -> String {
        isOn ? "Exit Focus Mode" : "Enter Focus Mode"
    }

    public static func slideshowTitle(isActive: Bool) -> String {
        isActive ? "Exit Slideshow" : "Start Slideshow"
    }

    public static func fullScreenTitle(isFullScreen: Bool) -> String {
        isFullScreen ? "Exit Full Screen" : "Enter Full Screen"
    }

    public static func decisionTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Decision" : "Show Decision"
    }

    public static func truthBadgeTitle(isVisible: Bool) -> String {
        isVisible ? "Hide RAW Badge" : "Show RAW Badge"
    }

    public static func histogramTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Histogram" : "Show Histogram"
    }

    public static func inspectorTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Inspector" : "Show Inspector"
    }

    public static func filterBarTitle(isVisible: Bool) -> String {
        isVisible ? "Hide Filter Bar" : "Show Filter Bar"
    }

    public static func videoPlayPauseTitle(isPlaying: Bool) -> String {
        isPlaying ? "Pause" : "Play"
    }

    public static func livePhotoToggleExpandTitle(targetCount: Int, allExpanded: Bool) -> String {
        if targetCount > 1 {
            return allExpanded ? "Collapse Live Photos" : "Expand Live Photos"
        }
        return allExpanded ? "Collapse Live Photo" : "Expand Live Photo"
    }

    public static func livePhotoExpandAllTitle(allExpanded: Bool) -> String {
        allExpanded ? "Collapse All Live Photos" : "Expand All Live Photos"
    }

    public static func livePhotoSplitTitle(count: Int) -> String {
        count > 1 ? "Split Live Photos" : "Split Live Photo"
    }

    public static func livePhotoRejoinTitle(count: Int) -> String {
        count > 1 ? "Rejoin Live Photos" : "Rejoin Live Photo"
    }

    public static func toggleTargetSetTitle(targetName: String, allInSet: Bool) -> String {
        allInSet ? "Remove from “\(targetName)”" : "Add to “\(targetName)”"
    }

    public static func toggleLightTableTitle(allOnLightTable: Bool) -> String {
        allOnLightTable ? "Remove from Light Table" : "Add to Light Table"
    }

    public static func filterByTargetSetTitle(targetName: String) -> String {
        "In “\(targetName)”"
    }

    public static func undoTitle(actionName: String?) -> String {
        actionName.map { "Undo \($0)" } ?? "Undo"
    }

    public static func redoTitle(actionName: String?) -> String {
        actionName.map { "Redo \($0)" } ?? "Redo"
    }

    // MARK: Auto-advance resolution

    public static func shouldAdvanceAfterCull(autoAdvanceSetting: Bool, isShiftAdvancing: Bool) -> Bool {
        autoAdvanceSetting != isShiftAdvancing
    }

    public static func cullAdvanceTarget(
        in mode: ViewMode,
        autoAdvanceSetting: Bool,
        isShiftAdvancing: Bool,
        targetCount: Int = 1
    ) -> CullAdvanceTarget {
        guard shouldAdvanceAfterCull(autoAdvanceSetting: autoAdvanceSetting, isShiftAdvancing: isShiftAdvancing) else {
            return .none
        }
        return switch mode {
        case .grid: targetCount == 1 ? .grid : .none
        case .loupe: .loupe
        case .compare: .none
        }
    }
}
