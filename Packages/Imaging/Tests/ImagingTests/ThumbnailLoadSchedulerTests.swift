@testable import Imaging
import Testing

@Suite struct ThumbnailLoadSchedulerTests {
    @Test func diskLaneRunsWhileColdSlotsAreFull() {
        var scheduler = ThumbnailLoadScheduler<String>(diskConcurrency: 2, coldConcurrency: 1)
        let resolved: Set<String> = []

        // Start key "a" on disk, miss, and move it into the sole cold decode slot.
        let e1 = scheduler.setWanted(["a"], isResolved: { resolved.contains($0) })
        guard case .startDisk(let k1, let t1) = e1.first else {
            Issue.record("expected startDisk for a, got \(e1)")
            return
        }
        #expect(k1 == "a")
        let e2 = scheduler.finishDisk(key: "a", id: t1.id, outcome: .miss, isResolved: { resolved.contains($0) })
        #expect(e2.contains { if case .startCold("a", _) = $0 { true } else { false } })
        #expect(scheduler.activeColdCount == 1)
        #expect(scheduler.activeDiskCount == 0)

        // While "a" occupies the cold lane, new keys "b" and "c" must still start on the disk lane.
        let e3 = scheduler.setWanted(["a", "b", "c"], isResolved: { resolved.contains($0) })
        let startedDisk = e3.compactMap { effect -> String? in
            if case .startDisk(let key, _) = effect { return key }
            return nil
        }
        #expect(startedDisk == ["b", "c"])
        #expect(scheduler.activeDiskCount == 2)
        #expect(scheduler.activeColdCount == 1)
    }

    @Test func cancelledColdDecodeHoldsSlotUntilFinished() {
        var scheduler = ThumbnailLoadScheduler<String>(diskConcurrency: 2, coldConcurrency: 2)
        let resolved: Set<String> = []

        let startA = scheduler.setWanted(["a", "b"], isResolved: { resolved.contains($0) })
        let diskTokens = startA.compactMap { effect -> (String, UInt64)? in
            if case .startDisk(let key, let token) = effect { return (key, token.id) }
            return nil
        }
        #expect(diskTokens.count == 2)

        var coldTokens: [String: UInt64] = [:]
        for (key, id) in diskTokens {
            let effects = scheduler.finishDisk(key: key, id: id, outcome: .miss, isResolved: { resolved.contains($0) })
            for effect in effects {
                if case .startCold(let k, let t) = effect { coldTokens[k] = t.id }
            }
        }
        #expect(scheduler.activeColdCount == 2)
        let coldA = coldTokens["a"]!
        let coldB = coldTokens["b"]!

        // Scroll away from "a" and "b" to "c" and "d". Both cold slots must stay draining.
        let scroll = scheduler.setWanted(["c", "d"], isResolved: { resolved.contains($0) })
        let cancelled = scroll.compactMap { effect -> String? in
            if case .cancel(let key, let token) = effect, token.lane == .cold { return key }
            return nil
        }
        #expect(Set(cancelled) == ["a", "b"])
        #expect(scheduler.activeColdCount == 2)

        // Disk misses for "c" and "d" must queue, NOT launch a 3rd/4th cold decode.
        for effect in scroll {
            if case .startDisk(let key, let token) = effect {
                let queued = scheduler.finishDisk(key: key, id: token.id, outcome: .miss, isResolved: { resolved.contains($0) })
                let startedCold = queued.filter { if case .startCold = $0 { true } else { false } }
                #expect(startedCold.isEmpty)
            }
        }
        #expect(scheduler.activeColdCount == 2)

        // Completing draining cold "a" releases exactly one slot and starts "c".
        let afterA = scheduler.finishCold(key: "a", id: coldA, isResolved: { resolved.contains($0) })
        let startedAfterA = afterA.compactMap { effect -> String? in
            if case .startCold(let key, _) = effect { return key }
            return nil
        }
        #expect(startedAfterA == ["c"])
        #expect(scheduler.activeColdCount == 2)

        // Completing draining cold "b" releases the other slot and starts "d".
        let afterB = scheduler.finishCold(key: "b", id: coldB, isResolved: { resolved.contains($0) })
        let startedAfterB = afterB.compactMap { effect -> String? in
            if case .startCold(let key, _) = effect { return key }
            return nil
        }
        #expect(startedAfterB == ["d"])
        #expect(scheduler.activeColdCount == 2)
    }

