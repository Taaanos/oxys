import Testing
@testable import Library

private struct LifecycleRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: Range<Int>) -> Int {
        Int(next() % UInt64(range.count)) + range.lowerBound
    }
}

@Suite struct SessionMemoryLifecycleTests {
    @Test func lazyLoadsOnInitialVisibilityAndShedsOnOcclusion() {
        var lifecycle = SessionMemoryLifecycle()
        #expect(lifecycle.state == .hiddenInitial)
        #expect(!lifecycle.allowsDecoding)

        #expect(lifecycle.handle(.becameOccluded) == .none)
        #expect(lifecycle.state == .hiddenInitial)

        #expect(lifecycle.handle(.becameVisible) == .loadOrRestore)
        #expect(lifecycle.state == .visible)
        #expect(lifecycle.allowsDecoding)

        #expect(lifecycle.handle(.becameVisible) == .none)
        #expect(lifecycle.handle(.becameOccluded) == .shedBuffers)
        #expect(lifecycle.state == .shed)
        #expect(!lifecycle.allowsDecoding)

        #expect(lifecycle.handle(.becameOccluded) == .none)
        #expect(lifecycle.handle(.becameVisible) == .loadOrRestore)
        #expect(lifecycle.state == .visible)
        #expect(lifecycle.allowsDecoding)
    }

    @Test func miniaturizeAndDeminiaturizeTransitions() {
        var hidden = SessionMemoryLifecycle()
        #expect(hidden.handle(.didMiniaturize) == .none)
        #expect(hidden.state == .shed)
        #expect(hidden.handle(.didDeminiaturize(isVisible: false)) == .none)
        #expect(hidden.state == .shed)
        #expect(hidden.handle(.didDeminiaturize(isVisible: true)) == .loadOrRestore)
        #expect(hidden.state == .visible)

        #expect(hidden.handle(.didMiniaturize) == .shedBuffers)
        #expect(hidden.state == .shed)
        #expect(hidden.handle(.didMiniaturize) == .none)
        #expect(hidden.handle(.didDeminiaturize(isVisible: true)) == .loadOrRestore)
        #expect(hidden.state == .visible)
    }

    @Test func seededPropertyStateMachineInvariants() {
        let events: [SessionMemoryLifecycle.Event] = [
            .becameVisible,
            .becameOccluded,
            .didMiniaturize,
            .didDeminiaturize(isVisible: false),
            .didDeminiaturize(isVisible: true),
        ]

        for seed in UInt64(1)...UInt64(64) {
            var rng = LifecycleRNG(seed: seed)
            var lifecycle = SessionMemoryLifecycle()

            for step in 0..<50 {
                let previous = lifecycle.state
                let event = events[rng.int(in: 0..<events.count)]
                let effect = lifecycle.handle(event)
                let next = lifecycle.state

                #expect(lifecycle.allowsDecoding == (next == .visible), "seed=\(seed) step=\(step)")
                if effect == .shedBuffers {
                    #expect(previous == .visible && next == .shed, "seed=\(seed) step=\(step)")
                }
                if effect == .loadOrRestore {
                    #expect(previous != .visible && next == .visible, "seed=\(seed) step=\(step)")
                }
            }
        }
    }

