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
    /// Notified whenever any live `FolderSource` updates photo metadata/decisions (e.g. for Light Table live sync).
    public var onPhotosUpdated: (@MainActor ([Photo]) -> Void)?

    public init() {}

    nonisolated public static func canonicalURL(for url: URL) -> URL {
        if let real = realpath(url.path, nil) {
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real)).standardizedFileURL
        }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Returns the existing live source for `url`, or creates a new one if none is currently alive.
    public func source(
        for url: URL,
        pairsRawAndJpeg: Bool = true,
        sidecarNaming: SidecarNaming = .stem,
        writer: SidecarWriteQueue? = nil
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
            writer: writer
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
        case listChanged(removed: Set<URL>)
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
    public private(set) var newFiles = Set<String>()

    public var newFileCount: Int { newFiles.count }

    /// The configured naming style (PRD "Sidecar naming"). Reads fall back to the other style.
    public var sidecarNaming: SidecarNaming

    /// Whether a RAW and its camera JPEG or HEIC are one frame (V-10). Takes effect when the folder is read again.
    public var pairsRawAndJpeg: Bool

    /// True when quitting would lose decisions. Exact right after `flushSidecarWrites()`.
    public var hasUnsavedDecisions: Bool {
        writer.unsavedCount > 0 || photos.contains { $0.sidecar.unsaved && $0.sidecar.problem != nil }
    }

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var writerStorage: SidecarWriteQueue?
    @ObservationIgnored private var positionCache: [URL: Int] = [:]
    @ObservationIgnored private var observers: [(id: UUID, handler: @MainActor (Change) -> Void)] = []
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
        writer: SidecarWriteQueue? = nil
    ) {
        self.url = url
        self.canonicalURL = canonicalURL ?? FolderSourceRegistry.canonicalURL(for: url)
        self.pairsRawAndJpeg = pairsRawAndJpeg
        self.sidecarNaming = sidecarNaming
        self.writerStorage = writer
        if self.writerStorage == nil {
            self.writerStorage = SidecarWriteQueue(onOutcome: { [weak self] outcome in
                Task { @MainActor in self?.handle(outcome) }
            })
        }
    }

    public func addObserver(_ handler: @escaping @MainActor (Change) -> Void) -> UUID {
        let id = UUID()
        observers.append((id: id, handler: handler))
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id }
    }

    private func notify(_ change: Change) {
        if case .photosUpdated(let updated) = change, !updated.isEmpty {
            onPhotosUpdated?(updated)
        }
        for entry in observers {
            entry.handler(change)
        }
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
        generation += 1
        let mine = generation
        photos = []
        positionCache.removeAll(keepingCapacity: true)
        newFiles = []
        isReadOnly = false
        unsavedCount = 0
        lastWriteFailure = nil
        watcher?.stop()
        watcher = FolderWatcher(folder: url) { [weak self] names in
            Task { @MainActor in self?.handleChanges(names, generation: mine) }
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
                notify(.statusChanged)
            case .success(let result) where result.photos.isEmpty:
                state = .empty(hasSubfolderPhotos: result.subfolderHasPhotos)
                notify(.statusChanged)
            case .success(let result):
                photos = result.photos
                positionCache.removeAll(keepingCapacity: true)
                state = .photos
                isReadingCaptureTimes = true
                isReadingSidecars = true
                notify(.listChanged(removed: []))
                notify(.statusChanged)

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

    /// Reacts to files that changed in this folder: a sidecar rewritten by another program is read again,
    /// a photo that disappeared leaves the list, a photo that appeared is counted for the banner.
    public func handleChanges(_ names: [String], generation mine: Int? = nil) {
        guard mine == nil || mine == generation, state == .photos else { return }
        // A folder that is gone (card pulled, share dropped, folder deleted) reports every file as removed. That is
        // not the photographer deleting photos: the list and its decisions stay as they are, so a retry or
        // "Save Decisions To…" can still use them (M-11).
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var bySidecarName: [String: [URL]] = [:]
        for photo in photos {
            for style in SidecarNaming.allCases {
                bySidecarName[style.fileName(for: photo.name).lowercased(), default: []].append(photo.url)
            }
        }
        var reread = Set<URL>()
        var gone = Set<URL>()
        var companionCleared: [Photo] = []
        var newFilesChanged = false

        for name in names where !name.hasPrefix(".") {
            let fileURL = url.appendingPathComponent(name)
            let ext = fileURL.pathExtension.lowercased()
            if ext == "xmp" {
                guard !writer.isOwnWrite(fileURL), let affected = bySidecarName[name.lowercased()] else { continue }
                reread.formUnion(affected)
            } else if let format = PhotoFormat(pathExtension: ext) {
                let exists = FileManager.default.fileExists(atPath: fileURL.path)
                if let index = photos.firstIndex(where: { $0.companion?.url.lastPathComponent == name }) {
                    // The JPEG of a pair: if it went away the frame is the RAW alone; it never counts as a new file.
                    if !exists {
                        photos[index].companion = nil
                        companionCleared.append(photos[index])
                    }
                } else if let photo = photos.first(where: { $0.url.lastPathComponent == name }) {
                    if !exists { gone.insert(photo.url) }
                    else if format.hasEmbeddedXMP, photo.sidecar.file == nil { reread.insert(photo.url) }
                } else if exists {
                    if newFiles.insert(name).inserted { newFilesChanged = true }
                } else {
                    if newFiles.remove(name) != nil { newFilesChanged = true }
                }
            }
        }

        if !companionCleared.isEmpty {
            notify(.photosUpdated(companionCleared))
        }
        if !gone.isEmpty {
            remove(gone)
        } else if newFilesChanged {
            notify(.statusChanged)
        }
        reread.subtract(gone)
        if !reread.isEmpty {
            reloadSidecars(of: Array(reread), generation: generation)
        }
    }

    // MARK: - Private helpers

    func contains(_ photoURL: URL) -> Bool {
        position(of: photoURL) != nil
    }

    private func position(of photoURL: URL) -> Int? {
        if let i = positionCache[photoURL], i < photos.count, photos[i].url == photoURL { return i }
        positionCache.removeAll(keepingCapacity: true)
        for (i, photo) in photos.enumerated() { positionCache[photo.url] = i }
        return positionCache[photoURL]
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
        let snapshotEpoch = snapshot.count
        let metadata = await FolderScanner.mediaMetadata(for: snapshot)
        let times = metadata.map(\.captureTime)
        let durations = metadata.map(\.videoDuration)
        guard mine == generation, !Task.isCancelled else { return }
        // The sort is the slow part (it took 22 ms for 10,000 files, a dropped frame in Grid, P-08), so it runs on a
        // copy off the main thread and gives back the new order as positions in that copy.
        let order = await Task.detached(priority: .userInitiated) { Self.captureOrder(of: snapshot, times: times) }.value
        guard mine == generation, !Task.isCancelled else { return }
        // Merge into the live list: decisions and previews recorded while the times were read must survive.
        if photos.count == snapshotEpoch {
            photos = order.map { index in
                var photo = photos[index]
                photo.captureTime = times[index]
                photo.videoDuration = durations[index]
                return photo
            }
        } else {
            var updated = photos
            let byURL = Dictionary(uniqueKeysWithValues: zip(snapshot.map(\.url), metadata))
            for index in updated.indices {
                let meta = byURL[updated[index].url]
                updated[index].captureTime = meta?.captureTime
                updated[index].videoDuration = meta?.videoDuration
            }
            updated.sort(by: Photo.isOrderedBefore)
            photos = updated
        }
        positionCache.removeAll(keepingCapacity: true)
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
        positionCache.removeAll(keepingCapacity: true)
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
        Task(priority: .userInitiated) { [weak self] in
            let results = await Task.detached(priority: .userInitiated) { () -> [(URL, SidecarReadResult)] in
                let index = SidecarIndex(folder: folderURL)
                var results: [(URL, SidecarReadResult)] = []
                for target in targets {
                    results.append((target.url, await GatedRead.sidecar(of: target.url, format: target.format, index: index, naming: naming)))
                }
                return results
            }.value
            guard let self, mine == generation else { return }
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
        let label: SidecarEdit.LabelChange = switch photo.sidecar.labelPreservation {
        case .managed:
            photo.decision.label.map { .set($0.name) } ?? .remove
        case .unknown, .photoMechanicColorClass:
            .keep
        }
        let selectionSets: SidecarEdit.SelectionSetsChange = (photo.sidecar.hasSelectionSets || !photo.decision.sets.isEmpty)
            ? .replace(Set(photo.decision.sets.map(\.name)))
            : .keep
        return SidecarEdit(rating: photo.decision.rating, label: label, selectionSets: selectionSets)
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
        writer.submit(
            sidecarEdit(for: photo),
            to: SidecarTarget(primary: primary, fallback: fallback),
            // Back to "nothing decided": a sidecar we created for this photo goes away again (M-09/Q1).
            removeIfCreatedByUs: restoring && photo.decision.isUndecided && photo.sidecar.labelPreservation == .managed
        )
        // With `name.ext.xmp` naming the JPEG of a pair has a sidecar of its own, and Lightroom reads that one (V-10/Q1).
        // With `name.xmp` both files share the RAW's sidecar, so there is nothing more to write.
        if let companion = photo.companion, sidecarNaming == .fullName {
            let target = url.appendingPathComponent(SidecarNaming.fullName.fileName(for: companion.url.lastPathComponent))
            writer.submit(
                sidecarEdit(for: photo),
                to: SidecarTarget(primary: target),
                removeIfCreatedByUs: restoring && photo.decision.isUndecided && photo.sidecar.labelPreservation == .managed
            )
        }
        if photo.sidecar.file == nil, photo.sidecar.isRead {
            photos[index].sidecar.markWritten(file: primary)
        }
    }
}
