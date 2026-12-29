import Testing
@testable import Commands

@Test func selectionAvailabilityRespectsModeAndFilmStrip() {
    #expect(SessionCommandRules.canSelect(in: .grid, filmStripVisible: false))
    #expect(SessionCommandRules.canSelect(in: .loupe, filmStripVisible: true))
    #expect(!SessionCommandRules.canSelect(in: .loupe, filmStripVisible: false))
    #expect(!SessionCommandRules.canSelect(in: .compare, filmStripVisible: true))

    #expect(SessionCommandRules.canSelectNone(activeSelectionCount: 1))
    #expect(!SessionCommandRules.canSelectNone(activeSelectionCount: 0))
    #expect(SessionCommandRules.canCancelGridSelection(hasGridSelection: true))
    #expect(!SessionCommandRules.canCancelGridSelection(hasGridSelection: false))

    #expect(SessionCommandRules.canDeselectActive(
        in: .grid,
        filmStripVisible: false,
        hasCurrentPhoto: true,
        isCurrentSelectedInGrid: true,
        isCurrentSelectedInLoupe: false
    ))
    #expect(!SessionCommandRules.canDeselectActive(
        in: .grid,
        filmStripVisible: false,
        hasCurrentPhoto: true,
        isCurrentSelectedInGrid: false,
        isCurrentSelectedInLoupe: true
    ))
    #expect(SessionCommandRules.canDeselectActive(
        in: .loupe,
        filmStripVisible: true,
        hasCurrentPhoto: true,
        isCurrentSelectedInGrid: false,
        isCurrentSelectedInLoupe: true
    ))
    #expect(!SessionCommandRules.canDeselectActive(
        in: .loupe,
        filmStripVisible: false,
        hasCurrentPhoto: true,
        isCurrentSelectedInGrid: true,
        isCurrentSelectedInLoupe: true
    ))
    #expect(!SessionCommandRules.canDeselectActive(
        in: .compare,
        filmStripVisible: true,
        hasCurrentPhoto: true,
        isCurrentSelectedInGrid: true,
        isCurrentSelectedInLoupe: true
    ))
    #expect(!SessionCommandRules.canDeselectActive(
        in: .grid,
        filmStripVisible: false,
        hasCurrentPhoto: false,
        isCurrentSelectedInGrid: true,
        isCurrentSelectedInLoupe: true
    ))
}

@Test func inspectionMediaFileAndInfoAvailability() {
    #expect(SessionCommandRules.allowsPhotoInspection(in: .compare, currentItemAllowsInspection: false))
    #expect(SessionCommandRules.allowsPhotoInspection(in: .loupe, currentItemAllowsInspection: true))
    #expect(!SessionCommandRules.allowsPhotoInspection(in: .loupe, currentItemAllowsInspection: false))

    #expect(SessionCommandRules.allowsRawDevelop(in: .loupe, currentItemAllowsInspection: true, canDevelop: true))
    #expect(!SessionCommandRules.allowsRawDevelop(in: .loupe, currentItemAllowsInspection: true, canDevelop: false))
    #expect(SessionCommandRules.allowsRawDevelop(in: .compare, currentItemAllowsInspection: false, canDevelop: true))

    #expect(SessionCommandRules.allowsVideoPlayback(in: .loupe, isCurrentVideo: true, isVideoUnsupported: false))
    #expect(!SessionCommandRules.allowsVideoPlayback(in: .grid, isCurrentVideo: true, isVideoUnsupported: false))
    #expect(!SessionCommandRules.allowsVideoPlayback(in: .loupe, isCurrentVideo: true, isVideoUnsupported: true))

    #expect(SessionCommandRules.allowsLivePhotoReplay(in: .loupe, isCurrentLivePhoto: true, isPresentedVideo: false, hasLoupeFailure: false))
    #expect(!SessionCommandRules.allowsLivePhotoReplay(in: .loupe, isCurrentLivePhoto: true, isPresentedVideo: true, hasLoupeFailure: false))
    #expect(!SessionCommandRules.allowsLivePhotoReplay(in: .loupe, isCurrentLivePhoto: true, isPresentedVideo: false, hasLoupeFailure: true))
    #expect(!SessionCommandRules.allowsLivePhotoReplay(in: .grid, isCurrentLivePhoto: true, isPresentedVideo: false, hasLoupeFailure: false))

    #expect(SessionCommandRules.allowsExport(isExportRunning: false, hasExportableTarget: true))
    #expect(!SessionCommandRules.allowsExport(isExportRunning: true, hasExportableTarget: true))
    #expect(!SessionCommandRules.allowsExport(isExportRunning: false, hasExportableTarget: false))

    #expect(SessionCommandRules.allowsExternalEdit(hasFileTargets: true, hasDefaultEditor: true))
    #expect(!SessionCommandRules.allowsExternalEdit(hasFileTargets: true, hasDefaultEditor: false))
    #expect(SessionCommandRules.allowsEditInChooser(hasFileTargets: true, hasInstalledEditor: true))
    #expect(!SessionCommandRules.allowsEditInChooser(hasFileTargets: true, hasInstalledEditor: false))
    #expect(!SessionCommandRules.allowsEditInChooser(hasFileTargets: false, hasInstalledEditor: true))
    #expect(!SessionCommandRules.canSaveDecisions(unsavedCount: 0))
    #expect(SessionCommandRules.canSaveDecisions(unsavedCount: 3))

    #expect(SessionCommandRules.canStepExifField(exifVisible: true, inspectorActive: false))
    #expect(!SessionCommandRules.canStepExifField(exifVisible: true, inspectorActive: true))
    #expect(SessionCommandRules.canCopyInfo(hasInspectorValue: true, exifVisible: false, hasExif: false))
    #expect(SessionCommandRules.canCopyInfo(hasInspectorValue: false, exifVisible: true, hasExif: true))
    #expect(!SessionCommandRules.canCopyInfo(hasInspectorValue: false, exifVisible: true, hasExif: false))

    #expect(!SessionCommandRules.canSeparateTabs(folderCount: 1))
    #expect(SessionCommandRules.canSeparateTabs(folderCount: 2))
    #expect(!SessionCommandRules.canSortByFolder(folderCount: 1))
    #expect(SessionCommandRules.canSortByFolder(folderCount: 2))
    #expect(SessionCommandRules.canSortByDuration(isVideoOnlyFilter: true))
    #expect(!SessionCommandRules.canSortByDuration(isVideoOnlyFilter: false))
}

