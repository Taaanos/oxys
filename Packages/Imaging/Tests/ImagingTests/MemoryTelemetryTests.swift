import Foundation
import Testing
@testable import Imaging

@Suite struct MemoryTelemetryTests {
    private struct SeededRNG {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        }

        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }

        mutating func int(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(next() % span)
        }
    }

    @Test func memoryBudgetSnapshotReadsAtomicallyAndClampsNegatives() {
        let clamped = MemoryBudget.Snapshot(total: -10, frames: -1, raw: 50, overlays: -2)
        #expect(clamped.total == 0)
        #expect(clamped.frames == 0)
        #expect(clamped.raw == 50)
        #expect(clamped.overlays == 0)
        #expect(clamped.used == 50)
        #expect(clamped.remaining == 0)

        let budget = MemoryBudget(total: 1000)
        budget.setUsed(.frames, 300)
        budget.setUsed(.raw, 200)
        budget.setUsed(.overlays, 50)
        let snap = budget.snapshot
        #expect(snap == MemoryBudget.Snapshot(total: 1000, frames: 300, raw: 200, overlays: 50))
        #expect(snap.used == 550)
        #expect(snap.remaining == 450)
    }

    @Test func telemetrySnapshotAggregatesTabsAndFormatsSummary() {
        let budget = MemoryBudget.Snapshot(
            total: 2048 << 20,
            frames: 512 << 20,
            raw: 300 << 20,
            overlays: 32 << 20
        )
        let tabs = [
            TabThumbnailMemory(gridBytes: 128 << 20, videoBytes: 16 << 20, filmStripBytes: 8 << 20),
            TabThumbnailMemory(gridBytes: 64 << 20, videoBytes: 8 << 20, filmStripBytes: 4 << 20),
            TabThumbnailMemory(gridBytes: -5, videoBytes: -1, filmStripBytes: -3),
        ]
        let snap = MemoryTelemetrySnapshot(
            budget: budget,
            framesBytes: 256 << 20,
            rawBytes: 128 << 20,
            tabs: tabs
        )
        #expect(snap.tabCount == 3)
        #expect(snap.budgetMB == 2048)
        #expect(snap.framesMB == 256)
        #expect(snap.rawMB == 128)
        #expect(snap.overlaysMB == 32)
        #expect(snap.gridThumbnailsMB == 192)
        #expect(snap.videoThumbnailsMB == 24)
        #expect(snap.filmStripThumbnailsMB == 12)
        #expect(snap.thumbnailsBytes == (228 << 20))
        #expect(snap.totalCachedBytes == ((256 + 128 + 32 + 228) << 20))
        #expect(snap.logSummary == "budget=2048MB frames=256MB raw=128MB overlays=32MB gridThumbs=192MB videoThumbs=24MB stripThumbs=12MB total=644MB tabs=3")

        let halfMiB = MemoryTelemetrySnapshot(
            budget: MemoryBudget.Snapshot(total: 1024 << 20, frames: 512 << 10, raw: 0, overlays: 0),
            tabs: []
        )
        #expect(halfMiB.logSummary.contains("frames=0.5MB"))
        #expect(halfMiB.logSummary.contains("tabs=0"))
    }

    @Test func guidanceClassifiesRamBoundaries() {
        let gb4: UInt64 = 4 << 30
        let gb8: UInt64 = 8 << 30
        let gb16: UInt64 = 16 << 30
        let gb24: UInt64 = 24 << 30

        #expect(FrameCacheBudgetGuidance.automaticBudgetBytes(physicalMemoryBytes: gb4) == (1 << 30))
        #expect(FrameCacheBudgetGuidance.automaticBudgetBytes(physicalMemoryBytes: gb8) == (2 << 30))
        #expect(FrameCacheBudgetGuidance.automaticBudgetBytes(physicalMemoryBytes: gb16) == (2 << 30))
        #expect(FrameCacheBudgetGuidance.automaticBudgetBytes(physicalMemoryBytes: gb24) == (2 << 30))

        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 0, physicalMemoryBytes: gb24) == .automatic)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: -256, physicalMemoryBytes: gb8) == .automatic)

        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 2048, physicalMemoryBytes: gb4) == .withinTypicalRange)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 2049, physicalMemoryBytes: gb4) == .exceedsHalfPhysicalMemory)

        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 4096, physicalMemoryBytes: gb8) == .withinTypicalRange)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 4097, physicalMemoryBytes: gb8) == .exceedsHalfPhysicalMemory)

        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 4096, physicalMemoryBytes: gb16) == .withinTypicalRange)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 4097, physicalMemoryBytes: gb16) == .aboveTypicalCullingBenefit)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 8192, physicalMemoryBytes: gb16) == .aboveTypicalCullingBenefit)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 8193, physicalMemoryBytes: gb16) == .exceedsHalfPhysicalMemory)

        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 4096, physicalMemoryBytes: gb24) == .withinTypicalRange)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 12288, physicalMemoryBytes: gb24) == .aboveTypicalCullingBenefit)
        #expect(FrameCacheBudgetGuidance.classify(configuredMB: 12289, physicalMemoryBytes: gb24) == .exceedsHalfPhysicalMemory)
    }

    @Test func seededPropertyTotalsAndGuidanceMonotonicity() {
        let seed: UInt64 = 0xB560_2026_1219_0001
        var rng = SeededRNG(seed: seed)

        func severity(_ guidance: FrameCacheBudgetGuidance) -> Int {
            switch guidance {
            case .automatic: 0
            case .withinTypicalRange: 1
            case .aboveTypicalCullingBenefit: 2
            case .exceedsHalfPhysicalMemory: 3
            }
        }

        for iteration in 0..<500 {
            let budget = MemoryBudget.Snapshot(
                total: rng.int(in: -100...(16_384 << 10)),
                frames: rng.int(in: -100...(4_096 << 10)),
                raw: rng.int(in: -100...(4_096 << 10)),
                overlays: rng.int(in: -100...(512 << 10))
            )
            let tabCount = rng.int(in: 0...8)
            let tabs = (0..<tabCount).map { _ in
                TabThumbnailMemory(
                    gridBytes: rng.int(in: -50...(256 << 10)),
                    videoBytes: rng.int(in: -50...(64 << 10)),
                    filmStripBytes: rng.int(in: -50...(32 << 10))
                )
            }
            let snap = MemoryTelemetrySnapshot(budget: budget, tabs: tabs)
            let expectedThumbs = tabs.reduce(0) { $0 + $1.totalBytes }
            #expect(snap.budgetBytes >= 0 && snap.totalCachedBytes >= 0, "seed=\(seed) iteration=\(iteration)")
            #expect(snap.thumbnailsBytes == expectedThumbs, "seed=\(seed) iteration=\(iteration)")
            #expect(snap.totalCachedBytes == budget.used + expectedThumbs, "seed=\(seed) iteration=\(iteration)")
            #expect(snap.tabCount == tabCount, "seed=\(seed) iteration=\(iteration)")

            let ramGB = UInt64(rng.int(in: 4...64))
            let ramBytes = ramGB << 30
            let a = rng.int(in: 0...Int(ramGB * 1024))
            let b = a + rng.int(in: 0...4096)
            let ga = FrameCacheBudgetGuidance.classify(configuredMB: a, physicalMemoryBytes: ramBytes)
            let gb = FrameCacheBudgetGuidance.classify(configuredMB: b, physicalMemoryBytes: ramBytes)
            #expect(severity(ga) <= severity(gb), "seed=\(seed) iteration=\(iteration) ramGB=\(ramGB) a=\(a) b=\(b)")
        }
    }

    @Test func gridThumbnailBudgetScalesAndClampsWithPhysicalMemory() {
        let gb: UInt64 = 1 << 30
        let mb = 1 << 20
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 0) == 128 * mb)
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 4 * gb) == 128 * mb)
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 8 * gb) == 256 * mb)
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 16 * gb) == 512 * mb)
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 24 * gb) == 768 * mb)
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 32 * gb) == 1024 * mb)
        #expect(GridThumbnailBudget.automaticBytes(physicalMemoryBytes: 64 * gb) == 1024 * mb)
    }
}