    @Test func cancelAllDrainsSafelyAndReachesIdle() {
        var scheduler = ThumbnailLoadScheduler<String>(diskConcurrency: 2, coldConcurrency: 1)
        let e1 = scheduler.setWanted(["a", "b"], isResolved: { _ in false })
        let diskA = e1.compactMap { if case .startDisk("a", let t) = $0 { return t.id }; return nil }.first!
        let diskB = e1.compactMap { if case .startDisk("b", let t) = $0 { return t.id }; return nil }.first!

        let e2 = scheduler.finishDisk(key: "a", id: diskA, outcome: .miss, isResolved: { _ in false })
        let coldA = e2.compactMap { if case .startCold("a", let t) = $0 { return t.id }; return nil }.first!

        let cancelled = scheduler.cancelAll()
        #expect(cancelled.count == 2)
        #expect(scheduler.activeDiskCount == 1)
        #expect(scheduler.activeColdCount == 1)
        #expect(!scheduler.isIdle)

        _ = scheduler.finishDisk(key: "b", id: diskB, outcome: .hit, isResolved: { _ in false })
        #expect(scheduler.activeDiskCount == 0)
        #expect(scheduler.activeColdCount == 1)
        #expect(!scheduler.isIdle)

        _ = scheduler.finishCold(key: "a", id: coldA, isResolved: { _ in false })
        #expect(scheduler.activeColdCount == 0)
        #expect(scheduler.isIdle)
    }

    @Test func seededSimulationRespectsConcurrencyInvariantsAndDrains() {
        let seed: UInt64 = 0x5EED_2026_1220_0001
        var rng = SplitMix64(state: seed)
        let diskLimit = 4
        let coldLimit = 3
        var scheduler = ThumbnailLoadScheduler<Int>(diskConcurrency: diskLimit, coldConcurrency: coldLimit)
        var inFlightDisk: [(key: Int, id: UInt64)] = []
        var inFlightCold: [(key: Int, id: UInt64)] = []
        var resolved: Set<Int> = []

        func apply(_ effects: [ThumbnailLoadScheduler<Int>.Effect]) {
            for effect in effects {
                switch effect {
                case .startDisk(let key, let token):
                    inFlightDisk.append((key, token.id))
                case .startCold(let key, let token):
                    inFlightCold.append((key, token.id))
                case .cancel:
                    break
                }
            }
        }

        for step in 0..<400 {
            let roll = rng.next() % 10
            if roll < 3 {
                let start = Int(rng.next() % 30)
                let len = Int(rng.next() % 12)
                let keys = Array(start..<(start + len))
                apply(scheduler.setWanted(keys, isResolved: { resolved.contains($0) }))
            } else if roll < 6, !inFlightDisk.isEmpty {
                let idx = Int(rng.next() % UInt64(inFlightDisk.count))
                let item = inFlightDisk.remove(at: idx)
                let isHit = (rng.next() % 2) == 0
                if isHit { resolved.insert(item.key) }
                apply(scheduler.finishDisk(key: item.key, id: item.id, outcome: isHit ? .hit : .miss, isResolved: { resolved.contains($0) }))
            } else if roll < 8, !inFlightCold.isEmpty {
                let idx = Int(rng.next() % UInt64(inFlightCold.count))
                let item = inFlightCold.remove(at: idx)
                resolved.insert(item.key)
                apply(scheduler.finishCold(key: item.key, id: item.id, isResolved: { resolved.contains($0) }))
            } else if roll == 8 {
                let mode: ThumbnailLoadScheduler<Int>.RunMode = (rng.next() % 2) == 0 ? .paused : .active
                apply(scheduler.setRunMode(mode, isResolved: { resolved.contains($0) }))
            } else {
                apply(scheduler.cancelAll())
                resolved.removeAll()
            }

            #expect(scheduler.activeDiskCount <= diskLimit, "seed=\(seed) step=\(step) activeDiskCount=\(scheduler.activeDiskCount)")
            #expect(scheduler.activeColdCount <= coldLimit, "seed=\(seed) step=\(step) activeColdCount=\(scheduler.activeColdCount)")
            #expect(scheduler.activeDiskCount == inFlightDisk.count, "seed=\(seed) step=\(step) disk count mismatch")
            #expect(scheduler.activeColdCount == inFlightCold.count, "seed=\(seed) step=\(step) cold count mismatch")
        }

        apply(scheduler.cancelAll())
        for item in inFlightDisk {
            _ = scheduler.finishDisk(key: item.key, id: item.id, outcome: .miss, isResolved: { _ in false })
        }
        for item in inFlightCold {
            _ = scheduler.finishCold(key: item.key, id: item.id, isResolved: { _ in false })
        }
        #expect(scheduler.isIdle, "seed=\(seed) scheduler failed to drain to idle")
    }
}

private struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
