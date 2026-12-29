import Diagnostics
import Foundation
import Synchronization

/// The developed RAWs held in memory (V-02): at most `maxCount` of them and `maxBytes` together, least recently
/// used out first (the newest always stays). Only one decode runs at a time; asking for another photo, or
/// `cancelInflight()`, cancels it, and a result that arrives after that is dropped, never cached or shown.
/// Like `FramePipeline` it does not know what a frame is: `load` decodes and uploads one file and should call
/// `Task.checkCancellation()` between the steps.
public final class RawFrameCache<Frame: Sendable>: Sendable {
    public typealias Loader = @Sendable (FrameKey) async throws -> LoadedFrame<Frame>

    private struct Inflight {
        let key: FrameKey
        let id: UInt64
        let task: Task<Frame?, any Error>
    }

    private struct State {
        var cache: ByteBudgetCache<FrameKey, Frame>
        var inflight: Inflight?
        var nextID: UInt64 = 0
        var maxBytes: Int
        /// Develops whose task has not ended: a cancelled one keeps its working memory until it returns (P-04).
        var running = 0
        var lastCost = 0
        var reportSequence: UInt64 = 0
    }

    private let state: Mutex<State>
    private let budget: MemoryBudget?
    private let transientFactor: Double

    /// `budget`: the shared budget (P-04); the cache keeps no more than its share of it, besides `maxBytes`.
    /// `transientFactor`: the working memory of one develop (the decoder, the render target) as a multiple of the
    /// finished frame's cost; it counts against the shared budget while the develop runs.
    public init(maxCount: Int = 5, maxBytes: Int = .max, budget: MemoryBudget? = nil, transientFactor: Double = 0) {
        let cache = ByteBudgetCache<FrameKey, Frame>(
            budget: maxBytes,
            maxCount: max(1, maxCount),
            minimumEntries: 1
        )
        state = Mutex(State(cache: cache, maxBytes: maxBytes))
        self.budget = budget
        self.transientFactor = transientFactor
        budget?.register(.raw) { [weak self] in self?.shrinkToShare() }
    }

    private func shrinkToShare() {
        locked { syncBudget(&$0) }
    }

    public var maxCount: Int { state.withLock { $0.cache.maxCount ?? 1 } }
    public var maxBytes: Int { state.withLock { $0.maxBytes } }

    /// New limits (the settings changed). Frames over them go at once, least recently used first. The bytes limit
    /// is the higher one: a large count never keeps more than `maxBytes`.
    public func setLimits(maxCount: Int, maxBytes: Int) {
        locked { s in
            s.cache.maxCount = max(1, maxCount)
            s.maxBytes = maxBytes
            syncBudget(&s)
        }
    }

    public var count: Int { state.withLock { $0.cache.count } }
    public var totalCost: Int { state.withLock { $0.cache.totalCost } }
    public var isDeveloping: Bool { state.withLock { $0.inflight != nil } }
    public func contains(_ key: FrameKey) -> Bool { state.withLock { $0.cache.contains(key) } }

    /// The developed frame for `key`, marked as most recently used.
    public func cached(_ key: FrameKey) -> Frame? {
        state.withLock { s in
            s.cache.value(for: key)
        }
    }

    /// Develops `key` (or returns it from the cache). Nil when this request was cancelled before it finished.
    public func develop(_ key: FrameKey, load: @escaping Loader) async throws -> Frame? {
        if let hit = cached(key) { return hit }
        return try await startDevelop(key, load: load).value
    }

    /// Registers and starts (or coalesces onto) an in-flight develop synchronously before returning its task.
    func startDevelop(_ key: FrameKey, load: @escaping Loader) -> Task<Frame?, any Error> {
        if let hit = cached(key) { return Task { hit } }
        return locked { s -> Task<Frame?, any Error> in
            if let running = s.inflight {
                if running.key == key { return running.task }
                running.task.cancel()
            }
            s.nextID += 1
            let id = s.nextID
            s.running += 1
            let task = Task<Frame?, any Error>(priority: .userInitiated) { [self] in
                do {
                    let loaded = try await load(key)
                    let kept = locked { s -> Bool in
                        s.running -= 1
                        // Only the request still registered, and not cancelled, may fill the cache.
                        guard s.inflight?.id == id else { return false }
                        s.inflight = nil
                        s.lastCost = loaded.cost
                        syncBudget(&s)
                        s.cache.insert(loaded.frame, cost: loaded.cost, for: key)
                        return true
                    }
                    if !kept { Perf.end(Perf.begin(.rawWasted)) }
                    return kept ? loaded.frame : nil
                } catch {
                    locked { s in
                        s.running -= 1
                        if s.inflight?.id == id { s.inflight = nil }
                    }
                    if error is CancellationError { return nil }
                    throw error
                }
            }
            s.inflight = Inflight(key: key, id: id, task: task)
            return task
        }
    }

    /// Moving on: the decode in flight, if any, stops at its next check and its result is dropped.
    public func cancelInflight() {
        state.withLock { s in
            s.inflight?.task.cancel()
            s.inflight = nil
        }
    }

    /// A new folder, or memory pressure: everything goes.
    public func removeAll() {
        locked { s in
            s.inflight?.task.cancel()
            s.inflight = nil
            s.cache.removeAll()
        }
    }

    /// Memory pressure (P-04): only the entry for `key` stays, if there is one.
    public func trim(keeping key: FrameKey?) {
        locked { s in
            if let inflight = s.inflight, inflight.key != key {
                inflight.task.cancel()
                s.inflight = nil
            }
            if let key {
                s.cache.retain([key])
            } else {
                s.cache.removeAll()
            }
        }
    }

    private func syncBudget(_ s: inout State) {
        // What a develop in progress needs comes out of the share first (P-04); the newest entry stays regardless.
        s.cache.budget = min(s.maxBytes, (budget?.share(of: .raw) ?? .max) - transient(s))
    }

    /// Runs `body` under the lock, then tells the shared budget what the cache uses now. The report goes out after
    /// the lock is released: the budget may call `shrinkToShare` back.
    @discardableResult
    private func locked<R>(_ body: (inout State) -> R) -> R {
        let (result, used, sequence) = state.withLock { s -> (R, Int, UInt64) in
            let result = body(&s)
            let held = s.cache.totalCost
            s.reportSequence += 1
            return (result, held + transient(s), s.reportSequence)
        }
        budget?.setUsed(.raw, used, sequence: sequence)
        return result
    }

    private func transient(_ s: State) -> Int { Int(Double(s.running * s.lastCost) * transientFactor) }
}
