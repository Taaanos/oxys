import CoreGraphics
import Foundation

/// Explicit pointer drag state machine for `LoupeView`, balancing cursor push/pop during zoomed pans and
/// triggering single-photo file drag-and-drop at Fit once the pointer crosses `dragThreshold`.
public struct LoupeDragTracker: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case panning
        case pendingFileDrag(origin: CGPoint)
        case draggingFile
    }

    public enum Action: Sendable, Equatable {
        case pushClosedHand
        case popCursor
        case pan(CGPoint)
        case beginFileDrag
    }

    public let dragThreshold: CGFloat
    public private(set) var state: State = .idle

    public init(dragThreshold: CGFloat = 4) {
        self.dragThreshold = dragThreshold
    }

    public mutating func mouseDown(
        isFit: Bool,
        canDragFile: Bool,
        spaceHeld: Bool,
        at point: CGPoint
    ) -> [Action] {
        var actions: [Action] = []
        if state == .panning {
            actions.append(.popCursor)
        }
        if !isFit {
            state = .panning
            actions.append(.pushClosedHand)
            return actions
        }
        if canDragFile && !spaceHeld {
            state = .pendingFileDrag(origin: point)
            return actions
        }
        state = .idle
        return actions
    }

    public mutating func mouseDragged(to point: CGPoint, delta: CGPoint) -> [Action] {
        switch state {
        case .panning:
            return [.pan(delta)]
        case .pendingFileDrag(let origin):
            guard hypot(point.x - origin.x, point.y - origin.y) >= dragThreshold else { return [] }
            state = .draggingFile
            return [.beginFileDrag]
        case .idle, .draggingFile:
            return []
        }
    }

    public mutating func end() -> [Action] {
        let wasPanning = (state == .panning)
        state = .idle
        return wasPanning ? [.popCursor] : []
    }

    public mutating func cancelFileDrag() {
        switch state {
        case .pendingFileDrag, .draggingFile:
            state = .idle
        case .idle, .panning:
            break
        }
    }
}
