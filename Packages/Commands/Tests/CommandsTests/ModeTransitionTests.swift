import Testing
@testable import Commands

@Test func gridToLoupeDissolveLifecycle() {
    var transition = ModeTransition(initial: .grid)
    #expect(transition.activeMode == .grid)
    #expect(!transition.isDissolving)
    #expect(transition.isGridMounted)
    #expect(transition.gridOpacity == 1)
    #expect(!transition.keepsLoupeVisible)
    #expect(!transition.animatesGridOpacity)

    let generation = transition.switchTo(.loupe, reduceMotion: false)
    #expect(generation == 1)
    #expect(transition.state == .dissolving(from: .grid, to: .loupe, phase: .running, generation: 1))
    #expect(transition.activeMode == .loupe)
    #expect(transition.isDissolving)
    #expect(transition.isGridMounted)
    #expect(transition.gridOpacity == 0)
    #expect(transition.keepsLoupeVisible)
    #expect(transition.animatesGridOpacity)

    let completed = transition.complete(generation: 1)
    #expect(completed)
    #expect(transition.state == .settled(.loupe))
    #expect(!transition.isDissolving)
    #expect(!transition.isGridMounted)
    #expect(transition.gridOpacity == 0)
    #expect(transition.keepsLoupeVisible)
    #expect(!transition.animatesGridOpacity)
}

@Test func loupeToGridDissolveLifecycle() {
    var transition = ModeTransition(initial: .loupe)
    let generation = transition.switchTo(.grid, reduceMotion: false)
    #expect(generation == 1)
    #expect(transition.state == .dissolving(from: .loupe, to: .grid, phase: .preparing, generation: 1))
    #expect(transition.activeMode == .grid)
    #expect(transition.isDissolving)
    #expect(transition.isGridMounted)
    #expect(transition.gridOpacity == 0)
    #expect(transition.keepsLoupeVisible)
    #expect(!transition.animatesGridOpacity)

    let began = transition.beginFade(generation: 1)
    #expect(began)
    #expect(transition.state == .dissolving(from: .loupe, to: .grid, phase: .running, generation: 1))
    #expect(transition.gridOpacity == 1)
    #expect(transition.keepsLoupeVisible)
    #expect(transition.animatesGridOpacity)

    let completed = transition.complete(generation: 1)
    #expect(completed)
    #expect(transition.state == .settled(.grid))
    #expect(!transition.isDissolving)
    #expect(transition.isGridMounted)
    #expect(transition.gridOpacity == 1)
    #expect(!transition.keepsLoupeVisible)
    #expect(!transition.animatesGridOpacity)
}

@Test func reduceMotionCompareCancellationAndStaleGenerations() {
    var transition = ModeTransition(initial: .grid)
    let noop = transition.switchTo(.grid, reduceMotion: false)
    #expect(noop == nil)
    let reduced = transition.switchTo(.loupe, reduceMotion: true)
    #expect(reduced == nil)
    #expect(transition.state == .settled(.loupe))

    let toCompare = transition.switchTo(.compare, reduceMotion: false)
    #expect(toCompare == nil)
    #expect(transition.state == .settled(.compare))
    #expect(!transition.isGridMounted)
    #expect(!transition.keepsLoupeVisible)

    let fromCompare = transition.switchTo(.grid, reduceMotion: false)
    #expect(fromCompare == nil)
    #expect(transition.state == .settled(.grid))

    let g1 = transition.switchTo(.loupe, reduceMotion: false)
    #expect(g1 == 1)
    let g2 = transition.switchTo(.grid, reduceMotion: false)
    #expect(g2 == 2)

    let staleBegin = transition.beginFade(generation: 1)
    let staleComplete = transition.complete(generation: 1)
    #expect(!staleBegin)
    #expect(!staleComplete)
    #expect(transition.generation == 2)

    let cancelled = transition.cancel()
    #expect(cancelled)
    #expect(transition.state == .settled(.grid))
    let cancelAgain = transition.cancel()
    let beginAfterCancel = transition.beginFade(generation: 2)
    let completeAfterCancel = transition.complete(generation: 2)
    #expect(!cancelAgain)
    #expect(!beginAfterCancel)
    #expect(!completeAfterCancel)

    _ = transition.switchTo(.loupe, reduceMotion: false)
    transition.reset(to: .compare)
    #expect(transition.state == .settled(.compare))
}

@Test func seededSimulationPreservesInvariants() {
    let seeds: [UInt64] = [0x1234_5678_9ABC_DEF0, 0xDEAD_BEEF_CAFE_BABE, 0x0000_0001_0000_0007]
    for seed in seeds {
        var rng = SeededGenerator(state: seed)
        var transition = ModeTransition(initial: .grid)
        var knownGeneration: UInt64 = 0

        for step in 0..<600 {
            let action = rng.next() % 6
            switch action {
            case 0:
                let modes = ViewMode.allCases
                let next = modes[Int(rng.next() % UInt64(modes.count))]
                let reduceMotion = (rng.next() % 4) == 0
                if let gen = transition.switchTo(next, reduceMotion: reduceMotion) {
                    #expect(gen > knownGeneration, "seed=\(seed) step=\(step)")
                    knownGeneration = gen
                }
            case 1:
                if let gen = transition.generation {
                    _ = transition.beginFade(generation: gen)
                }
            case 2:
                _ = transition.beginFade(generation: knownGeneration)
                _ = transition.beginFade(generation: knownGeneration &+ 1)
            case 3:
                if let gen = transition.generation {
                    let ok = transition.complete(generation: gen)
                    #expect(ok, "seed=\(seed) step=\(step)")
                }
            case 4:
                _ = transition.cancel()
            default:
                let modes = ViewMode.allCases
                let next = modes[Int(rng.next() % UInt64(modes.count))]
                transition.reset(to: next)
            }

            // State invariants at every step
            switch transition.state {
            case .settled(let mode):
                #expect(!transition.isDissolving, "seed=\(seed) step=\(step)")
                #expect(transition.generation == nil, "seed=\(seed) step=\(step)")
                #expect(transition.isGridMounted == (mode == .grid), "seed=\(seed) step=\(step)")
                #expect(transition.keepsLoupeVisible == (mode == .loupe), "seed=\(seed) step=\(step)")
                #expect(transition.gridOpacity == (mode == .grid ? 1 : 0), "seed=\(seed) step=\(step)")
                #expect(!transition.animatesGridOpacity, "seed=\(seed) step=\(step)")
            case .dissolving(let from, let to, let phase, let gen):
                #expect(transition.isDissolving, "seed=\(seed) step=\(step)")
                #expect(transition.generation == gen, "seed=\(seed) step=\(step)")
                #expect((from == .grid && to == .loupe) || (from == .loupe && to == .grid), "seed=\(seed) step=\(step)")
                #expect(transition.isGridMounted, "seed=\(seed) step=\(step)")
                #expect(transition.keepsLoupeVisible, "seed=\(seed) step=\(step)")
                #expect(transition.animatesGridOpacity == (phase == .running), "seed=\(seed) step=\(step)")
                let expectedOpacity: Double = (to == .grid && phase == .running) ? 1 : 0
                #expect(transition.gridOpacity == expectedOpacity, "seed=\(seed) step=\(step)")
            }
        }
    }
}

private struct SeededGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
