import AppKit
import Canvas
import Diagnostics
import Imaging
import Library
import SwiftUI

private final class GridCollectionView: NSCollectionView {
    var onPinchToLoupe: ((NSPoint) -> Void)?
    private var gestureRouter = TrackpadGestureRouter()

    override func mouseDown(with event: NSEvent) {
        resignTransientFocus()
        super.mouseDown(with: event)
    }

    override func magnify(with event: NSEvent) {
        if gestureRouter.handlePinchOut(event) {
            onPinchToLoupe?(convert(event.locationInWindow, from: nil))
            return
        }
        super.magnify(with: event)
    }
}

/// A scroll view that reports each layout pass and window change, so Grid can notice a viewport that
/// settled after its first thumbnail request.
final class GridScrollView: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onLayout?() }
    }
}

/// Grid's SwiftUI side: the scroll view the controller builds, nothing more.
struct GridScreen: NSViewRepresentable {
    let controller: GridController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }
    func makeNSView(context: Context) -> NSScrollView { controller.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {}
    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) { coordinator.controller.detach() }

    final class Coordinator {
        let controller: GridController
        init(controller: GridController) { self.controller = controller }
    }
}

/// Grid (M-12): an AppKit collection view with its own layout (`GridLayout`). The folder model stays the source of truth;
/// this watches it and redraws only the cells whose decision changed.
@MainActor
final class GridController: NSObject, NSCollectionViewDataSource {
    private let folder: FolderModel
    private let loupe: LoupeController
    private weak var lightTable: LightTableModel?
    private let loader = GridThumbnailLoader(store: FrameLoader.sharedThumbnails)
    private let videoLoader = VideoThumbnailLoader()
    /// The active cell's glass lens (D-13).
    private let glass = GlassCellLens()

    private struct AttachedView {
        let scrollView: NSScrollView
        let collectionView: NSCollectionView
        let layout: GridLayout
        let bands: BurstBandsBackgroundView
        let boundsObserver: Any
    }

    private var attached: AttachedView?
    #if OXYS_DEV_HOOKS
    var onFolderChanged: (() -> Void)?
    #endif

    private var entries: [BurstGridEntry] = []
    private var photos: [Photo] = []
    private var burstMarks: [BurstMark?] = []
    /// Maps every displayed cell URL and collapsed burst member URL to its cell index.
    private var indexByURL: [URL: Int] = [:]
    /// The positions of the pairs by the file whose pixels the cell shows (the JPEG of a RAW+JPEG pair, V-10);
    /// any other photo shows its own file, so `index(ofShown:)` falls back to `indexByURL`.
    private var indexByShownURL: [URL: Int] = [:]
    private var shownProjectionRevision: Int?
    private var shownCurrent: URL?
    private var wantedRange: Range<Int> = 0..<0
    private var wantedEdge = 0
    private var lastLowerBound = 0
    private var direction: GridPrefetch.Direction = .down
    private var firstScreenToken: Perf.Token?
    private var pendingArrowTokens: [Perf.Token] = []
    private var committedArrowTokens: [Perf.Token] = []
    private var arrowFrameTicker: FlushTicker?
    private var shownSelection = Set<URL>()
    private var shownRevision: Int?
    private var shownLightTableRevision = -1
    private var scrollState: GridScrollState = .unset
    private var attachScroll: GridAttachScrollPlan = .settled
    private(set) var isDecodingAllowed = true

    /// 0 to 4, into `GridGeometry.itemSizes`; remembered between launches.
    private(set) var step: Int = {
        let stored = UserDefaults.standard.object(forKey: "gridThumbnailStep") as? Int
        return GridGeometry.clampedStep(stored ?? GridGeometry.defaultStep)
    }()

    /// Whether folder section headers appear when sorted by Folder.
    var showFolderHeaders = true {
        didSet {
            if showFolderHeaders != oldValue {
                syncLayoutSections()
            }
        }
    }

    var onOpen: (() -> Void)?
    var onContextMenu: ((URL) -> NSMenu?)?
    var onBeginDrag: (([URL], NSEvent, NSView) -> Bool)?
    var onInitialLayoutReady: (() -> Void)?

    init(folder: FolderModel, loupe: LoupeController, lightTable: LightTableModel? = nil) {
        self.folder = folder
        self.loupe = loupe
        self.lightTable = lightTable
        super.init()
        loader.onResolved = { [weak self] key in self?.resolved(key) }
        videoLoader.onResolved = { [weak self] key in self?.resolved(key) }
    }

