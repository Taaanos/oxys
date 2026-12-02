import CoreGraphics
import Foundation

/// Explicit pointer state machine for Grid and FilmStrip cells, separating plain clicks, multi-selection-preserving
/// drags, modifier clicks, and double-clicks.
public struct GridPointerTracker: Sendable, Equatable {
    public struct Modifiers: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let shift = Modifiers(rawValue: 1 << 0)
        public static let command = Modifiers(rawValue: 1 << 1)
    }

    public enum State: Sendable, Equatable {
        case idle
        case tracking(url: URL, origin: CGPoint, collapseOnMouseUp: Bool)
        case dragging(url: URL)
    }

    public enum Action: Sendable, Equatable {
        case open(URL)
        case click(URL, FolderModel.ClickMode)
        case activatePlain(URL)
        case beginDrag(anchorURL: URL)
    }

    public let dragThreshold: CGFloat
    public private(set) var state: State = .idle

    public init(dragThreshold: CGFloat = 4) {
        self.dragThreshold = dragThreshold
    }

    public mutating func mouseDown(
        url: URL,
        clickCount: Int,
        modifiers: Modifiers,
        isSelected: Bool,
        at point: CGPoint
    ) -> [Action] {
        if clickCount >= 2 {
            state = .idle
            return [.open(url)]
        }
        if modifiers.contains(.shift) {
            state = .idle
            return [.click(url, .range)]
        }
        if modifiers.contains(.command) {
            state = .idle
            return [.click(url, .toggle)]
        }
        if isSelected {
            // Defer collapsing a multi-selection until mouseUp so dragging any selected cell keeps the whole group.
            state = .tracking(url: url, origin: point, collapseOnMouseUp: true)
            return []
        }
        state = .tracking(url: url, origin: point, collapseOnMouseUp: false)
        return [.activatePlain(url)]
    }

    public mutating func mouseDragged(to point: CGPoint) -> [Action] {
        guard case .tracking(let url, let origin, _) = state else { return [] }
        guard hypot(point.x - origin.x, point.y - origin.y) >= dragThreshold else { return [] }
        state = .dragging(url: url)
        return [.beginDrag(anchorURL: url)]
    }

    public mutating func mouseUp() -> [Action] {
        defer { state = .idle }
        if case .tracking(let url, _, let collapseOnMouseUp) = state, collapseOnMouseUp {
            return [.activatePlain(url)]
        }
        return []
    }

    public mutating func cancel() {
        state = .idle
    }
}
