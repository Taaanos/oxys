import Foundation
import Diagnostics
import Observation
import Sidecar

/// The open folder: its photos, in order, and whether it is still loading capture times.
@MainActor @Observable
public final class FolderModel {
    public enum Content: Equatable {
        case none
        case opening(URL)
        case photos
        case empty(hasSubfolderPhotos: Bool)
        case failed(String)
    }

    public private(set) var folder: URL?
    /// Every photo in the folder, in capture-time order. Decisions and sidecars are kept here; what the
    /// photographer sees and moves through is `visible`.
    public private(set) var photos: [Photo] = [] { didSet { visibleVersion &+= 1 } }
    /// Counts the changes that add, remove or reorder photos, so work done off the main thread on a copy of the list
    /// can tell whether its positions still fit the live one (P-08).
    @ObservationIgnored private var listEpoch = 0
    /// The same count for a view: while the filter and the sort are at their defaults, `visible` is `photos`, so two
    /// reads with one revision hold the same photos in the same order. Comparing 10,000 URLs to find that out took
    /// 10 ms on each sidecar chunk (P-08).
    public var listRevision: Int { listEpoch }
    public private(set) var content: Content = .none
    public private(set) var isReadingCaptureTimes = false
    public private(set) var isReadingSidecars = false

    /// The configured naming style (PRD "Sidecar naming"). Reads fall back to the other style.
    public var sidecarNaming: SidecarNaming = .stem

    /// Whether a RAW and its camera JPEG or HEIC are one frame (V-10). Takes effect when the folder is read again.
    public var pairsRawAndJpeg = true

    /// Grouping rule for stacking photos by capture time (`.off` disables stacking).
    public var stackRule: StackRule = .defaultRule

    /// Collapsed/expanded state for bursts in Grid.
    public var burstExpansion = BurstExpansionState()

    /// The filter and sort bar's settings (M-20).
    public private(set) var filter = PhotoFilter() { didSet { visibleVersion &+= 1 } }

    @ObservationIgnored private var visibleVersion = 0
    @ObservationIgnored private var visibleCache: (version: Int, keeping: URL?, photos: [Photo])?
    @ObservationIgnored private var burstCache: (epoch: Int, rule: StackRule, members: [URL: BurstMember])?

    /// The photos that pass the filter, in the chosen order: what Grid shows and what the arrow keys walk. The
    /// current photo stays in the list after a decision takes it out of the filter, until it stops being
    /// current, so the view never jumps under the photographer's fingers (G-6).
    public var visible: [Photo] {
        let all = photos
        guard filter.isNarrowing || !filter.isDefaultSort else { return all }
        let keeping = filter.isNarrowing ? currentURL : nil
        if let cache = visibleCache, cache.version == visibleVersion, cache.keeping == keeping { return cache.photos }
        let result = filter.apply(to: all, keeping: keeping)
        visibleCache = (visibleVersion, keeping, result)
        return result
    }

    /// The photo Loupe shows. Tracked by URL so the capture-time re-sort cannot change which frame is current.
    public private(set) var currentURL: URL?

    /// The latest write that could not be completed (M-11 turns this into UI). Refusals, where the sidecar on
    /// disk cannot be patched safely, also mark the photo's `sidecar.problem`.
    public private(set) var lastWriteFailure: String?

    /// The selected photos (M-19), apart from the current one and kept across Grid and Loupe. Only photos in
    /// `photos` can be selected, so what hand-off acts on is exactly what is shown (M-19/Q1).
    public private(set) var selection = Selection()

    /// What ⌘Z and ⇧⌘Z step through. Cleared when another folder opens (M-09/Q3).
    public private(set) var undoStack = UndoStack()

    /// Photo files that appeared in the open folder after it was read (M-10/Q1). They are not added to the list;
    /// the subtitle offers a reload.
    public var newFileCount: Int { newFiles.count }
    private var newFiles = Set<String>()

    /// What the banner says (M-11). Failures win over the plain read-only notice.
    public enum Banner: Equatable, Sendable {
        case readOnly
        case writeFailed(String)
        case savedCopy(URL, count: Int)
    }

    /// True when the folder (or its volume) cannot be written, found when it opened and again on a retry.
    public private(set) var isReadOnly = false
    /// How many photos hold a decision that is only in memory (M-11).
    public private(set) var unsavedCount = 0
    /// Set after "Save decisions to…": where the copies went and how many.
    public private(set) var savedCopy: (folder: URL, count: Int)?
    public private(set) var isBannerDismissed = false

    public var banner: Banner? {
        guard !isBannerDismissed else { return nil }
        if unsavedCount > 0 { return .writeFailed(lastWriteFailure ?? "Couldn’t write sidecars") }
        if let savedCopy { return .savedCopy(savedCopy.folder, count: savedCopy.count) }
        return isReadOnly ? .readOnly : nil
    }

    public func dismissBanner() { isBannerDismissed = true }

    /// True when quitting would lose decisions. Exact right after `flushSidecarWrites()`.
    public var hasUnsavedDecisions: Bool {
        writer.unsavedCount > 0 || photos.contains { $0.sidecar.unsaved && $0.sidecar.problem != nil }
    }

    /// Retries failed writes and waits for them, for the quit prompt: a card that came back saves quietly.
    public func retryAndFlush() {
        writer.retryFailed()
        writer.flush()
    }

    private var generation = 0
    @ObservationIgnored private var watcher: FolderWatcher?
    private var loading: Task<Void, Never>?
    @ObservationIgnored private var writer: SidecarWriteQueue!

