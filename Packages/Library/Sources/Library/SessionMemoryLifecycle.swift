/// Tracks a window or tab's visibility so background tabs lazy-load and shed decoded buffers.
public struct SessionMemoryLifecycle: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case hiddenInitial
        case visible
        case shed
    }

    public enum Event: Sendable, Equatable {
        case becameVisible
        case becameOccluded
        case didMiniaturize
        case didDeminiaturize(isVisible: Bool)
    }

    public enum Effect: Sendable, Equatable {
        case none
        case loadOrRestore
        case shedBuffers
    }

    public struct VisibilitySnapshot: Sendable, Equatable {
        public let isMiniaturized: Bool
        public let isSelectedTab: Bool
        public let isOcclusionVisible: Bool
        public let isActiveWindow: Bool
        public let isOnActiveSpace: Bool

        public init(
            isMiniaturized: Bool,
            isSelectedTab: Bool,
            isOcclusionVisible: Bool,
            isActiveWindow: Bool,
            isOnActiveSpace: Bool
        ) {
            self.isMiniaturized = isMiniaturized
            self.isSelectedTab = isSelectedTab
            self.isOcclusionVisible = isOcclusionVisible
            self.isActiveWindow = isActiveWindow
            self.isOnActiveSpace = isOnActiveSpace
        }

        public var isEffectivelyVisible: Bool {
            guard !isMiniaturized, isSelectedTab else { return false }
            return isOcclusionVisible || (isActiveWindow && isOnActiveSpace)
        }
    }

    public private(set) var state: State

    public init(initialState: State = .hiddenInitial) {
        self.state = initialState
    }

    public var allowsDecoding: Bool {
        state == .visible
    }

    public mutating func reconcile(_ snapshot: VisibilitySnapshot) -> Effect {
        if snapshot.isMiniaturized {
            return handle(.didMiniaturize)
        }
        return handle(snapshot.isEffectivelyVisible ? .becameVisible : .becameOccluded)
    }

    public mutating func handle(_ event: Event) -> Effect {
        switch (state, event) {
        case (.hiddenInitial, .becameVisible):
            state = .visible
            return .loadOrRestore
        case (.hiddenInitial, .becameOccluded):
            return .none
        case (.hiddenInitial, .didMiniaturize):
            state = .shed
            return .none
        case (.hiddenInitial, .didDeminiaturize(let isVisible)):
            if isVisible {
                state = .visible
                return .loadOrRestore
            }
            return .none
        case (.visible, .becameVisible):
            return .none
        case (.visible, .becameOccluded):
            state = .shed
            return .shedBuffers
        case (.visible, .didMiniaturize):
            state = .shed
            return .shedBuffers
        case (.visible, .didDeminiaturize(let isVisible)):
            if isVisible {
                return .none
            }
            state = .shed
            return .shedBuffers
        case (.shed, .becameVisible):
            state = .visible
            return .loadOrRestore
        case (.shed, .becameOccluded):
            return .none
        case (.shed, .didMiniaturize):
            return .none
        case (.shed, .didDeminiaturize(let isVisible)):
            if isVisible {
                state = .visible
                return .loadOrRestore
            }
            return .none
        }
    }
}
