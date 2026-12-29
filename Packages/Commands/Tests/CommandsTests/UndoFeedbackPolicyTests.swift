@testable import Commands
import Testing

@Test func loupeSinglePhotoVisibleDecisionUsesInPlacePulseWithoutHUD() {
    let plan = UndoFeedbackPolicy.plan(
        direction: .undo,
        mode: .loupe,
        stepName: "Set Rating",
        affectedCount: 1,
        photoChanged: false,
        decisionVisible: true,
        reduceMotion: false,
        photoName: "DSC0001.ARW",
        decisionSummary: "3 stars"
    )
    #expect(plan.hud == nil)
    #expect(plan.pulseInPlace)
    #expect(plan.announcement == "Undid Set Rating. DSC0001.ARW, 3 stars")
}

@Test func loupeJumpOrHiddenDecisionOrReduceMotionShowsHUD() {
    let jumped = UndoFeedbackPolicy.plan(
        direction: .redo,
        mode: .loupe,
        stepName: "Reject",
        affectedCount: 1,
        photoChanged: true,
        decisionVisible: true,
        reduceMotion: false,
        photoName: "DSC0002.ARW",
        decisionSummary: "rejected"
    )
    #expect(jumped.hud == UndoHUDCue(phrase: "Redid Reject", systemImage: "arrow.uturn.forward"))
    #expect(jumped.pulseInPlace)

    let hidden = UndoFeedbackPolicy.plan(
        direction: .undo,
        mode: .compare,
        stepName: "Set Label",
        affectedCount: 1,
        photoChanged: false,
        decisionVisible: false,
        reduceMotion: false,
        photoName: "DSC0003.ARW",
        decisionSummary: "red"
    )
    #expect(hidden.hud == UndoHUDCue(phrase: "Undid Set Label", systemImage: "arrow.uturn.backward"))
    #expect(hidden.pulseInPlace)

    let reduced = UndoFeedbackPolicy.plan(
        direction: .undo,
        mode: .loupe,
        stepName: "Set Rating",
        affectedCount: 1,
        photoChanged: false,
        decisionVisible: true,
        reduceMotion: true,
        photoName: "DSC0001.ARW",
        decisionSummary: "unrated"
    )
    #expect(reduced.hud == UndoHUDCue(phrase: "Undid Set Rating", systemImage: "arrow.uturn.backward"))
    #expect(!reduced.pulseInPlace)
}

@Test func gridAndBatchRestoreShowCountedHUDAndVoiceOverSummary() {
    let gridBatch = UndoFeedbackPolicy.plan(
        direction: .undo,
        mode: .grid,
        stepName: "Reject Rest of Stack",
        affectedCount: 5,
        photoChanged: false,
        decisionVisible: true,
        reduceMotion: false,
        photoName: "DSC0010.ARW",
        decisionSummary: "unrated"
    )
    #expect(gridBatch.hud == UndoHUDCue(phrase: "Undid Reject Rest of Stack (5)", systemImage: "arrow.uturn.backward"))
    #expect(gridBatch.pulseInPlace)
    #expect(gridBatch.announcement == "Undid Reject Rest of Stack, 5 photos. DSC0010.ARW, unrated")

    let gridSingle = UndoFeedbackPolicy.plan(
        direction: .redo,
        mode: .grid,
        stepName: "Set Rating",
        affectedCount: 1,
        photoChanged: false,
        decisionVisible: true,
        reduceMotion: false,
        photoName: "DSC0011.ARW",
        decisionSummary: "4 stars"
    )
    #expect(gridSingle.hud == UndoHUDCue(phrase: "Redid Set Rating", systemImage: "arrow.uturn.forward"))
    #expect(gridSingle.pulseInPlace)
}