    public init(writer: SidecarWriteQueue? = nil) {
        self.writer = writer ?? SidecarWriteQueue(onOutcome: { [weak self] outcome in
            Task { @MainActor in self?.handle(outcome) }
        })
    }

    /// Blocks until every decision made so far is on disk. Called on quit.
    public func flushSidecarWrites() { writer.flush() }

    /// Stops the live FSEvents watcher; used by tests that drive `handleChanges` directly.
    func stopWatcher() {
        watcher?.stop()
        watcher = nil
    }

    private func setUnsaved(_ unsaved: Bool, at index: Int) {
        guard photos[index].sidecar.unsaved != unsaved else { return }
        photos[index].sidecar.unsaved = unsaved
        unsavedCount += unsaved ? 1 : -1
        if unsavedCount == 0 { lastWriteFailure = nil }
    }

    /// Indices of the photos a sidecar URL could belong to (either naming style, or the file they read).
    private func indices(forSidecar url: URL) -> [Int] {
        let name = url.lastPathComponent.lowercased()
        return photos.indices.filter { i in
            photos[i].sidecar.file == url
                || SidecarNaming.allCases.contains { $0.fileName(for: photos[i].name).lowercased() == name }
                || photos[i].companion.map({ SidecarNaming.fullName.fileName(for: $0.url.lastPathComponent).lowercased() == name }) == true
        }
    }

    /// Tries failed writes again (a card remounted, space freed) and looks at the folder's access once more.
    public func retryUnsaved() {
        writer.retryFailed()
        guard let folder else { return }
        Task { [weak self] in
            let readOnly = await Task.detached { Self.isReadOnly(folder) }.value
            self?.isReadOnly = readOnly
        }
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
        let naming = sidecarNaming
        let outcomes = await Task.detached {
            jobs.map { job -> (URL, Bool) in
                let target = SidecarTarget(primary: destination.appendingPathComponent(naming.fileName(for: job.name)))
                if case .written = SidecarWriter.write(job.edit, to: target) { return (job.url, true) }
                return (job.url, false)
            }
        }.value
        var saved = 0
        for (url, ok) in outcomes where ok {
            guard let i = photos.firstIndex(where: { $0.url == url }) else { continue }
            if let primary = primaryURL(for: photos[i]) { writer.forgetFailure(for: primary) }
            if let file = photos[i].sidecar.file { writer.forgetFailure(for: file) }
            setUnsaved(false, at: i)
            saved += 1
        }
        if saved > 0 { savedCopy = (destination, saved); isBannerDismissed = false }
        return saved
    }

    private func handle(_ outcome: SidecarWriteOutcome) {
        switch outcome {
        case .written(let url):
            for i in indices(forSidecar: url) { setUnsaved(false, at: i) }
            // A redo can write a sidecar an undo just removed: the photo knows its file again.
            for index in photos.indices where photos[index].sidecar.file == nil && primaryURL(for: photos[index]) == url {
                photos[index].sidecar.markWritten(file: url)
            }
        case .removed(let url):
            for i in indices(forSidecar: url) { setUnsaved(false, at: i) }
            for index in photos.indices where photos[index].sidecar.file == url { photos[index].sidecar.markRemoved() }
        case .refused(let url, let reason):
            lastWriteFailure = "Not saved to \(url.lastPathComponent): \(reason)"
            for index in photos.indices where photos[index].sidecar.file == url { photos[index].sidecar.markMalformed(reason: reason) }
            for i in indices(forSidecar: url) { setUnsaved(true, at: i) }
        case .failed(let url, let reason):
            lastWriteFailure = "Couldn’t write \(url.lastPathComponent): \(reason)"
            for i in indices(forSidecar: url) { setUnsaved(true, at: i) }
        }
    }

    /// Replaces the open folder. The list is published as soon as the directory is read; capture times follow
    /// and re-sort it once. A newer `open` cancels an older one still reading.
    ///
    /// `restoring` is a saved session (V-15): the current photo comes back as soon as the list is read; the
    /// decisions that never reached disk are queued again at once; the filter, sort and selection are applied
    /// when the sidecars are read, because the filter needs the ratings.
    public func open(_ url: URL, restoring session: SessionState? = nil, focusing focusedNames: [String] = []) {
        loading?.cancel()
        generation += 1
        let mine = generation
        folder = url
        photos = []
        listEpoch &+= 1
        currentURL = nil
        selection.removeAll()
        undoStack.removeAll()
        filter = PhotoFilter()
        burstExpansion.resetOverrides()
        newFiles = []
        isReadOnly = false
        unsavedCount = 0
        lastWriteFailure = nil
        savedCopy = nil
        isBannerDismissed = false
        pendingSession = session
        pendingFocusNames = focusedNames
        watcher?.stop()
        watcher = FolderWatcher(folder: url) { [weak self] names in
            Task { @MainActor in self?.handleChanges(names, generation: mine) }
        }
        content = .opening(url)
        isReadingCaptureTimes = false

        let pairing = pairsRawAndJpeg
        loading = Task { [weak self] in
            let (scanned, readOnly) = await Task.detached { (Result { try FolderScanner.scan(url, pairing: pairing) }, Self.isReadOnly(url)) }.value
            guard let self, mine == generation else { return }
            isReadOnly = readOnly
            switch scanned {
            case .failure(let error):
                content = .failed(error.localizedDescription)
            case .success(let result) where result.photos.isEmpty:
                content = .empty(hasSubfolderPhotos: result.subfolderHasPhotos)
            case .success(let result):
                photos = result.photos
                listEpoch &+= 1
                currentURL = visible.first?.url
                content = .photos
                if let session { restoreEarly(session, preserveFocus: !focusedNames.isEmpty) }
                if !focusedNames.isEmpty {
                    let matched = OpenTarget.matchPhotos(focusedNames, in: photos)
                    if !matched.isEmpty {
                        currentURL = matched[0]
                        selection = Selection(urls: Set(matched), anchor: matched[0])
                    }
                }
                // Both passes start now and run off the main thread; neither holds up the first image.
                let sidecars = Task { await self.readSidecars(generation: mine) }
                await readCaptureTimes(generation: mine)
                await sidecars.value
                if mine == generation {
                    if let session { restoreLate(session) } else { pendingFocusNames = [] }
                }
            }
        }
    }

