import Foundation

/// Direction of a history restoration operation (B-42).
public enum UndoDirection: Sendable, Equatable {
    case undo
    case redo

    var verb: String {
        switch self {
        case .undo: "Undid"
        case .redo: "Redid"
        }
    }

    var systemImage: String {
        switch self {
        case .undo: "arrow.uturn.backward"
        case .redo: "arrow.uturn.forward"
        }
    }
}

/// Minimal glass HUD cue shown when in-place glyphs alone do not confirm an undo or redo (B-42).
public struct UndoHUDCue: Sendable, Equatable {
    public let phrase: String
    public let systemImage: String

    public init(phrase: String, systemImage: String) {
        self.phrase = phrase
        self.systemImage = systemImage
    }
}

/// Pure feedback plan produced for one undo or redo action across Grid, Loupe, and Compare (B-42).
public struct UndoFeedbackPlan: Sendable, Equatable {
    public let hud: UndoHUDCue?
    public let pulseInPlace: Bool
    public let announcement: String

    public init(hud: UndoHUDCue?, pulseInPlace: Bool, announcement: String) {
        self.hud = hud
        self.pulseInPlace = pulseInPlace
        self.announcement = announcement
    }
}

/// Decides restrained, HIG-aligned undo and redo feedback without noisy HUD clutter (B-42).
///
/// Single-photo restores on the active frame in Loupe or Compare rely on the in-place glyph pulse
/// when decision glyphs are visible and Reduce Motion is off. Grid, batch edits, jumps to another
/// photo, hidden decision UI, and Reduce Motion show a brief icon-and-phrase HUD capsule.
public enum UndoFeedbackPolicy: Sendable {
    public static func plan(
        direction: UndoDirection,
        mode: ViewMode,
        stepName: String,
        affectedCount: Int,
        photoChanged: Bool,
        decisionVisible: Bool,
        reduceMotion: Bool,
        photoName: String,
        decisionSummary: String
    ) -> UndoFeedbackPlan {
        let verb = direction.verb
        let isBatch = affectedCount > 1
        let needsHUD = mode == .grid || isBatch || photoChanged || !decisionVisible || reduceMotion
        let hud: UndoHUDCue?
        if needsHUD {
            let phrase = isBatch ? "\(verb) \(stepName) (\(affectedCount.formatted()))" : "\(verb) \(stepName)"
            hud = UndoHUDCue(phrase: phrase, systemImage: direction.systemImage)
        } else {
            hud = nil
        }

        let announcement = isBatch
            ? "\(verb) \(stepName), \(affectedCount.formatted()) photos. \(photoName), \(decisionSummary)"
            : "\(verb) \(stepName). \(photoName), \(decisionSummary)"

        return UndoFeedbackPlan(
            hud: hud,
            pulseInPlace: !reduceMotion,
            announcement: announcement
        )
    }
}
