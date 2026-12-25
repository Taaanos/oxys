/// Mouse button used to step through a cut-only slideshow.
public enum SlideshowClick: Equatable, Sendable {
    case left
    case right
}

/// Horizontal half of the slideshow canvas where a primary click landed.
public enum SlideshowSide: Equatable, Sendable {
    case left
    case right
}

/// Pure state machine for cut-only slideshow mode on top of Loupe.
/// It hides chrome and routes mouse clicks without touching saved panel states.
public struct SlideshowMode: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case inactive
        case active
    }

    public private(set) var state: State = .inactive

    public var isActive: Bool {
        switch state {
        case .inactive: false
        case .active: true
        }
    }

    public init() {}

    /// Enters slideshow mode.
    public mutating func start() {
        state = .active
    }

    /// Exits slideshow mode.
    public mutating func stop() {
        state = .inactive
    }

    /// Toggles slideshow mode on or off.
    public mutating func toggle() {
        switch state {
        case .inactive: state = .active
        case .active: state = .inactive
        }
    }

    /// Resolves which half of the canvas contains `x`.
    public static func side(forX x: Double, width: Double) -> SlideshowSide {
        guard width > 0 else { return .right }
        return x < (width / 2) ? .left : .right
    }

    /// Maps a mouse click and canvas side to a navigation command while slideshow mode is active.
    /// Primary clicks on the left half step back; primary clicks on the right half and right clicks step forward.
    public func command(for click: SlideshowClick, side: SlideshowSide = .right) -> CommandID? {
        switch state {
        case .inactive:
            return nil
        case .active:
            switch click {
            case .right:
                return "nav.next"
            case .left:
                switch side {
                case .left: return "nav.previous"
                case .right: return "nav.next"
                }
            }
        }
    }
}