    // MARK: session (V-15)

    /// Set while a saved session is waiting to be applied. Until it is applied the live state is not the
    /// photographer's, so `sessionState` returns nil and a quit in that time keeps the saved file.
    private var pendingSession: SessionState?
    private var pendingFocusNames: [String] = []

    /// What reopening this folder should bring back; nil while nothing is open or a restore is still running.
    /// `withUnsaved: false` is for a reload, which keeps the write queue's own retries.
    public func sessionState(mode: String, withUnsaved: Bool = true, now: Date = Date()) -> SessionState? {
        guard let folder, content == .photos, pendingSession == nil else { return nil }
        let unsaved = withUnsaved ? photos.filter(\.sidecar.unsaved).map { UnsavedDecision(name: $0.name, decision: $0.decision) } : []
        return SessionState(identity: FolderIdentity(folder), savedAt: now, mode: mode, currentName: currentURL?.lastPathComponent,
                            filter: filter, selected: selection.urls.map(\.lastPathComponent).sorted(),
                            selectionAnchor: selection.anchor?.lastPathComponent, unsaved: unsaved)
    }

    private func restoreEarly(_ session: SessionState, preserveFocus: Bool) {
        if !preserveFocus, let name = session.currentName, let photo = photos.first(where: { $0.name == name }) {
            currentURL = photo.url
        }
        let byName = Dictionary(photos.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { first, _ in first })
        for item in session.unsaved {
            guard let index = byName[item.name], !sidecarChanged(since: session.savedAt, photos[index]) else { continue }
            photos[index].decision = item.decision
            persist(at: index)
        }
    }

    private func restoreLate(_ session: SessionState) {
        pendingSession = nil
        let hadFocus = !pendingFocusNames.isEmpty
        pendingFocusNames = []
        // Only the sort comes back. A filter that hid every photo on reopen would look like an empty folder.
        updateFilter { $0.sortKey = session.filter.sortKey; $0.ascending = session.filter.ascending }
        let byName = Dictionary(photos.map { ($0.name, $0.url) }, uniquingKeysWith: { first, _ in first })
        let urls = Set(session.selected.compactMap { byName[$0] })
        let shown = Set(visible.map(\.url))
        guard !hadFocus, selection.isEmpty else { return }
        selection = Selection(urls: urls.intersection(shown), anchor: session.selectionAnchor.flatMap { byName[$0] })
    }

    /// True when another program wrote this photo's sidecar after `date`: its content then beats a decision we kept.
    private func sidecarChanged(since date: Date, _ photo: Photo) -> Bool {
        guard let folder else { return false }
        return [SidecarNaming.stem, .fullName].contains { naming in
            let url = folder.appendingPathComponent(naming.fileName(for: photo.name))
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return modified.map { $0 > date } ?? false
        }
    }

    private func readCaptureTimes(generation mine: Int) async {
        isReadingCaptureTimes = true
        let snapshot = photos
        let epoch = listEpoch
        let times = await FolderScanner.captureTimes(for: snapshot)
        guard mine == generation, !Task.isCancelled else { return }
        // The sort is the slow part (it took 22 ms for 10,000 files, a dropped frame in Grid, P-08), so it runs on a
        // copy off the main thread and gives back the new order as positions in that copy.
        let order = await Task.detached(priority: .userInitiated) { Self.captureOrder(of: snapshot, times: times) }.value
        guard mine == generation, !Task.isCancelled else { return }
        // Merge into the live list: decisions and previews recorded while the times were read must survive.
        if epoch == listEpoch {
            // Nothing was added, removed or moved meanwhile, so the positions still fit.
            photos = order.map { index in
                var photo = photos[index]
                photo.captureTime = times[index]
                return photo
            }
        } else {
            var updated = photos
            let byURL = Dictionary(uniqueKeysWithValues: zip(snapshot.map(\.url), times))
            for index in updated.indices { updated[index].captureTime = byURL[updated[index].url] ?? nil }
            updated.sort(by: Photo.isOrderedBefore)
            photos = updated
        }
        listEpoch &+= 1
        isReadingCaptureTimes = false
    }

    /// The positions of `photos` in the order their capture times give (then file names).
    nonisolated private static func captureOrder(of photos: [Photo], times: [Date?]) -> [Int] {
        var stamped = photos
        for index in stamped.indices { stamped[index].captureTime = times[index] }
        return stamped.indices.sorted { Photo.isOrderedBefore(stamped[$0], stamped[$1]) }
    }