@Test func stackAndSimilarityGroupRulesAndDynamicTitles() {
    #expect(SessionCommandRules.canStepGroup(
        isSimilarityActive: true,
        hasSimilarityGroups: true,
        isBurstGroupingEnabled: false,
        isSortedByCaptureTime: false
    ))
    #expect(!SessionCommandRules.canStepGroup(
        isSimilarityActive: true,
        hasSimilarityGroups: false,
        isBurstGroupingEnabled: true,
        isSortedByCaptureTime: true
    ))
    #expect(SessionCommandRules.canStepGroup(
        isSimilarityActive: false,
        hasSimilarityGroups: false,
        isBurstGroupingEnabled: true,
        isSortedByCaptureTime: true
    ))
    #expect(!SessionCommandRules.canStepGroup(
        isSimilarityActive: false,
        hasSimilarityGroups: true,
        isBurstGroupingEnabled: true,
        isSortedByCaptureTime: false
    ))

    #expect(SessionCommandRules.canToggleStack(canCollapseBursts: true, hasCurrentVisibleBurst: true))
    #expect(!SessionCommandRules.canToggleStack(canCollapseBursts: true, hasCurrentVisibleBurst: false))
    #expect(!SessionCommandRules.canToggleStack(canCollapseBursts: false, hasCurrentVisibleBurst: true))
    #expect(SessionCommandRules.toggleStackTitle(isCollapsed: true) == "Expand Stack")
    #expect(SessionCommandRules.toggleStackTitle(isCollapsed: false) == "Collapse Stack")

    #expect(SessionCommandRules.canCollapseAllStacks(canCollapseBursts: true, hasVisibleBursts: true))
    #expect(!SessionCommandRules.canCollapseAllStacks(canCollapseBursts: true, hasVisibleBursts: false))

    #expect(SessionCommandRules.canRejectRest(isSimilarityActive: true, hasActiveSimilarityGroup: true, hasBurstMember: false))
    #expect(!SessionCommandRules.canRejectRest(isSimilarityActive: true, hasActiveSimilarityGroup: false, hasBurstMember: true))
    #expect(SessionCommandRules.canRejectRest(isSimilarityActive: false, hasActiveSimilarityGroup: false, hasBurstMember: true))
    #expect(SessionCommandRules.canRunSimilaritySiblingAction(isSimilarityActive: true, hasActiveSimilarityGroup: true))
    #expect(!SessionCommandRules.canRunSimilaritySiblingAction(isSimilarityActive: false, hasActiveSimilarityGroup: true))

    #expect(SessionCommandRules.groupStepTitle(direction: .next, isSimilarityActive: true) == "Next Group")
    #expect(SessionCommandRules.groupStepTitle(direction: .next, isSimilarityActive: false) == "Next Stack")
    #expect(SessionCommandRules.groupStepTitle(direction: .previous, isSimilarityActive: true) == "Previous Group")
    #expect(SessionCommandRules.groupStepTitle(direction: .previous, isSimilarityActive: false) == "Previous Stack")
    #expect(SessionCommandRules.collapseAllStacksTitle(allCollapsed: true) == "Expand All Stacks")
    #expect(SessionCommandRules.collapseAllStacksTitle(allCollapsed: false) == "Collapse All Stacks")
    #expect(SessionCommandRules.rejectRestTitle(isSimilarityActive: true) == "Reject Rest of Group")
    #expect(SessionCommandRules.rejectRestTitle(isSimilarityActive: false) == "Reject Rest of Stack")
}

