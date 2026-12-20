import Diagnostics
import Foundation
import Imaging
import Library
import Observation
import os
import Synchronization

/// Fixed-capacity async FIFO channel connecting bounded decode and Vision worker pools (`ADR-020`).
private nonisolated final class BoundedChannel<Element: Sendable>: Sendable {
    private struct Waiter<T>: Sendable {
        let id: UInt64
        let continuation: CheckedContinuation<T, Never>
    }

    private struct State: Sendable {
        var buffer: [Element] = []
        var bufferHead = 0
        var isClosed = false
        var nextWaiterID: UInt64 = 1
        var senders: [Waiter<Bool>] = []
        var receivers: [Waiter<Element?>] = []

        var bufferedCount: Int { buffer.count - bufferHead }

        mutating func popBuffer() -> Element {
            let item = buffer[bufferHead]
            bufferHead += 1
            if bufferHead == buffer.count {
                buffer.removeAll(keepingCapacity: true)
                bufferHead = 0
            }
            return item
        }
    }

    private let capacity: Int
    private let state = Mutex(State())

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    private enum SendAction { case resume(Bool), wait }
    private enum ReceiveAction { case resume(Element?, Waiter<Bool>?), wait }

    func send(_ item: Element) async -> Bool {
        if Task.isCancelled { return false }
        let waiterID = state.withLock { s -> UInt64? in
            if s.isClosed { return nil }
            if !s.receivers.isEmpty {
                let receiver = s.receivers.removeFirst()
                receiver.continuation.resume(returning: item)
                return 0
            }
            if s.bufferedCount < capacity {
                s.buffer.append(item)
                return 0
            }
            let id = s.nextWaiterID
            s.nextWaiterID &+= 1
            return id
        }
        guard let waiterID else { return false }
        if waiterID == 0 { return true }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let action = state.withLock { s -> SendAction in
                    if Task.isCancelled || s.isClosed {
                        return .resume(false)
                    }
                    if !s.receivers.isEmpty {
                        let receiver = s.receivers.removeFirst()
                        receiver.continuation.resume(returning: item)
                        return .resume(true)
                    }
                    if s.bufferedCount < capacity {
                        s.buffer.append(item)
                        return .resume(true)
                    }
                    s.senders.append(Waiter(id: waiterID, continuation: continuation))
                    return .wait
                }
                if case .resume(let ok) = action {
                    continuation.resume(returning: ok)
                }
            }
        } onCancel: {
            let waiter = state.withLock { s -> Waiter<Bool>? in
                guard let idx = s.senders.firstIndex(where: { $0.id == waiterID }) else { return nil }
                return s.senders.remove(at: idx)
            }
            waiter?.continuation.resume(returning: false)
        }
    }

    func receive() async -> Element? {
        if Task.isCancelled { return nil }
        let waiterID = state.withLock { s -> UInt64? in
            if s.bufferedCount > 0 {
                return 0
            }
            if s.isClosed {
                return nil
            }
            let id = s.nextWaiterID
            s.nextWaiterID &+= 1
            return id
        }
        guard let waiterID else { return nil }
        if waiterID == 0 {
            let immediate = state.withLock { s -> (Element?, Waiter<Bool>?) in
                if s.bufferedCount > 0 {
                    let item = s.popBuffer()
                    let sender = s.senders.isEmpty ? nil : s.senders.removeFirst()
                    return (item, sender)
                }
                return (nil, nil)
            }
            immediate.1?.continuation.resume(returning: true)
            if let item = immediate.0 { return item }
        }

        let fallbackID: UInt64?
        if waiterID == 0 {
            fallbackID = state.withLock { s -> UInt64? in
                if s.isClosed { return nil }
                let id = s.nextWaiterID
                s.nextWaiterID &+= 1
                return id
            }
        } else {
            fallbackID = waiterID
        }
        guard let activeID = fallbackID else { return nil }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let action = state.withLock { s -> ReceiveAction in
                    if Task.isCancelled {
                        return .resume(nil, nil)
                    }
                    if s.bufferedCount > 0 {
                        let item = s.popBuffer()
                        let sender = s.senders.isEmpty ? nil : s.senders.removeFirst()
                        return .resume(item, sender)
                    }
                    if s.isClosed {
                        return .resume(nil, nil)
                    }
                    s.receivers.append(Waiter(id: activeID, continuation: continuation))
                    return .wait
                }
                if case .resume(let item, let sender) = action {
                    sender?.continuation.resume(returning: true)
                    continuation.resume(returning: item)
                }
            }
        } onCancel: {
            let waiter = state.withLock { s -> Waiter<Element?>? in
                guard let idx = s.receivers.firstIndex(where: { $0.id == activeID }) else { return nil }
                return s.receivers.remove(at: idx)
            }
            waiter?.continuation.resume(returning: nil)
        }
    }

    func close() {
        let pending = state.withLock { s -> ([Waiter<Bool>], [Waiter<Element?>]) in
            s.isClosed = true
            let senders = s.senders
            let receivers = s.receivers
            s.senders.removeAll()
            s.receivers.removeAll()
            return (senders, receivers)
        }
        for sender in pending.0 {
            sender.continuation.resume(returning: false)
        }
        for receiver in pending.1 {
            receiver.continuation.resume(returning: nil)
        }
    }
}