    /// Reads every sidecar (or embedded rating) with a few files in flight and applies the results chunk by chunk,
    /// so stars fill in while the photographer already works. A decision made meanwhile is never overwritten.
    private func readSidecars(generation mine: Int) async {
        guard let folder, !photos.isEmpty else { return }
        isReadingSidecars = true
        defer { if mine == generation { isReadingSidecars = false } }
        let token = Perf.begin(.sidecarRead)
        defer { Perf.end(token) }
        let targets = photos.map { (url: $0.url, format: $0.format) }
        let naming = sidecarNaming
        let chunkSize = 64
        let chunks = stride(from: 0, to: targets.count, by: chunkSize).map { Array(targets[$0..<min($0 + chunkSize, targets.count)]) }
        let index = await Task.detached {
            // A crash can leave a hidden temporary file from an atomic write behind (G-9).
            SidecarWriter.removeStaleTemps(in: folder)
            return SidecarIndex(folder: folder)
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
                guard mine == generation, !Task.isCancelled else { group.cancelAll(); return }
                applySidecarResults(results)
                addNext()
            }
        }
    }

    /// Where each photo is in `photos`, kept between chunks. Building it hashes every URL (about 5 ms for 10,000
    /// files), and a folder of 10,000 files has 157 chunks: rebuilding it per chunk held the main thread for 180 ms
    /// at a time while Grid was scrolling (P-08). A position is trusted only after a check against the list, so a
    /// re-sort or a removal costs one rebuild and never a wrong photo.
    @ObservationIgnored private var positionCache: [URL: Int] = [:]

    private func position(of url: URL) -> Int? {
        if let i = positionCache[url], i < photos.count, photos[i].url == url { return i }
        positionCache.removeAll(keepingCapacity: true)
        for (i, photo) in photos.enumerated() { positionCache[photo.url] = i }
        return positionCache[url]
    }

    private func applySidecarResults(_ results: [(URL, SidecarReadResult)]) {
        // The list may have been re-sorted by capture time since the chunk started, so look photos up by URL.
        for (url, result) in results {
            guard let i = position(of: url) else { continue }
            var (info, decision) = SidecarInfo.resolve(result)
            if let decision, photos[i].decision.isUndecided {
                photos[i].decision = decision
            } else if !photos[i].decision.isUndecided {
                // The photographer already decided: their label, not the file's custom or Photo Mechanic one, is what we keep.
                info.labelPreservation = .managed
            }
            info.unsaved = photos[i].sidecar.unsaved
            photos[i].sidecar = info
        }
    }

    /// Re-reads the open folder (the "reload" of the new-files banner).
    public func reload() {
        guard let folder else { return }
        open(folder, restoring: sessionState(mode: "", withUnsaved: false))
    }

    // MARK: outside changes (M-10)

    /// Reacts to files that changed in the open folder: a sidecar rewritten by another program is read again,
    /// a photo that disappeared leaves the list, a photo that appeared is counted for the banner.
    func handleChanges(_ names: [String], generation mine: Int? = nil) {
        guard let folder, mine == nil || mine == generation, content == .photos else { return }
        // A folder that is gone (card pulled, share dropped, folder deleted) reports every file as removed. That is
        // not the photographer deleting photos: the list and its decisions stay as they are, so a retry or
        // "Save Decisions To…" can still use them (M-11). Without this the report empties the list, and the
        // decision of a write that has just failed, or a saved one whose sidecar "disappeared", is lost.
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        var bySidecarName: [String: [URL]] = [:]
        var known = Set<URL>()
        for photo in photos {
            known.insert(photo.url)
            for style in SidecarNaming.allCases {
                bySidecarName[style.fileName(for: photo.name).lowercased(), default: []].append(photo.url)
            }
        }
        var reread = Set<URL>()
        var gone = Set<URL>()
        for name in names where !name.hasPrefix(".") {
            let url = folder.appendingPathComponent(name)
            let ext = url.pathExtension.lowercased()
            if ext == "xmp" {
                guard !writer.isOwnWrite(url), let affected = bySidecarName[name.lowercased()] else { continue }
                reread.formUnion(affected)
            } else if let format = PhotoFormat(pathExtension: ext) {
                let exists = FileManager.default.fileExists(atPath: url.path)
                if let index = photos.firstIndex(where: { $0.companion?.url.lastPathComponent == name }) {
                    // The JPEG of a pair: if it went away the frame is the RAW alone; it never counts as a new file.
                    if !exists { photos[index].companion = nil }
                } else if let photo = photos.first(where: { $0.url.lastPathComponent == name }) {
                    if !exists { gone.insert(photo.url) }
                    else if format.hasEmbeddedXMP, photo.sidecar.file == nil { reread.insert(photo.url) }
                } else if exists {
                    newFiles.insert(name)
                } else {
                    newFiles.remove(name)
                }
            }
        }
        if !gone.isEmpty { remove(gone) }
        reread.subtract(gone)
        if !reread.isEmpty { reloadSidecars(of: Array(reread), generation: generation) }
    }

    private func remove(_ urls: Set<URL>) {
        let oldIndex = currentIndex ?? 0
        photos.removeAll { urls.contains($0.url) }
        listEpoch &+= 1
        let shown = visible
        selection.retain(shown)
        if photos.isEmpty {
            currentURL = nil
            content = .empty(hasSubfolderPhotos: false)
        } else if let currentURL, urls.contains(currentURL) || !shown.contains(where: { $0.url == currentURL }) {
            self.currentURL = shown.isEmpty ? nil : shown[min(oldIndex, shown.count - 1)].url
        }
    }

    private func reloadSidecars(of urls: [URL], generation mine: Int) {
        guard let folder else { return }
        let naming = sidecarNaming
        let targets = photos.filter { urls.contains($0.url) }.map { (url: $0.url, format: $0.format) }
        Task { [weak self] in
            let results = await Task.detached { () -> [(URL, SidecarReadResult)] in
                let index = SidecarIndex(folder: folder)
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
        for (url, result) in results {
            guard let i = photos.firstIndex(where: { $0.url == url }) else { continue }
            var (info, decision) = SidecarInfo.resolve(result)
            // A sidecar that cannot be parsed keeps what is on screen; the problem stops further writes (M-08/Q3).
            let fresh = decision ?? (info.problem != nil ? photos[i].decision : .none)
            let target = photos[i].sidecar.file ?? primaryURL(for: photos[i])
            info.unsaved = photos[i].sidecar.unsaved
            if photos[i].sidecar.unsaved || target.map(writer.hasPendingWrite(for:)) == true {
                // Our change is still queued and is the user's latest intent: it stays, and its write patches
                // our properties onto this fresh file (M-10/Q2).
                if fresh != photos[i].decision {
                    info.overwrittenOutsideChange = "Replaced a change made outside Oxys (\(fresh.summary))"
                }
                info.labelPreservation = photos[i].sidecar.labelPreservation
                photos[i].sidecar = info
                continue
            }
            photos[i].decision = fresh
            photos[i].sidecar = info
        }
    }

    public var currentIndex: Int? {
        guard let currentURL else { return nil }
        return visible.firstIndex { $0.url == currentURL }
    }

    /// Every file Reveal in Finder selects: each target frame's RAW and, for a pair, its JPEG (V-10/Q5).
    public var revealURLs: [URL] {
        let targets = cullTargets
        let byURL = Dictionary(photos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return targets.flatMap { byURL[$0]?.files ?? [$0] }
    }

    /// Flushes pending sidecar writes and returns every file on disk belonging to `targets`:
    /// each photo's original, its paired companion (when paired), and any existing `.xmp` sidecars.
    public func transferURLs(for targets: [URL]) -> [URL] {
        guard !targets.isEmpty else { return [] }
        flushSidecarWrites()
        let index = folder.map(SidecarIndex.init(folder:))
        return OriginalTransfer.urls(for: targets, photos: photos, sidecarIndex: index, sidecarNaming: sidecarNaming)
    }

    public func decision(for url: URL) -> Decision? {
        photos.first { $0.url == url }?.decision
    }

    public var currentPhoto: Photo? { currentIndex.map { visible[$0] } }

    // MARK: bursts

    /// True when photo stacking is turned on.
    public var isBurstGroupingEnabled: Bool { stackRule.isEnabled }

    /// Multi-frame stack membership keyed by photo URL, computed over the full folder in capture-time order.
    /// Cached across decision edits; recomputed only when the folder's photo list/capture times or `stackRule` change.
    public var burstMembers: [URL: BurstMember] {
        let all = photos
        let rule = stackRule
        guard rule.isEnabled else { return [:] }
        if let cache = burstCache, cache.epoch == listEpoch, cache.rule == rule { return cache.members }
        let computed = BurstGrouping.members(in: all, rule: rule)
        burstCache = (listEpoch, rule, computed)
        return computed
    }

    /// The burst membership of `url`, or nil when burst grouping is off or the photo is not part of a multi-frame burst.
    public func burstMember(for url: URL) -> BurstMember? { burstMembers[url] }

    /// The active photo's burst membership, if any.
    public var currentBurstMember: BurstMember? { currentURL.flatMap { burstMember(for: $0) } }

    /// Visual burst connection marks for `displayed`. Empty (all nil) when burst grouping is off or not sorted by capture time.
    public func burstMarks(for displayed: [Photo]) -> [BurstMark?] {
        guard stackRule.isEnabled, filter.sortKey == .captureTime else { return Array(repeating: nil, count: displayed.count) }
        return BurstGrouping.marks(for: displayed, members: burstMembers)
    }

    /// True when bursts can be grouped and collapsed in Grid.
    public var canCollapseBursts: Bool { stackRule.isEnabled && filter.sortKey == .captureTime }

    /// Grid cells after folding collapsed multi-frame bursts into their cover photo.
    public var gridEntries: [BurstGridEntry] {
        let shown = visible
        guard canCollapseBursts else { return shown.map { BurstGridEntry(photo: $0, burst: nil) } }
        return BurstGrouping.gridEntries(from: shown, members: burstMembers, expansion: burstExpansion)
    }

    /// Multi-frame burst IDs currently visible in Grid.
    public var visibleBurstIDs: Set<Int> {
        guard canCollapseBursts else { return [] }
        return Set(gridEntries.compactMap { $0.burst?.burstID })
    }

    /// True when every visible burst in Grid is collapsed (or default mode is collapsed when no bursts exist).
    public var areAllBurstsCollapsed: Bool {
        burstExpansion.areAllCollapsed(in: visibleBurstIDs)
    }

    /// Index in `gridEntries` for `url`, matching either a visible cell or a hidden frame inside a collapsed stack.
    public func gridIndex(for url: URL) -> Int? {
        gridEntries.firstIndex { $0.contains(url) }
    }

    /// The active photo's cell index in Grid.
    public var currentGridIndex: Int? {
        currentURL.flatMap { gridIndex(for: $0) }
    }

    /// All visible photos in the active photo's burst, for Loupe's burst mini-filmstrip.
    public var currentBurstPhotos: [Photo] {
        guard canCollapseBursts, let currentURL else { return [] }
        return BurstGrouping.burstPhotos(for: currentURL, in: visible, members: burstMembers)
    }

    /// Returns collapsed burst IDs represented by any URL in `urls`.
    public func collapsedBurstIDs(for urls: [URL]) -> Set<Int> {
        guard canCollapseBursts, !urls.isEmpty else { return [] }
        let targetSet = Set(urls)
        var ids = Set<Int>()
        for entry in gridEntries {
            if case .collapsed(let burstID, _, let members) = entry.burst,
               targetSet.contains(entry.photo.url) || members.contains(where: { targetSet.contains($0) }) {
                ids.insert(burstID)
            }
        }
        return ids
    }

    /// Toggles a single burst between collapsed and expanded in Grid.
    public func toggleBurst(_ burstID: Int) {
        burstExpansion.toggle(burstID)
        normalizeSelectionForCollapsedBursts()
    }

    /// Expands the given burst IDs inline in Grid.
    public func expandBursts(_ burstIDs: Set<Int>) {
        guard !burstIDs.isEmpty else { return }
        for id in burstIDs { burstExpansion.setExpanded(id) }
    }

    /// Switches all bursts between collapsed and expanded, returning the new default mode.
    @discardableResult
    public func toggleAllBursts() -> BurstExpansionState.DefaultMode {
        let mode = burstExpansion.toggleAll(in: visibleBurstIDs)
        normalizeSelectionForCollapsedBursts()
        return mode
    }

    private func normalizeSelectionForCollapsedBursts() {
        let entries = gridEntries
        let shownPhotos = entries.map(\.photo)
        selection.retain(shownPhotos)
        if let currentURL, let entry = entries.first(where: { $0.contains(currentURL) }), entry.photo.url != currentURL {
            self.currentURL = entry.photo.url
        }
    }

    /// Moves the active photo across `gridEntries` (skipping hidden frames inside collapsed stacks).
    @discardableResult
    public func moveInGrid(_ step: Step) -> Bool {
        let entries = gridEntries
        guard !entries.isEmpty else { return false }
        let from = currentGridIndex ?? 0
        let to = switch step {
        case .next: min(from + 1, entries.count - 1)
        case .previous: max(from - 1, 0)
        case .first: 0
        case .last: entries.count - 1
        }
        let targetURL = entries[to].photo.url
        guard targetURL != currentURL else { return false }
        currentURL = targetURL
        return true
    }

    /// Makes the Grid cell at `index` active.
    @discardableResult
    public func setCurrentInGrid(index: Int) -> Bool {
        let entries = gridEntries
        guard entries.indices.contains(index) else { return false }
        let targetURL = entries[index].photo.url
        guard targetURL != currentURL else { return false }
        currentURL = targetURL
        return true
    }

    /// Extends the Grid selection to `index` in `gridEntries`.
    public func extendSelectionInGrid(toIndex index: Int) {
        let shown = gridEntries.map(\.photo)
        guard shown.indices.contains(index) else { return }
        selection.extend(to: shown[index].url, from: currentURL, in: shown)
        currentURL = shown[index].url
    }

    /// Handles a Grid click across `gridEntries` so range selection never selects hidden frames inside collapsed bursts.
    public func clickInGrid(_ url: URL, mode: ClickMode) {
        let shown = gridEntries.map(\.photo)
        guard shown.contains(where: { $0.url == url }) else { return }
        switch mode {
        case .replace: selection.select(only: url)
        case .toggle: selection.toggle(url)
        case .range: selection.extend(to: url, from: currentURL, in: shown)
        }
        currentURL = url
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) burst in Grid, including collapsed stacks.
    @discardableResult
    public func moveBurstInGrid(direction: Int) -> Bool {
        guard canCollapseBursts else { return false }
        let entries = gridEntries
        guard !entries.isEmpty else { return false }
        let from = currentGridIndex ?? 0
        let to = BurstGrouping.stepInGrid(entries: entries, current: from, direction: direction)
        let targetURL = entries[to].photo.url
        guard targetURL != currentURL else { return false }
        currentURL = targetURL
        return true
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) burst run in `visible`.
    /// Returns whether the current photo changed.
    @discardableResult
    public func moveBurst(direction: Int) -> Bool {
        guard stackRule.isEnabled, filter.sortKey == .captureTime else { return false }
        let shown = visible
        guard !shown.isEmpty else { return false }
        let from = currentIndex ?? 0
        let to = BurstGrouping.step(in: shown, current: from, direction: direction, members: burstMembers)
        guard to != from || currentURL == nil else { return false }
        currentURL = shown[to].url
        return true
    }

    /// Rejects every other unstarred, unrejected frame in the same burst as `url` (or `currentURL` when nil) as one
    /// atomic undo step. Existing star ratings (1–5) on sibling frames are preserved.
    @discardableResult
    public func rejectRestOfBurst(keeping url: URL? = nil) -> RejectRestResult {
        guard let keeper = url ?? currentURL else { return .empty }
        return rejectRestOfBurst(keeping: [keeper])
    }

    /// Computes what `rejectRestOfBurst(keeping:)` would reject without mutating decisions.
    public func planRejectRestOfBurst(keeping keepers: Set<URL>) -> RejectRestResult {
        guard stackRule.isEnabled, !keepers.isEmpty else { return .empty }
        return BurstGrouping.rejectRest(keeping: keepers, in: photos, members: burstMembers)
    }

    /// Rejects every other unstarred, unrejected frame in the stack(s) touched by `keepers` as one atomic undo step.
    /// Every photo in `keepers` and every sibling with a star rating (1–5) is preserved.
    @discardableResult
    public func rejectRestOfBurst(keeping keepers: Set<URL>) -> RejectRestResult {
        guard stackRule.isEnabled, !keepers.isEmpty else { return .empty }
        let result = BurstGrouping.rejectRest(keeping: keepers, in: photos, members: burstMembers)
        guard !result.rejected.isEmpty else { return result }
        var changes: [DecisionChange] = []
        changes.reserveCapacity(result.rejected.count)
        for target in result.rejected {
            guard let index = position(of: target) else { continue }
            let before = photos[index].decision
            let after = Decision(rating: .rejected, label: before.label)
            guard after != before else { continue }
            let preservation = photos[index].sidecar.labelPreservation
            photos[index].decision = after
            changes.append(DecisionChange(url: target, before: before, after: after,
                                          labelPreservationBefore: preservation,
                                          labelPreservationAfter: preservation))
            persist(at: index)
        }
        undoStack.record(UndoStep(name: "Reject Rest of Stack", changes: changes))
        return result
    }

    public enum Step: Sendable { case next, previous, first, last }

    /// Moves the current photo. Stops at either end (no wrap-around). Returns whether the photo changed.
    @discardableResult
    public func move(_ step: Step) -> Bool {
        let shown = visible
        guard !shown.isEmpty else { return false }
        let from = currentIndex ?? 0
        let to = switch step {
        case .next: min(from + 1, shown.count - 1)
        case .previous: max(from - 1, 0)
        case .first: 0
        case .last: shown.count - 1
        }
        guard to != from || currentURL == nil else { return false }
        currentURL = shown[to].url
        return true
    }

    /// Makes the photo at `url` the current one (a click in Grid, an arrow key). Ignored for a URL not in the folder.
    @discardableResult
    public func setCurrent(_ url: URL) -> Bool {
        guard url != currentURL, visible.contains(where: { $0.url == url }) else { return false }
        currentURL = url
        return true
    }

    /// Makes the photo at `index` the current one. Ignored outside the list.
    @discardableResult
    public func setCurrent(index: Int) -> Bool {
        let shown = visible
        guard shown.indices.contains(index) else { return false }
        return setCurrent(shown[index].url)
    }

    /// Focuses and selects existing photos by filename on an already-open folder, clearing any narrowing filter if needed.
    /// Returns `false` if any requested name is absent from `photos` so the caller can rescan.
    public func focus(names: [String]) -> Bool {
        guard content == .photos, !names.isEmpty else { return false }
        guard names.allSatisfy({ !OpenTarget.matchPhotos([$0], in: photos).isEmpty }) else { return false }
        let matched = OpenTarget.matchPhotos(names, in: photos)
        guard !matched.isEmpty else { return false }
        if filter.isNarrowing {
            let shown = Set(visible.map(\.url))
            if !matched.allSatisfy({ shown.contains($0) }) {
                updateFilter { $0.isOn = false }
            }
        }
        currentURL = matched[0]
        selection = Selection(urls: Set(matched), anchor: matched[0])
        return true
    }

    // MARK: selection (M-19)

    public enum ClickMode: Sendable { case replace, toggle, range }

    /// The photos a cull key acts on in Grid: the selection in screen order, or the current photo alone when
    /// nothing is selected (G-5). Loupe and Compare always use the current photo.
    public var cullTargets: [URL] {
        selection.isEmpty ? currentURL.map { [$0] } ?? [] : visible.filter { selection.contains($0.url) }.map(\.url)
    }

    public func selectAll() { selection.selectAll(visible) }
    public func selectNone() { selection.removeAll() }
    public func invertSelection() { selection.invert(visible) }
    public func select(matching criteria: SelectionCriteria) { selection.select(matching: criteria, in: visible) }

    /// `/`: takes the current photo out of the selection.
    public func deselectCurrent() {
        if let currentURL { selection.deselect(currentURL) }
    }

    /// A click in Grid: `.replace` selects only that photo, `.toggle` (`⌘`) flips it, `.range` (`⇧`) selects
    /// from the last anchor. The clicked photo becomes the current one.
    public func click(_ url: URL, mode: ClickMode) {
        let shown = visible
        guard shown.contains(where: { $0.url == url }) else { return }
        switch mode {
        case .replace: selection.select(only: url)
        case .toggle: selection.toggle(url)
        case .range: selection.extend(to: url, from: currentURL, in: shown)
        }
        currentURL = url
    }

    /// `⇧`-arrow: moves the current photo to `index` and selects the range from the anchor to it.
    public func extendSelection(toIndex index: Int) {
        let shown = visible
        guard shown.indices.contains(index) else { return }
        selection.extend(to: shown[index].url, from: currentURL, in: shown)
        currentURL = shown[index].url
    }

    // MARK: filter and sort (M-20)

    /// Changes the filter or sort. Selected photos the filter now hides are dropped from the selection, so
    /// what a cull key reaches is what is on screen (M-19/Q1). The current photo, if hidden, moves to the
    /// nearest shown one at or after it, else the last.
    public func updateFilter(_ change: (inout PhotoFilter) -> Void) {
        var next = filter
        change(&next)
        guard next != filter else { return }
        filter = next
        // Without the keep-current rule: a filter the current photo fails moves the current photo (G-6 is
        // about decisions, not about the photographer changing the filter).
        let shown = next.apply(to: photos)
        selection.retain(shown)
        if let currentURL, !shown.contains(where: { $0.url == currentURL }) {
            self.currentURL = nearestShown(to: currentURL, in: shown)
        } else if currentURL == nil {
            currentURL = shown.first?.url
        }
    }

    /// ⌘L.
    public func toggleFilter() { updateFilter { $0.isOn.toggle() } }

    /// The shown photo that follows `url` in the full list, else the one before it, else nil.
    private func nearestShown(to url: URL, in shown: [Photo]) -> URL? {
        guard let from = photos.firstIndex(where: { $0.url == url }) else { return shown.first?.url }
        let ids = Set(shown.map(\.url))
        if let after = photos[from...].first(where: { ids.contains($0.url) }) { return after.url }
        return photos[..<from].last(where: { ids.contains($0.url) })?.url
    }

    /// Records what the preview reader found for `url`. Ignored if the photo is no longer in the folder.
    public func setPreview(_ info: PreviewInfo, for url: URL) {
        guard let index = photos.firstIndex(where: { $0.url == url }) else { return }
        photos[index].preview = info
    }

    /// Applies a cull key to the photo at `url` (the current one when nil). Returns the new decision, or nil
    /// when the photo is not in the folder.
    @discardableResult
    public func apply(_ action: CullAction, to url: URL? = nil) -> Decision? {
        guard let url = url ?? currentURL else { return nil }
        return apply(action, toAll: [url])
    }

    /// Applies a cull key to several photos as one undo step (G-5). Returns the first photo's new decision, or
    /// nil when none of them is in the folder.
    @discardableResult
    public func apply(_ action: CullAction, toAll urls: [URL]) -> Decision? {
        var changes: [DecisionChange] = []
        var first: Decision?
        var name = ""
        for url in urls {
            guard let index = photos.firstIndex(where: { $0.url == url }) else { continue }
            let before = photos[index].decision
            let decision = action.applied(to: before)
            first = first ?? decision
            guard decision != before else { continue }
            let preservationBefore = photos[index].sidecar.labelPreservation
            if decision.label != before.label { photos[index].sidecar.labelPreservation = .managed }
            photos[index].decision = decision
            changes.append(DecisionChange(url: url, before: before, after: decision,
                                          labelPreservationBefore: preservationBefore,
                                          labelPreservationAfter: photos[index].sidecar.labelPreservation))
            if name.isEmpty { name = action.undoName(from: before, to: decision) }
            persist(at: index)
        }
        undoStack.record(UndoStep(name: name, changes: changes))
        return first
    }

    // MARK: undo and redo

    public var undoName: String? { undoStack.undoName }
    public var redoName: String? { undoStack.redoName }

    /// Takes back the last action, saves the restored decisions, and moves to the photo it changed so the
    /// photographer sees it (M-09/Q2). Returns that photo's URL, or nil when there was nothing to undo.
    @discardableResult
    public func undo() -> URL? {
        guard let step = undoStack.popUndo() else { return nil }
        return restore(step, forward: false)
    }

    @discardableResult
    public func redo() -> URL? {
        guard let step = undoStack.popRedo() else { return nil }
        return restore(step, forward: true)
    }

    private func restore(_ step: UndoStep, forward: Bool) -> URL? {
        var shown: URL?
        for change in step.changes {
            guard let index = photos.firstIndex(where: { $0.url == change.url }) else { continue }
            let decision = forward ? change.after : change.before
            photos[index].decision = decision
            photos[index].sidecar.labelPreservation = forward ? change.labelPreservationAfter : change.labelPreservationBefore
            persist(at: index, restoring: true)
            shown = shown ?? change.url
        }
        if let shown { currentURL = shown }
        return shown
    }

    /// Where the next write for `photo` goes: the sidecar it has, else the configured naming style's file (M-18).
    public func sidecarTarget(for photo: Photo) -> URL? { photo.sidecar.file ?? primaryURL(for: photo) }

    private func primaryURL(for photo: Photo) -> URL? {
        folder?.appendingPathComponent(sidecarNaming.fileName(for: photo.name))
    }

    private func sidecarEdit(for photo: Photo) -> SidecarEdit {
        let label: SidecarEdit.LabelChange = switch photo.sidecar.labelPreservation {
        case .managed:
            photo.decision.label.map { .set($0.name) } ?? .remove
        case .unknown, .photoMechanicColorClass:
            .keep
        }
        return SidecarEdit(rating: photo.decision.rating, label: label)
    }

    /// Queues the photo's decision for its sidecar. Never blocks: the write happens off the main thread.
    private func persist(at index: Int, restoring: Bool = false) {
        guard let folder else { return }
        let photo = photos[index]
        // M-08/Q3: a sidecar we could not parse is never overwritten; the decision stays in memory.
        guard photo.sidecar.problem == nil else { setUnsaved(true, at: index); return }
        let primary = photo.sidecar.file ?? folder.appendingPathComponent(sidecarNaming.fileName(for: photo.name))
        // Before the sidecar read reaches this photo an existing file under the other style is not known yet.
        let fallback = photo.sidecar.isRead ? nil : folder.appendingPathComponent(sidecarNaming.other.fileName(for: photo.name))
        writer.submit(sidecarEdit(for: photo),
                      to: SidecarTarget(primary: primary, fallback: fallback),
                      // Back to "nothing decided": a sidecar we created for this photo goes away again (M-09/Q1).
                      removeIfCreatedByUs: restoring && photo.decision.isUndecided && photo.sidecar.labelPreservation == .managed)
        // With `name.ext.xmp` naming the JPEG of a pair has a sidecar of its own, and Lightroom reads that one (V-10/Q1).
        // With `name.xmp` both files share the RAW's sidecar, so there is nothing more to write.
        if let companion = photo.companion, sidecarNaming == .fullName {
            let target = folder.appendingPathComponent(SidecarNaming.fullName.fileName(for: companion.url.lastPathComponent))
            writer.submit(sidecarEdit(for: photo), to: SidecarTarget(primary: target),
                          removeIfCreatedByUs: restoring && photo.decision.isUndecided && photo.sidecar.labelPreservation == .managed)
        }
        if photo.sidecar.file == nil, photo.sidecar.isRead { photos[index].sidecar.markWritten(file: primary) }
    }
}
