import Canvas
import Diagnostics
import Foundation
import Imaging

/// App-wide memory-budgeted decoded image cache shared across all open tabs and windows.
@MainActor
final class SharedImageCache {
    let memory: MemoryBudget
    let rawCache: RawFrameCache<LoupeFrame>
    let pipeline: FramePipeline<LoupeFrame>
    let screenRequest = ScreenFrameRequest()
    let thumbnails = FrameLoader.sharedThumbnails

    var onMemoryPressure: ((MemoryPressure) -> Void)?
    var onBudgetChanged: (() -> Void)?

    private var lastAppliedBudget: Int
    private var lastAppliedRawCount: Int
    private var budgetObserver: Any?
    private var pressureSource: DispatchSourceMemoryPressure?

    init() {
        let budget = CacheSettings.memoryBudgetBytes()
        let rawCount = CacheSettings.rawCacheCount()
        self.lastAppliedBudget = budget
        self.lastAppliedRawCount = rawCount
        let memory = MemoryBudget(total: budget)
        self.memory = memory
        self.rawCache = RawFrameCache<LoupeFrame>(
            maxCount: rawCount,
            maxBytes: budget,
            budget: memory,
            transientFactor: 3
        )
        let request = screenRequest
        let thumbnails = thumbnails
        // One load holds the final texture (1.0x) plus decode and staging working memory (about 1.5x).
        self.pipeline = FramePipeline(
            budget: budget,
            memory: memory,
            transientFactor: 2.5,
            prefetchHold: LoupeController.prefetchHold,
            reliefAfter: LoupeController.reliefAfter,
            reservingQuick: { key, reserve in
                try await FrameLoader.loadScreenSize(key, request: request, thumbnails: thumbnails, reserve: reserve)
            },
            reservingLoad: { key, reserve in
                try await FrameLoader.load(key, thumbnails: thumbnails, reserve: reserve)
            }
        )
        OverlayMemory.setOnChange { memory.setUsed(.overlays, $0) }
        startPressureSource()
        budgetObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyBudget() }
        }
    }

    func applyBudget() {
        let budget = CacheSettings.memoryBudgetBytes()
        let rawCount = CacheSettings.rawCacheCount()
        guard budget != lastAppliedBudget || rawCount != lastAppliedRawCount else { return }
        lastAppliedBudget = budget
        lastAppliedRawCount = rawCount
        memory.setTotal(budget)
        rawCache.setLimits(maxCount: rawCount, maxBytes: budget)
        let pipeline = pipeline
        Task { await pipeline.setBudget(budget) }
        onBudgetChanged?()
    }

    func clearAll() {
        rawCache.removeAll()
        let pipeline = pipeline
        Task { await pipeline.reset() }
    }

    private func startPressureSource() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            MainActor.assumeIsolated { self?.handlePressure(event) }
        }
        source.resume()
        pressureSource = source
    }

    private func handlePressure(_ event: DispatchSource.MemoryPressureEvent) {
        let level: MemoryPressure = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal
        let pipeline = pipeline
        Task { await pipeline.setPressure(level) }
        guard level != .normal else { return }
        onMemoryPressure?(level)
    }
}