/// Manages on-device visual similarity indexing, live threshold re-clustering, and resolved-group filtering (`ADR-020`).
@MainActor @Observable
final class SimilarityController {
    typealias ThumbnailDecoder = @Sendable (FrameKey, DiskThumbnailCache) -> VisionFeatureExtractor.DecodedThumbnail?

    private nonisolated struct ExtractionJob: Sendable {
        let index: Int
        let frameKey: FrameKey
        let featureKey: FeaturePrintKey
    }

    private nonisolated struct DecodedWorkItem: Sendable {
        let job: ExtractionJob
        let thumbnail: VisionFeatureExtractor.DecodedThumbnail
    }

    private nonisolated final class IndexingScratch: Sendable {
        private struct State: Sendable {
            var nextMiss = 0
            var completed: Int
            var vectors: [FeatureVector?]
            var pendingStore: [(key: FeaturePrintKey, vector: FeatureVector)] = []
            var lastProgressPost: ContinuousClock.Instant = .now - .milliseconds(200)
        }

        private let total: Int
        private let cacheHits: Int
        private let skippedVideoCount: Int
        private let state: Mutex<State>

        init(total: Int, cacheHits: Int, skippedVideoCount: Int, initialCompleted: Int, vectors: [FeatureVector?]) {
            self.total = total
            self.cacheHits = cacheHits
            self.skippedVideoCount = skippedVideoCount
            self.state = Mutex(State(completed: initialCompleted, vectors: vectors))
        }

        func claimNextMiss(totalMisses: Int) -> Int? {
            state.withLock { s in
                guard s.nextMiss < totalMisses else { return nil }
                let idx = s.nextMiss
                s.nextMiss += 1
                return idx
            }
        }

        func recordResult(
            index: Int,
            key: FeaturePrintKey?,
            vector: FeatureVector?,
            flushBatchSize: Int = 128
        ) -> (batch: [(key: FeaturePrintKey, vector: FeatureVector)], progress: IndexingProgress?) {
            state.withLock { s in
                if let vector {
                    s.vectors[index] = vector
                    if let key {
                        s.pendingStore.append((key: key, vector: vector))
                    }
                }
                s.completed = min(s.completed + 1, total)

                var batch: [(key: FeaturePrintKey, vector: FeatureVector)] = []
                if s.pendingStore.count >= flushBatchSize {
                    batch = s.pendingStore
                    s.pendingStore.removeAll(keepingCapacity: true)
                }

                let now = ContinuousClock.now
                let progress: IndexingProgress?
                if s.completed == total || s.lastProgressPost.duration(to: now) >= .milliseconds(100) {
                    s.lastProgressPost = now
                    progress = IndexingProgress(
                        completed: s.completed,
                        total: total,
                        cacheHits: cacheHits,
                        skippedVideoCount: skippedVideoCount,
                        phase: .extracting
                    )
                } else {
                    progress = nil
                }
                return (batch, progress)
            }
        }

        func drainPendingStore() -> [(key: FeaturePrintKey, vector: FeatureVector)] {
            state.withLock { s in
                let batch = s.pendingStore
                s.pendingStore.removeAll()
                return batch
            }
        }

        func takeVectors() -> [FeatureVector?] {
            state.withLock { s in
                let copy = s.vectors
                s.vectors.removeAll()
                return copy
            }
        }
    }

