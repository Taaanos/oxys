import Diagnostics
import Foundation
import Observation
import Sidecar

/// Shares one live `FolderSource` per canonical directory URL so multiple tabs and merged views stay in sync.
@MainActor
public final class FolderSourceRegistry {
    private final class WeakBox {
        weak var source: FolderSource?

        init(_ source: FolderSource) {
            self.source = source
        }
    }

    private var entries: [URL: WeakBox] = [:]
    /// Default stabilization delay for newly created `FolderSource` instances.
    public var incomingSettleInterval: Duration
    /// Notified whenever any live `FolderSource` updates photo metadata/decisions (e.g. for Light Table live sync).
    public var onPhotosUpdated: (@MainActor ([Photo]) -> Void)?

    public convenience init() {
        self.init(incomingSettleInterval: .milliseconds(250))
    }

    public init(incomingSettleInterval: Duration) {
        self.incomingSettleInterval = incomingSettleInterval
    }

    nonisolated public static func canonicalURL(for url: URL) -> URL {
        CanonicalURL.resolve(url)
    }

    /// Returns the existing live source for `url`, or creates a new one if none is currently alive.
    public func source(
        for url: URL,
        pairsRawAndJpeg: Bool = true,
        sidecarNaming: SidecarNaming = .stem,
        writer: SidecarWriteQueue? = nil,
        incomingSettleInterval: Duration? = nil
    ) -> FolderSource {
        let canonical = Self.canonicalURL(for: url)
        if let existing = entries[canonical]?.source {
            return existing
        }
        let created = FolderSource(
            url: url,
            canonicalURL: canonical,
            pairsRawAndJpeg: pairsRawAndJpeg,
            sidecarNaming: sidecarNaming,
            writer: writer,
            incomingSettleInterval: incomingSettleInterval ?? self.incomingSettleInterval
        )
        created.onPhotosUpdated = { [weak self] photos in
            self?.onPhotosUpdated?(photos)
        }
        entries[canonical] = WeakBox(created)
        return created
    }

    /// Returns the existing live source for `url` if one is currently alive.
    public func existingSource(for url: URL) -> FolderSource? {
        entries[Self.canonicalURL(for: url)]?.source
    }

    /// All currently alive folder sources in the registry.
    public var activeSources: [FolderSource] {
        entries = entries.filter { $0.value.source != nil }
        return entries.values.compactMap(\.source)
    }
}

/// One live directory on disk: owns its scanned photos, FSEvents watcher, and single `SidecarWriteQueue`.
@MainActor @Observable
public final class FolderSource {
    public enum State: Equatable, Sendable {
        case idle
        case opening
        case photos
        case empty(hasSubfolderPhotos: Bool)
        case failed(String)
    }

    public enum Change: Sendable {
        case listChanged(removed: Set<URL>, replaced: [URL: URL] = [:])
        case photosUpdated([Photo])
        case statusChanged
    }

    public let url: URL
    public let canonicalURL: URL

    public private(set) var state: State = .idle
    public private(set) var photos: [Photo] = []
    public private(set) var isReadingCaptureTimes = false
    public private(set) var isReadingSidecars = false
    public private(set) var isReadOnly = false
    public private(set) var unsavedCount = 0
    public private(set) var lastWriteFailure: String?

    /// The configured naming style (PRD "Sidecar naming"). Reads fall back to the other style.
    public var sidecarNaming: SidecarNaming

    /// Whether a RAW and its camera JPEG or HEIC are one frame (V-10). Takes effect when the folder is read again.
    public var pairsRawAndJpeg: Bool

    /// True when quitting would lose decisions. Exact right after `flushSidecarWrites()`.
    public var hasUnsavedDecisions: Bool {
        writer.unsavedCount > 0 || photos.contains { $0.sidecar.unsaved && $0.sidecar.problem != nil }
    }

    private struct ObserverEntry {
        let id: UUID
        weak var owner: AnyObject?
        let hasOwner: Bool
        let handler: @MainActor (Change) -> Void

        var isAlive: Bool { !hasOwner || owner != nil }
    }

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var catalogMutationEpoch = 0
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var incomingTracker: IncomingFileTracker
    @ObservationIgnored private var incomingWakeTask: Task<Void, Never>?
    @ObservationIgnored private var incomingTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var deferredChangeNames: [String] = []
    @ObservationIgnored private var deferredRescan = false
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private let clockOrigin: ContinuousClock.Instant
    @ObservationIgnored private var writerStorage: SidecarWriteQueue?
    @ObservationIgnored private var positionCache: [URL: Int] = [:]
    @ObservationIgnored private var companionIndexCache: [String: Int] = [:]
    @ObservationIgnored private var observers: [ObserverEntry] = []
    @ObservationIgnored var onPhotosUpdated: (@MainActor ([Photo]) -> Void)?

    private var writer: SidecarWriteQueue {
        if let writerStorage { return writerStorage }
        let queue = SidecarWriteQueue(onOutcome: { [weak self] outcome in
            Task { @MainActor in self?.handle(outcome) }
        })
        writerStorage = queue
        return queue
    }

    public init(
        url: URL,
        canonicalURL: URL? = nil,
        pairsRawAndJpeg: Bool = true,
        sidecarNaming: SidecarNaming = .stem,
        writer: SidecarWriteQueue? = nil,
        incomingSettleInterval: Duration = .milliseconds(250)
    ) {
        self.url = url
        self.canonicalURL = canonicalURL ?? FolderSourceRegistry.canonicalURL(for: url)
        self.pairsRawAndJpeg = pairsRawAndJpeg
        self.sidecarNaming = sidecarNaming
        self.writerStorage = writer
        self.incomingTracker = IncomingFileTracker(settleIntervalMs: Self.milliseconds(from: incomingSettleInterval))
        self.clockOrigin = clock.now
        if self.writerStorage == nil {
            self.writerStorage = SidecarWriteQueue(onOutcome: { [weak self] outcome in
                Task { @MainActor in self?.handle(outcome) }
            })
        }
    }

