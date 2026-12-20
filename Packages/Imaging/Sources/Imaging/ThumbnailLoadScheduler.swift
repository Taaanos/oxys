/// Pure two-lane thumbnail load scheduler.
///
/// Fast disk-cache reads run on a separate lane from slow cold decodes (such as full-frame JXL),
/// so cached cells stay responsive while cold decodes occupy their slots. Cancelling an active
/// task marks its slot as draining until the task reports completion, keeping real concurrency bounded.
public struct ThumbnailLoadScheduler<Key: Hashable & Sendable>: Sendable {
    public enum Lane: Sendable, Equatable {
        case disk
        case cold
    }

    public struct WorkToken: Hashable, Sendable {
        public let id: UInt64
        public let lane: Lane

        public init(id: UInt64, lane: Lane) {
            self.id = id
            self.lane = lane
        }
    }

    public enum KeyState: Sendable, Equatable {
        case diskReading(id: UInt64)
        case coldQueued
        case coldDecoding(id: UInt64)
    }

    public enum RunMode: Sendable, Equatable {
        case active
        case paused
    }

    public enum DiskOutcome: Sendable, Equatable {
        case hit
        case miss
    }

    public enum Effect: Sendable, Equatable {
        case startDisk(key: Key, token: WorkToken)
        case startCold(key: Key, token: WorkToken)
        case cancel(key: Key, token: WorkToken)
    }

    public let diskConcurrency: Int
    public let coldConcurrency: Int
    public private(set) var runMode: RunMode = .active

    private var wanted: [Key] = []
    private var wantedSet: Set<Key> = []
    private var keyStates: [Key: KeyState] = [:]
    private var drainingDisk: Set<UInt64> = []
    private var drainingCold: Set<UInt64> = []
    private var nextID: UInt64 = 0

    public init(diskConcurrency: Int, coldConcurrency: Int) {
        self.diskConcurrency = max(1, diskConcurrency)
        self.coldConcurrency = max(1, coldConcurrency)
    }

    public var activeDiskCount: Int {
        var count = drainingDisk.count
        for state in keyStates.values {
            if case .diskReading = state { count += 1 }
        }
        return count
    }

    public var activeColdCount: Int {
        var count = drainingCold.count
        for state in keyStates.values {
            if case .coldDecoding = state { count += 1 }
        }
        return count
    }

    public var isIdle: Bool {
        keyStates.isEmpty && drainingDisk.isEmpty && drainingCold.isEmpty
    }

    public func isWanted(_ key: Key) -> Bool {
        wantedSet.contains(key)
    }

    public mutating func setWanted(_ keys: [Key], isResolved: (Key) -> Bool) -> [Effect] {
        var deduped: [Key] = []
        deduped.reserveCapacity(keys.count)
        var seen: Set<Key> = []
        seen.reserveCapacity(keys.count)
        for key in keys where seen.insert(key).inserted {
            deduped.append(key)
        }
        wanted = deduped
        wantedSet = seen

        var effects: [Effect] = []
        let keysToDrop = keyStates.keys.filter { !wantedSet.contains($0) }
        for key in keysToDrop {
            guard let state = keyStates.removeValue(forKey: key) else { continue }
            switch state {
            case .diskReading(let id):
                drainingDisk.insert(id)
                effects.append(.cancel(key: key, token: WorkToken(id: id, lane: .disk)))
            case .coldQueued:
                break
            case .coldDecoding(let id):
                drainingCold.insert(id)
                effects.append(.cancel(key: key, token: WorkToken(id: id, lane: .cold)))
            }
        }
        effects.append(contentsOf: pump(isResolved: isResolved))
        return effects
    }

    public mutating func setRunMode(_ mode: RunMode, isResolved: (Key) -> Bool) -> [Effect] {
        guard mode != runMode else { return [] }
        runMode = mode
        switch mode {
        case .active:
            return pump(isResolved: isResolved)
        case .paused:
            return []
        }
    }

    public mutating func finishDisk(
        key: Key,
        id: UInt64,
        outcome: DiskOutcome,
        isResolved: (Key) -> Bool
    ) -> [Effect] {
        if drainingDisk.remove(id) != nil {
            return pump(isResolved: isResolved)
        }
        guard keyStates[key] == .diskReading(id: id) else {
            return []
        }
        switch outcome {
        case .hit:
            keyStates.removeValue(forKey: key)
        case .miss:
            if wantedSet.contains(key) && !isResolved(key) {
                keyStates[key] = .coldQueued
            } else {
                keyStates.removeValue(forKey: key)
            }
        }
        return pump(isResolved: isResolved)
    }

    public mutating func finishCold(
        key: Key,
        id: UInt64,
        isResolved: (Key) -> Bool
    ) -> [Effect] {
        if drainingCold.remove(id) != nil {
            return pump(isResolved: isResolved)
        }
        guard keyStates[key] == .coldDecoding(id: id) else {
            return []
        }
        keyStates.removeValue(forKey: key)
        return pump(isResolved: isResolved)
    }

    public mutating func cancelAll() -> [Effect] {
        wanted.removeAll()
        wantedSet.removeAll()
        var effects: [Effect] = []
        for (key, state) in keyStates {
            switch state {
            case .diskReading(let id):
                drainingDisk.insert(id)
                effects.append(.cancel(key: key, token: WorkToken(id: id, lane: .disk)))
            case .coldQueued:
                break
            case .coldDecoding(let id):
                drainingCold.insert(id)
                effects.append(.cancel(key: key, token: WorkToken(id: id, lane: .cold)))
            }
        }
        keyStates.removeAll()
        return effects
    }

    private mutating func pump(isResolved: (Key) -> Bool) -> [Effect] {
        guard runMode == .active else { return [] }

        let resolvedQueued = keyStates.compactMap { key, state -> Key? in
            guard case .coldQueued = state, isResolved(key) else { return nil }
            return key
        }
        for key in resolvedQueued {
            keyStates.removeValue(forKey: key)
        }

        var effects: [Effect] = []

        // Start disk reads independently so cached thumbnails never wait behind occupied cold decode slots.
        var diskSlots = activeDiskCount
        if diskSlots < diskConcurrency {
            for key in wanted {
                if diskSlots >= diskConcurrency { break }
                guard keyStates[key] == nil, !isResolved(key) else { continue }
                nextID += 1
                let id = nextID
                keyStates[key] = .diskReading(id: id)
                diskSlots += 1
                effects.append(.startDisk(key: key, token: WorkToken(id: id, lane: .disk)))
            }
        }

        var coldSlots = activeColdCount
        if coldSlots < coldConcurrency {
            for key in wanted {
                if coldSlots >= coldConcurrency { break }
                guard keyStates[key] == .coldQueued, !isResolved(key) else { continue }
                nextID += 1
                let id = nextID
                keyStates[key] = .coldDecoding(id: id)
                coldSlots += 1
                effects.append(.startCold(key: key, token: WorkToken(id: id, lane: .cold)))
            }
        }

        return effects
    }
}
