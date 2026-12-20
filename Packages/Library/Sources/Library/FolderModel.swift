import Diagnostics
import Foundation
import Observation
import Sidecar

/// A view's open folder(s): aggregates one or more shared live `FolderSource` instances,
/// along with view-local filter, sort, selection, and undo history.
@MainActor @Observable
public final class FolderModel {
    public enum Content: Equatable {
        case none
        case opening(URL)
        case photos
        case empty(hasSubfolderPhotos: Bool)
        case failed(String)
    }

    public let registry: FolderSourceRegistry
    public private(set) var sources: [FolderSource] = [] {
        didSet {
            if let cache = folderLabelsCache, !matchesCachedSources(cache.ids) {
                folderLabelsCache = nil
            }
        }
    }

    /// Ordered directory URLs currently backing this view.
    public var folders: [URL] { sources.map(\.url) }
    /// Primary folder URL (first open folder), preserved for single-folder callers.
    public var folder: URL? { folders.first }

    /// Diff-token labels for the current `sources`, cached until source identity, count, or order changes.
    public var folderLabels: [URL: String] {
        let currentSources = sources
        guard !currentSources.isEmpty else { return [:] }
        if let cache = folderLabelsCache {
            return cache.labels
        }
        let mapped = Perf.measure(.folderLabels) {
            Self.buildFolderLabels(for: currentSources)
        }
        folderLabelsBuildCount &+= 1
        folderLabelsCache = (ids: currentSources.map(ObjectIdentifier.init), labels: mapped)
        return mapped
    }

    private func matchesCachedSources(_ ids: [ObjectIdentifier]) -> Bool {
        guard ids.count == sources.count else { return false }
        for index in sources.indices where ObjectIdentifier(sources[index]) != ids[index] {
            return false
        }
        return true
    }

    private static func buildFolderLabels(for currentSources: [FolderSource]) -> [URL: String] {
        let base = FolderLabeler.labels(for: currentSources.map(\.canonicalURL))
        var mapped = base
        mapped.reserveCapacity(base.count + currentSources.count * 4)
        for source in currentSources {
            let label = base[source.canonicalURL] ?? source.url.lastPathComponent
            mapped[source.url] = label
            let standardized = source.url.standardizedFileURL
            if standardized != source.url {
                mapped[standardized] = label
            }
            mapped[URL(fileURLWithPath: standardized.path, isDirectory: !standardized.hasDirectoryPath)] = label
            if let firstPhoto = source.photos.first {
                let rawDir = firstPhoto.url.deletingLastPathComponent()
                mapped[rawDir] = label
                let standardizedDir = rawDir.standardizedFileURL
                if standardizedDir != rawDir {
                    mapped[standardizedDir] = label
                }
            }
        }
        return mapped
    }

    private func registerScannedFolderAliasesIfCached() {
        guard var cache = folderLabelsCache else { return }
        var updated = false
        for source in sources {
            guard let firstPhoto = source.photos.first else { continue }
            let rawDir = firstPhoto.url.deletingLastPathComponent()
            guard cache.labels[rawDir] == nil else { continue }
            let label = cache.labels[source.canonicalURL] ?? source.url.lastPathComponent
            cache.labels[rawDir] = label
            let standardizedDir = rawDir.standardizedFileURL
            if standardizedDir != rawDir {
                cache.labels[standardizedDir] = label
            }
            updated = true
        }
        if updated {
            folderLabelsCache = cache
        }
    }

    /// Short label for `photo`'s source folder within this view.
    public func folderLabel(for photo: Photo) -> String {
        let dir = photo.url.deletingLastPathComponent()
        let labels = folderLabels
        if let label = labels[dir] {
            return label
        }
        let standardized = dir.standardizedFileURL
        return labels[standardized] ?? standardized.lastPathComponent
    }

    /// Window and tab title derived from open folders and their diff-token labels.
    public var displayTitle: String {
        let currentSources = sources
        switch currentSources.count {
        case 0:
            return "Oxys"
        case 1:
            return currentSources[0].url.lastPathComponent
        case 2:
            let labels = folderLabels
            let first = labels[currentSources[0].url] ?? currentSources[0].url.lastPathComponent
            let second = labels[currentSources[1].url] ?? currentSources[1].url.lastPathComponent
            return "\(first) + \(second)"
        default:
            let labels = folderLabels
            let first = labels[currentSources[0].url] ?? currentSources[0].url.lastPathComponent
            let second = labels[currentSources[1].url] ?? currentSources[1].url.lastPathComponent
            return "\(first), \(second) +\(currentSources.count - 2)"
        }
    }

    /// Every photo across all open sources, in capture-time order. Decisions and sidecars are kept here;
    /// what the photographer sees and moves through is `visible`.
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
    public private(set) var livePhotoPairs: [URL: LivePhotoPair] = [:] {
        didSet { livePhotoPairsEpoch &+= 1 }
    }
    public private(set) var splitLivePhotoStills: Set<URL> = []
    public private(set) var splitLivePhotoPairs: [URL: LivePhotoPair] = [:]
    public private(set) var isResolvingLivePhotos = false

    /// Returns the Live Photo pair for either the still URL or the paired MOV URL.
    public func livePhotoPair(for url: URL) -> LivePhotoPair? {
        if let direct = livePhotoPairs[url] { return direct }
        guard let stillURL = stillURLByVideoURL[url] else { return nil }
        return livePhotoPairs[stillURL]
    }

    /// The configured naming style (PRD "Sidecar naming"). Reads fall back to the other style.
    public var sidecarNaming: SidecarNaming = .stem {
        didSet {
            for source in sources { source.sidecarNaming = sidecarNaming }
        }
    }

    /// Whether a RAW and its camera JPEG or HEIC are one frame (V-10). Takes effect when the folder is read again.
    public var pairsRawAndJpeg = true {
        didSet {
            for source in sources { source.pairsRawAndJpeg = pairsRawAndJpeg }
        }
    }

    /// Grouping rule for stacking photos by capture time (`.off` disables stacking).
    public var stackRule: StackRule = .defaultRule

    /// Whether bursts group across all open folders or stay within each folder.
    public var burstScope: BurstScope = .acrossFolders

    /// Collapsed/expanded state for bursts in Grid.
    public var burstExpansion = BurstExpansionState() {
        didSet {
            if burstExpansion != oldValue {
                burstExpansionEpoch &+= 1
            }
        }
    }

    /// Collapsed/expanded state for Live Photo pairs in Grid (ADR-018, B-35).
    public var livePhotoExpansion = LivePhotoExpansionState() {
        didSet {
            if livePhotoExpansion != oldValue {
                livePhotoExpansionEpoch &+= 1
            }
        }
    }

    /// The filter and sort bar's settings (M-20).
    public private(set) var filter = PhotoFilter() { didSet { visibleVersion &+= 1 } }

    /// Active visual similarity groups displayed in Grid, Loupe, and Compare (`ADR-020`).
    /// When non-nil, `visible` projects these groups in order instead of `filteredVisible`.
    public private(set) var similarityGroups: [SimilarityGroup]? {
        didSet {
            similarityEpoch &+= 1
            visibleVersion &+= 1
        }
    }

    public var isSimilarityActive: Bool { similarityGroups != nil }

    /// Active similarity groups filtered to photos currently present in `photos`.
    public var activeSimilarityGroups: [SimilarityGroup]? {
        guard let groups = similarityGroups else { return nil }
        if let cache = activeSimilarityGroupsCache,
           cache.listEpoch == listEpoch,
           cache.similarityEpoch == similarityEpoch {
            return cache.groups
        }
        let filtered: [SimilarityGroup] = groups.compactMap { group in
            let present = group.memberURLs.filter { position(of: $0) != nil }
            guard !present.isEmpty else { return nil }
            if present.count == group.memberURLs.count { return group }
            return SimilarityGroup(
                id: group.id,
                anchorURL: present.contains(group.anchorURL) ? group.anchorURL : present[0],
                memberURLs: present,
                minSimilarity: group.minSimilarity
            )
        }
        activeSimilarityGroupsCache = (listEpoch, similarityEpoch, filtered)
        return filtered
    }

    private struct GridProjectionKey: Equatable {
        let listEpoch: Int
        let visibleVersion: Int
        let effectiveKeeping: URL?
        let stackRule: StackRule
        let burstScope: BurstScope
        let burstExpansionEpoch: Int
        let livePhotoPairsEpoch: Int
        let livePhotoExpansionEpoch: Int
        let similarityEpoch: Int
    }

