import Foundation
import Sidecar
import Testing
@testable import Library

@Suite struct IncomingFileTrackerTests {
    private func snap(
        format: PhotoFormat = .arw,
        size: Int,
        mtimeNs: Int64 = 1_000,
        inode: UInt64 = 1
    ) throws -> IncomingFileTracker.FileProbeSnapshot {
        // Build a real FileSignature via a temp file only once? Better: use a small helper writing temp file?
        // FileSignature has no public memberwise init, so create tiny temp files or reuse one URL.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-sig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("f")
        try Data(repeating: 1, count: max(1, size)).write(to: file)
        let mod = Date(timeIntervalSince1970: TimeInterval(mtimeNs) / 1_000_000_000.0)
        try FileManager.default.setAttributes([.modificationDate: mod], ofItemAtPath: file.path)
        let sig = try #require(FileSignature(of: file))
        return IncomingFileTracker.FileProbeSnapshot(
            format: format,
            fileSize: size,
            modificationDate: mod,
            signature: sig
        )
    }

    @Test func stabilizesAfterSettleIntervalAndResetsOnGrowth() throws {
        var tracker = IncomingFileTracker(settleIntervalMs: 250, zeroByteTimeoutMs: 5_000)
        let s1 = try snap(size: 100, mtimeNs: 1_000_000_000)
        let s2 = try snap(size: 250, mtimeNs: 2_000_000_000)

        let ignored = tracker.markChanged([".hidden.ARW", "a.ARW", "a.ARW"], nowMs: 0)
        #expect(ignored == ["a.ARW"])

        let out1 = tracker.applyProbeResults([("a.ARW", .present(s1))], nowMs: 0)
        #expect(out1.ready.isEmpty)
        #expect(out1.nextWakeDelayMs == 250)

        // File grew before settling: timer restarts with new snapshot.
        let out2 = tracker.applyProbeResults([("a.ARW", .present(s2))], nowMs: 250)
        #expect(out2.ready.isEmpty)
        #expect(out2.nextWakeDelayMs == 250)

        // Still identical before full interval elapsed.
        let out3 = tracker.applyProbeResults([("a.ARW", .present(s2))], nowMs: 400)
        #expect(out3.ready.isEmpty)
        #expect(out3.nextWakeDelayMs == 100)

        // Reaches full 250 ms unchanged -> ready.
        let out4 = tracker.applyProbeResults([("a.ARW", .present(s2))], nowMs: 500)
        #expect(out4.ready == [.init(name: "a.ARW", snapshot: s2)])
        #expect(out4.nextWakeDelayMs == nil)
        #expect(tracker.isEmpty)
    }

    @Test func zeroByteFileTimesOutAndWakesOnNewEvent() throws {
        var tracker = IncomingFileTracker(settleIntervalMs: 250, zeroByteTimeoutMs: 1_000)
        let valid = try snap(size: 64, mtimeNs: 3_000_000_000)

        _ = tracker.markChanged(["empty.ARW"], nowMs: 0)
        let out1 = tracker.applyProbeResults([("empty.ARW", .emptyFile)], nowMs: 0)
        #expect(out1.ready.isEmpty)
        #expect(out1.nextWakeDelayMs == 250)

        let out2 = tracker.applyProbeResults([("empty.ARW", .emptyFile)], nowMs: 500)
        #expect(out2.ready.isEmpty)
        #expect(out2.nextWakeDelayMs == 250)

        let out3 = tracker.applyProbeResults([("empty.ARW", .emptyFile)], nowMs: 1_000)
        #expect(out3.ready.isEmpty)
        #expect(out3.nextWakeDelayMs == nil)
        #expect(tracker.isEmpty)

        // Fresh FSEvents event wakes it back up.
        _ = tracker.markChanged(["empty.ARW"], nowMs: 1_500)
        let out4 = tracker.applyProbeResults([("empty.ARW", .present(valid))], nowMs: 1_500)
        #expect(out4.ready.isEmpty)
        let out5 = tracker.applyProbeResults([("empty.ARW", .present(valid))], nowMs: 1_750)
        #expect(out5.ready == [.init(name: "empty.ARW", snapshot: valid)])
    }

    @Test func immediateSettleZeroIntervalAndMissingDrop() throws {
        var tracker = IncomingFileTracker(settleIntervalMs: 0, zeroByteTimeoutMs: 0)
        let s = try snap(size: 10, mtimeNs: 1_000_000_000)
        _ = tracker.markChanged(["a.ARW", "b.ARW", "c.ARW"], nowMs: 0)
        let out = tracker.applyProbeResults([
            ("a.ARW", .present(s)),
            ("b.ARW", .missingOrUnsupported),
            ("c.ARW", .emptyFile),
        ], nowMs: 0)
        #expect(out.ready == [.init(name: "a.ARW", snapshot: s)])
        #expect(out.nextWakeDelayMs == nil)
        #expect(tracker.isEmpty)
    }

    @Test(arguments: [UInt64(0xB0801), 0xB0802, 0xB0803, 0xB0804])
    func seededSimulationNeverEmitsUnstableOrEmptyFiles(seed: UInt64) throws {
        struct RNG {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
            mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
        }

        let snapshots = [
            try snap(size: 10, mtimeNs: 1_000_000_000),
            try snap(size: 20, mtimeNs: 2_000_000_000),
            try snap(size: 30, mtimeNs: 3_000_000_000),
        ]
        var rng = RNG(state: seed)
        let settleMs: UInt64 = 250
        var tracker = IncomingFileTracker(settleIntervalMs: settleMs, zeroByteTimeoutMs: 1_000)
        let names = ["a.ARW", "b.JPG", "c.MOV", "d.HEIC"]

        var diskState: [String: IncomingFileTracker.FileProbeResult] = [:]
        var lastChangeAt: [String: UInt64] = [:]
        var now: UInt64 = 0

        for step in 0..<80 {
            let name = names[rng.int(names.count)]
            switch rng.int(4) {
            case 0:
                let s = snapshots[rng.int(snapshots.count)]
                diskState[name] = .present(s)
                lastChangeAt[name] = now
                _ = tracker.markChanged([name], nowMs: now)
            case 1:
                diskState[name] = .emptyFile
                lastChangeAt[name] = now
                _ = tracker.markChanged([name], nowMs: now)
            case 2:
                diskState[name] = .missingOrUnsupported
                _ = tracker.markChanged([name], nowMs: now)
            default:
                break
            }

            let due = tracker.dueNames(at: now)
            if !due.isEmpty {
                let results = due.map { ($0, diskState[$0] ?? .missingOrUnsupported) }
                let output = tracker.applyProbeResults(results, nowMs: now)
                for ready in output.ready {
                    guard case .present(let current) = diskState[ready.name] else {
                        Issue.record("seed=\(seed) step=\(step): emitted non-present file \(ready.name)")
                        continue
                    }
                    #expect(ready.snapshot == current, "seed=\(seed) step=\(step): emitted stale snapshot")
                    #expect(now >= (lastChangeAt[ready.name] ?? 0) + settleMs,
                            "seed=\(seed) step=\(step): emitted \(ready.name) too early")
                }
            }
            now += 100
        }

        // Advance time with no more changes: tracker must drain completely.
        for _ in 0..<25 where !tracker.isEmpty {
            let due = tracker.dueNames(at: now)
            if !due.isEmpty {
                let results = due.map { ($0, diskState[$0] ?? .missingOrUnsupported) }
                _ = tracker.applyProbeResults(results, nowMs: now)
            }
            now += 250
        }
        #expect(tracker.isEmpty, "seed=\(seed): tracker did not drain")
    }
}
