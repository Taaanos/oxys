import Foundation

/// Pure state machine that coalesces multi-folder list rebuilds during initial merged-view loads (B-57).
public struct ListRebuildCoalescer: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case idle
        case batching(dirtyList: Bool, pendingRemoved: Set<URL>, dirtyStatus: Bool)
        case scheduled(pendingRemoved: Set<URL>, dirtyStatus: Bool, generation: UInt64)
    }

    public struct LoadContext: Sendable, Equatable {
        public let sourceCount: Int
        public let isMultiFolderLoading: Bool
        public let hasVisiblePhotos: Bool
        public let allListWorkSettled: Bool

        public init(
            sourceCount: Int,
            isMultiFolderLoading: Bool,
            hasVisiblePhotos: Bool,
            allListWorkSettled: Bool
        ) {
            self.sourceCount = sourceCount
            self.isMultiFolderLoading = isMultiFolderLoading
            self.hasVisiblePhotos = hasVisiblePhotos
            self.allListWorkSettled = allListWorkSettled
        }
    }

    public enum Event: Sendable, Equatable {
        case beginBatch
        case endBatch(LoadContext)
        case listChanged(removed: Set<URL>, context: LoadContext)
        case statusChanged(context: LoadContext)
        case timerFired(generation: UInt64)
        case forceFlush(removed: Set<URL>)
        case reset
    }

    public enum Effect: Sendable, Equatable {
        case rebuildNow(removed: Set<URL>, cancelTimer: Bool)
        case syncStatusOnly
        case scheduleTimer(generation: UInt64, delay: Duration)
        case cancelTimer
    }

    public let initialDelay: Duration
    public let progressiveDelay: Duration
    public private(set) var phase: Phase = .idle
    private var generation: UInt64 = 0

    public init(
        initialDelay: Duration = .milliseconds(50),
        progressiveDelay: Duration = .milliseconds(100)
    ) {
        self.initialDelay = initialDelay
        self.progressiveDelay = progressiveDelay
    }

    public var hasPendingRebuild: Bool {
        switch phase {
        case .idle:
            false
        case .batching(let dirtyList, _, _):
            dirtyList
        case .scheduled:
            true
        }
    }

    public var isBatching: Bool {
        switch phase {
        case .batching:
            true
        case .idle, .scheduled:
            false
        }
    }

    public mutating func handle(_ event: Event) -> Effect? {
        switch (phase, event) {
        case (.idle, .reset), (.batching, .reset):
            phase = .idle
            return nil

        case (.scheduled, .reset):
            generation &+= 1
            phase = .idle
            return .cancelTimer

        case (.idle, .beginBatch):
            phase = .batching(dirtyList: false, pendingRemoved: [], dirtyStatus: false)
            return nil

        case (.batching, .beginBatch):
            return nil

        case (.scheduled(let pendingRemoved, let dirtyStatus, _), .beginBatch):
            generation &+= 1
            phase = .batching(dirtyList: true, pendingRemoved: pendingRemoved, dirtyStatus: dirtyStatus)
            return .cancelTimer

        case (.idle, .endBatch), (.scheduled, .endBatch):
            return nil

        case (.batching(_, let pendingRemoved, _), .endBatch):
            phase = .idle
            return .rebuildNow(removed: pendingRemoved, cancelTimer: false)

        case (.idle, .forceFlush(let removed)):
            return .rebuildNow(removed: removed, cancelTimer: false)

        case (.batching(_, let pendingRemoved, _), .forceFlush(let removed)):
            phase = .idle
            return .rebuildNow(removed: pendingRemoved.union(removed), cancelTimer: false)

        case (.scheduled(let pendingRemoved, _, _), .forceFlush(let removed)):
            generation &+= 1
            phase = .idle
            return .rebuildNow(removed: pendingRemoved.union(removed), cancelTimer: true)

        case (.batching(_, var pendingRemoved, _), .listChanged(let removed, _)):
            pendingRemoved.formUnion(removed)
            phase = .batching(dirtyList: true, pendingRemoved: pendingRemoved, dirtyStatus: true)
            return nil

        case (.idle, .listChanged(let removed, let context)):
            if !removed.isEmpty || context.sourceCount <= 1 || !context.isMultiFolderLoading || context.allListWorkSettled {
                return .rebuildNow(removed: removed, cancelTimer: false)
            }
            generation &+= 1
            phase = .scheduled(pendingRemoved: [], dirtyStatus: true, generation: generation)
            let delay = context.hasVisiblePhotos ? progressiveDelay : initialDelay
            return .scheduleTimer(generation: generation, delay: delay)

        case (.scheduled(let pendingRemoved, _, let currentGeneration), .listChanged(let removed, let context)):
            if !removed.isEmpty || context.sourceCount <= 1 || !context.isMultiFolderLoading || context.allListWorkSettled {
                generation &+= 1
                phase = .idle
                return .rebuildNow(removed: pendingRemoved.union(removed), cancelTimer: true)
            }
            phase = .scheduled(pendingRemoved: pendingRemoved, dirtyStatus: true, generation: currentGeneration)
            return nil

        case (.batching(let dirtyList, let pendingRemoved, _), .statusChanged):
            phase = .batching(dirtyList: dirtyList, pendingRemoved: pendingRemoved, dirtyStatus: true)
            return nil

        case (.scheduled(let pendingRemoved, _, let currentGeneration), .statusChanged(let context)):
            if context.allListWorkSettled {
                generation &+= 1
                phase = .idle
                return .rebuildNow(removed: pendingRemoved, cancelTimer: true)
            }
            phase = .scheduled(pendingRemoved: pendingRemoved, dirtyStatus: true, generation: currentGeneration)
            return nil

        case (.idle, .statusChanged):
            return .syncStatusOnly

        case (.scheduled(let pendingRemoved, _, let currentGeneration), .timerFired(let firedGeneration)):
            guard currentGeneration == firedGeneration else { return nil }
            phase = .idle
            return .rebuildNow(removed: pendingRemoved, cancelTimer: false)

        case (.idle, .timerFired), (.batching, .timerFired):
            return nil
        }
    }
}