    @ObservationIgnored private var visibleVersion = 0
    @ObservationIgnored private var similarityEpoch = 0
    @ObservationIgnored private var activeSimilarityGroupsCache: (listEpoch: Int, similarityEpoch: Int, groups: [SimilarityGroup])?
    @ObservationIgnored private var visibleCache: (version: Int, keeping: URL?, photos: [Photo], indexByURL: [URL: Int]?)?
    @ObservationIgnored internal private(set) var visibleBuildCount = 0
    @ObservationIgnored private var burstCache: (epoch: Int, rule: StackRule, scope: BurstScope, members: [URL: BurstMember])?
    @ObservationIgnored private var burstExpansionEpoch = 0
    @ObservationIgnored private var livePhotoPairsEpoch = 0
    @ObservationIgnored private var livePhotoExpansionEpoch = 0
    @ObservationIgnored private var gridProjectionRevision = 0
    @ObservationIgnored private var gridProjectionCache: (key: GridProjectionKey, snapshot: GridProjectionSnapshot)?
    @ObservationIgnored internal private(set) var gridProjectionBuildCount = 0
    @ObservationIgnored private var videoCountCache: (epoch: Int, count: Int)?
    @ObservationIgnored internal private(set) var videoCountBuildCount = 0
    @ObservationIgnored private var folderLabelsCache: (ids: [ObjectIdentifier], labels: [URL: String])?
    @ObservationIgnored internal private(set) var folderLabelsBuildCount = 0

    /// Total video count in `photos`, cached with `listEpoch`.
    public var videoCount: Int {
        let all = photos
        if let cache = videoCountCache, cache.epoch == listEpoch {
            return cache.count
        }
        let count = all.reduce(0) { $0 + ($1.isVideo ? 1 : 0) }
        videoCountCache = (listEpoch, count)
        videoCountBuildCount &+= 1
        return count
    }

    private func effectiveKeepingURL(for currentFilter: PhotoFilter) -> URL? {
        guard !isSimilarityActive else { return nil }
        guard currentFilter.isNarrowing, let currentURL else { return nil }
        guard let index = position(of: currentURL) else { return nil }
        return currentFilter.matches(photos[index]) ? nil : currentURL
    }

    private func visibleIndex(of url: URL) -> Int? {
        _ = photos
        let currentFilter = filter
        if !isSimilarityActive && !currentFilter.isNarrowing && currentFilter.isDefaultSort {
            return position(of: url)
        }
        _ = visible
        guard var cache = visibleCache else { return nil }
        if cache.indexByURL == nil {
            var map: [URL: Int] = [:]
            map.reserveCapacity(cache.photos.count)
            for (index, photo) in cache.photos.enumerated() where map[photo.url] == nil {
                map[photo.url] = index
            }
            cache.indexByURL = map
            visibleCache = cache
        }
        return cache.indexByURL?[url]
    }

    /// Photos passing the active filter and sort, ignoring any active similarity session snapshot.
    public var filteredVisible: [Photo] {
        let all = photos
        let currentFilter = filter
        guard currentFilter.isNarrowing || !currentFilter.isDefaultSort else { return all }
        let keeping = effectiveKeepingURL(for: currentFilter)
        if !isSimilarityActive, let cache = visibleCache, cache.version == visibleVersion, cache.keeping == keeping {
            return cache.photos
        }
        let labels = currentFilter.sortKey.usesFolderLabels ? folderLabels : [:]
        let result = currentFilter.apply(to: all, keeping: keeping, folderLabels: labels)
        if !isSimilarityActive {
            visibleCache = (visibleVersion, keeping, result, nil)
            visibleBuildCount &+= 1
        }
        return result
    }

    /// The photos that pass the filter, in the chosen order: what Grid shows and what the arrow keys walk. The
    /// current photo stays in the list after a decision takes it out of the filter, until it stops being
    /// current, so the view never jumps under the photographer's fingers (G-6).
    /// When visual similarity groups are active, returns the frozen group members in group order.
    public var visible: [Photo] {
        if let groups = activeSimilarityGroups {
            // Register dependency on `photos` so `withObservationTracking` observes in-place decision updates on cache hits.
            _ = photos
            if let cache = visibleCache, cache.version == visibleVersion, cache.keeping == nil {
                return cache.photos
            }
            var result: [Photo] = []
            result.reserveCapacity(groups.reduce(0) { $0 + $1.memberURLs.count })
            for group in groups {
                for url in group.memberURLs {
                    if let photo = photo(for: url) {
                        result.append(photo)
                    }
                }
            }
            visibleCache = (visibleVersion, nil, result, nil)
            visibleBuildCount &+= 1
            return result
        }
        return filteredVisible
    }

    /// The photo Loupe shows. Tracked by URL so the capture-time re-sort cannot change which frame is current.
    public private(set) var currentURL: URL?

    /// The latest write that could not be completed (M-11 turns this into UI). Refusals, where the sidecar on
    /// disk cannot be patched safely, also mark the photo's `sidecar.problem`.
    public private(set) var lastWriteFailure: String?

    /// The selected photos in Grid (M-19), apart from the current one. Only photos in `photos` can be selected,
    /// so what hand-off acts on is exactly what is shown (M-19/Q1).
    public private(set) var selection = Selection()

    /// The selected photos in Loupe's Film Strip (B-38), kept separate from Grid `selection`.
    public private(set) var loupeSelection = Selection()

    /// What ⌘Z and ⇧⌘Z step through. Cleared when another folder opens (M-09/Q3).
    public private(set) var undoStack = UndoStack()

    /// Photo files that appeared in the open folder(s) after they were read (M-10/Q1).
    public private(set) var newFileCount = 0

    /// What the banner says (M-11). Failures win over the plain read-only notice.
    public enum Banner: Equatable, Sendable {
        case readOnly
        case writeFailed(String)
        case savedCopy(URL, count: Int)
    }

