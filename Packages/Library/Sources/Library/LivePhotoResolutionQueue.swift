import Foundation

/// Pure state machine that queues uncached Live Photo Content Identifier reads without restarting active work (B-57).
public struct LivePhotoResolutionQueue<Key: Hashable & Sendable, Payload: Sendable>: Sendable {
    public enum State: Sendable, Equatable {
        case idle
        case running(generation: UInt64)
    }

    public struct Item: Sendable {
        public let key: Key
        public let payload: Payload

        public init(key: Key, payload: Payload) {
            self.key = key
            self.payload = payload
        }
    }

    public enum SyncEffect: Sendable, Equatable {
        case none
        case startWorker(generation: UInt64)
    }

    public private(set) var state: State = .idle
    private var generation: UInt64 = 0
    private var inFlight: Set<Key> = []
    private var pendingOrder: [Item] = []

    public init() {}

    public var isResolving: Bool {
        switch state {
        case .running:
            true
        case .idle:
            false
        }
    }

    public var currentGeneration: UInt64 { generation }
    public var pendingCount: Int { pendingOrder.count }
    public var inFlightCount: Int { inFlight.count }

    /// Replaces the pending queue with deduplicated `uncached` items not currently in flight.
    public mutating func sync(uncached: [Item]) -> SyncEffect {
        var seenPending = Set<Key>()
        var nextPending: [Item] = []
        nextPending.reserveCapacity(uncached.count)
        for item in uncached where !inFlight.contains(item.key) && seenPending.insert(item.key).inserted {
            nextPending.append(item)
        }
        pendingOrder = nextPending

        switch state {
        case .idle:
            guard !pendingOrder.isEmpty else { return .none }
            generation &+= 1
            state = .running(generation: generation)
            return .startWorker(generation: generation)
        case .running:
            return .none
        }
    }

    /// Hands the pending wave to the active worker, or returns nil and transitions to `.idle` when drained.
    public mutating func takeNextBatch(generation mine: UInt64) -> [Item]? {
        guard case .running(let active) = state, active == mine else { return nil }
        if pendingOrder.isEmpty {
            inFlight.removeAll()
            state = .idle
            return nil
        }
        let batch = pendingOrder
        pendingOrder.removeAll(keepingCapacity: true)
        for item in batch {
            inFlight.insert(item.key)
        }
        return batch
    }

    /// Marks keys from a completed batch as no longer in flight when `mine` matches the active generation.
    @discardableResult
    public mutating func finishBatch(_ keys: [Key], generation mine: UInt64) -> Bool {
        guard case .running(let active) = state, active == mine else { return false }
        for key in keys {
            inFlight.remove(key)
        }
        return true
    }

    /// Invalidates the active generation and clears all queued and in-flight keys. Returns whether a worker was running.
    @discardableResult
    public mutating func reset() -> Bool {
        let wasRunning = isResolving
        generation &+= 1
        state = .idle
        inFlight.removeAll(keepingCapacity: false)
        pendingOrder.removeAll(keepingCapacity: false)
        return wasRunning
    }
}
