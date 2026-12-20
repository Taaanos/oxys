import Foundation

/// Desired window chrome state derived from SwiftUI view state (`BUG-02`, `BUG-03`).
public struct WindowChromeState: Equatable, Sendable {
    public let toolbarHidden: Bool
    public let showsTitle: Bool
    public let representedURL: URL?

    public init(toolbarHidden: Bool, showsTitle: Bool, representedURL: URL?) {
        self.toolbarHidden = toolbarHidden
        self.showsTitle = showsTitle
        self.representedURL = representedURL
    }
}

/// Pure state machine that coalesces window chrome updates and defers AppKit writes across full-screen transitions.
public struct WindowChromeSync: Equatable, Sendable {
    public enum FullScreenPhase: Equatable, Sendable {
        case detached
        case windowed
        case enteringFullScreen
        case fullScreen
        case exitingFullScreen
    }

    public enum Event: Equatable, Sendable {
        case attach(isFullScreen: Bool)
        case detach
        case updateDesired(WindowChromeState)
        case willEnterFullScreen
        case didEnterFullScreen
        case willExitFullScreen
        case didExitFullScreen
    }

    public struct ApplyPlan: Equatable, Sendable {
        /// `nil` leaves `window.toolbar?.isVisible` untouched.
        public let toolbarVisible: Bool?
        public let showsTitle: Bool
        public let representedURL: URL?

        public init(toolbarVisible: Bool?, showsTitle: Bool, representedURL: URL?) {
            self.toolbarVisible = toolbarVisible
            self.showsTitle = showsTitle
            self.representedURL = representedURL
        }

        public func merged(with newer: ApplyPlan) -> ApplyPlan {
            ApplyPlan(
                toolbarVisible: newer.toolbarVisible ?? toolbarVisible,
                showsTitle: newer.showsTitle,
                representedURL: newer.representedURL
            )
        }
    }

    public private(set) var phase: FullScreenPhase = .detached
    public private(set) var desired: WindowChromeState?
    private var applied: WindowChromeState?

    public init() {}

    public mutating func handle(_ event: Event) -> ApplyPlan? {
        switch event {
        case .attach(let isFullScreen):
            phase = isFullScreen ? .fullScreen : .windowed
            applied = nil
            return makePlan(forceToolbarSync: true)
        case .detach:
            phase = .detached
            applied = nil
            return nil
        case .updateDesired(let next):
            desired = next
            return makePlan(forceToolbarSync: false)
        case .willEnterFullScreen:
            phase = .enteringFullScreen
            return nil
        case .didEnterFullScreen:
            phase = .fullScreen
            applied = nil
            return makePlan(forceToolbarSync: true)
        case .willExitFullScreen:
            phase = .exitingFullScreen
            return nil
        case .didExitFullScreen:
            phase = .windowed
            applied = nil
            return makePlan(forceToolbarSync: true)
        }
    }

    private mutating func makePlan(forceToolbarSync: Bool) -> ApplyPlan? {
        guard let desired else { return nil }
        switch phase {
        case .detached, .enteringFullScreen, .exitingFullScreen:
            return nil
        case .windowed, .fullScreen:
            if !forceToolbarSync && applied == desired {
                return nil
            }
            let toolbarChanged = forceToolbarSync || applied?.toolbarHidden != desired.toolbarHidden
            applied = desired
            return ApplyPlan(
                toolbarVisible: toolbarChanged ? !desired.toolbarHidden : nil,
                showsTitle: desired.showsTitle,
                representedURL: desired.representedURL
            )
        }
    }
}
