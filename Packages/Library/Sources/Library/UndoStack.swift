import Foundation

/// One photo's change within an undo step: what it was, what it became, and the label preservation state
/// (for custom labels like Lightroom's "Select" or Photo Mechanic color classes), which a label change drops
/// and an undo must bring back.
public struct DecisionChange: Sendable, Hashable {
    public var url: URL
    public var before: Decision
    public var after: Decision
    public var labelPreservationBefore: SidecarInfo.LabelPreservation
    public var labelPreservationAfter: SidecarInfo.LabelPreservation

    public init(url: URL, before: Decision, after: Decision,
                labelPreservationBefore: SidecarInfo.LabelPreservation = .managed,
                labelPreservationAfter: SidecarInfo.LabelPreservation = .managed) {
        self.url = url
        self.before = before
        self.after = after
        self.labelPreservationBefore = labelPreservationBefore
        self.labelPreservationAfter = labelPreservationAfter
    }

    /// Returns nil when `after == before`; otherwise records label preservation transitioning to `.managed` on label edits.
    public static func make(
        url: URL,
        before: Decision,
        after: Decision,
        labelPreservationBefore: SidecarInfo.LabelPreservation
    ) -> DecisionChange? {
        guard after != before else { return nil }
        let labelPreservationAfter: SidecarInfo.LabelPreservation = after.label != before.label ? .managed : labelPreservationBefore
        return DecisionChange(
            url: url,
            before: before,
            after: after,
            labelPreservationBefore: labelPreservationBefore,
            labelPreservationAfter: labelPreservationAfter
        )
    }
}

/// One undoable action. A key press on a group of photos is one step (G-5).
public struct UndoStep: Sendable, Hashable {
    /// "Set Rating", "Reject": the Edit menu shows it after "Undo" or "Redo".
    public var name: String
    public var changes: [DecisionChange]

    public init(name: String, changes: [DecisionChange]) {
        self.name = name
        self.changes = changes
    }
}

/// Outcome of applying an undo or redo step to the live folder model (B-42).
public struct UndoRestoreResult: Sendable, Hashable {
    public enum Direction: Sendable, Hashable {
        case undo
        case redo
    }

    public let direction: Direction
    public let stepName: String
    public let primaryURL: URL
    public let affectedURLs: [URL]

    public var count: Int { affectedURLs.count }

    public init(direction: Direction, stepName: String, primaryURL: URL, affectedURLs: [URL]) {
        self.direction = direction
        self.stepName = stepName
        self.primaryURL = primaryURL
        self.affectedURLs = affectedURLs
    }
}

/// The undo and redo history of the open folder (M-09/Q3). Pure value logic; `FolderModel` applies the steps.
public struct UndoStack: Sendable {
    private var history = HistoryStack<UndoStep>(limit: limit)

    /// Old steps fall off the bottom; a day of culling is a few thousand keys at most.
    public static let limit = 10_000

    public init() {}

    public var undoSteps: [UndoStep] { history.undoSteps }
    public var redoSteps: [UndoStep] { history.redoSteps }
    public var undoName: String? { history.undoSteps.last?.name }
    public var redoName: String? { history.redoSteps.last?.name }

    /// A new action ends the redo history.
    public mutating func record(_ step: UndoStep) {
        guard !step.changes.isEmpty else { return }
        history.record(step)
    }

    /// Takes the step to undo; it becomes the next redo.
    public mutating func popUndo() -> UndoStep? {
        history.popUndo()
    }

    /// Takes the step to redo; it becomes the next undo.
    public mutating func popRedo() -> UndoStep? {
        history.popRedo()
    }

    public mutating func removeAll() {
        history.removeAll()
    }

    public mutating func remapURLs(_ mapping: [URL: URL]) {
        guard !mapping.isEmpty else { return }
        history.mapSteps { step in
            var updated = step
            for index in updated.changes.indices {
                if let mapped = mapping[updated.changes[index].url] {
                    updated.changes[index].url = mapped
                }
            }
            return updated
        }
    }
}

extension CullAction {
    /// The Edit menu name of this action when it changed `before` into `after`.
    public func undoName(from before: Decision, to after: Decision) -> String {
        switch self {
        case .setRating(0): "Clear Rating"
        case .setRating, .stepRating: "Set Rating"
        case .toggleLabel: after.label == nil ? "Clear Label" : "Set Label"
        case .toggleReject: after.isReject ? "Reject" : "Unreject"
        case .toggleSet(let set): after.sets.contains(set) ? "Add to “\(set.name)”" : "Remove from “\(set.name)”"
        case .addToSet(let set): "Add to “\(set.name)”"
        case .removeFromSet(let set): "Remove from “\(set.name)”"
        }
    }
}