@Test func dynamicTitlesAndAutoAdvanceResolution() {
    #expect(SessionCommandRules.editInDefaultTitle(editorName: "Capture One") == "Edit in Capture One")
    #expect(SessionCommandRules.editInDefaultTitle(editorName: nil) == "Edit in External Editor")
    #expect(SessionCommandRules.exportCancelTitle(isRunning: true) == "Cancel Export")
    #expect(SessionCommandRules.exportCancelTitle(isRunning: false) == "Close Export Summary")

    #expect(SessionCommandRules.filmStripTitle(mode: .loupe, filmStripVisible: true, savedShowFilmStrip: false) == "Hide Film Strip")
    #expect(SessionCommandRules.filmStripTitle(mode: .loupe, filmStripVisible: false, savedShowFilmStrip: true) == "Show Film Strip")
    #expect(SessionCommandRules.filmStripTitle(mode: .grid, filmStripVisible: false, savedShowFilmStrip: true) == "Hide Film Strip")
    #expect(SessionCommandRules.filmStripTitle(mode: .compare, filmStripVisible: true, savedShowFilmStrip: false) == "Show Film Strip")

    #expect(SessionCommandRules.toolbarTitle(isVisible: true) == "Hide Toolbar")
    #expect(SessionCommandRules.tabBarTitle(isVisible: false) == "Show Tab Bar")
    #expect(SessionCommandRules.focusModeTitle(isOn: true) == "Exit Focus Mode")
    #expect(SessionCommandRules.fullScreenTitle(isFullScreen: false) == "Enter Full Screen")
    #expect(SessionCommandRules.decisionTitle(isVisible: true) == "Hide Decision")
    #expect(SessionCommandRules.truthBadgeTitle(isVisible: false) == "Show RAW Badge")
    #expect(SessionCommandRules.histogramTitle(isVisible: true) == "Hide Histogram")
    #expect(SessionCommandRules.inspectorTitle(isVisible: false) == "Show Inspector")
    #expect(SessionCommandRules.filterBarTitle(isVisible: true) == "Hide Filter Bar")
    #expect(SessionCommandRules.videoPlayPauseTitle(isPlaying: true) == "Pause")
    #expect(SessionCommandRules.videoPlayPauseTitle(isPlaying: false) == "Play")

    #expect(SessionCommandRules.livePhotoToggleExpandTitle(targetCount: 1, allExpanded: false) == "Expand Live Photo")
    #expect(SessionCommandRules.livePhotoToggleExpandTitle(targetCount: 2, allExpanded: true) == "Collapse Live Photos")
    #expect(SessionCommandRules.livePhotoExpandAllTitle(allExpanded: false) == "Expand All Live Photos")
    #expect(SessionCommandRules.livePhotoSplitTitle(count: 1) == "Split Live Photo")
    #expect(SessionCommandRules.livePhotoSplitTitle(count: 3) == "Split Live Photos")
    #expect(SessionCommandRules.livePhotoRejoinTitle(count: 1) == "Rejoin Live Photo")
    #expect(SessionCommandRules.livePhotoRejoinTitle(count: 2) == "Rejoin Live Photos")

    #expect(SessionCommandRules.undoTitle(actionName: "Reject") == "Undo Reject")
    #expect(SessionCommandRules.undoTitle(actionName: nil) == "Undo")
    #expect(SessionCommandRules.redoTitle(actionName: "Rate 5") == "Redo Rate 5")
    #expect(SessionCommandRules.redoTitle(actionName: nil) == "Redo")

    #expect(!SessionCommandRules.shouldAdvanceAfterCull(autoAdvanceSetting: false, isShiftAdvancing: false))
    #expect(SessionCommandRules.shouldAdvanceAfterCull(autoAdvanceSetting: false, isShiftAdvancing: true))
    #expect(SessionCommandRules.shouldAdvanceAfterCull(autoAdvanceSetting: true, isShiftAdvancing: false))
    #expect(!SessionCommandRules.shouldAdvanceAfterCull(autoAdvanceSetting: true, isShiftAdvancing: true))
}