    private(set) var state: SimilaritySessionState = .inactive
    private(set) var preferredThreshold: SimilarityThreshold = .default
    private(set) var preferredMatchMode: SimilarityMatchMode = .anywhere
    private(set) var preferredHideResolved = false

    @ObservationIgnored private let folder: FolderModel
    @ObservationIgnored private let cache: FeaturePrintCache
    @ObservationIgnored private let thumbnails: DiskThumbnailCache
    @ObservationIgnored private let extractor: any FeatureExtracting
    @ObservationIgnored private let decoder: ThumbnailDecoder
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var filterRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var filterSync = SimilarityFilterSync()
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var pinnedGroupID: Int?
    @ObservationIgnored private var isObservingFolder = false
    @ObservationIgnored var onProjectionChange: (() -> Void)?

    private static let filterRebuildDebounce: Duration = .milliseconds(120)

    var isActive: Bool { state.isActive }
    var isIndexing: Bool {
        if case .indexing = state { return true }
        return false
    }
    var isShowingResults: Bool { state.snapshot != nil }

    var visibleGroupCount: Int {
        guard let snapshot = state.snapshot else { return 0 }
        return snapshot.visibleGroups(
            currentDecisions: currentDecisions(for: snapshot),
            keepingGroupID: pinnedGroupID
        ).count
    }

    var visiblePhotoCount: Int {
        guard let snapshot = state.snapshot else { return 0 }
        return snapshot.visibleGroups(
            currentDecisions: currentDecisions(for: snapshot),
            keepingGroupID: pinnedGroupID
        ).reduce(0) { $0 + $1.memberURLs.count }
    }

    init(
        folder: FolderModel,
        cache: FeaturePrintCache,
        thumbnails: DiskThumbnailCache,
        extractor: any FeatureExtracting = VisionFeatureExtractor(),
        decoder: @escaping ThumbnailDecoder = VisionFeatureExtractor.decodeThumbnail
    ) {
        self.folder = folder
        self.cache = cache
        self.thumbnails = thumbnails
        self.extractor = extractor
        self.decoder = decoder
    }

