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
}
