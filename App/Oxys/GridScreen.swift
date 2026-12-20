import AppKit
import Canvas
import Diagnostics
import Imaging
import Library
import SwiftUI

private final class GridCollectionView: NSCollectionView {
    var onPinchToLoupe: ((NSPoint) -> Void)?
    private var pinchTracker = PinchNavigationTracker()

    override func mouseDown(with event: NSEvent) {
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        }
        super.mouseDown(with: event)
    }

    override func magnify(with event: NSEvent) {
        let phase: SwipeTracker.Phase? =
            event.phase.contains(.began) || event.phase.contains(.mayBegin) ? .began :
            event.phase.contains(.changed) ? .changed :
            event.phase.contains(.ended) ? .ended :
            event.phase.contains(.cancelled) ? .cancelled : nil
        if let phase, pinchTracker.update(phase: phase, magnification: event.magnification) == 1 {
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

    init(folder: FolderModel, loupe: LoupeController) {
        self.folder = folder
        self.loupe = loupe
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

    private func folderChanged() {
        guard attached != nil else { return }
        defer { observe() }
        applyFolderChanges()
    }

    private func applyFolderChanges() {
        guard let attached else { return }
        let projection = folder.gridProjection
        if projection.revision == shownProjectionRevision
            && folder.selection.urls == shownSelection
            && shownCurrent == folder.currentURL {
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
            let currentWasOnScreen = shownCurrent.flatMap { gridIndex(for: $0) }.map { wantedRange.contains($0) } ?? true
            let keepsPlace = new.count == old.count && !currentWasOnScreen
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
        for i in new.indices where new[i].decision != old[i].decision {
            decisionChanged = true
            refresh(index: i)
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
        cell.configure(from: self, index: index)
    }

    private func refreshAllVisible() {
        for item in visibleItems { item.cell.configure(from: self, index: item.index) }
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
        viewportChanged(force: true)
        refreshAllVisible()
    }

    /// What a cell shows for the photo at `index`: its thumbnail (or one of the other size while that loads). The
    /// active photo's cell shows it through the glass lens, with its marks under the glass (D-13).
    fileprivate func presentation(at index: Int) -> GridCellView.Content {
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
        let look = GlassCellLens.Look.bevel
        // A photo without a preview keeps "No preview" in the badge view, so its lens carries no marks.
        let lens = isCurrent ? glass.image(
            plain: plain, imageKey: shownKey, decision: failed ? .none : photo.decision, isPair: !failed && photo.isPair,
            isSelected: folder.selection.contains(photo.url), points: size, scale: attached?.scrollView.window?.backingScaleFactor ?? 2,
            tile: GridCellView.tileGray, look: look, signpost: .glassLens) : nil
        let surface: GridCellView.Surface = lens.map { .glass($0, corner: look.corner) } ?? .tile(plain)
        let status: GridCellView.Status = failed ? .failed : .normal(decision: photo.decision, isPair: photo.isPair)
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
            livePhoto: entry.livePhoto
        )
        if case .collapsed(_, let count, _) = entry.burst {
            return "\(base), collapsed stack of \(count) photos"
        }
        return base
    }

    fileprivate func toggleBurst(_ burstID: Int) {
        let wasCollapsed = folder.burstExpansion.isCollapsed(burstID)
        folder.toggleBurst(burstID)
        announce(wasCollapsed ? "Expanded stack" : "Collapsed stack")
    }

    fileprivate func toggleLivePhoto(_ stillURL: URL) {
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
        if photo.isVideo {
            if let image = videoLoader.image(for: primary) { return (primary, image) }
            for fallback in fallbacks {
                let candidate = key(for: photo, edge: fallback.longEdge)
                if let image = videoLoader.image(for: candidate) { return (candidate, image) }
            }
            return nil
        }
        if let image = loader.image(for: primary) { return (primary, image) }
        for fallback in fallbacks {
            let candidate = key(for: photo, edge: fallback.longEdge)
            if let image = loader.image(for: candidate) { return (candidate, image) }
        }
        return nil
    }

    fileprivate func dragTargets(startingAt anchorURL: URL) -> [URL] {
        folder.selection.contains(anchorURL) ? folder.cullTargets : [anchorURL]
    }

    fileprivate func handlePointerAction(_ action: GridPointerTracker.Action, event: NSEvent, in view: NSView) -> Bool {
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
        (item.view as? GridCellView)?.configure(from: self, index: indexPath.item)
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

extension Photo {
    /// What VoiceOver says for a cell: "name, RAW and JPEG, burst 2 of 5, 3 stars, red label" (Grid and the film strip).
    var cellLabel: String { cellLabel(burst: nil) }

    func cellLabel(burst: BurstMember? = nil, videoDuration: VideoDuration? = nil, livePhoto: LivePhotoCellState? = nil) -> String {
        let livePhrase: String? = switch livePhoto {
        case .collapsed: "Live Photo"
        case .expandedStill: "Live Photo, expanded"
        case .expandedVideo: "Live Photo video"
        case nil: isLivePhoto ? "Live Photo" : nil
        }
        return [
            name,
            isVideo ? "video" : nil,
            isVideo ? videoDuration?.spokenSummary : nil,
            livePhrase,
            isPair ? "RAW and JPEG" : nil,
            burst?.spokenSummary,
            decision.isUndecided ? nil : decision.summary,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - cell

final class GridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("grid-item")
    override func loadView() { view = GridCellView() }
}

/// One thumbnail: a gray tile, the image fitted inside it, and a small capsule of marks near the bottom (stars, label
/// letter, reject mark, "R+J") that never relies on color alone. The active photo's cell is a glass lens instead of a
/// tile (D-13), with the marks drawn into it, under the glass.
@MainActor
final class GridCellView: NSView {
    /// How the thumbnail is rendered: on a gray tile (optional image while loading) or inside the active glass lens
    /// (which always carries a composited bitmap and its corner radius).
    enum Surface {
        case tile(CGImage?)
        case glass(CGImage, corner: CGFloat = 3)

        var image: CGImage? {
            switch self {
            case .tile(let image): image
            case .glass(let image, _): image
            }
        }

        var isGlass: Bool { if case .glass = self { true } else { false } }

        var corner: CGFloat {
            switch self {
            case .tile: 3
            case .glass(_, let corner): corner
            }
        }
    }

    /// Either the preview failed ("No preview") or the cell shows the photo's decision and pair badges.
    enum Status {
        case normal(decision: Decision, isPair: Bool)
        case failed

        var isFailed: Bool { if case .failed = self { true } else { false } }
        var isReject: Bool { if case .normal(let decision, _) = self { decision.isReject } else { false } }
    }

    struct Content {
        let url: URL
        let surface: Surface
        let status: Status
        let isCurrent: Bool
        let isSelected: Bool
        let label: String
        var burst: BurstCellState? = nil
        var livePhoto: LivePhotoCellState? = nil
        var isVideo: Bool = false
        var videoDuration: VideoDuration? = nil
    }

    /// The tile behind a thumbnail, as a gray from 0 to 1.
    static let tileGray: Double = 0.2
    /// How much of the accent color a selected cell is tinted with.
    static let selectionTint: CGFloat = 0.28
    /// Offset in points for the two stacked card edges behind a collapsed burst thumbnail.
    private static let stackInset: CGFloat = 7

    private let stackBackLayer = CALayer()
    private let stackMidLayer = CALayer()
    private let frontTileLayer = CALayer()
    private let imageLayer = CALayer()
    private let tintLayer = CALayer()
    private let checkLayer = CATextLayer()
    private let badges = GridBadgeView()
    private let stackBadge = BurstStackBadgeView()
    private let livePhotoBadge = LivePhotoBadgeView()
    private let videoBadge = VideoBadgeView()
    private(set) var url: URL?
    private var burstState: BurstCellState?
    private var livePhotoState: LivePhotoCellState?
    private var pointerTracker = GridPointerTracker()
    private var isCellSelected = false
    private var onPointerAction: ((GridPointerTracker.Action, NSEvent, NSView) -> Bool)?
    private var onContextMenu: ((URL) -> NSMenu?)?
    private var onToggleBurst: ((Int) -> Void)?
    private var onToggleLivePhoto: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: Self.tileGray, alpha: 1).cgColor
        layer?.cornerRadius = 3
        layer?.masksToBounds = true

        stackBackLayer.backgroundColor = NSColor(white: 0.14, alpha: 1).cgColor
        stackBackLayer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        stackBackLayer.borderWidth = 0.5
        stackBackLayer.cornerRadius = 3
        stackBackLayer.isHidden = true
        layer?.addSublayer(stackBackLayer)

        stackMidLayer.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        stackMidLayer.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        stackMidLayer.borderWidth = 0.5
        stackMidLayer.cornerRadius = 3
        stackMidLayer.isHidden = true
        layer?.addSublayer(stackMidLayer)

        frontTileLayer.backgroundColor = NSColor(white: Self.tileGray, alpha: 1).cgColor
        frontTileLayer.cornerRadius = 3
        frontTileLayer.masksToBounds = true
        layer?.addSublayer(frontTileLayer)

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        frontTileLayer.addSublayer(imageLayer)

        tintLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(Self.selectionTint).cgColor
        tintLayer.isHidden = true
        frontTileLayer.addSublayer(tintLayer)

        // A checkmark as well as the tint, so selection never relies on color alone.
        checkLayer.string = "✓"
        checkLayer.fontSize = 13
        checkLayer.alignmentMode = .center
        checkLayer.foregroundColor = NSColor.white.cgColor
        checkLayer.backgroundColor = NSColor.controlAccentColor.cgColor
        checkLayer.cornerRadius = 9
        checkLayer.isHidden = true
        layer?.addSublayer(checkLayer)

        addSubview(badges)
        stackBadge.isHidden = true
        stackBadge.onPress = { [weak self] in
            if let burstID = self?.burstState?.burstID { self?.onToggleBurst?(burstID) }
        }
        addSubview(stackBadge)
        livePhotoBadge.isHidden = true
        addSubview(livePhotoBadge)
        videoBadge.isHidden = true
        addSubview(videoBadge)
        setAccessibilityRole(.cell)
        setAccessibilityElement(true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var frontCardFrame: NSRect {
        guard burstState?.isCollapsed == true else { return bounds }
        let inset = Self.stackInset
        return NSRect(x: 0, y: 0, width: max(bounds.width - inset, 1), height: max(bounds.height - inset, 1))
    }

    override func layout() {
        super.layout()
        let front = frontCardFrame
        let collapsed = burstState?.isCollapsed == true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if collapsed {
            let inset = Self.stackInset
            let mid = inset / 2
            stackBackLayer.frame = NSRect(x: inset, y: inset, width: front.width, height: front.height)
            stackMidLayer.frame = NSRect(x: mid, y: mid, width: front.width, height: front.height)
        }
        frontTileLayer.frame = front
        imageLayer.frame = frontTileLayer.bounds
        tintLayer.frame = frontTileLayer.bounds
        checkLayer.frame = NSRect(x: front.maxX - 24, y: front.maxY - 24, width: 18, height: 18)
        checkLayer.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
        badges.frame = NSRect(x: front.minX, y: front.minY + GridBadgeView.lift, width: front.width, height: GridBadgeView.height)
        let pad: CGFloat = 5
        var topLeftX = front.minX + pad
        if !stackBadge.isHidden {
            let badgeSize = stackBadge.intrinsicContentSize
            stackBadge.frame = NSRect(x: topLeftX,
                                      y: front.maxY - badgeSize.height - pad,
                                      width: badgeSize.width, height: badgeSize.height)
            topLeftX = stackBadge.frame.maxX + 4
        }
        if !livePhotoBadge.isHidden {
            let badgeSize = livePhotoBadge.intrinsicContentSize
            livePhotoBadge.frame = NSRect(x: topLeftX,
                                          y: front.maxY - badgeSize.height - pad,
                                          width: badgeSize.width, height: badgeSize.height)
            topLeftX = livePhotoBadge.frame.maxX + 4
        }
        if !videoBadge.isHidden {
            let badgeSize = videoBadge.intrinsicContentSize
            videoBadge.frame = NSRect(x: topLeftX,
                                      y: front.maxY - badgeSize.height - pad,
                                      width: badgeSize.width, height: badgeSize.height)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func configure(from controller: GridController, index: Int) {
        configure(controller.presentation(at: index), onPointerAction: { [weak controller] action, event, view in
            controller?.handlePointerAction(action, event: event, in: view) ?? false
        }, onContextMenu: { [weak controller] url in
            controller?.onContextMenu?(url)
        }, onToggleBurst: { [weak controller] burstID in
            controller?.toggleBurst(burstID)
        }, onToggleLivePhoto: { [weak controller] stillURL in
            controller?.toggleLivePhoto(stillURL)
        })
    }

    func configure(_ content: Content,
                   onPointerAction: @escaping (GridPointerTracker.Action, NSEvent, NSView) -> Bool,
                   onContextMenu: ((URL) -> NSMenu?)? = nil,
                   onToggleBurst: ((Int) -> Void)? = nil,
                   onToggleLivePhoto: ((URL) -> Void)? = nil) {
        if url != content.url { pointerTracker.cancel() }
        self.onPointerAction = onPointerAction
        self.onContextMenu = onContextMenu
        self.onToggleBurst = onToggleBurst
        self.onToggleLivePhoto = onToggleLivePhoto
        url = content.url
        burstState = content.burst
        livePhotoState = content.livePhoto
        isCellSelected = content.isSelected
        let isGlass = content.surface.isGlass
        let isCollapsed = content.burst?.isCollapsed == true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = content.surface.image
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        // A reject is dimmed; on the lens the bitmap carries the dimming with the marks.
        imageLayer.opacity = content.status.isReject && !isGlass ? 0.35 : 1
        layer?.backgroundColor = (isGlass || isCollapsed) ? nil : NSColor(white: Self.tileGray, alpha: 1).cgColor
        layer?.cornerRadius = isCollapsed ? 0 : content.surface.corner
        stackBackLayer.isHidden = !isCollapsed
        stackMidLayer.isHidden = !isCollapsed
        frontTileLayer.backgroundColor = isGlass ? nil : NSColor(white: Self.tileGray, alpha: 1).cgColor
        frontTileLayer.cornerRadius = content.surface.corner
        frontTileLayer.borderColor = isCollapsed ? NSColor.white.withAlphaComponent(0.3).cgColor : nil
        frontTileLayer.borderWidth = isCollapsed && !isGlass ? 0.5 : 0
        // On the lens the tint is in the bitmap, under the glass.
        tintLayer.isHidden = !content.isSelected || isGlass
        checkLayer.isHidden = !content.isSelected
        CATransaction.commit()
        switch content.burst {
        case .collapsed(_, let count, _):
            stackBadge.isHidden = false
            stackBadge.configure(count: count, collapsed: true)
        case .expanded(_, let count, true, _):
            stackBadge.isHidden = false
            stackBadge.configure(count: count, collapsed: false)
        default:
            stackBadge.isHidden = true
        }
        if let livePhoto = content.livePhoto {
            livePhotoBadge.isHidden = false
            if onToggleLivePhoto != nil && !isCollapsed {
                livePhotoBadge.onPress = { [weak self] in
                    if let stillURL = self?.livePhotoState?.stillURL {
                        self?.onToggleLivePhoto?(stillURL)
                    }
                }
            } else {
                livePhotoBadge.onPress = nil
            }
            livePhotoBadge.configure(state: livePhoto, compact: onToggleLivePhoto == nil)
        } else {
            livePhotoBadge.isHidden = true
            livePhotoBadge.onPress = nil
        }
        if content.isVideo {
            videoBadge.isHidden = false
            videoBadge.configure(duration: content.videoDuration)
        } else {
            videoBadge.isHidden = true
        }
        needsLayout = true
        switch content.status {
        case .failed:
            badges.isHidden = false
            badges.content = .failed
            setAccessibilityLabel("\(content.label), no preview")
        case .normal(let decision, let isPair):
            badges.isHidden = isGlass
            badges.content = .badges(decision: decision, isPair: isPair)
            setAccessibilityLabel(content.label)
        }
        setAccessibilitySelected(content.isCurrent || content.isSelected)
    }

    override func mouseDown(with event: NSEvent) {
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        }
        guard let url else { return }
        var modifiers: GridPointerTracker.Modifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        let point = convert(event.locationInWindow, from: nil)
        let actions = pointerTracker.mouseDown(
            url: url,
            clickCount: event.clickCount,
            modifiers: modifiers,
            isSelected: isCellSelected,
            at: point
        )
        applyPointerActions(actions, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        applyPointerActions(pointerTracker.mouseDragged(to: point), event: event)
    }

    override func mouseUp(with event: NSEvent) {
        applyPointerActions(pointerTracker.mouseUp(), event: event)
    }

    private func applyPointerActions(_ actions: [GridPointerTracker.Action], event: NSEvent) {
        for action in actions {
            let handled = onPointerAction?(action, event, self) ?? false
            if case .beginDrag = action, !handled {
                pointerTracker.cancel()
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pointerTracker.cancel()
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        }
        guard let url else { return nil }
        return onContextMenu?(url)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let url else { return false }
        _ = onPointerAction?(.open(url), NSApp.currentEvent ?? NSEvent(), self)
        return true
    }
}

/// The marks of a decision: one small dark capsule near the bottom of the cell. Draws nothing for an undecided photo.
final class GridBadgeView: NSView {
    static let height: CGFloat = 22
    /// Space between the bottom of the cell and the bottom of the strip (22 pt, with the 20 pt capsule centered in it),
    /// so the capsule's bottom edge is 3 pt above the cell's bottom edge: one height on every cell, whatever the shape
    /// of its picture, and the same on the active cell, so nothing moves when a cell becomes the active one. On the lens
    /// the rim bends the capsule's lower edge; that is accepted (user decision, V-20).
    static let lift: CGFloat = 2

    /// The strip inside a cell of `cellWidth` × `height` points, in a flipped coordinate system (top-left origin).
    static func strip(cellWidth: CGFloat, height cellHeight: CGFloat) -> NSRect {
        NSRect(x: 0, y: cellHeight - Self.height - lift, width: cellWidth, height: Self.height)
    }

    enum Content: Equatable {
        case failed
        case badges(decision: Decision, isPair: Bool)
    }

    var content: Content = .badges(decision: .none, isPair: false) {
        didSet { if content != oldValue { needsDisplay = true } }
    }
    private var accessibilityObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, accessibilityObserver == nil {
            accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
        } else if window == nil, let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            accessibilityObserver = nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        switch content {
        case .failed:
            if let font = Self.font(size: 11) { Self.draw("No preview", at: NSPoint(x: 6, y: 4), color: .white, font: font) }
        case .badges(let decision, let isPair):
            Self.drawBadges(decision: decision, isPair: isPair, in: bounds)
        }
    }

    /// All the marks in one dark capsule with a faint light edge, centered in `strip` (a rectangle in a flipped
    /// coordinate system, `height` tall; V-20, D-13). Also drawn into the lens bitmap of the active cell, so the glass
    /// bends them with the picture. When the marks do not fit in the strip the stars and chips shrink in two steps,
    /// so a rating always reads as a pattern of stars; only the stars of a rating with both chips left over turn into
    /// a star and a number.
    static func drawBadges(decision: Decision, isPair: Bool, in strip: NSRect) {
        guard !decision.isUndecided || isPair else { return }
        struct Level { let star: CGFloat, chip: CGFloat, gap: CGFloat, padding: CGFloat }
        let levels = [Level(star: 12, chip: 16, gap: 6, padding: 7), Level(star: 10.5, chip: 15, gap: 5, padding: 6),
                      Level(star: 9, chip: 14, gap: 4, padding: 5)]
        let height: CGFloat = 20, available = strip.width - 4
        func text(_ level: Level, numeric: Bool) -> NSAttributedString {
            let value = numeric && decision.stars > 1 ? "★\(decision.stars)" : String(repeating: "★", count: decision.stars)
            guard let font = font(size: level.star) else { return NSAttributedString() }
            return NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.systemYellow])
        }
        func width(_ level: Level, numeric: Bool) -> CGFloat {
            var items: [CGFloat] = []
            if decision.isReject { items.append(level.chip) }
            else if decision.stars > 0 { items.append(text(level, numeric: numeric).size().width) }
            if isPair { items.append(level.chip * 2) }
            if decision.label != nil { items.append(level.chip) }
            return items.reduce(0, +) + level.gap * CGFloat(max(items.count - 1, 0)) + 2 * level.padding
        }
        let fitting = levels.first { width($0, numeric: false) <= available }
        let numeric = fitting == nil
        let level = fitting ?? levels[levels.count - 1]
        let total = width(level, numeric: numeric)
        let pill = NSRect(x: strip.midX - total / 2, y: strip.midY - height / 2, width: total, height: height)
        let shape = NSBezierPath(roundedRect: pill, xRadius: height / 2, yRadius: height / 2)
        NSColor.black.withAlphaComponent(0.5).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.2).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        let chip = level.chip
        let letterSize = chip - 5
        var x = pill.minX + level.padding
        let markY = pill.midY - chip / 2
        if decision.isReject {
            let mark = NSRect(x: x, y: markY, width: chip, height: chip)
            NSColor(srgbRed: 0.78, green: 0.06, blue: 0.12, alpha: 1).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 4, yRadius: 4).fill()
            draw("✕", in: mark, color: .white, font: font(size: letterSize, weight: .bold))
            x += chip + level.gap
        } else if decision.stars > 0 {
            let stars = text(level, numeric: numeric)
            let size = stars.size()
            stars.draw(at: NSPoint(x: x, y: pill.midY - size.height / 2))
            x += size.width + level.gap
        }
        if isPair {
            let rect = NSRect(x: x, y: markY, width: chip * 2, height: chip)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            draw("R+J", in: rect, color: .black, font: font(size: letterSize - 1, weight: .bold, monospaced: true))
            x += chip * 2 + level.gap
        }
        if let label = decision.label {
            if NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor {
                let rect = NSRect(x: x, y: markY, width: chip, height: chip)
                label.nsColor.setFill()
                NSBezierPath(ovalIn: rect).fill()
                draw(String(label.letter), in: rect, color: .black, font: font(size: letterSize, weight: .bold, monospaced: true))
            } else {
                let dotSize = min(chip, max(10, round(chip * 0.78)))
                let dotRect = NSRect(x: x + (chip - dotSize) / 2, y: markY + (chip - dotSize) / 2, width: dotSize, height: dotSize)
                label.nsColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
        }
    }

    /// The badge fonts, made once per size. They are made through the failable `NSFont(descriptor:size:)`, because
    /// `systemFont` and `monospacedSystemFont` are imported as non-optional: once one of them gave nil while a newly
    /// opened folder loaded its thumbnails. Swift did not check the nil, and CoreText aborted the app when it copied
    /// the attributes ("attempt to insert nil object", 4 Oct 2026). Nil here: the mark is not drawn, and the next draw
    /// tries again. Same typefaces and metrics as those two calls.
    private static var fonts: [String: NSFont] = [:]

    static func font(size: CGFloat, weight: NSFont.Weight = .regular, monospaced: Bool = false) -> NSFont? {
        let key = "\(size) \(weight.rawValue) \(monospaced)"
        if let font = fonts[key] { return font }
        var descriptor: NSFontDescriptor? = NSFontDescriptor.preferredFontDescriptor(forTextStyle: .body)
        if monospaced { descriptor = descriptor?.withDesign(.monospaced) }
        guard let descriptor = descriptor?.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]]),
              let font = NSFont(descriptor: descriptor, size: size) else { return nil }
        fonts[key] = font
        return font
    }

    @discardableResult
    private static func draw(_ text: String, at point: NSPoint, color: NSColor, font: NSFont) -> CGFloat {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        string.draw(at: point)
        return string.size().width
    }

    private static func draw(_ text: String, in rect: NSRect, color: NSColor, font: NSFont?) {
        guard let font else { return }
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        string.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

private extension ColorLabel {
    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        }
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

/// Interactive top-left count pill on burst cells: clicking expands a collapsed stack or collapses an expanded burst.
@MainActor
private final class BurstStackBadgeView: NSView {
    private static let pillHeight: CGFloat = 17
    private static let horizontalPadding: CGFloat = 5
    private static let iconGap: CGFloat = 3

    private var count = 0
    private var collapsed = true
    private var hovered = false
    private var trackingArea: NSTrackingArea?
    var onPress: (() -> Void)?

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let label = attributedCount
        let textW = ceil(label.size().width)
        let iconW: CGFloat = 11
        return NSSize(width: Self.horizontalPadding * 2 + iconW + Self.iconGap + textW, height: Self.pillHeight)
    }

    func configure(count: Int, collapsed: Bool) {
        guard count != self.count || collapsed != self.collapsed else { return }
        self.count = count
        self.collapsed = collapsed
        toolTip = collapsed ? "Expand stack (\(count) photos)" : "Collapse stack (\(count) photos)"
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
        setAccessibilityLabel(collapsed ? "Expand stack of \(count) photos" : "Collapse stack of \(count) photos")
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    private var attributedCount: NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let color = NSColor.white.withAlphaComponent(hovered ? 0.95 : 0.85)
        return NSAttributedString(string: "\(count)", attributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.black.withAlphaComponent(hovered ? 0.65 : 0.5).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(hovered ? 0.35 : 0.2).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()

        let symbolName = collapsed ? "square.stack.fill" : "square.stack"
        let config = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .medium)
            .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(hovered ? 0.95 : 0.82)]))
        let iconSize: CGFloat = 10
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let iconRect = NSRect(x: Self.horizontalPadding, y: (bounds.height - iconSize) / 2,
                                  width: iconSize, height: iconSize)
            symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0,
                        respectFlipped: true, hints: nil)
        }

        let label = attributedCount
        let textSize = label.size()
        let textX = Self.horizontalPadding + iconSize + Self.iconGap
        let textY = (bounds.height - textSize.height) / 2
        label.draw(at: NSPoint(x: textX, y: textY))
    }
}