    /// Freezes the current filtered view into a snapshot and runs cached or Vision similarity analysis.
    func start() {
        filterRebuildTask?.cancel()
        filterRebuildTask = nil
        indexTask?.cancel()
        indexTask = nil
        generation &+= 1
        let myGeneration = generation
        pinnedGroupID = nil

        filterSync.beginSession(filter: folder.filter)

        let hadGroups = folder.isSimilarityActive
        folder.setSimilarityGroups(nil)

        let sourcePhotos = folder.filteredVisible
        let prepared = SimilarityClustering.prepareInputs(from: sourcePhotos)

        var jobs: [ExtractionJob] = []
        jobs.reserveCapacity(prepared.items.count)
        let visionRevision = extractor.visionRevision
        var stillIndex = 0
        for photo in sourcePhotos where !photo.isVideo {
            let frameKey = FrameLoader.key(for: photo)
            let featureKey = FeaturePrintKey(
                url: frameKey.url,
                fileSize: frameKey.fileSize,
                modified: frameKey.modified,
                visionRevision: visionRevision
            )
            jobs.append(ExtractionJob(index: stillIndex, frameKey: frameKey, featureKey: featureKey))
            stillIndex += 1
        }

        state.apply(.startIndexing(total: prepared.items.count, skippedVideoCount: prepared.skippedVideoCount))
        observeFolderIfNeeded()

        let threshold = preferredThreshold
        let matchMode = preferredMatchMode
        let hideResolved = preferredHideResolved

        if prepared.items.count < 2 {
            let snapshot = SimilaritySnapshot(
                items: prepared.items,
                edges: [],
                initialDecisions: prepared.initialDecisions,
                skippedVideoCount: prepared.skippedVideoCount,
                threshold: threshold,
                matchMode: matchMode,
                hideResolved: hideResolved
            )
            state.apply(.finishIndexing(snapshot))
            syncFolderGroups()
            return
        }

        if hadGroups {
            onProjectionChange?()
        }

        let cache = self.cache
        let thumbnails = self.thumbnails
        let extractor = self.extractor
        let decoder = self.decoder

        indexTask = Task.detached(priority: .utility) { [weak self] in
            let lookup = cache.lookup(keys: jobs.map(\.featureKey))
            if Task.isCancelled { return }

            var initialVectors = [FeatureVector?](repeating: nil, count: jobs.count)
            var misses: [ExtractionJob] = []
            misses.reserveCapacity(lookup.misses.count)
            var hitCount = 0
            for job in jobs {
                if let cached = lookup.hits[job.featureKey] {
                    initialVectors[job.index] = cached
                    hitCount += 1
                } else {
                    misses.append(job)
                }
            }

            let initialProgress = IndexingProgress(
                completed: hitCount,
                total: jobs.count,
                cacheHits: hitCount,
                skippedVideoCount: prepared.skippedVideoCount,
                phase: .extracting
            )
            await MainActor.run { [weak self] in
                guard let self, self.generation == myGeneration else { return }
                self.state.apply(.updateProgress(initialProgress))
            }

            let scratch = IndexingScratch(
                total: jobs.count,
                cacheHits: hitCount,
                skippedVideoCount: prepared.skippedVideoCount,
                initialCompleted: hitCount,
                vectors: initialVectors
            )

            if !misses.isEmpty {
                let pCores = Self.performanceCoreCount()
                let decodeConcurrency = max(1, min(4, pCores))
                let visionConcurrency = max(1, min(3, pCores))
                let channel = BoundedChannel<DecodedWorkItem>(capacity: 8)
                let missesCopy = misses

                await withTaskGroup(of: Void.self) { outer in
                    outer.addTask {
                        await withTaskGroup(of: Void.self) { decodeGroup in
                            for _ in 0..<decodeConcurrency {
                                decodeGroup.addTask {
                                    while !Task.isCancelled {
                                        guard let missIdx = scratch.claimNextMiss(totalMisses: missesCopy.count) else {
                                            break
                                        }
                                        let job = missesCopy[missIdx]
                                        if let thumbnail = decoder(job.frameKey, thumbnails) {
                                            let sent = await channel.send(DecodedWorkItem(job: job, thumbnail: thumbnail))
                                            if !sent { break }
                                        } else {
                                            let outcome = scratch.recordResult(index: job.index, key: nil, vector: nil)
                                            if let progress = outcome.progress {
                                                await MainActor.run { [weak self] in
                                                    guard let self, self.generation == myGeneration else { return }
                                                    self.state.apply(.updateProgress(progress))
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        channel.close()
                    }

                    outer.addTask {
                        await withTaskGroup(of: Void.self) { visionGroup in
                            for _ in 0..<visionConcurrency {
                                visionGroup.addTask {
                                    while let work = await channel.receive() {
                                        if Task.isCancelled { break }
                                        let vector = try? extractor.extract(
                                            from: work.thumbnail.image,
                                            orientation: work.thumbnail.orientation
                                        )
                                        let outcome = scratch.recordResult(
                                            index: work.job.index,
                                            key: vector == nil ? nil : work.job.featureKey,
                                            vector: vector
                                        )
                                        if !outcome.batch.isEmpty {
                                            cache.store(outcome.batch)
                                        }
                                        if let progress = outcome.progress {
                                            await MainActor.run { [weak self] in
                                                guard let self, self.generation == myGeneration else { return }
                                                self.state.apply(.updateProgress(progress))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                let remaining = scratch.drainPendingStore()
                if !remaining.isEmpty {
                    cache.store(remaining)
                }
            }

            if Task.isCancelled { return }

            let matchingProgress = IndexingProgress(
                completed: jobs.count,
                total: jobs.count,
                cacheHits: hitCount,
                skippedVideoCount: prepared.skippedVideoCount,
                phase: .matching
            )
            await MainActor.run { [weak self] in
                guard let self, self.generation == myGeneration else { return }
                self.state.apply(.updateProgress(matchingProgress))
            }

            let rawVectors = scratch.takeVectors()
            var validItems: [SimilarityItem] = []
            var denseVectors: [FeatureVector] = []
            validItems.reserveCapacity(prepared.items.count)
            denseVectors.reserveCapacity(prepared.items.count)
            for idx in 0..<prepared.items.count {
                guard let vector = rawVectors[idx] else { continue }
                validItems.append(prepared.items[idx])
                denseVectors.append(vector)
            }

            let edges = SimilarityMatrix.candidateEdges(
                draining: &denseVectors,
                minSimilarity: SimilarityMatrix.defaultMinSimilarity
            )
            if Task.isCancelled { return }

            let snapshot = SimilaritySnapshot(
                items: validItems,
                edges: edges,
                initialDecisions: prepared.initialDecisions,
                skippedVideoCount: prepared.skippedVideoCount,
                threshold: threshold,
                matchMode: matchMode,
                hideResolved: hideResolved
            )

            await MainActor.run { [weak self] in
                guard let self, self.generation == myGeneration, !Task.isCancelled else { return }
                self.indexTask = nil
                self.state.apply(.finishIndexing(snapshot))
                self.syncFolderGroups()
                self.observeFolderIfNeeded()
                OxysLog.similarity.info(
                    "similarity ready items=\(validItems.count, privacy: .public) edges=\(edges.count, privacy: .public) groups=\(snapshot.groups.count, privacy: .public) cacheHits=\(hitCount, privacy: .public)"
                )
            }
        }
    }

    func setThreshold(_ threshold: SimilarityThreshold) {
        preferredThreshold = threshold
        guard state.snapshot != nil else { return }
        pinnedGroupID = nil
        state.apply(.setThreshold(threshold))
        syncFolderGroups()
        updatePinnedGroupFromCurrent()
    }

    func setMatchMode(_ mode: SimilarityMatchMode) {
        preferredMatchMode = mode
        guard state.snapshot != nil else { return }
        pinnedGroupID = nil
        state.apply(.setMatchMode(mode))
        syncFolderGroups()
        updatePinnedGroupFromCurrent()
    }

    func setHideResolved(_ hide: Bool) {
        preferredHideResolved = hide
        guard state.snapshot != nil else { return }
        pinnedGroupID = nil
        state.apply(.setHideResolved(hide))
        syncFolderGroups()
        updatePinnedGroupFromCurrent()
    }

    @discardableResult
    func handleFilterChange() -> Bool {
        guard state.isActive else { return false }
        switch filterSync.filterChanged(to: folder.filter) {
        case .none:
            return filterSync.isPendingRebuild
        case .cancelPendingRebuild:
            filterRebuildTask?.cancel()
            filterRebuildTask = nil
            return false
        case .scheduleRebuild:
            scheduleFilterRebuild()
            return true
        }
    }

    private func scheduleFilterRebuild() {
        filterRebuildTask?.cancel()
        filterRebuildTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.filterRebuildDebounce)
            guard !Task.isCancelled, let self, self.state.isActive else { return }
            guard self.filterSync.debounceFired(currentFilter: self.folder.filter) else {
                self.filterRebuildTask = nil
                return
            }
            self.filterRebuildTask = nil
            self.start()
        }
    }

    func cancel() {
        guard isIndexing else { return }
        filterRebuildTask?.cancel()
        filterRebuildTask = nil
        filterSync.endSession()
        generation &+= 1
        indexTask?.cancel()
        indexTask = nil
        pinnedGroupID = nil
        state.apply(.cancel)
        let hadGroups = folder.isSimilarityActive
        folder.setSimilarityGroups(nil)
        if hadGroups {
            onProjectionChange?()
        }
    }

    func exit() {
        guard state.isActive || folder.isSimilarityActive else { return }
        filterRebuildTask?.cancel()
        filterRebuildTask = nil
        filterSync.endSession()
        generation &+= 1
        indexTask?.cancel()
        indexTask = nil
        pinnedGroupID = nil
        state.apply(.exit)
        let hadGroups = folder.isSimilarityActive
        folder.setSimilarityGroups(nil)
        if hadGroups {
            onProjectionChange?()
        }
    }

    func shedBuffers() {
        guard state.isActive || indexTask != nil else { return }
        filterRebuildTask?.cancel()
        filterRebuildTask = nil
        filterSync.endSession()
        generation &+= 1
        indexTask?.cancel()
        indexTask = nil
        pinnedGroupID = nil
        state.apply(.shedBuffers)
        let hadGroups = folder.isSimilarityActive
        folder.setSimilarityGroups(nil)
        if hadGroups {
            onProjectionChange?()
        }
    }

    // MARK: - Group Projection & Observation

    private func currentDecisions(for snapshot: SimilaritySnapshot) -> [URL: Decision] {
        var decisions: [URL: Decision] = [:]
        decisions.reserveCapacity(snapshot.items.count)
        for item in snapshot.items {
            if let decision = folder.decision(for: item.url) {
                decisions[item.url] = decision
            }
        }
        return decisions
    }

    private func syncFolderGroups() {
        guard let snapshot = state.snapshot else {
            if folder.isSimilarityActive {
                folder.setSimilarityGroups(nil)
                onProjectionChange?()
            }
            return
        }
        let next = snapshot.visibleGroups(
            currentDecisions: currentDecisions(for: snapshot),
            keepingGroupID: pinnedGroupID
        )
        if folder.similarityGroups != next {
            folder.setSimilarityGroups(next)
            onProjectionChange?()
        }
    }

    private func updatePinnedGroupFromCurrent() {
        guard let snapshot = state.snapshot, snapshot.hideResolved else {
            pinnedGroupID = nil
            return
        }
        guard let currentURL = folder.currentURL else {
            pinnedGroupID = nil
            return
        }
        pinnedGroupID = snapshot.group(containing: currentURL)?.id
    }

    private func observeFolderIfNeeded() {
        guard !isObservingFolder else { return }
        isObservingFolder = true
        observeFolder()
    }

    private func observeFolder() {
        guard state.isActive else {
            isObservingFolder = false
            return
        }
        withObservationTracking {
            _ = folder.currentURL
            _ = folder.photos
            _ = folder.filter
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.state.isActive else {
                    self.isObservingFolder = false
                    return
                }
                _ = self.handleFilterChange()
                if let snapshot = self.state.snapshot, snapshot.hideResolved, !self.filterSync.isPendingRebuild {
                    self.updatePinnedGroupFromCurrent()
                    self.syncFolderGroups()
                }
                self.observeFolder()
            }
        }
    }

    private nonisolated static func performanceCoreCount() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &value, &size, nil, 0) == 0, value > 0 {
            return Int(value)
        }
        return max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    }
}