    /// True when at least one open folder (or its volume) cannot be written.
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
        sources.contains(where: \.hasUnsavedDecisions)
    }

    /// Retries failed writes and waits for them, for the quit prompt: a card that came back saves quietly.
    public func retryAndFlush() {
        for source in sources { source.retryAndFlush() }
    }

    private struct ContentIDCacheKey: Hashable, Sendable {
        let url: URL
        let fileSize: Int
        let modificationDate: Date
    }

    private typealias LivePhotoQueueItem = LivePhotoResolutionQueue<ContentIDCacheKey, PhotoFormat>.Item

    @ObservationIgnored public var onEmptyWithSubfolders: (([URL]) -> Void)?
    @ObservationIgnored private var injectedWriter: SidecarWriteQueue?
    @ObservationIgnored private var observerTokens: [(source: FolderSource, id: UUID)] = []
    @ObservationIgnored private var sourcesByFolder: [URL: FolderSource] = [:]
    @ObservationIgnored private var positionCache: [URL: Int] = [:]
    @ObservationIgnored private var positionCacheEpoch = -1
    @ObservationIgnored private var contentIdentifierCache: [ContentIDCacheKey: ContentIdentifier?] = [:]
    @ObservationIgnored private var stillURLByVideoURL: [URL: URL] = [:]
    @ObservationIgnored private var splitStillURLByVideoURL: [URL: URL] = [:]
    @ObservationIgnored private var listCoalescer = ListRebuildCoalescer()
    @ObservationIgnored private var listCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var livePhotoQueue = LivePhotoResolutionQueue<ContentIDCacheKey, PhotoFormat>()
    @ObservationIgnored private var livePhotoResolutionTask: Task<Void, Never>?
    @ObservationIgnored internal private(set) var rebuildPhotosCount = 0
    @ObservationIgnored internal private(set) var livePhotoWorkerStartCount = 0

    public init(registry: FolderSourceRegistry = FolderSourceRegistry(), writer: SidecarWriteQueue? = nil) {
        self.registry = registry
        self.injectedWriter = writer
    }

    /// Blocks until every decision made so far is on disk. Called on quit.
    public func flushSidecarWrites() {
        for source in sources { source.flushSidecarWrites() }
    }

    /// Stops the live FSEvents watchers; used by tests that drive `handleChanges` directly.
    func stopWatcher() {
        for source in sources { source.stopWatcher() }
    }

    /// Tries failed writes again (a card remounted, space freed) and looks at the folders' access once more.
    public func retryUnsaved() {
        for source in sources { source.retryUnsaved() }
    }

    /// Writes the sidecars of every unsaved decision into `destination` (same names), so nothing is lost when
    /// the photo folder cannot take them (M-11/Q1). Returns how many were written; the rest stay unsaved.
    @discardableResult
    public func saveUnsaved(to destination: URL) async -> Int {
        var saved = 0
        for source in sources {
            saved += await source.saveUnsaved(to: destination)
        }
        if saved > 0 {
            savedCopy = (destination, saved)
            isBannerDismissed = false
        }
        return saved
    }

    /// Replaces the open folder with one directory.
    public func open(_ url: URL, restoring session: SessionState? = nil, focusing focusedNames: [String] = []) {
        open([url], restoring: session, focusing: focusedNames)
    }

    /// Replaces the open view with one or more directories backed by shared live `FolderSource`s.
    public func open(_ urls: [URL], restoring session: SessionState? = nil, focusing focusedNames: [String] = []) {
        for entry in observerTokens {
            entry.source.removeObserver(entry.id)
        }
        observerTokens.removeAll(keepingCapacity: true)

        var seenCanonical = Set<URL>()
        var uniqueURLs: [URL] = []
        for url in urls {
            let canonical = FolderSourceRegistry.canonicalURL(for: url)
            if seenCanonical.insert(canonical).inserted {
                uniqueURLs.append(url)
            }
        }

        applyListCoalescerEvent(.reset)
        photos = []
        listEpoch &+= 1
        positionCache.removeAll(keepingCapacity: true)
        positionCacheEpoch = -1
        if livePhotoQueue.reset() {
            livePhotoResolutionTask?.cancel()
        }
        livePhotoResolutionTask = nil
        livePhotoPairs = [:]
        stillURLByVideoURL = [:]
        splitLivePhotoStills = []
        splitLivePhotoPairs = [:]
        splitStillURLByVideoURL = [:]
        isResolvingLivePhotos = false
        currentURL = nil
        selection.removeAll()
        loupeSelection.removeAll()
        undoStack.removeAll()
        filter = PhotoFilter()
        similarityGroups = nil
        burstExpansion.resetOverrides()
        livePhotoExpansion.resetOverrides()
        newFileCount = 0
        isReadOnly = false
        unsavedCount = 0
        lastWriteFailure = nil
        savedCopy = nil
        isBannerDismissed = false
        pendingSession = session
        earlyRestoreApplied = false
        pendingFocusNames = focusedNames
        focusApplied = false

        guard !uniqueURLs.isEmpty else {
            sources = []
            sourcesByFolder = [:]
            content = .none
            isReadingCaptureTimes = false
            isReadingSidecars = false
            return
        }

        content = .opening(uniqueURLs[0])

        let nextSources = uniqueURLs.map { url in
            registry.source(
                for: url,
                pairsRawAndJpeg: pairsRawAndJpeg,
                sidecarNaming: sidecarNaming,
                writer: uniqueURLs.count == 1 ? injectedWriter : nil
            )
        }
        sources = nextSources
        var map: [URL: FolderSource] = [:]
        for source in nextSources {
            source.sidecarNaming = sidecarNaming
            source.pairsRawAndJpeg = pairsRawAndJpeg
            map[source.url] = source
            map[source.url.standardizedFileURL] = source
            map[source.canonicalURL] = source
            map[source.canonicalURL.standardizedFileURL] = source
            let token = source.addObserver { [weak self, weak source] change in
                guard let self, let source else { return }
                self.handleSourceChange(change, from: source)
            }
            observerTokens.append((source, token))
        }
        sourcesByFolder = map

        applyListCoalescerEvent(.beginBatch)
        for source in nextSources {
            source.openIfNeeded()
        }
        applyListCoalescerEvent(.endBatch(currentLoadContext))
    }

    /// Drops one folder from a merged view without reloading surviving folders.
    @discardableResult
    public func removeFolder(_ url: URL) -> Bool {
        guard sources.count >= 2 else { return false }
        let targetCanonical = FolderSourceRegistry.canonicalURL(for: url)
        guard let sourceIndex = sources.firstIndex(where: { $0.canonicalURL == targetCanonical }) else {
            return false
        }
        let removedSource = sources.remove(at: sourceIndex)

        var keptTokens: [(source: FolderSource, id: UUID)] = []
        for entry in observerTokens {
            if entry.source === removedSource {
                entry.source.removeObserver(entry.id)
            } else {
                keptTokens.append(entry)
            }
        }
        observerTokens = keptTokens

        var map: [URL: FolderSource] = [:]
        for source in sources {
            map[source.url] = source
            map[source.url.standardizedFileURL] = source
            map[source.canonicalURL] = source
            map[source.canonicalURL.standardizedFileURL] = source
        }
        sourcesByFolder = map

        let removedURLs = Set(removedSource.photos.map(\.url))
        var nextFilter = filter
        nextFilter.folders = Set(nextFilter.folders.filter {
            FolderSourceRegistry.canonicalURL(for: $0) != targetCanonical
        })
        if sources.count == 1, nextFilter.sortKey == .folder || nextFilter.sortKey == .folderThenCaptureTime {
            nextFilter.sortKey = .captureTime
        }
        if nextFilter != filter {
            filter = nextFilter
        }
        similarityGroups = nil

        applyListCoalescerEvent(.forceFlush(removed: removedURLs))
        return true
    }

    /// Re-reads the open folder(s) from disk (the "reload" of the new-files banner).
    public func reload() {
        guard !sources.isEmpty else { return }
        let saved = sessionState(mode: "", withUnsaved: false)
        undoStack.removeAll()
        filter = PhotoFilter()
        similarityGroups = nil
        burstExpansion.resetOverrides()
        livePhotoExpansion.resetOverrides()
        savedCopy = nil
        isBannerDismissed = false
        pendingSession = saved
        earlyRestoreApplied = false
        pendingFocusNames = []
        focusApplied = false
        applyListCoalescerEvent(.reset)
        if livePhotoQueue.reset() {
            livePhotoResolutionTask?.cancel()
        }
        livePhotoResolutionTask = nil
        livePhotoPairs = [:]
        stillURLByVideoURL = [:]
        splitLivePhotoStills = []
        splitLivePhotoPairs = [:]
        splitStillURLByVideoURL = [:]
        isResolvingLivePhotos = false
        contentIdentifierCache.removeAll(keepingCapacity: true)
        applyListCoalescerEvent(.beginBatch)
        for source in sources {
            source.reload()
        }
        applyListCoalescerEvent(.endBatch(currentLoadContext))
    }

    // MARK: source synchronization

    private var currentLoadContext: ListRebuildCoalescer.LoadContext {
        var allScanned = true
        var anyReadingCaptureTimes = false
        for source in sources {
            switch source.state {
            case .idle, .opening:
                allScanned = false
            case .photos, .empty, .failed:
                break
            }
            if source.isReadingCaptureTimes {
                anyReadingCaptureTimes = true
            }
        }
        let allSettled = allScanned && !anyReadingCaptureTimes
        return ListRebuildCoalescer.LoadContext(
            sourceCount: sources.count,
            isMultiFolderLoading: sources.count > 1 && !allSettled,
            hasVisiblePhotos: !photos.isEmpty,
            allListWorkSettled: allSettled
        )
    }

    private func syncLoadingFlags() {
        isReadingCaptureTimes = sources.contains(where: \.isReadingCaptureTimes)
        isReadingSidecars = sources.contains(where: \.isReadingSidecars)
    }

    private func applyListCoalescerEvent(_ event: ListRebuildCoalescer.Event) {
        guard let effect = listCoalescer.handle(event) else {
            if !listCoalescer.isBatching {
                syncLoadingFlags()
            }
            return
        }
        switch effect {
        case .cancelTimer:
            listCoalesceTask?.cancel()
            listCoalesceTask = nil
        case .scheduleTimer(let generation, let delay):
            syncLoadingFlags()
            listCoalesceTask?.cancel()
            listCoalesceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.listCoalesceTask = nil
                self.applyListCoalescerEvent(.timerFired(generation: generation))
            }
        case .syncStatusOnly:
            syncStatus()
            applyPendingRestoreAndFocusIfNeeded()
        case .rebuildNow(let removed, let cancelTimer):
            if cancelTimer {
                listCoalesceTask?.cancel()
                listCoalesceTask = nil
            }
            rebuildPhotos(removed: removed)
            syncStatus()
            applyPendingRestoreAndFocusIfNeeded()
        }
    }

    private func handleSourceChange(_ change: FolderSource.Change, from source: FolderSource) {
        switch change {
        case .listChanged(let removed):
            applyListCoalescerEvent(.listChanged(removed: removed, context: currentLoadContext))
        case .photosUpdated(let updated):
            for photo in updated {
                if let index = position(of: photo.url) {
                    var nextPhoto = photo
                    nextPhoto.livePhotoVideo = photos[index].livePhotoVideo
                    photos[index] = nextPhoto
                    if let existingPair = livePhotoPairs[photo.url] {
                        livePhotoPairs[photo.url] = LivePhotoPair(
                            still: nextPhoto,
                            video: existingPair.video,
                            contentIdentifier: existingPair.contentIdentifier
                        )
                    }
                } else if let stillURL = stillURLByVideoURL[photo.url],
                          let index = position(of: stillURL),
                          let existingVideo = photos[index].livePhotoVideo {
                    photos[index].livePhotoVideo = Photo.LivePhotoVideo(
                        url: photo.url,
                        format: photo.format,
                        fileSize: photo.fileSize,
                        modificationDate: photo.modificationDate,
                        captureTime: photo.captureTime,
                        contentIdentifier: existingVideo.contentIdentifier
                    )
                    livePhotoPairs[stillURL] = LivePhotoPair(
                        still: photos[index],
                        video: photo,
                        contentIdentifier: existingVideo.contentIdentifier
                    )
                }
            }
            if !listCoalescer.isBatching {
                syncStatus()
            }
        case .statusChanged:
            applyListCoalescerEvent(.statusChanged(context: currentLoadContext))
        }
    }

    private var gridProjectionMatchesVisible: Bool {
        let mayCollapseBursts = canCollapseBursts
            && (burstExpansion.defaultMode == .collapsed || !burstExpansion.overrides.isEmpty)
        let mayExpandLivePhotos = !livePhotoPairs.isEmpty
            && (livePhotoExpansion.defaultMode == .expanded || !livePhotoExpansion.overrides.isEmpty)
        return !mayCollapseBursts && !mayExpandLivePhotos
    }

    private func rebuildPhotos(removed: Set<URL>) {
        rebuildPhotosCount &+= 1
        let rawMerged = sources.flatMap(\.photos).sorted(by: Photo.isOrderedBefore)
        let candidates = LivePhotoPairing.candidateFiles(in: rawMerged)
        var identifiers: [URL: ContentIdentifier] = [:]
        var uncached: [(key: ContentIDCacheKey, format: PhotoFormat)] = []
        var seenUncached = Set<ContentIDCacheKey>()

        for candidate in candidates {
            let cacheKey = ContentIDCacheKey(
                url: candidate.url,
                fileSize: candidate.fileSize,
                modificationDate: candidate.modificationDate
            )
            if let cached = contentIdentifierCache[cacheKey] {
                if let id = cached {
                    identifiers[candidate.url] = id
                }
            } else if seenUncached.insert(cacheKey).inserted {
                uncached.append((cacheKey, candidate.format))
            }
        }

        if !removed.isEmpty {
            for url in removed {
                splitLivePhotoStills.remove(url)
                if let stillURL = splitStillURLByVideoURL[url] {
                    splitLivePhotoStills.remove(stillURL)
                }
                livePhotoExpansion.removeOverride(url)
                if let stillURL = stillURLByVideoURL[url] {
                    livePhotoExpansion.removeOverride(stillURL)
                }
            }
        }

        let paired = LivePhotoPairing.pair(
            rawMerged,
            identifiers: identifiers,
            splitStillURLs: splitLivePhotoStills
        )
        livePhotoPairs = paired.pairs
        stillURLByVideoURL = paired.stillByVideoURL
        splitLivePhotoPairs = paired.splitPairs
        splitStillURLByVideoURL = paired.splitStillByVideoURL

        if let current = currentURL, let mappedStill = paired.stillByVideoURL[current], !livePhotoExpansion.isExpanded(mappedStill) {
            currentURL = mappedStill
        }
        let remapPair: (URL) -> URL = { url in
            guard let mappedStill = paired.stillByVideoURL[url], !self.livePhotoExpansion.isExpanded(mappedStill) else { return url }
            return mappedStill
        }
        remapSelection(&selection, using: remapPair)
        remapSelection(&loupeSelection, using: remapPair)

        let merged = paired.photos
        let oldIndex = currentIndex ?? 0
        photos = merged
        listEpoch &+= 1
        positionCache.removeAll(keepingCapacity: true)
        positionCacheEpoch = -1
        registerScannedFolderAliasesIfCached()
        content = resolvedContent(hasPhotos: !merged.isEmpty)

        if merged.isEmpty {
            selection.removeAll()
            loupeSelection.removeAll()
            currentURL = nil
            if livePhotoQueue.reset() {
                livePhotoResolutionTask?.cancel()
            }
            livePhotoResolutionTask = nil
            isResolvingLivePhotos = false
            return
        }

        let shown = visible
        if !loupeSelection.isEmpty {
            loupeSelection.retain(shown)
        }
        if selection.isEmpty && currentURL == nil {
            currentURL = shown.first?.url ?? merged.first?.url
        } else {
            let currentSelectable: Bool
            if gridProjectionMatchesVisible {
                if !selection.isEmpty {
                    selection.retain(shown)
                }
                currentSelectable = currentURL.map { visibleIndex(of: $0) != nil } ?? false
            } else {
                let projection = gridProjection
                if !selection.isEmpty {
                    selection.retain(projection.entries.map(\.photo))
                }
                currentSelectable = currentURL.flatMap { url in
                    projection.index(for: url).map { projection.entries[$0].photo.url == url }
                } ?? false
            }
            if !removed.isEmpty {
                if let currentURL, removed.contains(currentURL) || !currentSelectable {
                    self.currentURL = shown.isEmpty ? nil : shown[min(oldIndex, shown.count - 1)].url
                }
            } else if currentURL != nil {
                if !currentSelectable {
                    self.currentURL = shown.first?.url ?? merged.first?.url
                }
            } else {
                currentURL = shown.first?.url ?? merged.first?.url
            }
        }

        let items = uncached.map { LivePhotoQueueItem(key: $0.key, payload: $0.format) }
        switch livePhotoQueue.sync(uncached: items) {
        case .none:
            isResolvingLivePhotos = livePhotoQueue.isResolving
        case .startWorker(let generation):
            livePhotoWorkerStartCount &+= 1
            startLivePhotoWorker(generation: generation)
        }
    }

    nonisolated private static func resolveContentIdentifiers(
        for batch: [LivePhotoQueueItem]
    ) async -> [(ContentIDCacheKey, ContentIdentifier?)] {
        await withTaskGroup(of: (ContentIDCacheKey, ContentIdentifier?)?.self) { group in
            var results: [(ContentIDCacheKey, ContentIdentifier?)] = []
            results.reserveCapacity(batch.count)
            var next = 0
            let width = min(8, batch.count)

            func addNext() {
                guard !Task.isCancelled, next < batch.count else { return }
                let item = batch[next]
                next += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let id = await GatedRead.contentIdentifier(of: item.key.url, format: item.payload)
                    guard !Task.isCancelled else { return nil }
                    return (item.key, id)
                }
            }

            for _ in 0..<width { addNext() }
            while let entry = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return results
                }
                if let entry {
                    results.append(entry)
                }
                addNext()
            }
            return results
        }
    }

    private func startLivePhotoWorker(generation mine: UInt64) {
        isResolvingLivePhotos = true
        livePhotoResolutionTask = Task(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let token = Perf.begin(.livePhotoPairing)
            defer { Perf.end(token) }
            var resolvedAny = false

            while !Task.isCancelled {
                guard let self, let batch = self.livePhotoQueue.takeNextBatch(generation: mine) else {
                    break
                }
                let resolved = await Self.resolveContentIdentifiers(for: batch)
                guard !Task.isCancelled,
                      self.livePhotoQueue.finishBatch(batch.map(\.key), generation: mine) else {
                    return
                }
                for (key, id) in resolved {
                    self.contentIdentifierCache[key] = id
                }
                if !resolved.isEmpty {
                    resolvedAny = true
                }
            }

            guard let self, !Task.isCancelled, self.livePhotoQueue.currentGeneration == mine else { return }
            self.livePhotoResolutionTask = nil
            if resolvedAny {
                self.applyListCoalescerEvent(.forceFlush(removed: []))
            } else {
                self.isResolvingLivePhotos = self.livePhotoQueue.isResolving
                self.syncStatus()
                self.applyPendingRestoreAndFocusIfNeeded()
            }
        }
    }

    private func resolvedContent(hasPhotos: Bool) -> Content {
        guard let primary = sources.first else { return .none }
        if hasPhotos { return .photos }
        if let opening = sources.first(where: { $0.state == .opening || $0.state == .idle }) {
            return .opening(opening.url)
        }
        var failureMessage: String?
        var hasEmpty = false
        var hasSubfolderPhotos = false
        for source in sources {
            switch source.state {
            case .failed(let message):
                failureMessage = failureMessage ?? message
            case .empty(let subfolder):
                hasEmpty = true
                if subfolder { hasSubfolderPhotos = true }
            case .idle, .opening, .photos:
                break
            }
        }
        if !hasEmpty, let failureMessage {
            return .failed(failureMessage)
        }
        if hasEmpty {
            return .empty(hasSubfolderPhotos: hasSubfolderPhotos)
        }
        return .opening(primary.url)
    }

    private func syncStatus() {
        let previousContent = content
        isReadingCaptureTimes = sources.contains(where: \.isReadingCaptureTimes)
        isReadingSidecars = sources.contains(where: \.isReadingSidecars)
        isReadOnly = sources.contains(where: \.isReadOnly)
        unsavedCount = sources.reduce(0) { $0 + $1.unsavedCount }
        lastWriteFailure = sources.compactMap(\.lastWriteFailure).last
        newFileCount = sources.reduce(0) { $0 + $1.newFileCount }
        let nextContent = resolvedContent(hasPhotos: !photos.isEmpty)
        content = nextContent
        if previousContent != nextContent,
           nextContent == .empty(hasSubfolderPhotos: true),
           !sources.isEmpty {
            onEmptyWithSubfolders?(sources.map(\.url))
        }
    }

    private func source(for photoURL: URL) -> FolderSource? {
        let parent = photoURL.deletingLastPathComponent().standardizedFileURL
        if let direct = sourcesByFolder[parent] { return direct }
        let canonical = FolderSourceRegistry.canonicalURL(for: parent)
        if let byCanonical = sourcesByFolder[canonical] { return byCanonical }
        return sources.first { $0.contains(photoURL) }
    }

    private func position(of url: URL) -> Int? {
        if positionCacheEpoch != listEpoch {
            positionCache.removeAll(keepingCapacity: true)
            positionCache.reserveCapacity(photos.count)
            for (i, photo) in photos.enumerated() where positionCache[photo.url] == nil {
                positionCache[photo.url] = i
            }
            positionCacheEpoch = listEpoch
        }
        return positionCache[url]
    }

    /// Returns the photo in `photos` matching `url` in `O(1)` time.
    public func photo(for url: URL) -> Photo? {
        position(of: url).map { photos[$0] }
    }

    // MARK: session (V-15)

    /// Set while a saved session is waiting to be applied. Until it is applied the live state is not the
    /// photographer's, so `sessionState` returns nil and a quit in that time keeps the saved file.
    private var pendingSession: SessionState?
    private var earlyRestoreApplied = false
    private var pendingFocusNames: [String] = []
    private var focusApplied = false

    /// What reopening this folder should bring back; nil while nothing is open or a restore is still running.
    /// `withUnsaved: false` is for a reload, which keeps the write queue's own retries.
    public func sessionState(mode: String, withUnsaved: Bool = true, now: Date = Date()) -> SessionState? {
        guard let folder, content == .photos, pendingSession == nil else { return nil }
        let unsaved = withUnsaved ? photos.filter(\.sidecar.unsaved).map { UnsavedDecision(name: $0.name, decision: $0.decision) } : []
        return SessionState(
            identity: FolderIdentity(folder),
            savedAt: now,
            mode: mode,
            currentName: currentURL?.lastPathComponent,
            filter: filter,
            selected: selection.urls.map(\.lastPathComponent).sorted(),
            selectionAnchor: selection.anchor?.lastPathComponent,
            unsaved: unsaved
        )
    }

    private func applyPendingRestoreAndFocusIfNeeded() {
        guard content == .photos, !photos.isEmpty else { return }
        if let session = pendingSession, !earlyRestoreApplied {
            earlyRestoreApplied = true
            restoreEarly(session, preserveFocus: !pendingFocusNames.isEmpty)
        }
        if !pendingFocusNames.isEmpty, !focusApplied {
            focusApplied = true
            let matched = OpenTarget.matchPhotos(pendingFocusNames, in: photos)
            if !matched.isEmpty {
                currentURL = matched[0]
                selection = Selection(urls: Set(matched), anchor: matched[0])
            }
        }
        let allScanned = sources.allSatisfy {
            switch $0.state {
            case .idle, .opening: false
            case .photos, .empty, .failed: true
            }
        }
        if allScanned, !listCoalescer.hasPendingRebuild, !isReadingCaptureTimes, !isReadingSidecars, !isResolvingLivePhotos {
            if let session = pendingSession {
                restoreLate(session)
            } else {
                pendingFocusNames = []
            }
        }
    }

    private func restoreEarly(_ session: SessionState, preserveFocus: Bool) {
        if !preserveFocus, let name = session.currentName, let photo = photos.first(where: { $0.name == name }) {
            currentURL = photo.url
        }
        let byName = Dictionary(photos.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { first, _ in first })
        for item in session.unsaved {
            guard let index = byName[item.name] else { continue }
            let photo = photos[index]
            guard let owner = source(for: photo.url), !owner.sidecarChanged(since: session.savedAt, photo) else { continue }
            owner.applyDecision(item.decision, labelPreservation: photo.sidecar.labelPreservation, to: photo.url)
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

    // MARK: outside changes (M-10)

    /// Forwards simulated file-change events to the primary source (or a specific folder's source).
    func handleChanges(_ names: [String], in folderURL: URL? = nil, generation mine: Int? = nil) {
        let target: FolderSource?
        if let folderURL {
            let canonical = FolderSourceRegistry.canonicalURL(for: folderURL)
            target = sourcesByFolder[folderURL.standardizedFileURL] ?? sourcesByFolder[canonical]
        } else {
            target = sources.first
        }
        target?.handleChanges(names, generation: mine)
    }

    public var currentIndex: Int? {
        guard let currentURL else { return nil }
        return visibleIndex(of: currentURL)
    }

    /// One-based position of `url` in `visible` (B-44). Maps a Live Photo video URL to its still photo.
    public func visiblePosition(for url: URL) -> PhotoPosition? {
        let canonical = stillURLByVideoURL[url] ?? url
        guard let offset = visibleIndex(of: canonical) else { return nil }
        return PhotoPosition(zeroBasedIndex: offset, total: visible.count)
    }

    /// Every file Reveal in Finder selects: each target frame's RAW and, for a pair, its JPEG (V-10/Q5).
    public var revealURLs: [URL] {
        revealURLs(for: cullTargets)
    }

    /// Every file Reveal in Finder selects for explicit `targets` (B-38).
    public func revealURLs(for targets: [URL]) -> [URL] {
        let byURL = Dictionary(photos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return targets.flatMap { byURL[$0]?.files ?? [$0] }
    }

    /// Flushes pending sidecar writes and returns every file on disk belonging to `targets`:
    /// each photo's original, its paired companion (when paired), and any existing `.xmp` sidecars.
    public func transferURLs(for targets: [URL]) -> [URL] {
        guard !targets.isEmpty else { return [] }
        flushSidecarWrites()
        var indexesByFolder: [URL: SidecarIndex] = [:]
        var result: [URL] = []
        var seen = Set<String>()
        for target in targets {
            let folderURL = target.deletingLastPathComponent().standardizedFileURL
            let index: SidecarIndex
            if let cached = indexesByFolder[folderURL] {
                index = cached
            } else if let owner = source(for: target) {
                let created = owner.sidecarIndex()
                indexesByFolder[folderURL] = created
                index = created
            } else {
                let created = SidecarIndex(folder: folderURL)
                indexesByFolder[folderURL] = created
                index = created
            }
            for url in OriginalTransfer.urls(for: [target], photos: photos, sidecarIndex: index, sidecarNaming: sidecarNaming) {
                let key = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
                if seen.insert(key).inserted {
                    result.append(url)
                }
            }
        }
        return result
    }

    public func decision(for url: URL) -> Decision? {
        let canonical = stillURLByVideoURL[url] ?? url
        guard let i = position(of: canonical) else { return nil }
        return photos[i].decision
    }

    public var currentPhoto: Photo? {
        if let i = currentIndex { return visible[i] }
        guard let currentURL,
              let stillURL = stillURLByVideoURL[currentURL],
              let pair = livePhotoPairs[stillURL],
              let stillIndex = position(of: stillURL) else { return nil }
        var video = pair.video
        video.decision = photos[stillIndex].decision
        video.sidecar = photos[stillIndex].sidecar
        return video
    }

    // MARK: bursts

    /// True when photo stacking is turned on.
    public var isBurstGroupingEnabled: Bool { stackRule.isEnabled }

    /// Multi-frame stack membership keyed by photo URL, computed over the full list in capture-time order.
    /// Cached across decision edits; recomputed only when the photo list/capture times, `stackRule`, or `burstScope` change.
    public var burstMembers: [URL: BurstMember] {
        let all = photos
        let rule = stackRule
        let scope = burstScope
        guard rule.isEnabled else { return [:] }
        if let cache = burstCache, cache.epoch == listEpoch, cache.rule == rule, cache.scope == scope {
            return cache.members
        }
        let computed = BurstGrouping.members(in: all, rule: rule, scope: scope)
        burstCache = (listEpoch, rule, scope, computed)
        return computed
    }

    /// The burst membership of `url`, or nil when burst grouping is off or the photo is not part of a multi-frame burst.
    public func burstMember(for url: URL) -> BurstMember? { burstMembers[url] }

    /// The active photo's burst membership, if any.
    public var currentBurstMember: BurstMember? { currentURL.flatMap { burstMember(for: $0) } }

    /// Visual burst connection marks for `displayed`. Empty (all nil) when burst grouping is off or not sorted by capture time.
    public func burstMarks(for displayed: [Photo]) -> [BurstMark?] {
        guard !isSimilarityActive, stackRule.isEnabled, filter.sortKey == .captureTime else {
            return Array(repeating: nil, count: displayed.count)
        }
        var members = burstMembers
        if !livePhotoPairs.isEmpty {
            for (videoURL, stillURL) in stillURLByVideoURL {
                if let member = members[stillURL] {
                    members[videoURL] = member
                }
            }
        }
        return BurstGrouping.marks(for: displayed, members: members)
    }

    /// True when bursts can be grouped and collapsed in Grid.
    public var canCollapseBursts: Bool { !isSimilarityActive && stackRule.isEnabled && filter.sortKey == .captureTime }

    /// Cached Grid projection containing projected entries, URL index lookup, and Live Photo/burst summaries (B-53).
    public var gridProjection: GridProjectionSnapshot {
        // Always read every observable input so SwiftUI and `withObservationTracking` register dependencies on cache hits.
        _ = photos
        let currentFilter = filter
        let rule = stackRule
        let scope = burstScope
        let bExpansion = burstExpansion
        let pairs = livePhotoPairs
        let lpExpansion = livePhotoExpansion
        let activeSimilarity = similarityGroups != nil
        let keeping = activeSimilarity ? nil : effectiveKeepingURL(for: currentFilter)

        let key = GridProjectionKey(
            listEpoch: listEpoch,
            visibleVersion: visibleVersion,
            effectiveKeeping: keeping,
            stackRule: rule,
            burstScope: scope,
            burstExpansionEpoch: burstExpansionEpoch,
            livePhotoPairsEpoch: livePhotoPairsEpoch,
            livePhotoExpansionEpoch: livePhotoExpansionEpoch,
            similarityEpoch: similarityEpoch
        )
        if let cache = gridProjectionCache, cache.key == key {
            return cache.snapshot
        }

        let snapshot = Perf.measure(.gridEntries) {
            let shown = visible
            let collapsible = !activeSimilarity && rule.isEnabled && currentFilter.sortKey == .captureTime
            let members = collapsible ? burstMembers : [:]
            let allowExpandedVideo = !activeSimilarity && !(currentFilter.isNarrowing && currentFilter.mediaType == .photos)
            let effectiveLivePhotoExpansion = activeSimilarity ? LivePhotoExpansionState(defaultMode: .collapsed) : lpExpansion
            gridProjectionRevision &+= 1
            return GridProjectionSnapshot.build(
                revision: gridProjectionRevision,
                shown: shown,
                canCollapseBursts: collapsible,
                burstMembers: members,
                burstExpansion: bExpansion,
                livePhotoPairs: pairs,
                livePhotoExpansion: effectiveLivePhotoExpansion,
                allowExpandedVideo: allowExpandedVideo,
                trustPhotoLivePhotoFlag: true
            )
        }
        gridProjectionBuildCount &+= 1
        gridProjectionCache = (key, snapshot)
        return snapshot
    }

    /// Grid cells after folding collapsed multi-frame bursts and expanding any expanded Live Photo pairs.
    public var gridEntries: [BurstGridEntry] {
        gridProjection.entries
    }

    /// Still URL for `url` when it belongs to a Live Photo pair (still or paired MOV), else nil.
    public func livePhotoStillURL(for url: URL) -> URL? {
        if livePhotoPairs[url] != nil { return url }
        return stillURLByVideoURL[url]
    }

    /// Distinct Live Photo still URLs currently visible as expandable cells in Grid (excludes collapsed burst covers).
    public var visibleLivePhotoStillURLs: Set<URL> {
        gridProjection.visibleLivePhotoStillURLs
    }

    /// True when every visible Live Photo in Grid is expanded (or default mode is expanded when none are visible).
    public var areAllLivePhotosExpanded: Bool {
        gridProjection.areAllLivePhotosExpanded
    }

    /// Toggles a single Live Photo pair between collapsed (1 cell) and expanded (2 cells) in Grid.
    public func toggleLivePhoto(_ stillURL: URL) {
        livePhotoExpansion.toggle(stillURL)
        normalizeSelectionForCollapsedLivePhotos()
    }

    /// Expands or collapses the given Live Photo pairs together in Grid.
    public func toggleLivePhotos(_ stillURLs: Set<URL>) {
        guard !stillURLs.isEmpty else { return }
        let allExpanded = stillURLs.allSatisfy { livePhotoExpansion.isExpanded($0) }
        for stillURL in stillURLs {
            if allExpanded {
                livePhotoExpansion.setCollapsed(stillURL)
            } else {
                livePhotoExpansion.setExpanded(stillURL)
            }
        }
        normalizeSelectionForCollapsedLivePhotos()
    }

    /// Switches all Live Photo pairs between collapsed and expanded, returning the new default mode.
    @discardableResult
    public func toggleAllLivePhotos() -> LivePhotoExpansionState.DefaultMode {
        let mode = livePhotoExpansion.toggleAll(in: visibleLivePhotoStillURLs)
        normalizeSelectionForCollapsedLivePhotos()
        return mode
    }

    /// Applies a new global default Live Photo Grid expansion mode.
    public func setLivePhotoDefaultExpansionMode(_ mode: LivePhotoExpansionState.DefaultMode) {
        livePhotoExpansion.setAll(mode)
        normalizeSelectionForCollapsedLivePhotos()
    }

    /// Still URL for `url` when it belongs to a currently split Live Photo pair, else nil.
    public func splitLivePhotoStillURL(for url: URL) -> URL? {
        if splitLivePhotoPairs[url] != nil { return url }
        return splitStillURLByVideoURL[url]
    }

    /// Paired Live Photo still URLs among `targets` that can be split into separate items.
    public func splittableLivePhotoStillURLs(for targets: [URL]) -> Set<URL> {
        Set(targets.compactMap { livePhotoStillURL(for: $0) })
    }

    /// Split Live Photo still URLs among `targets` that can be rejoined into pairs.
    public func rejoinableLivePhotoStillURLs(for targets: [URL]) -> Set<URL> {
        Set(targets.compactMap { splitLivePhotoStillURL(for: $0) })
    }

    /// Splits paired Live Photos into separate still and MOV items in the current session,
    /// copying existing metadata to both sidecars without modifying original files (ADR-018, B-36).
    @discardableResult
    public func splitLivePhotos(_ stillURLs: Set<URL>) -> Int {
        var splitCount = 0
        for stillURL in stillURLs {
            guard let pair = livePhotoPairs[stillURL],
                  let stillIndex = position(of: stillURL) else { continue }
            let still = photos[stillIndex]
            let shouldCopyMetadata = !still.decision.isUndecided
                || still.sidecar.file != nil
                || still.sidecar.labelPreservation != .managed
            if shouldCopyMetadata {
                source(for: still.url)?.applyDecision(
                    still.decision,
                    labelPreservation: still.sidecar.labelPreservation,
                    to: still.url
                )
                source(for: pair.video.url)?.applyDecision(
                    still.decision,
                    labelPreservation: still.sidecar.labelPreservation,
                    to: pair.video.url
                )
            }
            splitLivePhotoStills.insert(stillURL)
            livePhotoExpansion.removeOverride(stillURL)
            splitCount += 1
        }
        guard splitCount > 0 else { return 0 }
        applyListCoalescerEvent(.forceFlush(removed: []))
        return splitCount
    }

    /// Rejoins previously split Live Photo pairs in the current session (ADR-018, B-36).
    @discardableResult
    public func rejoinLivePhotos(_ stillURLs: Set<URL>) -> Int {
        var rejoinedCount = 0
        for stillURL in stillURLs {
            if splitLivePhotoStills.remove(stillURL) != nil {
                rejoinedCount += 1
            }
        }
        guard rejoinedCount > 0 else { return 0 }
        applyListCoalescerEvent(.forceFlush(removed: []))
        return rejoinedCount
    }

    /// Builds a trash plan for `targets`, keeping paired Live Photo files together (ADR-018, B-36).
    public func trashPlan(for targets: [URL]) -> LivePhotoTrashPlan {
        LivePhotoTrashPlan.plan(
            targets: targets,
            photos: photos,
            livePhotoPairs: livePhotoPairs,
            stillURLByVideoURL: stillURLByVideoURL
        )
    }

    /// Removes files that were moved to the Trash from their owning folder sources.
    public func removeTrashedURLs(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        for source in sources {
            source.removeTrashed(urls)
        }
    }

    private func normalizeSelectionForCollapsedLivePhotos() {
        let entries = gridEntries
        let shownPhotos = entries.map(\.photo)
        let shownURLs = Set(shownPhotos.map(\.url))
        if let currentURL, !shownURLs.contains(currentURL), let stillURL = stillURLByVideoURL[currentURL], shownURLs.contains(stillURL) {
            self.currentURL = stillURL
        }
        remapSelection(&selection) { url in
            if !shownURLs.contains(url), let stillURL = stillURLByVideoURL[url] { return stillURL }
            return url
        }
        selection.retain(shownPhotos)
        let visiblePhotos = visible
        let visibleURLs = Set(visiblePhotos.map(\.url))
        remapSelection(&loupeSelection) { url in
            if !visibleURLs.contains(url), let stillURL = stillURLByVideoURL[url] { return stillURL }
            return url
        }
        loupeSelection.retain(visiblePhotos)
    }

    /// Multi-frame burst IDs currently visible in Grid.
    public var visibleBurstIDs: Set<Int> {
        gridProjection.visibleBurstIDs
    }

    /// True when every visible burst in Grid is collapsed (or default mode is collapsed when no bursts exist).
    public var areAllBurstsCollapsed: Bool {
        gridProjection.areAllBurstsCollapsed
    }

    /// Index in `gridEntries` for `url`, matching either a visible cell or a hidden frame inside a collapsed stack.
    public func gridIndex(for url: URL) -> Int? {
        gridProjection.index(for: url)
    }

    /// The active photo's cell index in Grid.
    public var currentGridIndex: Int? {
        currentURL.flatMap { gridProjection.index(for: $0) }
    }

    /// All visible photos in the active photo's burst, for Loupe's burst mini-filmstrip.
    public var currentBurstPhotos: [Photo] {
        guard canCollapseBursts, let currentURL else { return [] }
        return BurstGrouping.burstPhotos(for: currentURL, in: visible, members: burstMembers)
    }

    /// Returns collapsed burst IDs represented by any URL in `urls`.
    public func collapsedBurstIDs(for urls: [URL]) -> Set<Int> {
        guard canCollapseBursts, !urls.isEmpty else { return [] }
        let projection = gridProjection
        var ids = Set<Int>()
        for url in urls {
            guard let index = projection.index(for: url),
                  case .collapsed(let burstID, _, _) = projection.entries[index].burst else { continue }
            ids.insert(burstID)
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

    /// Synchronizes `currentURL` and Grid `selection` with visible Grid cells (B-40).
    /// Normalizes `currentURL` to the stack cover when it points to a hidden frame inside a collapsed stack.
    @discardableResult
    public func normalizeForGridEntry() -> Bool {
        let projection = gridProjection
        let shownPhotos = projection.entries.map(\.photo)
        selection.retain(shownPhotos)
        guard let currentURL,
              let index = projection.index(for: currentURL) else {
            return false
        }
        let resolved = projection.entries[index].photo.url
        guard resolved != currentURL else { return false }
        self.currentURL = resolved
        return true
    }

    private func normalizeSelectionForCollapsedBursts() {
        let projection = gridProjection
        let shownPhotos = projection.entries.map(\.photo)
        selection.retain(shownPhotos)
        loupeSelection.retain(visible)
        if let currentURL, let index = projection.index(for: currentURL) {
            let resolved = projection.entries[index].photo.url
            if resolved != currentURL {
                self.currentURL = resolved
            }
        }
    }

    /// Moves the active photo across `gridEntries` (skipping hidden frames inside collapsed stacks).
    @discardableResult
    public func moveInGrid(_ step: Step) -> Bool {
        let projection = gridProjection
        let entries = projection.entries
        guard !entries.isEmpty else { return false }
        let from = currentURL.flatMap { projection.index(for: $0) } ?? 0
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
        let entries = gridProjection.entries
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
        let projection = gridProjection
        let entries = projection.entries
        guard !entries.isEmpty else { return false }
        let from = currentURL.flatMap { projection.index(for: $0) } ?? 0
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
            guard let index = position(of: target), let owner = source(for: target) else { continue }
            let before = photos[index].decision
            let after = Decision(rating: .rejected, label: before.label)
            guard after != before else { continue }
            let preservation = photos[index].sidecar.labelPreservation
            changes.append(DecisionChange(
                url: target,
                before: before,
                after: after,
                labelPreservationBefore: preservation,
                labelPreservationAfter: preservation
            ))
            owner.applyDecision(after, labelPreservation: preservation, to: target)
        }
        undoStack.record(UndoStep(name: "Reject Rest of Stack", changes: changes))
        return result
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) active similarity group.
    /// Returns whether the current photo changed.
    @discardableResult
    public func moveSimilarityGroup(direction: Int) -> Bool {
        guard let groups = activeSimilarityGroups,
              let target = SimilarityActions.step(in: groups, currentURL: currentURL, direction: direction),
              target != currentURL
        else { return false }
        currentURL = target
        return true
    }

    /// True when any active multi-photo similarity group contains at least one canonicalized URL from `keepers`.
    public func hasActiveSimilarityGroup(for keepers: Set<URL>) -> Bool {
        guard let groups = activeSimilarityGroups, !keepers.isEmpty else { return false }
        let canonical = Set(keepers.map { stillURLByVideoURL[$0] ?? $0 })
        return groups.contains { group in
            group.memberURLs.count >= 2 && group.memberURLs.contains { canonical.contains($0) }
        }
    }

    /// Computes what `applySimilarityAction(_:keeping:)` would change without mutating decisions.
    public func planSimilarityAction(_ action: SimilarityAction, keeping keepers: Set<URL>) -> SimilarityActionResult {
        guard let groups = activeSimilarityGroups, !keepers.isEmpty else { return .empty(for: action) }
        let canonical = Set(keepers.map { stillURLByVideoURL[$0] ?? $0 })
        return SimilarityActions.siblingTargets(for: action, keeping: canonical, in: groups, photos: photos)
    }

    /// Applies a sibling action to the active similarity group(s) touched by `keepers` as one atomic undo step.
    @discardableResult
    public func applySimilarityAction(_ action: SimilarityAction, keeping keepers: Set<URL>) -> SimilarityActionResult {
        guard let groups = activeSimilarityGroups, !keepers.isEmpty else { return .empty(for: action) }
        let canonical = Set(keepers.map { stillURLByVideoURL[$0] ?? $0 })
        let result = SimilarityActions.siblingTargets(for: action, keeping: canonical, in: groups, photos: photos)
        guard !result.changes.isEmpty else { return result }

        var undoChanges: [DecisionChange] = []
        undoChanges.reserveCapacity(result.changes.count)
        for change in result.changes {
            guard let index = position(of: change.url), let owner = source(for: change.url) else { continue }
            let before = photos[index].decision
            guard change.to != before else { continue }
            let preservation = photos[index].sidecar.labelPreservation
            undoChanges.append(DecisionChange(
                url: change.url,
                before: before,
                after: change.to,
                labelPreservationBefore: preservation,
                labelPreservationAfter: preservation
            ))
            owner.applyDecision(change.to, labelPreservation: preservation, to: change.url)
        }
        if !undoChanges.isEmpty {
            undoStack.record(UndoStep(name: action.undoStepName, changes: undoChanges))
        }
        return result
    }

    public enum Step: Sendable { case next, previous, first, last }

    /// Moves the current photo. Stops at either end (no wrap-around). Returns whether the photo changed.
    @discardableResult
    public func move(_ step: Step) -> Bool {
        let shown = visible
        guard !shown.isEmpty else { return false }
        let from: Int = if let idx = currentIndex {
            idx
        } else if let currentURL, let stillURL = stillURLByVideoURL[currentURL],
                  let idx = shown.firstIndex(where: { $0.url == stillURL }) {
            idx
        } else {
            0
        }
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
        guard url != currentURL else { return false }
        let isPresent = visibleIndex(of: url) != nil || {
            let projection = gridProjection
            guard let index = projection.index(for: url) else { return false }
            return projection.entries[index].photo.url == url
        }()
        guard isPresent else { return false }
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
        guard !selection.isEmpty else { return currentURL.map { [$0] } ?? [] }
        if !livePhotoPairs.isEmpty && (livePhotoExpansion.defaultMode == .expanded || !livePhotoExpansion.overrides.isEmpty) {
            return gridEntries.map(\.photo.url).filter { selection.contains($0) }
        }
        return visible.filter { selection.contains($0.url) }.map(\.url)
    }

    /// Loupe Film Strip selection in screen order (B-38).
    public var loupeSelectionTargets: [URL] {
        visible.filter { loupeSelection.contains($0.url) }.map(\.url)
    }

    /// Resolves which photo URLs a file action targets in `scope` (B-38).
    public func fileActionTargets(in scope: FileActionScope) -> [URL] {
        FileActionTargets.resolve(
            scope: scope,
            currentURL: currentURL,
            gridTargets: cullTargets,
            loupeSelection: loupeSelection,
            visible: visible
        )
    }

    public func selectAll() { selection.selectAll(visible) }
    public func selectNone() { selection.removeAll() }
    public func invertSelection() { selection.invert(visible) }
    public func select(matching criteria: SelectionCriteria) { selection.select(matching: criteria, in: visible) }

    public func clearLoupeSelection() { loupeSelection.removeAll() }
    public func selectAllInLoupe() { loupeSelection.selectAll(visible) }
    public func invertLoupeSelection() { loupeSelection.invert(visible) }
    public func selectInLoupe(matching criteria: SelectionCriteria) { loupeSelection.select(matching: criteria, in: visible) }

    /// `/`: takes the current photo out of the selection.
    public func deselectCurrent() {
        if let currentURL { selection.deselect(currentURL) }
    }

    /// `/`: takes the current photo out of the Loupe Film Strip selection.
    public func deselectCurrentInLoupe() {
        if let currentURL { loupeSelection.deselect(currentURL) }
    }

    /// A click in Loupe's Film Strip: `.replace` clears selection and makes `url` current, `.toggle` (`⌘`) flips
    /// `url` in `loupeSelection` without changing `currentURL`, and `.range` (`⇧`) extends from anchor/`currentURL`.
    public func clickInLoupe(_ url: URL, mode: ClickMode) {
        let shown = visible
        guard shown.contains(where: { $0.url == url }) else { return }
        switch mode {
        case .replace:
            loupeSelection.select(only: url)
            currentURL = url
        case .toggle:
            loupeSelection.toggle(url)
        case .range:
            loupeSelection.extend(to: url, from: currentURL, in: shown)
        }
    }

    private func remapSelection(_ target: inout Selection, using transform: (URL) -> URL) {
        guard !target.isEmpty else { return }
        let remappedURLs = Set(target.urls.map(transform))
        let remappedAnchor = target.anchor.map(transform)
        if remappedURLs != target.urls || remappedAnchor != target.anchor {
            target = Selection(urls: remappedURLs, anchor: remappedAnchor)
        }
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
    /// Activates or clears visual similarity group projection in Grid, Loupe, and Compare (`ADR-020`).
    public func setSimilarityGroups(_ groups: [SimilarityGroup]?) {
        similarityGroups = groups
        if groups == nil {
            let currentFilter = filter
            let labels = currentFilter.sortKey.usesFolderLabels ? folderLabels : [:]
            let matching = (currentFilter.isNarrowing || !currentFilter.isDefaultSort)
                ? currentFilter.apply(to: photos, folderLabels: labels)
                : photos
            selection.retain(matching)
            loupeSelection.retain(matching)
            if let currentURL {
                if !matching.contains(where: { $0.url == currentURL }) {
                    self.currentURL = nearestShown(to: currentURL, in: matching)
                }
            } else {
                self.currentURL = matching.first?.url
            }
            return
        }
        let shown = visible
        selection.retain(shown)
        loupeSelection.retain(shown)
        if let currentURL {
            if visibleIndex(of: currentURL) == nil {
                self.currentURL = shown.first?.url
            }
        } else {
            self.currentURL = shown.first?.url
        }
    }

    public func updateFilter(_ change: (inout PhotoFilter) -> Void) {
        var next = filter
        change(&next)
        if next.sortKey == .duration, next.mediaType != .videos {
            next.sortKey = .captureTime
        }
        guard next != filter else { return }
        filter = next
        if isSimilarityActive { return }
        // Without the keep-current rule: a filter the current photo fails moves the current photo (G-6 is
        // about decisions, not about the photographer changing the filter).
        let labels = next.sortKey.usesFolderLabels ? folderLabels : [:]
        let shown = next.apply(to: photos, folderLabels: labels)
        selection.retain(shown)
        loupeSelection.retain(shown)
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
        source(for: url)?.setPreview(info, for: url)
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
        var seenCanonical = Set<URL>()
        for rawURL in urls {
            let url = stillURLByVideoURL[rawURL] ?? rawURL
            guard seenCanonical.insert(url).inserted else { continue }
            guard let index = position(of: url), let owner = source(for: url) else { continue }
            let before = photos[index].decision
            let decision = action.applied(to: before)
            first = first ?? decision
            guard decision != before else { continue }
            let preservationBefore = photos[index].sidecar.labelPreservation
            let preservationAfter: SidecarInfo.LabelPreservation = decision.label != before.label ? .managed : preservationBefore
            changes.append(DecisionChange(
                url: url,
                before: before,
                after: decision,
                labelPreservationBefore: preservationBefore,
                labelPreservationAfter: preservationAfter
            ))
            if name.isEmpty { name = action.undoName(from: before, to: decision) }
            owner.applyDecision(decision, labelPreservation: preservationAfter, to: url)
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
            guard position(of: change.url) != nil, let owner = source(for: change.url) else { continue }
            let decision = forward ? change.after : change.before
            let preservation = forward ? change.labelPreservationAfter : change.labelPreservationBefore
            owner.applyDecision(decision, labelPreservation: preservation, to: change.url, restoring: true)
            shown = shown ?? change.url
        }
        if let shown { currentURL = shown }
        return shown
    }

    /// Where the next write for `photo` goes: the sidecar it has, else the configured naming style's file (M-18).
    public func sidecarTarget(for photo: Photo) -> URL? {
        let canonicalPhoto: Photo
        if let stillURL = stillURLByVideoURL[photo.url], let idx = position(of: stillURL) {
            canonicalPhoto = photos[idx]
        } else {
            canonicalPhoto = photo
        }
        return source(for: canonicalPhoto.url)?.sidecarTarget(for: canonicalPhoto)
            ?? canonicalPhoto.sidecar.file
            ?? canonicalPhoto.folderURL.appendingPathComponent(sidecarNaming.fileName(for: canonicalPhoto.name))
    }
}