    // MARK: building

    func makeView() -> NSScrollView {
        detach()
        attachScroll = .pending(scrollState)
        // The right side leaves room for the scroller, so its knob does not sit on the last column.
        let layout = GridLayout()
        layout.itemSize = size

        let bands = BurstBandsBackgroundView()
        let collection = GridCollectionView()
        bands.collectionView = collection
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.isSelectable = false
        collection.backgroundView = bands
        collection.register(GridItem.self, forItemWithIdentifier: GridItem.identifier)
        collection.register(
            GridFolderHeaderView.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: GridFolderHeaderView.identifier
        )
        collection.setAccessibilityLabel("Photos")
        collection.onPinchToLoupe = { [weak self, weak collection] point in
            guard let self, let collection else { return }
            if let indexPath = collection.indexPathForItem(at: point) {
                folder.setCurrentInGrid(index: indexPath.item)
            }
            if folder.currentURL != nil { onOpen?() }
        }

        let scroll = GridScrollView()
        scroll.onLayout = { [weak self] in self?.handleLayout() }
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(white: LoupeView.canvasGray, alpha: 1)
        scroll.contentView.postsBoundsChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewportChanged() }
        }
        attached = AttachedView(scrollView: scroll, collectionView: collection, layout: layout, bands: bands, boundsObserver: observer)
        loader.batchHost = scroll
        videoLoader.batchHost = scroll
        loupe.fallbackHost = scroll

        let projection = folder.gridProjection
        shownProjectionRevision = projection.revision
        entries = projection.entries
        photos = entries.map(\.photo)
        indexByURL = projection.indexByURL
        burstMarks = folder.burstMarks(for: photos)
        shownRevision = currentRevision
        syncLayoutSections()
        rebuildShownURLIndex()
        shownCurrent = folder.currentURL
        shownSelection = folder.selection.urls
        observe()
        // The first layout pass happens once the view is in a window; restore or scroll to the current photo then.
        DispatchQueue.main.async { [weak self] in
            self?.applyInitialScrollIfReady()
            self?.viewportChanged(force: true)
            self?.updateBurstBands()
            self?.onInitialLayoutReady?()
        }
        return scroll
    }

    func detach() {
        if let attached {
            if attachScroll == .settled {
                let clip = attached.scrollView.contentView
                scrollState = .capture(boundsOriginY: clip.bounds.origin.y, topInset: clip.contentInsets.top)
            }
            NotificationCenter.default.removeObserver(attached.boundsObserver)
        }
        attached = nil
        attachScroll = .settled
        loader.batchHost = nil
        videoLoader.batchHost = nil
        if let token = firstScreenToken { Perf.end(token) }
        firstScreenToken = nil
        arrowFrameTicker?.stop()
        arrowFrameTicker = nil
        for token in pendingArrowTokens { Perf.end(token) }
        pendingArrowTokens.removeAll()
        for token in committedArrowTokens { Perf.end(token) }
        committedArrowTokens.removeAll()
    }

    /// A folder is being opened: the first-screen interval runs from here until its thumbnails are drawn.
    func noteOpening() {
        scrollState = .unset
        if let token = firstScreenToken { Perf.end(token) }
        firstScreenToken = Perf.begin(.gridFirstScreen)
        loader.reset()
        videoLoader.reset()
        wantedRange = 0..<0
    }

    // MARK: bench (M-26)

    var gridThumbnailsCachedBytes: Int { loader.cachedBytes }
    var videoThumbnailsCachedBytes: Int { videoLoader.cachedBytes }

    /// What the bench logs at the start of a pass: the columns, the document height and the clip width in points.
    var layoutSummary: (columns: Int, documentHeight: Double, clipWidth: Double) {
        (geometry.columns, Double(attached?.collectionView.frame.height ?? 0), Double(attached?.scrollView.contentView.bounds.width ?? 0))
    }

    func scrollToTop() {
        guard let scrollView = attached?.scrollView else { return }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Scrolls to the bottom at a constant speed, one step per display-link tick, and reports the time between
    /// ticks in milliseconds: a tick that comes late is a frame that was dropped.
    func scrollWithDisplayLink(pointsPerSecond: CGFloat, interval report: @escaping @MainActor (Double) -> Void) async {
        guard let scrollView = attached?.scrollView else { return }
        let driver = GridScroller(scrollView: scrollView, speed: pointsPerSecond, report: report)
        await driver.run()
    }

    // MARK: geometry

    private var size: CGFloat { GridGeometry.itemSizes[step] }

    private var geometry: GridGeometry {
        .grid(itemSize: size, width: attached?.scrollView.contentView.bounds.width ?? 800)
    }

    private var tier: GridThumbnailTier {
        let scale = attached?.scrollView.window?.backingScaleFactor ?? 2
        return GridThumbnailTier.forDisplay(itemSize: size, backingScale: scale)
    }

    private var edge: Int { tier.longEdge }

    private func key(for photo: Photo, edge: Int) -> GridThumbnailLoader.Key {
        .init(frame: FrameLoader.key(for: photo), edge: edge)
    }

    private var effectiveGeometry: GridSectionGeometry {
        attached?.layout.sectionGeometry ?? GridSectionGeometry(base: geometry, inputs: [])
    }

    private func syncLayoutSections() {
        guard let layout = attached?.layout else { return }
        let inputs: [GridSectionGeometry.SectionInput]
        if let similarityGroups = folder.activeSimilarityGroups {
            inputs = GridSectionGeometry.buildSimilarityInputs(groups: similarityGroups)
        } else {
            let sortKey = folder.filter.sortKey
            let wantsHeaders = showFolderHeaders
                && folder.folders.count >= 2
                && (sortKey == .folder || sortKey == .folderThenCaptureTime)
            inputs = wantsHeaders
                ? GridSectionGeometry.buildInputs(photos: photos, folderLabels: folder.folderLabels)
                : []
        }
        if layout.sectionInputs != inputs {
            layout.sectionInputs = inputs
            attached?.collectionView.reloadData()
        }
    }

    // MARK: commands

    func step(_ step: FolderModel.Step) {
        let token = Perf.begin(.gridArrowToFrame)
        guard folder.moveInGrid(step) else {
            Perf.end(token)
            return
        }
        if attached != nil {
            pendingArrowTokens.append(token)
            applySyncCurrentChangeIfPossible()
        } else {
            Perf.end(token)
        }
    }

    func move(_ move: GridGeometry.Move) {
        guard !photos.isEmpty else { return }
        let token = Perf.begin(.gridArrowToFrame)
        let from = folder.currentGridIndex ?? 0
        guard folder.setCurrentInGrid(index: effectiveGeometry.moved(from: from, move, count: photos.count)) else {
            Perf.end(token)
            return
        }
        if attached != nil {
            pendingArrowTokens.append(token)
            applySyncCurrentChangeIfPossible()
        } else {
            Perf.end(token)
        }
    }

    private func applySyncCurrentChangeIfPossible() {
        guard let attached else { return }
        let projection = folder.gridProjection
        guard projection.revision == shownProjectionRevision,
              shownCurrent != folder.currentURL else { return }
        let previous = shownCurrent
        shownCurrent = folder.currentURL
        if let previous, let i = gridIndex(for: previous) { refresh(index: i) }
        if let current = shownCurrent, let i = gridIndex(for: current) {
            refresh(index: i)
            announce(label(for: entries[i]))
            scrollToIndex(i)
        }
        flushPendingArrowTokens(on: attached.scrollView)
    }

    /// `⇧`-arrow: moves the active photo like the plain arrow and selects the range to it (M-19).
    func extend(_ move: GridGeometry.Move) {
        guard !photos.isEmpty else { return }
        let from = folder.currentGridIndex ?? 0
        folder.extendSelectionInGrid(toIndex: effectiveGeometry.moved(from: from, move, count: photos.count))
    }

    func resize(by delta: Int) {
        let next = GridGeometry.clampedStep(step + delta)
        guard next != step else { return }
        step = next
        UserDefaults.standard.set(step, forKey: "gridThumbnailStep")
        attached?.layout.itemSize = size
        scrollToCurrent()
        viewportChanged(force: true)
        refreshAllVisible()
        updateBurstBands()
        announce("\(Int(size)) point thumbnails, \(geometry.columns) per row")
    }

    private func updateBurstBands() {
        guard let attached else { return }
        let bounds = attached.scrollView.contentView.bounds
        let g = attached.layout.geometry
        let range = g.visibleRange(offset: bounds.minY, height: bounds.height, count: photos.count)
        let segments = BurstGrouping.gridSegments(photos: photos, marks: burstMarks, visible: range, geometry: g)
        attached.bands.update(segments: segments, scrollOrigin: bounds.origin)
    }

    // MARK: observation

    private func observe() {
        guard attached != nil else { return }
        withObservationTracking {
            _ = folder.visible
            _ = folder.currentURL
            _ = folder.selection
            _ = folder.stackRule
            _ = folder.burstScope
            _ = folder.burstExpansion
            _ = folder.livePhotoExpansion
            _ = folder.livePhotoPairs
            _ = folder.filter
            _ = folder.similarityGroups
            _ = lightTable?.revision
        } onChange: { [weak self] in
            // Runs before the change lands; look at the folder once it has.
            Task { @MainActor in self?.folderChanged() }
        }
    }

    private func flushPendingArrowTokens(on scrollView: NSScrollView) {
        guard !pendingArrowTokens.isEmpty else { return }
        committedArrowTokens.append(contentsOf: pendingArrowTokens)
        pendingArrowTokens.removeAll()
        guard arrowFrameTicker == nil else { return }
        let ticker = FlushTicker { [weak self] in self?.endCommittedArrowTokens() }
        guard ticker.start(on: scrollView) else {
            endCommittedArrowTokens()
            return
        }
        arrowFrameTicker = ticker
    }

    private func endCommittedArrowTokens() {
        arrowFrameTicker?.stop()
        arrowFrameTicker = nil
        let tokens = committedArrowTokens
        committedArrowTokens.removeAll()
        for token in tokens { Perf.end(token) }
    }

    func syncAfterDecisionChange() {
        applyFolderChanges()
    }

    /// Briefly highlights restored cells in Grid after undo or redo (B-42).
    func highlightRestored(urls: [URL]) {
        guard let collectionView = attached?.collectionView else { return }
        collectionView.layoutSubtreeIfNeeded()
        let indices = Set(urls.compactMap { gridIndex(for: $0) })
        for index in indices {
            guard let cell = collectionView.item(at: IndexPath(item: index, section: 0))?.view as? GridCellView else { continue }
            cell.flashHighlight()
        }
    }

    #if OXYS_DEV_HOOKS
    var areVisibleThumbnailsReady: Bool {
        guard attached != nil else { return false }
        if photos.isEmpty { return true }
        guard !wantedRange.isEmpty else { return false }
        let edge = wantedEdge
        return wantedRange.allSatisfy { isResolved(photos[$0], edge: edge) }
    }

    func setThumbnailStep(_ newStep: Int) {
        let clamped = GridGeometry.clampedStep(newStep)
        resize(by: clamped - step)
    }
    #endif

    private func folderChanged() {
        guard attached != nil else { return }
        defer { observe() }
        applyFolderChanges()
    }

    private func applyFolderChanges() {
        guard let attached else { return }
        let projection = folder.gridProjection
        let ltRev = lightTable?.revision ?? -1
        let ltChanged = ltRev != shownLightTableRevision
        shownLightTableRevision = ltRev
        if projection.revision == shownProjectionRevision
            && folder.selection.urls == shownSelection
            && shownCurrent == folder.currentURL {
            if ltChanged { refreshAllVisible() }
            flushPendingArrowTokens(on: attached.scrollView)
            return
        }
        let token = Perf.begin(.gridFolderChanged)
        defer {
            Perf.end(token)
            #if OXYS_DEV_HOOKS
            onFolderChanged?()
            #endif
        }
        if projection.revision == shownProjectionRevision {
            let selection = folder.selection.urls
            if selection != shownSelection {
                for url in selection.symmetricDifference(shownSelection) {
                    if let i = gridIndex(for: url) { refresh(index: i) }
                }
                announceSelection(selection.count)
                shownSelection = selection
            }
            if shownCurrent != folder.currentURL {
                let previous = shownCurrent
                shownCurrent = folder.currentURL
                if let previous, let i = gridIndex(for: previous) { refresh(index: i) }
                if let current = shownCurrent, let i = gridIndex(for: current) {
                    refresh(index: i)
                    announce(label(for: entries[i]))
                    scrollToIndex(i)
                }
            }
            flushPendingArrowTokens(on: attached.scrollView)
            return
        }
        let newEntries = projection.entries
        let new = newEntries.map(\.photo)
        let old = photos
        let cellMetadataChanged = newEntries.count != entries.count
            || !zip(newEntries, entries).allSatisfy { $0.burst == $1.burst && $0.livePhoto == $1.livePhoto }
        let revision = currentRevision
        let sameList = new.count == old.count && ((revision != nil && revision == shownRevision) || zip(new, old).allSatisfy { $0.url == $1.url })
        shownRevision = revision
        shownProjectionRevision = projection.revision
        let oldIndexByURL = indexByURL
        entries = newEntries
        photos = new
        indexByURL = projection.indexByURL
        let newMarks = folder.burstMarks(for: new)
        let marksChanged = newMarks != burstMarks
        burstMarks = newMarks
        syncLayoutSections()
        if !sameList {
            // The photographer scrolled away from the active photo and the list came back in another order (the capture
            // times arriving during a scroll): the view stays where it is. Before, it jumped to the active photo's new
            // place in the middle of the flick.
            let currentWasOnScreen = shownCurrent.flatMap { oldIndexByURL[$0] }.map { wantedRange.contains($0) } ?? true
            let keepsPlace = shownCurrent != nil && shownCurrent == folder.currentURL && !currentWasOnScreen
            rebuildShownURLIndex()
            // The same number of photos in another order (the capture times arriving): the cells on screen stay and
            // show their new photos. A reload would drop them and make about a hundred new ones, 30 ms (P-08).
            if new.count == old.count { refreshAllVisible() } else { attached.collectionView.reloadData() }
            wantedRange = 0..<0
            shownCurrent = folder.currentURL
            shownSelection = folder.selection.urls
            if !keepsPlace { scrollToCurrent() }
            viewportChanged(force: true)
            updateBurstBands()
            flushPendingArrowTokens(on: attached.scrollView)
            return
        }
        let selection = folder.selection.urls
        if selection != shownSelection {
            for url in selection.symmetricDifference(shownSelection) { if let i = gridIndex(for: url) { refresh(index: i) } }
            announceSelection(selection.count)
            shownSelection = selection
        }
        var decisionChanged = false
        var shownAssetChanged = false
        for i in new.indices {
            let decisionDiff = new[i].decision != old[i].decision
            let assetDiff = new[i].shownURL != old[i].shownURL
                || new[i].shownFileSize != old[i].shownFileSize
                || new[i].shownModificationDate != old[i].shownModificationDate
            if decisionDiff { decisionChanged = true }
            if assetDiff { shownAssetChanged = true }
            if decisionDiff || assetDiff {
                refresh(index: i)
            }
        }
        if shownAssetChanged {
            rebuildShownURLIndex()
            viewportChanged(force: true)
        }
        if marksChanged || cellMetadataChanged { refreshAllVisible() }
        if shownCurrent != folder.currentURL {
            let previous = shownCurrent
            shownCurrent = folder.currentURL
            if let previous, let i = gridIndex(for: previous) { refresh(index: i) }
            if let current = shownCurrent, let i = gridIndex(for: current) {
                refresh(index: i)
                announce(label(for: entries[i]))
                scrollToIndex(i)
            }
        }
        if marksChanged || decisionChanged || cellMetadataChanged { updateBurstBands() }
        flushPendingArrowTokens(on: attached.scrollView)
    }

    /// `folder.listRevision` while the list shown is all of the photos in their own order, else nil (a filter, sort,
    /// or collapsed burst makes the Grid list differ from raw `photos`, so a comparison is needed).
    private var currentRevision: Int? {
        if folder.isSimilarityActive { return nil }
        if folder.filter.isNarrowing || !folder.filter.isDefaultSort { return nil }
        if folder.canCollapseBursts && (folder.burstExpansion.defaultMode == .collapsed || !folder.burstExpansion.overrides.isEmpty) { return nil }
        if !folder.livePhotoPairs.isEmpty && (folder.livePhotoExpansion.defaultMode == .expanded || !folder.livePhotoExpansion.overrides.isEmpty) { return nil }
        return folder.listRevision
    }

    private func rebuildShownURLIndex() {
        indexByShownURL = [:]
        for (i, entry) in entries.enumerated() {
            if let companion = entry.photo.companion {
                indexByShownURL[companion.url] = i
            }
        }
    }

    private func gridIndex(for url: URL) -> Int? { indexByURL[url] }

    private func index(ofShown url: URL) -> Int? { indexByShownURL[url] ?? indexByURL[url] }

    private func scrollToIndex(_ index: Int) {
        guard let collectionView = attached?.collectionView else { return }
        collectionView.layoutSubtreeIfNeeded()
        let g = effectiveGeometry
        let rect = NSRect(x: 0, y: g.rowOrigin(of: index) - g.base.spacing, width: 1, height: g.base.itemSize + 2 * g.base.spacing)
        collectionView.scrollToVisible(rect)
    }

    private func scrollToCurrent() {
        guard let index = shownCurrent.flatMap({ gridIndex(for: $0) }) ?? folder.currentGridIndex else { return }
        scrollToIndex(index)
    }

    private func handleLayout() {
        applyInitialScrollIfReady()
        viewportChanged()
    }

    private func applyInitialScrollIfReady() {
        guard case .pending(let state) = attachScroll else { return }
        guard let attached, attached.scrollView.window != nil else { return }
        let clip = attached.scrollView.contentView
        guard clip.bounds.width > 0, clip.bounds.height > 0 else { return }
        attached.collectionView.layoutSubtreeIfNeeded()
        if !photos.isEmpty, attached.collectionView.frame.height <= 0 { return }
        attachScroll = .settled

        let g = effectiveGeometry
        let contentHeight = g.contentHeight(count: photos.count)
        let currentRowOrigin = (shownCurrent.flatMap { gridIndex(for: $0) } ?? folder.currentGridIndex).map { g.rowOrigin(of: $0) }
        let originY = state.restoredOriginY(
            contentHeight: contentHeight,
            viewportHeight: clip.bounds.height,
            topInset: clip.contentInsets.top,
            bottomInset: clip.contentInsets.bottom,
            currentRowOrigin: currentRowOrigin,
            itemSize: g.base.itemSize,
            spacing: g.base.spacing
        )
        clip.scroll(to: NSPoint(x: 0, y: originY))
        attached.scrollView.reflectScrolledClipView(clip)
    }

    // MARK: thumbnails

    private func viewportChanged(force: Bool = false) {
        updateBurstBands()
        guard isDecodingAllowed, let scrollView = attached?.scrollView, !photos.isEmpty else { return }
        let bounds = scrollView.contentView.bounds
        let g = effectiveGeometry
        let range = g.visibleRange(offset: bounds.minY, height: bounds.height, count: photos.count)
        let edge = edge
        // The first pass can run before the view has its size or a window and want nothing; a later layout
        // then finds the same range. When nothing is loading and something visible is missing, ask again.
        let photoStarved = loader.isIdle && !range.allSatisfy {
            let p = photos[$0]
            return p.isVideo || loader.isResolved(key(for: p, edge: edge))
        }
        let videoStarved = videoLoader.isIdle && !range.allSatisfy {
            let p = photos[$0]
            return !p.isVideo || videoLoader.isResolved(key(for: p, edge: edge))
        }
        let starved = photoStarved || videoStarved
        guard force || starved || range != wantedRange || edge != wantedEdge else { return }
        if range.lowerBound != lastLowerBound { direction = range.lowerBound > lastLowerBound ? .down : .up }
        lastLowerBound = range.lowerBound
        wantedRange = range
        wantedEdge = edge
        let order = GridPrefetch.order(visible: range, count: photos.count, columns: g.base.columns, direction: direction)
        var photoKeys: [GridThumbnailLoader.Key] = []
        var videoKeys: [GridThumbnailLoader.Key] = []
        for idx in order {
            let p = photos[idx]
            let k = key(for: p, edge: edge)
            if p.isVideo { videoKeys.append(k) } else { photoKeys.append(k) }
        }
        loader.want(photoKeys)
        videoLoader.want(videoKeys)
        checkFirstScreen()
    }

    private func resolved(_ key: GridThumbnailLoader.Key) {
        if let index = index(ofShown: key.frame.url) { refresh(index: index) }
        checkFirstScreen()
    }

    private func isResolved(_ photo: Photo, edge: Int) -> Bool {
        let k = key(for: photo, edge: edge)
        return photo.isVideo ? videoLoader.isResolved(k) : loader.isResolved(k)
    }

    private func checkFirstScreen() {
        guard let token = firstScreenToken, !wantedRange.isEmpty else { return }
        let edge = wantedEdge
        guard wantedRange.allSatisfy({ isResolved(photos[$0], edge: edge) }) else { return }
        Perf.end(token)
        firstScreenToken = nil
    }

    // MARK: cells

    private var visibleItems: [(index: Int, cell: GridCellView)] {
        guard let collectionView = attached?.collectionView else { return [] }
        return collectionView.visibleItems().compactMap { item in
            guard let cell = item.view as? GridCellView, let path = collectionView.indexPath(for: item) else { return nil }
            return (path.item, cell)
        }
    }

    private func refresh(index: Int) {
        guard let item = attached?.collectionView.item(at: IndexPath(item: index, section: 0)), let cell = item.view as? GridCellView
        else { return }
        configureCell(cell, at: index)
    }

    private func refreshAllVisible() {
        for item in visibleItems { configureCell(item.cell, at: item.index) }
    }

    private func configureCell(_ cell: GridCellView, at index: Int) {
        cell.configure(presentation(at: index), onPointerAction: { [weak self] action, event, view in
            self?.handlePointerAction(action, event: event, in: view) ?? false
        }, onContextMenu: { [weak self] url in
            self?.onContextMenu?(url)
        }, onToggleBurst: { [weak self] burstID in
            self?.toggleBurst(burstID)
        }, onToggleLivePhoto: { [weak self] stillURL in
            self?.toggleLivePhoto(stillURL)
        })
    }

    func shedDecodedBuffers() {
        isDecodingAllowed = false
        wantedRange = 0..<0
        loader.shedMemory()
        videoLoader.shedMemory()
        refreshAllVisible()
    }

    func handleMemoryPressure(_ level: MemoryPressure) {
        if !isDecodingAllowed {
            loader.shedMemory()
            videoLoader.shedMemory()
            refreshAllVisible()
            return
        }
        var keepPhotos: Set<GridThumbnailLoader.Key> = []
        var keepVideos: Set<GridThumbnailLoader.Key> = []
        for item in visibleItems {
            guard photos.indices.contains(item.index) else { continue }
            let photo = photos[item.index]
            let k = key(for: photo, edge: edge)
            if photo.isVideo {
                keepVideos.insert(k)
            } else {
                keepPhotos.insert(k)
            }
        }
        loader.trim(retaining: keepPhotos)
        if level == .critical {
            videoLoader.shedMemory()
        } else {
            videoLoader.trim(retaining: keepVideos)
        }
    }

    func restoreIfNeeded() {
        isDecodingAllowed = true
        loader.flushPendingIfNeeded()
        videoLoader.flushPendingIfNeeded()
        viewportChanged(force: true)
        refreshAllVisible()
    }

    /// What a cell shows for the photo at `index`: its thumbnail (or one of the other size while that loads). The
    /// active photo's cell shows it through the glass lens, with its marks under the glass (D-13).
    private func presentation(at index: Int) -> GridCellView.Content {
        let entry = entries[index]
        let photo = entry.photo
        let activeTier = tier
        let primary = key(for: photo, edge: activeTier.longEdge)
        let isVideo = photo.isVideo
        let hit = cachedThumbnailEntry(for: photo, primary: primary, fallbacks: activeTier.fallbackTiers)
        let shownKey = hit?.key
        let plain = hit?.image
        let failed = isVideo ? videoLoader.isFailed(primary) : loader.isFailed(primary)
        let duration = isVideo ? (photo.videoDuration ?? videoLoader.duration(for: primary.frame)) : nil
        let isCurrent = folder.currentURL.map { entry.contains($0) } ?? false
        let onLightTable = lightTable?.contains(photo: photo) ?? false
        let look = GlassCellLens.Look.bevel
        // A photo without a preview keeps "No preview" in the badge view, so its lens carries no marks.
        let lens = isCurrent ? glass.image(
            plain: plain, imageKey: shownKey, decision: failed ? .none : photo.decision, isPair: !failed && photo.isPair,
            isOnLightTable: !failed && onLightTable,
            isSelected: folder.selection.contains(photo.url), points: size, scale: attached?.scrollView.window?.backingScaleFactor ?? 2,
            tile: GridCellView.tileGray, look: look, appearance: attached?.scrollView.effectiveAppearance, signpost: .glassLens) : nil
        let surface: GridCellView.Surface = lens.map { .glass($0, corner: look.corner) } ?? .tile(plain)
        let status: GridCellView.Status = failed ? .failed : .normal(decision: photo.decision, isPair: photo.isPair, isOnLightTable: onLightTable)
        return .init(url: photo.url, surface: surface, status: status,
                     isCurrent: isCurrent, isSelected: folder.selection.contains(photo.url),
                     label: label(for: entry), burst: entry.burst, livePhoto: entry.livePhoto,
                     isVideo: isVideo, videoDuration: duration)
    }

    private func label(for entry: BurstGridEntry) -> String {
        let duration = entry.photo.isVideo ? (entry.photo.videoDuration ?? videoLoader.duration(for: FrameLoader.key(for: entry.photo))) : nil
        let base = entry.photo.cellLabel(
            burst: folder.burstMember(for: entry.photo.url),
            videoDuration: duration,
            livePhoto: entry.livePhoto,
            isOnLightTable: lightTable?.contains(photo: entry.photo) ?? false
        )
        if case .collapsed(_, let count, _) = entry.burst {
            return "\(base), collapsed stack of \(count) photos"
        }
        return base
    }

    private func toggleBurst(_ burstID: Int) {
        let wasCollapsed = folder.burstExpansion.isCollapsed(burstID)
        folder.toggleBurst(burstID)
        announce(wasCollapsed ? "Expanded stack" : "Collapsed stack")
    }

    private func toggleLivePhoto(_ stillURL: URL) {
        let wasExpanded = folder.livePhotoExpansion.isExpanded(stillURL)
        folder.toggleLivePhoto(stillURL)
        announce(wasExpanded ? "Collapsed Live Photo" : "Expanded Live Photo")
    }

    func cachedThumbnail(for photo: Photo) -> CGImage? {
        let activeTier = tier
        let primary = key(for: photo, edge: activeTier.longEdge)
        return cachedThumbnailEntry(for: photo, primary: primary, fallbacks: activeTier.fallbackTiers)?.image
    }

    private func cachedThumbnailEntry(
        for photo: Photo,
        primary: GridThumbnailLoader.Key,
        fallbacks: [GridThumbnailTier]
    ) -> (key: GridThumbnailLoader.Key, image: CGImage)? {
        ThumbnailCacheLookup.cachedEntry(
            isVideo: photo.isVideo,
            photoLoader: loader,
            videoLoader: videoLoader,
            primary: primary,
            fallbacks: fallbacks
        ) { edge in
            key(for: photo, edge: edge)
        }
    }

    private func dragTargets(startingAt anchorURL: URL) -> [URL] {
        folder.selection.contains(anchorURL) ? folder.cullTargets : [anchorURL]
    }

    private func handlePointerAction(_ action: GridPointerTracker.Action, event: NSEvent, in view: NSView) -> Bool {
        switch action {
        case .open(let url):
            folder.setCurrent(url)
            onOpen?()
            return true
        case .click(let url, let mode):
            folder.clickInGrid(url, mode: mode)
            return true
        case .activatePlain(let url):
            // A plain click makes the photo active and ends any selection, so a cull key cannot reach photos
            // the photographer no longer sees as chosen (M-19).
            folder.setCurrent(url)
            folder.selectNone()
            return true
        case .beginDrag(let anchorURL):
            return onBeginDrag?(dragTargets(startingAt: anchorURL), event, view) ?? false
        }
    }

    private func announceSelection(_ count: Int) {
        announce(count == 0 ? "Selection cleared" : count == 1 ? "1 photo selected" : "\(count.formatted()) photos selected")
    }

    private func announce(_ phrase: String) {
        guard let scrollView = attached?.scrollView else { return }
        NSAccessibility.post(element: scrollView, notification: .announcementRequested, userInfo: [
            .announcement: phrase, .priority: NSAccessibilityPriorityLevel.low.rawValue,
        ])
    }

    // MARK: NSCollectionViewDataSource

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { photos.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GridItem.identifier, for: indexPath)
        if let cell = item.view as? GridCellView { configureCell(cell, at: indexPath.item) }
        return item
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
        at indexPath: IndexPath
    ) -> NSView {
        let view = collectionView.makeSupplementaryView(
            ofKind: kind,
            withIdentifier: GridFolderHeaderView.identifier,
            for: indexPath
        )
        let sections = effectiveGeometry.sections
        if let header = view as? GridFolderHeaderView, sections.indices.contains(indexPath.item) {
            header.configure(section: sections[indexPath.item])
        }
        return view
    }
}

/// Drives `GridController.scrollWithDisplayLink`.
@MainActor
private final class GridScroller: NSObject {
    private let scrollView: NSScrollView
    private let speed: CGFloat
    private let report: @MainActor (Double) -> Void
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var continuation: CheckedContinuation<Void, Never>?

    init(scrollView: NSScrollView, speed: CGFloat, report: @escaping @MainActor (Double) -> Void) {
        self.scrollView = scrollView
        self.speed = speed
        self.report = report
    }

    func run() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
            link = scrollView.displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let clip = scrollView.contentView
        let maxY = (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height
        if let last {
            report((link.timestamp - last) * 1000)
            let y = clip.bounds.origin.y + speed * CGFloat(link.timestamp - last)
            if y >= maxY {
                link.invalidate()
                self.link = nil
                continuation?.resume()
                continuation = nil
                return
            }
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
        last = link.timestamp
    }
}