@Test func cullAdvanceTargetMapsModeAndShiftToggle() {
    #expect(SessionCommandRules.cullAdvanceTarget(in: .grid, autoAdvanceSetting: false, isShiftAdvancing: false) == .none)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .grid, autoAdvanceSetting: false, isShiftAdvancing: true) == .grid)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .grid, autoAdvanceSetting: true, isShiftAdvancing: false) == .grid)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .grid, autoAdvanceSetting: true, isShiftAdvancing: true) == .none)

    #expect(SessionCommandRules.cullAdvanceTarget(in: .loupe, autoAdvanceSetting: false, isShiftAdvancing: false) == .none)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .loupe, autoAdvanceSetting: false, isShiftAdvancing: true) == .loupe)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .loupe, autoAdvanceSetting: true, isShiftAdvancing: false) == .loupe)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .loupe, autoAdvanceSetting: true, isShiftAdvancing: true) == .none)

    #expect(SessionCommandRules.cullAdvanceTarget(in: .compare, autoAdvanceSetting: false, isShiftAdvancing: false) == .none)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .compare, autoAdvanceSetting: false, isShiftAdvancing: true) == .none)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .compare, autoAdvanceSetting: true, isShiftAdvancing: false) == .none)
    #expect(SessionCommandRules.cullAdvanceTarget(in: .compare, autoAdvanceSetting: true, isShiftAdvancing: true) == .none)
}

@Test func cullAdvanceTargetDisablesGridAdvanceForMultiCellAndEmptySelections() {
    for count in [0, 2, 5] {
        #expect(SessionCommandRules.cullAdvanceTarget(
            in: .grid,
            autoAdvanceSetting: true,
            isShiftAdvancing: false,
            targetCount: count
        ) == .none)
        #expect(SessionCommandRules.cullAdvanceTarget(
            in: .grid,
            autoAdvanceSetting: false,
            isShiftAdvancing: true,
            targetCount: count
        ) == .none)
        #expect(SessionCommandRules.cullAdvanceTarget(
            in: .grid,
            autoAdvanceSetting: true,
            isShiftAdvancing: true,
            targetCount: count
        ) == .none)
        #expect(SessionCommandRules.cullAdvanceTarget(
            in: .grid,
            autoAdvanceSetting: false,
            isShiftAdvancing: false,
            targetCount: count
        ) == .none)
    }

    #expect(SessionCommandRules.cullAdvanceTarget(
        in: .grid,
        autoAdvanceSetting: true,
        isShiftAdvancing: false,
        targetCount: 1
    ) == .grid)
    #expect(SessionCommandRules.cullAdvanceTarget(
        in: .grid,
        autoAdvanceSetting: false,
        isShiftAdvancing: true,
        targetCount: 1
    ) == .grid)

    for count in [0, 1, 2] {
        #expect(SessionCommandRules.cullAdvanceTarget(
            in: .loupe,
            autoAdvanceSetting: true,
            isShiftAdvancing: false,
            targetCount: count
        ) == .loupe)
        #expect(SessionCommandRules.cullAdvanceTarget(
            in: .compare,
            autoAdvanceSetting: true,
            isShiftAdvancing: false,
            targetCount: count
        ) == .none)
    }
}

@Test func loupeEscapeActionPrioritizesSlideshowThenExifFocusThenGrid() {
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: true, exifVisible: false, hasFocusedExifField: false) == .exitSlideshow)
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: true, exifVisible: true, hasFocusedExifField: true) == .exitSlideshow)
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: true, exifVisible: true, hasFocusedExifField: false) == .exitSlideshow)
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: true, exifVisible: false, hasFocusedExifField: true) == .exitSlideshow)

    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: false, exifVisible: true, hasFocusedExifField: true) == .clearExifFocus)
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: false, exifVisible: true, hasFocusedExifField: false) == .exitToGrid)
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: false, exifVisible: false, hasFocusedExifField: true) == .exitToGrid)
    #expect(SessionCommandRules.loupeEscapeAction(isSlideshowActive: false, exifVisible: false, hasFocusedExifField: false) == .exitToGrid)
}