    public func addObserver(_ handler: @escaping @MainActor (Change) -> Void) -> UUID {
        pruneDeadObservers()
        let id = UUID()
        observers.append(ObserverEntry(id: id, owner: nil, hasOwner: false, handler: handler))
        return id
    }

    public func addObserver(owner: AnyObject, _ handler: @escaping @MainActor (Change) -> Void) -> UUID {
        pruneDeadObservers()
        let id = UUID()
        observers.append(ObserverEntry(id: id, owner: owner, hasOwner: true, handler: handler))
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id || !$0.isAlive }
    }

    internal var liveObserverCount: Int {
        pruneDeadObservers()
        return observers.count
    }

    internal var activeIncomingTaskCount: Int {
        incomingTasks.count + (incomingWakeTask == nil ? 0 : 1)
    }

    private func pruneDeadObservers() {
        observers.removeAll { !$0.isAlive }
    }

    private func notify(_ change: Change) {
        if case .photosUpdated(let updated) = change, !updated.isEmpty {
            onPhotosUpdated?(updated)
        }
        pruneDeadObservers()
        let snapshot = observers
        for entry in snapshot where entry.isAlive {
            entry.handler(change)
        }
    }

    private func cancelIncomingTasks() {
        incomingWakeTask?.cancel()
        incomingWakeTask = nil
        for task in incomingTasks.values {
            task.cancel()
        }
        incomingTasks.removeAll()
    }

    private func trackIncomingTask(
        priority: TaskPriority? = nil,
        _ operation: @escaping @MainActor () async -> Void
    ) {
        let taskID = UUID()
        let task = Task(priority: priority) { [weak self] in
            defer { self?.incomingTasks.removeValue(forKey: taskID) }
            await operation()
        }
        incomingTasks[taskID] = task
    }

    /// Starts scanning if the source has not been loaded yet (or previously failed).
    public func openIfNeeded() {
        switch state {
        case .idle, .failed:
            reload()
        case .opening, .photos, .empty:
            break
        }
    }

    /// Re-reads the folder from disk. A newer `reload` cancels an older one still reading.
    public func reload() {
        loading?.cancel()
        cancelIncomingTasks()
        incomingTracker.reset()
        deferredChangeNames.removeAll()
        deferredRescan = false
        generation += 1
        catalogMutationEpoch = 0
        let mine = generation
        photos = []
        invalidateLookupCaches()
        isReadOnly = false
        unsavedCount = 0
        lastWriteFailure = nil
        watcher?.stop()
        watcher = FolderWatcher(folder: url) { [weak self] batch in
            Task { @MainActor in self?.handleWatcherBatch(batch, generation: mine) }
        }
        state = .opening
        isReadingCaptureTimes = false
        isReadingSidecars = false
        notify(.listChanged(removed: []))
        notify(.statusChanged)

        let pairing = pairsRawAndJpeg
        let folderURL = url
        loading = Task { [weak self] in
            let (scanned, readOnly) = await Task.detached {
                (Result { try FolderScanner.scan(folderURL, pairing: pairing) }, Self.isReadOnly(folderURL))
            }.value
            guard let self, mine == generation else { return }
            isReadOnly = readOnly
            switch scanned {
            case .failure(let error):
                state = .failed(error.localizedDescription)
                deferredChangeNames.removeAll()
                deferredRescan = false
                notify(.statusChanged)
            case .success(let result) where result.photos.isEmpty:
                state = .empty(hasSubfolderPhotos: result.subfolderHasPhotos)
                notify(.statusChanged)
                replayDeferredChanges(generation: mine)
            case .success(let result):
                photos = result.photos
                invalidateLookupCaches()
                state = .photos
                isReadingCaptureTimes = true
                isReadingSidecars = true
                notify(.listChanged(removed: []))
                notify(.statusChanged)
                replayDeferredChanges(generation: mine)

                // Both passes start now and run off the main thread; neither holds up the first image.
                let sidecars = Task { await self.readSidecars(generation: mine) }
                await readCaptureTimes(generation: mine)
                await sidecars.value
                if mine == generation {
                    notify(.statusChanged)
                }
            }
        }
    }

    /// Blocks until every decision made so far is on disk.
    public func flushSidecarWrites() {
        writer.flush()
    }

    /// Retries failed writes and waits for them.
    public func retryAndFlush() {
        writer.retryFailed()
        writer.flush()
    }

    /// Tries failed writes again (a card remounted, space freed) and looks at the folder's access once more.
    public func retryUnsaved() {
        writer.retryFailed()
        let folderURL = url
        Task { [weak self] in
            let readOnly = await Task.detached { Self.isReadOnly(folderURL) }.value
            guard let self else { return }
            self.isReadOnly = readOnly
            self.notify(.statusChanged)
        }
    }

    /// Stops the live FSEvents watcher; used by tests that drive `handleChanges` directly.
    public func stopWatcher() {
        watcher?.stop()
        watcher = nil
        cancelIncomingTasks()
        incomingTracker.reset()
        deferredChangeNames.removeAll()
        deferredRescan = false
    }

    nonisolated static func isReadOnly(_ folder: URL) -> Bool {
        let values = try? folder.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly == true || !FileManager.default.isWritableFile(atPath: folder.path)
    }

    /// Writes the sidecars of every unsaved decision into `destination` (same names), so nothing is lost when
    /// the photo folder cannot take them (M-11/Q1). Returns how many were written; the rest stay unsaved.
    @discardableResult
    public func saveUnsaved(to destination: URL) async -> Int {
        let jobs = photos.filter(\.sidecar.unsaved).map { (url: $0.url, name: $0.name, edit: sidecarEdit(for: $0)) }
        guard !jobs.isEmpty else { return 0 }
        let naming = sidecarNaming
        let outcomes = await Task.detached {
            jobs.map { job -> (URL, Bool) in
                let target = SidecarTarget(primary: destination.appendingPathComponent(naming.fileName(for: job.name)))
                if case .written = SidecarWriter.write(job.edit, to: target) { return (job.url, true) }
                return (job.url, false)
            }
        }.value
        var saved = 0
        var updated: [Photo] = []
        for (url, ok) in outcomes where ok {
            guard let i = position(of: url) else { continue }
            if let primary = primaryURL(for: photos[i]) { writer.forgetFailure(for: primary) }
            if let file = photos[i].sidecar.file { writer.forgetFailure(for: file) }
            setUnsaved(false, at: i)
            updated.append(photos[i])
            saved += 1
        }
        if !updated.isEmpty { notify(.photosUpdated(updated)) }
        if saved > 0 { notify(.statusChanged) }
        return saved
    }

    /// Returns the live `Photo` matching `url` (or symlink-equivalent canonical path) if present in this source.
    public func photo(for url: URL) -> Photo? {
        if let index = position(of: url) { return photos[index] }
        let targetPath = FolderSourceRegistry.canonicalURL(for: url).path
        return photos.first { FolderSourceRegistry.canonicalURL(for: $0.url).path == targetPath }
    }

    /// Applies a decision update to `photoURL` and queues its sidecar write.
    @discardableResult
    public func applyDecision(
        _ decision: Decision,
        labelPreservation: SidecarInfo.LabelPreservation,
        to photoURL: URL,
        restoring: Bool = false
    ) -> Photo? {
        guard let index = position(of: photoURL) else { return nil }
        photos[index].decision = decision
        photos[index].sidecar.labelPreservation = labelPreservation
        persist(at: index, restoring: restoring)
        let updated = photos[index]
        notify(.photosUpdated([updated]))
        notify(.statusChanged)
        return updated
    }

    /// Records what the preview reader found for `photoURL`.
    func setPreview(_ info: PreviewInfo, for photoURL: URL) {
        guard let index = position(of: photoURL) else { return }
        photos[index].preview = info
        notify(.photosUpdated([photos[index]]))
    }

    public func sidecarTarget(for photo: Photo) -> URL? {
        photo.sidecar.file ?? primaryURL(for: photo)
    }

    public func sidecarIndex() -> SidecarIndex {
        SidecarIndex(folder: url)
    }

    /// True when another program wrote this photo's sidecar after `date`: its content then beats a decision we kept.
    public func sidecarChanged(since date: Date, _ photo: Photo) -> Bool {
        [SidecarNaming.stem, .fullName].contains { naming in
            let sidecarURL = url.appendingPathComponent(naming.fileName(for: photo.name))
            let modified = (try? sidecarURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return modified.map { $0 > date } ?? false
        }
    }

    /// Reacts to FSEvents batches, including dropped-event rescan flags (B-08).
    internal func handleWatcherBatch(_ batch: FolderWatcher.Batch, generation mine: Int? = nil) {
        let targetGeneration = mine ?? generation
        guard targetGeneration == generation else { return }
        if state == .opening {
            deferredChangeNames.append(contentsOf: batch.changedNames)
            if batch.requiresRescan { deferredRescan = true }
            return
        }
        if !batch.changedNames.isEmpty {
            handleChanges(batch.changedNames, generation: targetGeneration)
        }
        if batch.requiresRescan {
            reconcileDirectory(generation: targetGeneration)
        }
    }

    private func replayDeferredChanges(generation mine: Int) {
        let names = deferredChangeNames
        let rescan = deferredRescan
        deferredChangeNames.removeAll()
        deferredRescan = false
        if !names.isEmpty {
            handleChanges(names, generation: mine)
        }
        if rescan {
            reconcileDirectory(generation: mine)
        }
    }

    /// Reacts to files that changed in this folder: a sidecar rewritten by another program is read again,
    /// a photo that disappeared leaves the list, and incoming or modified photos stabilize before ingestion (B-08).
    public func handleChanges(_ names: [String], generation mine: Int? = nil) {
        guard mine == nil || mine == generation else { return }
        switch state {
        case .idle, .failed:
            return
        case .opening:
            deferredChangeNames.append(contentsOf: names)
            return
        case .empty, .photos:
            break
        }
        // A folder that is gone (card pulled, share dropped, folder deleted) reports every file as removed. That is
        // not the photographer deleting photos: the list and its decisions stay as they are, so a retry or
        // "Save Decisions To…" can still use them (M-11).
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var bySidecarName: [String: [URL]]?
        let baseURL = resolvedPhotoDirectory()
        var reread = Set<URL>()
        var gone = Set<URL>()
        var companionCleared: [Photo] = []
        var promotedCompanions: [(oldURL: URL, promoted: Photo)] = []
        var incomingCandidates: [String] = []
        var cancelTracked: [String] = []

        for name in names where !name.hasPrefix(".") {
            let fileURL = url.appendingPathComponent(name)
            let ext = fileURL.pathExtension.lowercased()
            if ext == "xmp" {
                guard !writer.isOwnWrite(fileURL) else { continue }
                if bySidecarName == nil {
                    var map: [String: [URL]] = [:]
                    map.reserveCapacity(photos.count * SidecarNaming.allCases.count)
                    for photo in photos {
                        for style in SidecarNaming.allCases {
                            map[style.fileName(for: photo.name).lowercased(), default: []].append(photo.url)
                        }
                    }
                    bySidecarName = map
                }
                guard let affected = bySidecarName?[name.lowercased()] else { continue }
                reread.formUnion(affected)
            } else if let format = PhotoFormat(pathExtension: ext) {
                let exists = FileManager.default.fileExists(atPath: fileURL.path)
                let resolvedURL = baseURL.appendingPathComponent(name)
                if let index = companionPosition(forName: name) {
                    // The JPEG of a pair: if it went away the frame is the RAW alone.
                    if !exists {
                        photos[index].companion = nil
                        companionIndexCache.removeValue(forKey: name)
                        companionCleared.append(photos[index])
                        cancelTracked.append(name)
                    } else if let companion = photos[index].companion,
                              Self.fileChangedOnDisk(fileURL, expectedSize: companion.fileSize, expectedDate: companion.modificationDate) {
                        incomingCandidates.append(name)
                    }
                } else if let index = position(of: resolvedURL) {
                    let photo = photos[index]
                    if !exists {
                        cancelTracked.append(name)
                        if let companion = photo.companion, FileManager.default.fileExists(atPath: companion.url.path) {
                            let promoted = Photo(
                                url: companion.url,
                                format: companion.format,
                                fileSize: companion.fileSize,
                                modificationDate: companion.modificationDate,
                                captureTime: photo.captureTime
                            )
                            promotedCompanions.append((oldURL: photo.url, promoted: promoted))
                        } else {
                            gone.insert(photo.url)
                        }
                    } else if Self.fileChangedOnDisk(fileURL, expectedSize: photo.fileSize, expectedDate: photo.modificationDate) {
                        incomingCandidates.append(name)
                    } else if format.hasEmbeddedXMP, photo.sidecar.file == nil {
                        reread.insert(photo.url)
                    }
                } else if exists {
                    incomingCandidates.append(name)
                } else {
                    cancelTracked.append(name)
                }
            }
        }

        let targetGeneration = mine ?? generation
        if !cancelTracked.isEmpty {
            incomingTracker.remove(cancelTracked)
            if incomingTracker.isEmpty {
                incomingWakeTask?.cancel()
                incomingWakeTask = nil
            }
        }
        if !companionCleared.isEmpty {
            notify(.photosUpdated(companionCleared))
        }
        if !promotedCompanions.isEmpty {
            var replaced: [URL: URL] = [:]
            var promotedPhotos: [Photo] = []
            promotedPhotos.reserveCapacity(promotedCompanions.count)
            for item in promotedCompanions {
                guard let idx = position(of: item.oldURL) else { continue }
                photos[idx] = item.promoted
                Self.repositionIfNeeded(at: idx, in: &photos)
                invalidateLookupCaches()
                replaced[item.oldURL] = item.promoted.url
                promotedPhotos.append(item.promoted)
            }
            if !gone.isEmpty {
                photos.removeAll { gone.contains($0.url) }
            }
            catalogMutationEpoch &+= 1
            invalidateLookupCaches()
            unsavedCount = photos.filter(\.sidecar.unsaved).count
            if photos.isEmpty {
                state = .empty(hasSubfolderPhotos: false)
            }
            notify(.listChanged(removed: gone, replaced: replaced))
            notify(.statusChanged)
            if !promotedPhotos.isEmpty {
                readIncomingMetadata(
                    promotedPhotos,
                    readSidecarsFor: Set(promotedPhotos.map(\.url)),
                    refreshEmbeddedFor: [],
                    carriedDecisionURLs: [],
                    generation: targetGeneration
                )
            }
        } else if !gone.isEmpty {
            remove(gone)
        }
        reread.subtract(gone)
        if !reread.isEmpty {
            reloadSidecars(of: Array(reread), generation: targetGeneration)
        }
        if !incomingCandidates.isEmpty {
            let toProbe = incomingTracker.markChanged(incomingCandidates, nowMs: nowMs())
            probeIncoming(requests: toProbe, generation: targetGeneration)
        }
    }

    private func reconcileDirectory(generation mine: Int) {
        let folderURL = url
        let known: [String: (fileSize: Int, modificationDate: Date)] = photos.reduce(into: [:]) { map, photo in
            map[photo.name] = (photo.fileSize, photo.modificationDate)
            if let companion = photo.companion {
                map[companion.url.lastPathComponent] = (companion.fileSize, companion.modificationDate)
            }
        }
        let knownSidecars = Set(photos.compactMap { $0.sidecar.file?.lastPathComponent.lowercased() })
        trackIncomingTask { [weak self] in
            let diff: [String] = await Task.detached {
                guard FileManager.default.fileExists(atPath: folderURL.path),
                      let entries = try? FileManager.default.contentsOfDirectory(
                        at: folderURL,
                        includingPropertiesForKeys: DirectoryEntryClassifier.photoKeys,
                        options: [.skipsHiddenFiles]
                      )
                else { return [] }
                var disk: [String: (fileSize: Int, modificationDate: Date)] = [:]
                var diskSidecars = Set<String>()
                var changed = Set<String>()
                for entry in entries {
                    if entry.pathExtension.lowercased() == "xmp" {
                        let name = entry.lastPathComponent
                        diskSidecars.insert(name.lowercased())
                        changed.insert(name)
                        continue
                    }
                    guard case .photo(_, let fileSize, let modificationDate) =
                        DirectoryEntryClassifier.classify(entry, keys: DirectoryEntryClassifier.photoKeySet, includePhotoAttributes: true)
                    else { continue }
                    disk[entry.lastPathComponent] = (fileSize, modificationDate)
                }
                for (name, attrs) in disk {
                    guard let current = known[name] else {
                        changed.insert(name)
                        continue
                    }
                    if current.fileSize != attrs.fileSize || current.modificationDate != attrs.modificationDate {
                        changed.insert(name)
                    }
                }
                for name in known.keys where disk[name] == nil {
                    changed.insert(name)
                }
                for name in knownSidecars where !diskSidecars.contains(name) {
                    changed.insert(name)
                }
                return changed.sorted()
            }.value
            guard let self, !Task.isCancelled, mine == self.generation, !diff.isEmpty else { return }
            self.handleChanges(diff, generation: mine)
        }
    }

    private func probeIncoming(requests: [IncomingFileTracker.ProbeRequest], generation mine: Int) {
        guard !requests.isEmpty, mine == generation else { return }
        let folderURL = url
        trackIncomingTask { [weak self] in
            let results: [IncomingFileTracker.ProbeOutcome] = await Task.detached {
                requests.map { request in
                    let fileURL = folderURL.appendingPathComponent(request.name)
                    guard case .photo(let format, let fileSize, let modificationDate) =
                        DirectoryEntryClassifier.classify(fileURL, keys: DirectoryEntryClassifier.photoKeySet, includePhotoAttributes: true),
                        let signature = FileSignature(of: fileURL)
                    else {
                        return IncomingFileTracker.ProbeOutcome(name: request.name, epoch: request.epoch, result: .missingOrUnsupported)
                    }
                    if fileSize == 0 {
                        return IncomingFileTracker.ProbeOutcome(name: request.name, epoch: request.epoch, result: .emptyFile)
                    }
                    let snapshot = IncomingFileTracker.FileProbeSnapshot(
                        format: format,
                        fileSize: fileSize,
                        modificationDate: modificationDate,
                        signature: signature
                    )
                    return IncomingFileTracker.ProbeOutcome(name: request.name, epoch: request.epoch, result: .present(snapshot))
                }
            }.value
            guard let self, !Task.isCancelled, mine == self.generation else { return }
            self.finishIncomingProbe(results, generation: mine)
        }
    }

    private func finishIncomingProbe(
        _ results: [IncomingFileTracker.ProbeOutcome],
        generation mine: Int
    ) {
        guard mine == generation else { return }
        let output = incomingTracker.applyProbeResults(results, nowMs: nowMs())
        if !output.ready.isEmpty {
            ingestStabilized(output.ready, generation: mine)
        }
        if let delayMs = output.nextWakeDelayMs {
            scheduleIncomingWake(delayMs: delayMs, generation: mine)
        } else {
            incomingWakeTask?.cancel()
            incomingWakeTask = nil
        }
    }

    private func scheduleIncomingWake(delayMs: UInt64, generation mine: Int) {
        incomingWakeTask?.cancel()
        incomingWakeTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(Int64(delayMs)))
            }
            guard let self, !Task.isCancelled, mine == self.generation else { return }
            self.incomingWakeTask = nil
            let due = self.incomingTracker.dueRequests(at: self.nowMs())
            self.probeIncoming(requests: due, generation: mine)
        }
    }

    private func ingestStabilized(_ ready: [IncomingFileTracker.ReadyFile], generation mine: Int) {
        guard mine == generation, FileManager.default.fileExists(atPath: url.path) else { return }
        let baseURL = resolvedPhotoDirectory()
        let incomingPhotos = ready.map { item in
            Photo(
                url: baseURL.appendingPathComponent(item.name),
                format: item.snapshot.format,
                fileSize: item.snapshot.fileSize,
                modificationDate: item.snapshot.modificationDate
            )
        }
        let result = IncomingPhotoMerger.merge(
            existing: photos,
            incoming: incomingPhotos,
            pairsRawAndJpeg: pairsRawAndJpeg
        )
        photos = result.photos
        invalidateLookupCaches()
        if result.listChanged || !result.replacedURLs.isEmpty || !result.metadataRefreshURLs.isEmpty || !result.updatedPhotos.isEmpty {
            catalogMutationEpoch &+= 1
        }
        if case .empty = state, !photos.isEmpty {
            state = .photos
        }
        if result.listChanged || !result.replacedURLs.isEmpty {
            notify(.listChanged(removed: [], replaced: result.replacedURLs))
            notify(.statusChanged)
        }
        if !result.updatedPhotos.isEmpty {
            notify(.photosUpdated(result.updatedPhotos))
        }

        let insertedSet = Set(result.insertedURLs)
        let metadataURLs = Set(result.insertedURLs).union(result.metadataRefreshURLs)
        if !metadataURLs.isEmpty {
            let targets = photos.filter { metadataURLs.contains($0.url) }
            readIncomingMetadata(
                targets,
                readSidecarsFor: insertedSet,
                refreshEmbeddedFor: Set(result.metadataRefreshURLs),
                carriedDecisionURLs: Set(result.carriedDecisionURLs),
                generation: mine
            )
        }
    }

    private func readIncomingMetadata(
        _ targets: [Photo],
        readSidecarsFor insertedURLs: Set<URL>,
        refreshEmbeddedFor refreshURLs: Set<URL>,
        carriedDecisionURLs: Set<URL>,
        generation mine: Int
    ) {
        guard !targets.isEmpty else { return }
        let folderURL = url
        let naming = sidecarNaming
        trackIncomingTask(priority: .utility) { [weak self] in
            let metadata = await FolderScanner.mediaMetadata(for: targets)
            guard let self, mine == self.generation, !Task.isCancelled else { return }
            self.applyIncomingMediaMetadata(zip(targets.map(\.url), metadata))

            let sidecarTargets = targets.filter { target in
                insertedURLs.contains(target.url)
                    || (refreshURLs.contains(target.url) && target.format.hasEmbeddedXMP && target.sidecar.file == nil)
            }.map { (url: $0.url, format: $0.format) }
            guard !sidecarTargets.isEmpty else { return }

            let sidecarResults = await Task.detached(priority: .utility) { () -> [(URL, SidecarReadResult)] in
                let index = SidecarIndex(folder: folderURL)
                var results: [(URL, SidecarReadResult)] = []
                results.reserveCapacity(sidecarTargets.count)
                for target in sidecarTargets {
                    results.append((target.url, await GatedRead.sidecar(of: target.url, format: target.format, index: index, naming: naming)))
                }
                return results
            }.value
            guard mine == self.generation, !Task.isCancelled else { return }
            self.applySidecarResults(sidecarResults.filter { insertedURLs.contains($0.0) })
            if !carriedDecisionURLs.isEmpty {
                var persisted = false
                for carriedURL in carriedDecisionURLs {
                    if let index = self.position(of: carriedURL) {
                        self.persist(at: index)
                        persisted = true
                    }
                }
                if persisted {
                    self.notify(.statusChanged)
                }
            }
            let embeddedRefreshes = sidecarResults.filter { !insertedURLs.contains($0.0) }
            if !embeddedRefreshes.isEmpty {
                self.applyOutsideChanges(embeddedRefreshes)
            }
        }
    }

    private func applyIncomingMediaMetadata(_ entries: Zip2Sequence<[URL], [(captureTime: Date?, videoDuration: VideoDuration?)]>) {
        var updated: [Photo] = []
        var updatedIndices: [Int] = []
        for (targetURL, meta) in entries {
            guard let index = position(of: targetURL) else { continue }
            var changed = false
            if photos[index].captureTime != meta.captureTime {
                photos[index].captureTime = meta.captureTime
                changed = true
            }
            if photos[index].videoDuration != meta.videoDuration {
                photos[index].videoDuration = meta.videoDuration
                changed = true
            }
            if changed {
                updated.append(photos[index])
                updatedIndices.append(index)
            }
        }
        guard !updated.isEmpty else { return }
        let outOfOrder = updatedIndices.filter { index in
            (index > 0 && Photo.isOrderedBefore(photos[index], photos[index - 1]))
                || (index + 1 < photos.count && Photo.isOrderedBefore(photos[index + 1], photos[index]))
        }
        guard !outOfOrder.isEmpty else {
            notify(.photosUpdated(updated))
            return
        }
        if outOfOrder.count * 16 < photos.count {
            var moved: [Photo] = []
            moved.reserveCapacity(outOfOrder.count)
            for index in Set(outOfOrder).sorted(by: >) {
                moved.append(photos.remove(at: index))
            }
            for photo in moved {
                Self.insertSorted(photo, into: &photos)
            }
        } else {
            photos.sort(by: Photo.isOrderedBefore)
        }
        catalogMutationEpoch &+= 1
        invalidateLookupCaches()
        notify(.listChanged(removed: []))
    }

    private func resolvedPhotoDirectory() -> URL {
        // Match FileManager.contentsOfDirectory URL shape (including /private on macOS) without standardizedFileURL stripping it.
        if let existingDir = photos.first?.url.deletingLastPathComponent() {
            return existingDir
        }
        if let real = realpath(url.path, nil) {
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real), isDirectory: true)
        }
        return url
    }

    private func nowMs() -> UInt64 {
        Self.milliseconds(from: clockOrigin.duration(to: clock.now))
    }

    nonisolated private static func milliseconds(from duration: Duration) -> UInt64 {
        let components = duration.components
        let secondsMs = max(0, components.seconds) * 1_000
        let attoMs = max(0, components.attoseconds) / 1_000_000_000_000_000
        return UInt64(secondsMs + attoMs)
    }

    nonisolated private static func fileChangedOnDisk(_ url: URL, expectedSize: Int, expectedDate: Date) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
            return false
        }
        let size = values.fileSize ?? 0
        let date = values.contentModificationDate ?? .distantPast
        return size != expectedSize || date != expectedDate
    }

    // MARK: - Private helpers

    func contains(_ photoURL: URL) -> Bool {
        position(of: photoURL) != nil
    }

    private func invalidateLookupCaches() {
        positionCache.removeAll(keepingCapacity: true)
        companionIndexCache.removeAll(keepingCapacity: true)
    }

    private func rebuildLookupCaches() {
        positionCache.removeAll(keepingCapacity: true)
        companionIndexCache.removeAll(keepingCapacity: true)
        positionCache.reserveCapacity(photos.count)
        for (i, photo) in photos.enumerated() {
            positionCache[photo.url] = i
            if let companion = photo.companion {
                companionIndexCache[companion.url.lastPathComponent] = i
            }
        }
    }

    private func position(of photoURL: URL) -> Int? {
        if let i = positionCache[photoURL], i < photos.count, photos[i].url == photoURL { return i }
        if positionCache.count != photos.count {
            rebuildLookupCaches()
        }
        return positionCache[photoURL]
    }

    private func companionPosition(forName name: String) -> Int? {
        if positionCache.count != photos.count {
            rebuildLookupCaches()
        }
        guard let i = companionIndexCache[name], i < photos.count,
              photos[i].companion?.url.lastPathComponent == name
        else { return nil }
        return i
    }

    private static func insertSorted(_ photo: Photo, into sorted: inout [Photo]) {
        if let last = sorted.last, !Photo.isOrderedBefore(photo, last) {
            sorted.append(photo)
            return
        }
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = low + (high - low) / 2
            if Photo.isOrderedBefore(sorted[mid], photo) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        sorted.insert(photo, at: low)
    }

    private static func repositionIfNeeded(at index: Int, in sorted: inout [Photo]) {
        let outOfOrderBefore = index > 0 && Photo.isOrderedBefore(sorted[index], sorted[index - 1])
        let outOfOrderAfter = index + 1 < sorted.count && Photo.isOrderedBefore(sorted[index + 1], sorted[index])
        guard outOfOrderBefore || outOfOrderAfter else { return }
        let item = sorted.remove(at: index)
        insertSorted(item, into: &sorted)
    }

    private func setUnsaved(_ unsaved: Bool, at index: Int) {
        guard photos[index].sidecar.unsaved != unsaved else { return }
        photos[index].sidecar.unsaved = unsaved
        unsavedCount += unsaved ? 1 : -1
        if unsavedCount == 0 { lastWriteFailure = nil }
    }

    /// Indices of the photos a sidecar URL could belong to (either naming style, or the file they read).
    private func indices(forSidecar sidecarURL: URL) -> [Int] {
        let name = sidecarURL.lastPathComponent.lowercased()
        return photos.indices.filter { i in
            photos[i].sidecar.file == sidecarURL
                || SidecarNaming.allCases.contains { $0.fileName(for: photos[i].name).lowercased() == name }
                || photos[i].companion.map({ SidecarNaming.fullName.fileName(for: $0.url.lastPathComponent).lowercased() == name }) == true
        }
    }

    private func handle(_ outcome: SidecarWriteOutcome) {
        var updatedIndices = Set<Int>()
        switch outcome {
        case .written(let sidecarURL):
            for i in indices(forSidecar: sidecarURL) {
                setUnsaved(false, at: i)
                updatedIndices.insert(i)
            }
            // A redo can write a sidecar an undo just removed: the photo knows its file again.
            for index in photos.indices where photos[index].sidecar.file == nil && primaryURL(for: photos[index]) == sidecarURL {
                photos[index].sidecar.markWritten(file: sidecarURL)
                updatedIndices.insert(index)
            }
        case .removed(let sidecarURL):
            for i in indices(forSidecar: sidecarURL) {
                setUnsaved(false, at: i)
                updatedIndices.insert(i)
            }
            for index in photos.indices where photos[index].sidecar.file == sidecarURL {
                photos[index].sidecar.markRemoved()
                updatedIndices.insert(index)
            }
        case .refused(let sidecarURL, let reason):
            lastWriteFailure = "Not saved to \(sidecarURL.lastPathComponent): \(reason)"
            for index in photos.indices where photos[index].sidecar.file == sidecarURL {
                photos[index].sidecar.markMalformed(reason: reason)
                updatedIndices.insert(index)
            }
            for i in indices(forSidecar: sidecarURL) {
                setUnsaved(true, at: i)
                updatedIndices.insert(i)
            }
        case .failed(let sidecarURL, let reason):
            lastWriteFailure = "Couldn’t write \(sidecarURL.lastPathComponent): \(reason)"
            for i in indices(forSidecar: sidecarURL) {
                setUnsaved(true, at: i)
                updatedIndices.insert(i)
            }
        }
        if !updatedIndices.isEmpty {
            notify(.photosUpdated(updatedIndices.sorted().map { photos[$0] }))
        }
        notify(.statusChanged)
    }

    private func readCaptureTimes(generation mine: Int) async {
        isReadingCaptureTimes = true
        let snapshot = photos
        let startEpoch = catalogMutationEpoch
        let metadata = await FolderScanner.mediaMetadata(for: snapshot)
        let times = metadata.map(\.captureTime)
        let durations = metadata.map(\.videoDuration)
        guard mine == generation, !Task.isCancelled else { return }
        // The sort is the slow part (it took 22 ms for 10,000 files, a dropped frame in Grid, P-08), so it runs on a
        // copy off the main thread and gives back the new order as positions in that copy.
        let order = await Task.detached(priority: .userInitiated) { Self.captureOrder(of: snapshot, times: times) }.value
        guard mine == generation, !Task.isCancelled else { return }
        // Merge into the live list: decisions, previews, and newly ingested photos must survive.
        if catalogMutationEpoch == startEpoch && photos.count == snapshot.count {
            photos = order.map { index in
                var photo = photos[index]
                photo.captureTime = times[index]
                photo.videoDuration = durations[index]
                return photo
            }
        } else {
            var updated = photos
            var byURL: [URL: (fileSize: Int, modificationDate: Date, captureTime: Date?, videoDuration: VideoDuration?)] = [:]
            byURL.reserveCapacity(snapshot.count)
            for (photo, meta) in zip(snapshot, metadata) {
                byURL[photo.url] = (photo.fileSize, photo.modificationDate, meta.captureTime, meta.videoDuration)
            }
            for index in updated.indices {
                if let entry = byURL[updated[index].url],
                   updated[index].fileSize == entry.fileSize,
                   updated[index].modificationDate == entry.modificationDate {
                    updated[index].captureTime = entry.captureTime
                    updated[index].videoDuration = entry.videoDuration
                }
            }
            updated.sort(by: Photo.isOrderedBefore)
            photos = updated
        }
        invalidateLookupCaches()
        isReadingCaptureTimes = false
        notify(.listChanged(removed: []))
        notify(.statusChanged)
    }

    nonisolated private static func captureOrder(of photos: [Photo], times: [Date?]) -> [Int] {
        var stamped = photos
        for index in stamped.indices { stamped[index].captureTime = times[index] }
        return stamped.indices.sorted { Photo.isOrderedBefore(stamped[$0], stamped[$1]) }
    }

    private func readSidecars(generation mine: Int) async {
        guard !photos.isEmpty else {
            isReadingSidecars = false
            return
        }
        isReadingSidecars = true
        defer {
            if mine == generation {
                isReadingSidecars = false
                notify(.statusChanged)
            }
        }
        let token = Perf.begin(.sidecarRead)
        defer { Perf.end(token) }
        let targets = photos.map { (url: $0.url, format: $0.format) }
        let naming = sidecarNaming
        let folderURL = url
        let chunkSize = 64
        let chunks = stride(from: 0, to: targets.count, by: chunkSize).map {
            Array(targets[$0..<min($0 + chunkSize, targets.count)])
        }
        let index = await Task.detached {
            // A crash can leave a hidden temporary file from an atomic write behind (G-9).
            SidecarWriter.removeStaleTemps(in: folderURL)
            return SidecarIndex(folder: folderURL)
        }.value
        await withTaskGroup(of: [(URL, SidecarReadResult)].self) { group in
            var next = 0
            func addNext() {
                guard next < chunks.count else { return }
                let chunk = chunks[next]
                next += 1
                group.addTask {
                    var results: [(URL, SidecarReadResult)] = []
                    results.reserveCapacity(chunk.count)
                    for target in chunk {
                        results.append((target.url, await GatedRead.sidecar(of: target.url, format: target.format, index: index, naming: naming)))
                    }
                    return results
                }
            }
            for _ in 0..<min(4, chunks.count) { addNext() }
            while let results = await group.next() {
                guard mine == generation, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                applySidecarResults(results)
                addNext()
            }
        }
    }

    private func applySidecarResults(_ results: [(URL, SidecarReadResult)]) {
        var updated: [Photo] = []
        updated.reserveCapacity(results.count)
        for (photoURL, result) in results {
            guard let i = position(of: photoURL) else { continue }
            // An outside-change reload already read a newer state for this photo.
            guard !photos[i].sidecar.isRead else { continue }
            var (info, decision) = SidecarInfo.resolve(result)
            if let decision, photos[i].decision.isUndecided {
                photos[i].decision = decision
            } else if photos[i].decision.label != nil {
                // The photographer already set a label: their label, not the file's custom or Photo Mechanic one, is what we keep.
                info.labelPreservation = .managed
            }
            info.unsaved = photos[i].sidecar.unsaved
            info.hasSelectionSets = info.hasSelectionSets || photos[i].sidecar.hasSelectionSets
            photos[i].sidecar = info
            updated.append(photos[i])
        }
        if !updated.isEmpty {
            notify(.photosUpdated(updated))
        }
    }

    /// Removes items that were explicitly moved to the Trash by the user.
    func removeTrashed(_ urls: Set<URL>) {
        let present = urls.filter { position(of: $0) != nil }
        guard !present.isEmpty else { return }
        remove(present)
    }

    private func remove(_ urls: Set<URL>) {
        photos.removeAll { urls.contains($0.url) }
        catalogMutationEpoch &+= 1
        invalidateLookupCaches()
        unsavedCount = photos.filter(\.sidecar.unsaved).count
        if photos.isEmpty {
            state = .empty(hasSubfolderPhotos: false)
        }
        notify(.listChanged(removed: urls))
        notify(.statusChanged)
    }

    private func reloadSidecars(of urls: [URL], generation mine: Int) {
        let folderURL = url
        let naming = sidecarNaming
        let targets = photos.filter { urls.contains($0.url) }.map { (url: $0.url, format: $0.format) }
        trackIncomingTask(priority: .userInitiated) { [weak self] in
            let results = await Task.detached(priority: .userInitiated) { () -> [(URL, SidecarReadResult)] in
                let index = SidecarIndex(folder: folderURL)
                var results: [(URL, SidecarReadResult)] = []
                for target in targets {
                    results.append((target.url, await GatedRead.sidecar(of: target.url, format: target.format, index: index, naming: naming)))
                }
                return results
            }.value
            guard let self, !Task.isCancelled, mine == generation else { return }
            applyOutsideChanges(results)
        }
    }

    private func applyOutsideChanges(_ results: [(URL, SidecarReadResult)]) {
        var updated: [Photo] = []
        for (photoURL, result) in results {
            guard let i = position(of: photoURL) else { continue }
            var (info, decision) = SidecarInfo.resolve(result)
            // A sidecar that cannot be parsed keeps what is on screen; the problem stops further writes (M-08/Q3).
            let fresh = decision ?? (info.problem != nil ? photos[i].decision : .none)
            let target = photos[i].sidecar.file ?? primaryURL(for: photos[i])
            if let target, writer.isOwnWrite(target) { continue }
            info.unsaved = photos[i].sidecar.unsaved
            if photos[i].sidecar.unsaved || target.map(writer.hasPendingWrite(for:)) == true {
                // Our change is still queued and is the user's latest intent: it stays, and its write patches
                // our properties onto this fresh file (M-10/Q2).
                if fresh != photos[i].decision {
                    info.overwrittenOutsideChange = "Replaced a change made outside Oxys (\(fresh.summary))"
                }
                info.labelPreservation = photos[i].sidecar.labelPreservation
                photos[i].sidecar = info
                updated.append(photos[i])
                continue
            }
            photos[i].decision = fresh
            photos[i].sidecar = info
            updated.append(photos[i])
        }
        if !updated.isEmpty {
            notify(.photosUpdated(updated))
        }
    }

    private func primaryURL(for photo: Photo) -> URL? {
        url.appendingPathComponent(sidecarNaming.fileName(for: photo.name))
    }

    private func sidecarEdit(for photo: Photo) -> SidecarEdit {
        SidecarEdit.make(
            decision: photo.decision,
            labelPreservation: photo.sidecar.labelPreservation,
            hasSelectionSets: photo.sidecar.hasSelectionSets
        )
    }

    /// Queues the photo's decision for its sidecar. Never blocks: the write happens off the main thread.
    private func persist(at index: Int, restoring: Bool = false) {
        let photo = photos[index]
        // M-08/Q3: a sidecar we could not parse is never overwritten; the decision stays in memory.
        guard photo.sidecar.problem == nil else {
            setUnsaved(true, at: index)
            return
        }
        if !photo.decision.sets.isEmpty {
            photos[index].sidecar.hasSelectionSets = true
        }
        let primary = photo.sidecar.file ?? url.appendingPathComponent(sidecarNaming.fileName(for: photo.name))
        // Before the sidecar read reaches this photo an existing file under the other style is not known yet.
        let fallback = photo.sidecar.isRead ? nil : url.appendingPathComponent(sidecarNaming.other.fileName(for: photo.name))
        let edit = sidecarEdit(for: photo)
        // Back to "nothing decided": a sidecar we created for this photo goes away again (M-09/Q1).
        let removeIfCreated = SidecarEdit.shouldRemoveIfCreatedByUs(
            restoring: restoring,
            decision: photo.decision,
            labelPreservation: photo.sidecar.labelPreservation
        )
        writer.submit(
            edit,
            to: SidecarTarget(primary: primary, fallback: fallback),
            removeIfCreatedByUs: removeIfCreated
        )
        // With `name.ext.xmp` naming the JPEG of a pair has a sidecar of its own, and Lightroom reads that one (V-10/Q1).
        // With `name.xmp` both files share the RAW's sidecar, so there is nothing more to write.
        if let companion = photo.companion, sidecarNaming == .fullName {
            let target = url.appendingPathComponent(SidecarNaming.fullName.fileName(for: companion.url.lastPathComponent))
            writer.submit(
                edit,
                to: SidecarTarget(primary: target),
                removeIfCreatedByUs: removeIfCreated
            )
        }
        if photo.sidecar.file == nil, photo.sidecar.isRead {
            photos[index].sidecar.markWritten(file: primary)
        }
    }
}
