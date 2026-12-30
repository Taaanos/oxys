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
            folderLabelCache.invalidateIfSourcesChanged(sources)
        }
    }

    /// Ordered directory URLs currently backing this view.
    public var folders: [URL] { sources.map(\.url) }
    /// Primary folder URL (first open folder), preserved for single-folder callers.
    public var folder: URL? { folders.first }

    /// Diff-token labels for the current `sources`, cached until source identity, count, or order changes.
    public var folderLabels: [URL: String] {
        let currentSources = sources
        return folderLabelCache.labels(for: currentSources) { build in
            Perf.measure(.folderLabels, build)
        }
    }

    /// Short label for `photo`'s source folder within this view.
    public func folderLabel(for photo: Photo) -> String {
        FolderLabeler.label(for: photo.url.deletingLastPathComponent(), in: folderLabels)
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
    public private(set) var photos: [Photo] = [] {
        didSet {
            visibleCache.invalidate()
            gridProjectionCache.invalidate()
        }
    }

    /// The same count for a view: while the filter and the sort are at their defaults, `visible` is `photos`, so two
    /// reads with one revision hold the same photos in the same order. Comparing 10,000 URLs to find that out took
    /// 10 ms on each sidecar chunk (P-08).
    public var listRevision: Int { catalogCache.listEpoch }
    /// URLs remapped by the most recent list rebuild (for example, late RAW+JPEG upgrades or promoted companions).
    public private(set) var lastReplacedURLs: [URL: URL] = [:]
    public private(set) var content: Content = .none
    public private(set) var isReadingCaptureTimes = false
    public private(set) var isReadingSidecars = false
    public private(set) var livePhotoPairs: [URL: LivePhotoPair] = [:] {
        didSet { gridProjectionCache.invalidateForLivePhotoPairs() }
    }
    public private(set) var splitLivePhotoStills: Set<URL> = []
    public private(set) var splitLivePhotoPairs: [URL: LivePhotoPair] = [:]
    public private(set) var isResolvingLivePhotos = false

    /// Returns the Live Photo pair for either the still URL or the paired MOV URL.
    public func livePhotoPair(for url: URL) -> LivePhotoPair? {
        if let direct = livePhotoPairs[url] { return direct }
        guard let stillURL = livePhotoCache.stillURL(forVideoURL: url) else { return nil }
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
    public var stackRule: StackRule = .defaultRule {
        didSet {
            if stackRule != oldValue {
                catalogCache.invalidateBursts()
                gridProjectionCache.invalidate()
            }
        }
    }

    /// Whether bursts group across all open folders or stay within each folder.
    public var burstScope: BurstScope = .acrossFolders {
        didSet {
            if burstScope != oldValue {
                catalogCache.invalidateBursts()
                gridProjectionCache.invalidate()
            }
        }
    }

    /// Collapsed/expanded state for bursts in Grid.
    public var burstExpansion = BurstExpansionState() {
        didSet {
            if burstExpansion != oldValue {
                gridProjectionCache.invalidateForBurstExpansion()
            }
        }
    }

    /// Collapsed/expanded state for Live Photo pairs in Grid (ADR-018, B-35).
    public var livePhotoExpansion = LivePhotoExpansionState() {
        didSet {
            if livePhotoExpansion != oldValue {
                gridProjectionCache.invalidateForLivePhotoExpansion()
            }
        }
    }

    /// The filter and sort bar's settings (M-20).
    public private(set) var filter = PhotoFilter() {
        didSet {
            visibleCache.invalidate()
            gridProjectionCache.invalidate()
        }
    }

    /// Active visual similarity groups displayed in Grid, Loupe, and Compare (`ADR-020`).
    /// When non-nil, `visible` projects these groups in order instead of `filteredVisible`.
    public private(set) var similarityGroups: [SimilarityGroup]? {
        didSet {
            activeSimilarityCache.invalidateForSimilarityChange()
            visibleCache.invalidate()
            gridProjectionCache.invalidate()
        }
    }

    public var isSimilarityActive: Bool { similarityGroups != nil }

    /// Active similarity groups filtered to photos currently present in `photos`.
    public var activeSimilarityGroups: [SimilarityGroup]? {
        activeSimilarityCache.groups(
            from: similarityGroups,
            listEpoch: catalogCache.listEpoch,
            containsURL: { position(of: $0) != nil }
        )
    }

    @ObservationIgnored private var folderLabelCache = FolderLabelCache()
    @ObservationIgnored private var catalogCache = PhotoCatalogCache()
    @ObservationIgnored private var activeSimilarityCache = ActiveSimilarityGroupsCache()
    @ObservationIgnored private var visibleCache = VisiblePhotosCache()
    @ObservationIgnored private var gridProjectionCache = GridProjectionCache()
    @ObservationIgnored private var livePhotoCache = LivePhotoDerivedCache()

    internal var visibleBuildCount: Int { visibleCache.buildCount }
    internal var gridProjectionBuildCount: Int { gridProjectionCache.buildCount }
    internal var videoCountBuildCount: Int { catalogCache.videoCountBuildCount }
    internal var folderLabelsBuildCount: Int { folderLabelCache.buildCount }

    /// Total video count in `photos`, cached with `listEpoch`.
    public var videoCount: Int {
        let all = photos
        return catalogCache.videoCount(in: all)
    }

    private func effectiveKeepingURL(for currentFilter: PhotoFilter) -> URL? {
        guard !isSimilarityActive else { return nil }
        guard currentFilter.isNarrowing, let currentURL else { return nil }
        guard let index = position(of: currentURL) else { return nil }
        return currentFilter.matches(photos[index]) ? nil : currentURL
    }

    func visibleIndex(of url: URL) -> Int? {
        _ = photos
        let currentFilter = filter
        if !isSimilarityActive && !currentFilter.isNarrowing && currentFilter.isDefaultSort {
            return position(of: url)
        }
        _ = visible
        return visibleCache.cachedIndex(of: url)
    }

    /// Photos passing the active filter and sort, ignoring any active similarity session snapshot.
    public var filteredVisible: [Photo] {
        let all = photos
        let currentFilter = filter
        guard currentFilter.isNarrowing || !currentFilter.isDefaultSort else { return all }
        let keeping = effectiveKeepingURL(for: currentFilter)
        if isSimilarityActive {
            let labels = currentFilter.sortKey.usesFolderLabels ? folderLabels : [:]
            return currentFilter.apply(to: all, keeping: keeping, folderLabels: labels)
        }
        return visibleCache.photos(keeping: keeping, isSimilarity: false) {
            let labels = currentFilter.sortKey.usesFolderLabels ? folderLabels : [:]
            return currentFilter.apply(to: all, keeping: keeping, folderLabels: labels)
        }
    }

    /// The photos that pass the filter, in the chosen order: what Grid shows and what the arrow keys walk. The
    /// current photo stays in the list after a decision takes it out of the filter, until it stops being
    /// current, so the view never jumps under the photographer's fingers (G-6).
    /// When visual similarity groups are active, returns the frozen group members in group order.
    public var visible: [Photo] {
        if let groups = activeSimilarityGroups {
            // Register dependency on `photos` so `withObservationTracking` observes in-place decision updates on cache hits.
            _ = photos
            return visibleCache.photos(keeping: nil, isSimilarity: true) {
                var result: [Photo] = []
                result.reserveCapacity(groups.reduce(0) { $0 + $1.memberURLs.count })
                for group in groups {
                    for url in group.memberURLs {
                        if let photo = photo(for: url) {
                            result.append(photo)
                        }
                    }
                }
                return result
            }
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

    private typealias LivePhotoQueueItem = LivePhotoResolutionQueue<LivePhotoDerivedCache.ContentIDKey, PhotoFormat>.Item

    @ObservationIgnored public var onEmptyWithSubfolders: (([URL]) -> Void)?
    @ObservationIgnored private var injectedWriter: SidecarWriteQueue?
    @ObservationIgnored private var observerTokens: [(source: FolderSource, id: UUID)] = []
    @ObservationIgnored private var sourcesByFolder: [URL: FolderSource] = [:]
    @ObservationIgnored private var listCoalescer = ListRebuildCoalescer()
    @ObservationIgnored private var listCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var livePhotoQueue = LivePhotoResolutionQueue<LivePhotoDerivedCache.ContentIDKey, PhotoFormat>()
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
        lastReplacedURLs = [:]
        catalogCache.invalidateForListChange()
        activeSimilarityCache.invalidateForListChange()
        if livePhotoQueue.reset() {
            livePhotoResolutionTask?.cancel()
        }
        livePhotoResolutionTask = nil
        livePhotoPairs = [:]
        livePhotoCache.invalidatePairs()
        splitLivePhotoStills = []
        splitLivePhotoPairs = [:]
        isResolvingLivePhotos = false
        currentURL = nil
        selection.removeAll()
        loupeSelection.removeAll()
        undoStack.removeAll()
        lastReplacedURLs = [:]
        filter = PhotoFilter()
        similarityGroups = nil
        burstExpansion.resetOverrides()
        livePhotoExpansion.resetOverrides()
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
            let token = source.addObserver(owner: self) { [weak self, weak source] change in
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
        lastReplacedURLs = [:]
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
        splitLivePhotoStills = []
        splitLivePhotoPairs = [:]
        livePhotoCache.invalidateAll()
        isResolvingLivePhotos = false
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
        case .rebuildNow(let removed, let replaced, let cancelTimer):
            if cancelTimer {
                listCoalesceTask?.cancel()
                listCoalesceTask = nil
            }
            rebuildPhotos(removed: removed, replaced: replaced)
            syncStatus()
            applyPendingRestoreAndFocusIfNeeded()
        }
    }

    private func handleSourceChange(_ change: FolderSource.Change, from source: FolderSource) {
        switch change {
        case .listChanged(let removed, let replaced):
            applyListCoalescerEvent(.listChanged(removed: removed, replaced: replaced, context: currentLoadContext))
        case .photosUpdated(let updated):
            var needsLivePhotoReevaluation = false
            for photo in updated {
                if let index = position(of: photo.url) {
                    let previous = photos[index]
                    if (LivePhotoPairing.isEligibleStill(photo) || LivePhotoPairing.isEligibleVideo(photo)),
                       (previous.fileSize != photo.fileSize || previous.modificationDate != photo.modificationDate) {
                        needsLivePhotoReevaluation = true
                    }
                    var nextPhoto = photo
                    nextPhoto.livePhotoVideo = previous.livePhotoVideo
                    photos[index] = nextPhoto
                    if let existingPair = livePhotoPairs[photo.url] {
                        livePhotoPairs[photo.url] = LivePhotoPair(
                            still: nextPhoto,
                            video: existingPair.video,
                            contentIdentifier: existingPair.contentIdentifier
                        )
                    }
                } else if let stillURL = livePhotoCache.stillURL(forVideoURL: photo.url),
                          let index = position(of: stillURL),
                          let existingVideo = photos[index].livePhotoVideo {
                    if existingVideo.fileSize != photo.fileSize || existingVideo.modificationDate != photo.modificationDate {
                        needsLivePhotoReevaluation = true
                    }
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
            if needsLivePhotoReevaluation {
                applyListCoalescerEvent(.listChanged(removed: [], replaced: [:], context: currentLoadContext))
            } else if !listCoalescer.isBatching {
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

    private func rebuildPhotos(removed: Set<URL>, replaced: [URL: URL] = [:]) {
        rebuildPhotosCount &+= 1
        lastReplacedURLs = replaced
        let rawMerged = sources.count == 1 ? sources[0].photos : sources.flatMap(\.photos).sorted(by: Photo.isOrderedBefore)
        let candidates = LivePhotoPairing.candidateFiles(in: rawMerged)
        let (identifiers, uncached) = livePhotoCache.partitionCandidates(candidates)

        if !replaced.isEmpty {
            if let current = currentURL, let mapped = replaced[current] {
                currentURL = mapped
            }
            let remapReplaced: (URL) -> URL = { url in replaced[url] ?? url }
            remapSelection(&selection, using: remapReplaced)
            remapSelection(&loupeSelection, using: remapReplaced)
            undoStack.remapURLs(replaced)
            if let groups = similarityGroups {
                similarityGroups = groups.map { group in
                    let nextAnchor = replaced[group.anchorURL] ?? group.anchorURL
                    var seen = Set<URL>()
                    var nextMembers: [URL] = []
                    nextMembers.reserveCapacity(group.memberURLs.count)
                    for url in group.memberURLs {
                        let mapped = replaced[url] ?? url
                        if seen.insert(mapped).inserted {
                            nextMembers.append(mapped)
                        }
                    }
                    return SimilarityGroup(
                        id: group.id,
                        anchorURL: nextAnchor,
                        memberURLs: nextMembers,
                        minSimilarity: group.minSimilarity
                    )
                }
            }
            for (oldURL, newURL) in replaced {
                if splitLivePhotoStills.remove(oldURL) != nil {
                    splitLivePhotoStills.insert(newURL)
                }
                if livePhotoExpansion.isExpanded(oldURL) {
                    livePhotoExpansion.removeOverride(oldURL)
                    livePhotoExpansion.setExpanded(newURL)
                } else {
                    livePhotoExpansion.removeOverride(oldURL)
                }
            }
        }

        if !removed.isEmpty {
            for url in removed {
                splitLivePhotoStills.remove(url)
                if let stillURL = livePhotoCache.splitStillURL(forVideoURL: url) {
                    splitLivePhotoStills.remove(stillURL)
                }
                livePhotoExpansion.removeOverride(url)
                if let stillURL = livePhotoCache.stillURL(forVideoURL: url) {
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
        livePhotoCache.updatePairs(from: paired)
        splitLivePhotoPairs = paired.splitPairs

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
        catalogCache.invalidateForListChange()
        activeSimilarityCache.invalidateForListChange()
        folderLabelCache.registerScannedFolderAliases(for: sources)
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
                currentSelectable = currentURL.map { url in
                    visibleIndex(of: url) != nil
                        || projection.index(for: url).map { projection.entries[$0].photo.url == url } == true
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
    ) async -> [(LivePhotoDerivedCache.ContentIDKey, ContentIdentifier?)] {
        await withTaskGroup(of: (LivePhotoDerivedCache.ContentIDKey, ContentIdentifier?)?.self) { group in
            var results: [(LivePhotoDerivedCache.ContentIDKey, ContentIdentifier?)] = []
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
                self.livePhotoCache.storeContentIdentifiers(resolved)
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
        catalogCache.position(of: url, in: photos)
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
        let shown = Set(gridPhotos.map(\.url))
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
        let canonical = livePhotoCache.canonicalURL(for: url)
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
        var byCanonicalPath: [String: Photo]?
        let items: [OriginalTransfer.TransferItem] = targets.map { target in
            if let photo = photo(for: target) {
                return OriginalTransfer.TransferItem(photo: photo)
            }
            if byCanonicalPath == nil {
                byCanonicalPath = Dictionary(
                    photos.map { (CanonicalURL.lowercaseKey(for: $0.url), $0) },
                    uniquingKeysWith: { first, _ in first }
                )
            }
            if let photo = byCanonicalPath?[CanonicalURL.lowercaseKey(for: target)] {
                return OriginalTransfer.TransferItem(photo: photo)
            }
            return OriginalTransfer.TransferItem(primaryURL: target)
        }
        return OriginalTransfer.urls(
            for: items,
            sidecarIndexForFolder: { folderURL in
                let owner = sourcesByFolder[folderURL.standardizedFileURL]
                    ?? sourcesByFolder[FolderSourceRegistry.canonicalURL(for: folderURL)]
                return owner?.sidecarIndex() ?? SidecarIndex(folder: folderURL)
            },
            sidecarNaming: sidecarNaming
        )
    }

    public func decision(for url: URL) -> Decision? {
        let canonical = livePhotoCache.canonicalURL(for: url)
        guard let i = position(of: canonical) else { return nil }
        return photos[i].decision
    }

    public var currentPhoto: Photo? {
        if let i = currentIndex { return visible[i] }
        guard let currentURL,
              let stillURL = livePhotoCache.stillURL(forVideoURL: currentURL),
              let pair = livePhotoPairs[stillURL],
              let stillIndex = position(of: stillURL) else { return nil }
        var video = pair.video
        video.decision = photos[stillIndex].decision
        video.sidecar = photos[stillIndex].sidecar
        return video
    }

    // MARK: cached projections

    /// Multi-frame stack membership keyed by photo URL, computed over the full list in capture-time order.
    /// Cached across decision edits; recomputed only when the photo list/capture times, `stackRule`, or `burstScope` change.
    public var burstMembers: [URL: BurstMember] {
        let all = photos
        let rule = stackRule
        let scope = burstScope
        return catalogCache.burstMembers(in: all, rule: rule, scope: scope)
    }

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

        return gridProjectionCache.snapshot(
            listEpoch: catalogCache.listEpoch,
            visibleVersion: visibleCache.version,
            effectiveKeeping: keeping,
            stackRule: rule,
            burstScope: scope,
            similarityEpoch: activeSimilarityCache.similarityEpoch
        ) { revision in
            Perf.measure(.gridEntries) {
                let shown = visible
                let collapsible = !activeSimilarity && rule.isEnabled && currentFilter.sortKey == .captureTime
                let members = collapsible ? burstMembers : [:]
                let allowExpandedVideo = !activeSimilarity && !(currentFilter.isNarrowing && currentFilter.mediaType == .photos)
                let effectiveLivePhotoExpansion = activeSimilarity ? LivePhotoExpansionState(defaultMode: .collapsed) : lpExpansion
                return GridProjectionSnapshot.build(
                    revision: revision,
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
        }
    }

    /// Grid cells after folding collapsed multi-frame bursts and expanding any expanded Live Photo pairs.
    public var gridEntries: [BurstGridEntry] {
        gridProjection.entries
    }

    /// Still URL for `url` when it belongs to a Live Photo pair (still or paired MOV), else nil.
    public func livePhotoStillURL(for url: URL) -> URL? {
        if livePhotoPairs[url] != nil { return url }
        return livePhotoCache.stillURL(forVideoURL: url)
    }

    /// Still URL for `url` when it belongs to a currently split Live Photo pair, else nil.
    public func splitLivePhotoStillURL(for url: URL) -> URL? {
        if splitLivePhotoPairs[url] != nil { return url }
        return livePhotoCache.splitStillURL(forVideoURL: url)
    }

    // MARK: extension helpers

    func assignCurrentURL(_ url: URL?) {
        currentURL = url
    }

    func assignSimilarityGroups(_ groups: [SimilarityGroup]?) {
        similarityGroups = groups
    }

    func mutateSelection(_ body: (inout Selection) -> Void) {
        body(&selection)
    }

    func mutateLoupeSelection(_ body: (inout Selection) -> Void) {
        body(&loupeSelection)
    }

    func applyDecisionDirectly(_ decision: Decision, labelPreservation: SidecarInfo.LabelPreservation, to url: URL) {
        source(for: url)?.applyDecision(decision, labelPreservation: labelPreservation, to: url)
    }

    func insertSplitLivePhotoStill(_ url: URL) {
        splitLivePhotoStills.insert(url)
    }

    func removeSplitLivePhotoStill(_ url: URL) -> Bool {
        splitLivePhotoStills.remove(url) != nil
    }

    func forceFlushListRebuild() {
        applyListCoalescerEvent(.forceFlush(removed: []))
    }

    func buildLivePhotoTrashPlan(for targets: [URL]) -> LivePhotoTrashPlan {
        LivePhotoTrashPlan.plan(
            targets: targets,
            photos: photos,
            livePhotoPairs: livePhotoPairs,
            stillURLByVideoURL: livePhotoCache.videoToStillMap
        )
    }

    func applyDecisionBatch(_ updates: [(url: URL, decision: Decision)], undoStepName: String) {
        guard !updates.isEmpty else { return }
        var undoChanges: [DecisionChange] = []
        undoChanges.reserveCapacity(updates.count)
        for update in updates {
            guard let index = position(of: update.url), let owner = source(for: update.url) else { continue }
            let before = photos[index].decision
            let preservationBefore = photos[index].sidecar.labelPreservation
            guard let change = DecisionChange.make(
                url: update.url,
                before: before,
                after: update.decision,
                labelPreservationBefore: preservationBefore
            ) else { continue }
            undoChanges.append(change)
            owner.applyDecision(update.decision, labelPreservation: change.labelPreservationAfter, to: update.url)
        }
        if !undoChanges.isEmpty {
            undoStack.record(UndoStep(name: undoStepName, changes: undoChanges))
        }
    }

    public enum Step: Sendable { case next, previous, first, last }

    /// Moves the current photo. Stops at either end (no wrap-around). Returns whether the photo changed.
    @discardableResult
    public func move(_ step: Step) -> Bool {
        let shown = visible
        guard !shown.isEmpty else { return false }
        let from: Int = if let idx = currentIndex {
            idx
        } else if let currentURL, let stillURL = livePhotoCache.stillURL(forVideoURL: currentURL),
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
            let shown = Set(gridPhotos.map(\.url))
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

    private var gridPhotos: [Photo] {
        gridProjectionMatchesVisible ? visible : gridEntries.map(\.photo)
    }

    /// The photos a cull key acts on in Grid: the selection in screen order, or the current photo alone when
    /// nothing is selected (G-5). Loupe and Compare always use the current photo.
    public var cullTargets: [URL] {
        guard !selection.isEmpty else { return currentURL.map { [$0] } ?? [] }
        return gridPhotos.filter { selection.contains($0.url) }.map(\.url)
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

    public func selectAll() { selection.selectAll(gridPhotos) }
    public func selectNone() { selection.removeAll() }
    public func invertSelection() { selection.invert(gridPhotos) }
    public func select(matching criteria: SelectionCriteria) { selection.select(matching: criteria, in: gridPhotos) }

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

    func remapSelection(_ target: inout Selection, using transform: (URL) -> URL) {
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
        applyClick(url, mode: mode, in: visible)
    }

    func applyClick(_ url: URL, mode: ClickMode, in shown: [Photo]) {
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
        applyExtendSelection(toIndex: index, in: visible)
    }

    func applyExtendSelection(toIndex index: Int, in shown: [Photo]) {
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
        if let currentURL, !shown.contains(where: { $0.url == currentURL }) {
            self.currentURL = nearestShown(to: currentURL, in: shown)
        } else if currentURL == nil {
            currentURL = shown.first?.url
        }
        loupeSelection.retain(shown)
        selection.retain(gridProjectionMatchesVisible ? shown : gridEntries.map(\.photo))
    }

    /// ⌘L.
    public func toggleFilter() { updateFilter { $0.isOn.toggle() } }

    /// The shown photo that follows `url` in the full list, else the one before it, else nil.
    func nearestShown(to url: URL, in shown: [Photo]) -> URL? {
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
            let url = livePhotoCache.canonicalURL(for: rawURL)
            guard seenCanonical.insert(url).inserted else { continue }
            guard let index = position(of: url), let owner = source(for: url) else { continue }
            let before = photos[index].decision
            let decision = action.applied(to: before)
            first = first ?? decision
            let preservationBefore = photos[index].sidecar.labelPreservation
            guard let change = DecisionChange.make(
                url: url,
                before: before,
                after: decision,
                labelPreservationBefore: preservationBefore
            ) else { continue }
            changes.append(change)
            if name.isEmpty { name = action.undoName(from: before, to: decision) }
            owner.applyDecision(decision, labelPreservation: change.labelPreservationAfter, to: url)
        }
        undoStack.record(UndoStep(name: name, changes: changes))
        return first
    }

    // MARK: undo and redo

    public var undoName: String? { undoStack.undoName }
    public var redoName: String? { undoStack.redoName }

    /// Takes back the last action, saves the restored decisions, and moves to the photo it changed so the
    /// photographer sees it (M-09/Q2). Returns details of the restored step, or nil when nothing was undone.
    @discardableResult
    public func undoRestore() -> UndoRestoreResult? {
        guard let step = undoStack.popUndo() else { return nil }
        return restore(step, forward: false)
    }

    @discardableResult
    public func redoRestore() -> UndoRestoreResult? {
        guard let step = undoStack.popRedo() else { return nil }
        return restore(step, forward: true)
    }

    @discardableResult
    public func undo() -> URL? {
        undoRestore()?.primaryURL
    }

    @discardableResult
    public func redo() -> URL? {
        redoRestore()?.primaryURL
    }

    private func restore(_ step: UndoStep, forward: Bool) -> UndoRestoreResult? {
        var affected: [URL] = []
        affected.reserveCapacity(step.changes.count)
        for change in step.changes {
            guard position(of: change.url) != nil, let owner = source(for: change.url) else { continue }
            let decision = forward ? change.after : change.before
            let preservation = forward ? change.labelPreservationAfter : change.labelPreservationBefore
            owner.applyDecision(decision, labelPreservation: preservation, to: change.url, restoring: true)
            affected.append(change.url)
        }
        guard let primary = affected.first else { return nil }
        currentURL = primary
        return UndoRestoreResult(
            direction: forward ? .redo : .undo,
            stepName: step.name,
            primaryURL: primary,
            affectedURLs: affected
        )
    }

    /// Where the next write for `photo` goes: the sidecar it has, else the configured naming style's file (M-18).
    public func sidecarTarget(for photo: Photo) -> URL? {
        let canonicalPhoto: Photo
        if let stillURL = livePhotoCache.stillURL(forVideoURL: photo.url), let idx = position(of: stillURL) {
            canonicalPhoto = photos[idx]
        } else {
            canonicalPhoto = photo
        }
        return source(for: canonicalPhoto.url)?.sidecarTarget(for: canonicalPhoto)
            ?? canonicalPhoto.sidecar.file
            ?? canonicalPhoto.folderURL.appendingPathComponent(sidecarNaming.fileName(for: canonicalPhoto.name))
    }
}
