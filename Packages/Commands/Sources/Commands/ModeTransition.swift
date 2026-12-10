import Foundation

/// Pure state machine for the brief dissolve between Grid and Loupe.
public struct ModeTransition: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case preparing
        case running
    }

    public enum State: Sendable, Equatable {
        case settled(ViewMode)
        case dissolving(from: ViewMode, to: ViewMode, phase: Phase, generation: UInt64)
    }

    public static let dissolveDuration: Duration = .milliseconds(120)
    public static let prepareTimeout: Duration = .milliseconds(50)

    public private(set) var state: State
    private var nextGeneration: UInt64 = 0

    public init(initial: ViewMode = .grid) {
        self.state = .settled(initial)
    }

    public var activeMode: ViewMode {
        switch state {
        case .settled(let mode):
            mode
        case .dissolving(_, let to, _, _):
            to
        }
    }

    public var isDissolving: Bool {
        switch state {
        case .settled:
            false
        case .dissolving:
            true
        }
    }

    public var generation: UInt64? {
        switch state {
        case .settled:
            nil
        case .dissolving(_, _, _, let generation):
            generation
        }
    }

    public var isGridMounted: Bool {
        switch state {
        case .settled(let mode):
            mode == .grid
        case .dissolving(let from, let to, _, _):
            from == .grid || to == .grid
        }
    }

    public var gridOpacity: Double {
        switch state {
        case .settled(let mode):
            switch mode {
            case .grid:
                1
            case .loupe, .compare:
                0
            }
        case .dissolving(_, let to, let phase, _):
            switch to {
            case .grid:
                switch phase {
                case .preparing:
                    0
                case .running:
                    1
                }
            case .loupe, .compare:
                0
            }
        }
    }

    public var keepsLoupeVisible: Bool {
        switch state {
        case .settled(let mode):
            mode == .loupe
        case .dissolving(let from, let to, _, _):
            from == .loupe || to == .loupe
        }
    }

    public var animatesGridOpacity: Bool {
        switch state {
        case .settled:
            false
        case .dissolving(_, _, let phase, _):
            switch phase {
            case .preparing:
                false
            case .running:
                true
            }
        }
    }

    /// Starts a dissolve when switching between Grid and Loupe, or settles immediately otherwise.
    @discardableResult
    public mutating func switchTo(_ next: ViewMode, reduceMotion: Bool) -> UInt64? {
        let current = activeMode
        guard next != current else { return nil }
        let isGridLoupePair = (current == .grid && next == .loupe) || (current == .loupe && next == .grid)
        guard !reduceMotion, isGridLoupePair else {
            state = .settled(next)
            return nil
        }
        nextGeneration &+= 1
        let phase: Phase = next == .grid ? .preparing : .running
        state = .dissolving(from: current, to: next, phase: phase, generation: nextGeneration)
        return nextGeneration
    }

    /// Advances a preparing Loupe-to-Grid transition to the running fade.
    @discardableResult
    public mutating func beginFade(generation: UInt64) -> Bool {
        guard case .dissolving(let from, let to, .preparing, let activeGeneration) = state,
              activeGeneration == generation
        else { return false }
        state = .dissolving(from: from, to: to, phase: .running, generation: activeGeneration)
        return true
    }

    /// Completes the active dissolve if its generation matches.
    @discardableResult
    public mutating func complete(generation: UInt64) -> Bool {
        guard case .dissolving(_, let to, _, let activeGeneration) = state,
              activeGeneration == generation
        else { return false }
        state = .settled(to)
        return true
    }

    /// Cancels any active dissolve and settles on its destination mode.
    @discardableResult
    public mutating func cancel() -> Bool {
        guard case .dissolving(_, let to, _, _) = state else { return false }
        state = .settled(to)
        return true
    }

    /// Resets the state machine directly to `mode`.
    public mutating func reset(to mode: ViewMode) {
        state = .settled(mode)
    }
}