    @Test func tabSwitchRestoreIgnoresTransitionalOcclusion() {
        var lifecycle = SessionMemoryLifecycle()
        #expect(lifecycle.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: true,
            isActiveWindow: true,
            isOnActiveSpace: true
        )) == .loadOrRestore)
        #expect(lifecycle.state == .visible)

        #expect(lifecycle.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: false,
            isOcclusionVisible: false,
            isActiveWindow: false,
            isOnActiveSpace: true
        )) == .shedBuffers)
        #expect(lifecycle.state == .shed)

        // Switching back can report key/main before AppKit updates occlusionState.
        #expect(lifecycle.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: false,
            isActiveWindow: true,
            isOnActiveSpace: true
        )) == .loadOrRestore)
        #expect(lifecycle.state == .visible)

        // A stale occlusion-off notification while still selected and active must not re-shed.
        #expect(lifecycle.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: false,
            isActiveWindow: true,
            isOnActiveSpace: true
        )) == .none)
        #expect(lifecycle.state == .visible)

        #expect(lifecycle.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: true,
            isActiveWindow: true,
            isOnActiveSpace: true
        )) == .none)
        #expect(lifecycle.state == .visible)
    }

    @Test func visibilitySnapshotBoundaries() {
        // Unselected background tab with transient occlusion visible stays hidden.
        var hidden = SessionMemoryLifecycle()
        #expect(hidden.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: false,
            isOcclusionVisible: true,
            isActiveWindow: false,
            isOnActiveSpace: true
        )) == .none)
        #expect(hidden.state == .hiddenInitial)

        var shed = SessionMemoryLifecycle(initialState: .shed)
        #expect(shed.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: false,
            isOcclusionVisible: true,
            isActiveWindow: false,
            isOnActiveSpace: true
        )) == .none)
        #expect(shed.state == .shed)

        // Active tab on another Space sheds.
        var otherSpace = SessionMemoryLifecycle(initialState: .visible)
        #expect(otherSpace.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: false,
            isActiveWindow: true,
            isOnActiveSpace: false
        )) == .shedBuffers)
        #expect(otherSpace.state == .shed)

        // Hidden or covered selected tab sheds.
        var covered = SessionMemoryLifecycle(initialState: .visible)
        #expect(covered.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: false,
            isActiveWindow: false,
            isOnActiveSpace: true
        )) == .shedBuffers)
        #expect(covered.state == .shed)

        // Partially visible unfocused tab restores and stays visible.
        #expect(covered.reconcile(.init(
            isMiniaturized: false,
            isSelectedTab: true,
            isOcclusionVisible: true,
            isActiveWindow: false,
            isOnActiveSpace: true
        )) == .loadOrRestore)
        #expect(covered.state == .visible)

        // Miniaturized selected tab sheds.
        #expect(covered.reconcile(.init(
            isMiniaturized: true,
            isSelectedTab: true,
            isOcclusionVisible: true,
            isActiveWindow: true,
            isOnActiveSpace: true
        )) == .shedBuffers)
        #expect(covered.state == .shed)
    }

    @Test func seededPropertyReconcileInvariants() {
        for seed in UInt64(1)...UInt64(64) {
            var rng = LifecycleRNG(seed: seed)
            var lifecycle = SessionMemoryLifecycle()

            for step in 0..<50 {
                let previous = lifecycle.state
                let snapshot = SessionMemoryLifecycle.VisibilitySnapshot(
                    isMiniaturized: (rng.next() & 1) == 1,
                    isSelectedTab: (rng.next() & 1) == 1,
                    isOcclusionVisible: (rng.next() & 1) == 1,
                    isActiveWindow: (rng.next() & 1) == 1,
                    isOnActiveSpace: (rng.next() & 1) == 1
                )
                let effect = lifecycle.reconcile(snapshot)
                let next = lifecycle.state

                #expect(lifecycle.allowsDecoding == (next == .visible), "seed=\(seed) step=\(step)")
                if snapshot.isEffectivelyVisible {
                    #expect(next == .visible, "seed=\(seed) step=\(step)")
                } else {
                    #expect(next != .visible, "seed=\(seed) step=\(step)")
                }
                if snapshot.isMiniaturized {
                    #expect(next == .shed, "seed=\(seed) step=\(step)")
                }
                if effect == .shedBuffers {
                    #expect(previous == .visible && next == .shed, "seed=\(seed) step=\(step)")
                }
                if effect == .loadOrRestore {
                    #expect(previous != .visible && next == .visible, "seed=\(seed) step=\(step)")
                }
            }
        }
    }
}
