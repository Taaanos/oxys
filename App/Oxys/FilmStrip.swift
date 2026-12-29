import AppKit
import Canvas
import Diagnostics
import Imaging
import Library
import SwiftUI

/// The film strip's SwiftUI side (V-20): the scroll view the controller builds, and a hairline on top that marks
/// where the picture area ends. The band is layout, so it never overlays the photo.
struct FilmStripView: View {
    let controller: FilmStripController

    var body: some View {
        FilmStripRepresentable(controller: controller)
            .frame(height: FilmStripGeometry.bandHeight)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1).allowsHitTesting(false) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Film strip")
    }
}

private struct FilmStripRepresentable: NSViewRepresentable {
    let controller: FilmStripController

    func makeNSView(context: Context) -> NSScrollView { controller.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {}
    static func dismantleNSView(_ view: NSScrollView, coordinator: ()) {}
}

/// A scroll view that never takes the keyboard and turns the wheel into a sideways scroll. A scroll moves the
/// strip and not the active photo; `onScroll` tells the controller the strip is no longer centered on it.
private final class FilmStripScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    var onScroll: (() -> Void)?

    override var acceptsFirstResponder: Bool { false }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func scrollWheel(with event: NSEvent) {
        let sideways = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        guard sideways != 0 else { return }
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let clip = contentView
        let width = (documentView?.frame.width ?? 0) - clip.bounds.width
        let x = min(max(clip.bounds.origin.x - sideways * unit, 0), max(width, 0))
        guard x != clip.bounds.origin.x else { return }
        clip.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(clip)
        onScroll?()
    }
}

private final class FilmStripCollectionView: NSCollectionView {
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        resignTransientFocus()
        super.mouseDown(with: event)
    }
}

private final class FilmStripItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("filmstrip-item")
    override func loadView() { view = GridCellView() }
}

/// The film strip: one row of small thumbnails around the active photo in Loupe, with the Grid's cell and badges.
/// It shows `FolderModel.visible`, follows the active photo with a cut, and is an indicator: a click makes a
/// cell the active photo, and nothing else on it is interactive.
@MainActor
final class FilmStripController: NSObject, NSCollectionViewDataSource {
    /// The thumbnail edge in pixels: an 80 pt cell at 2x.
    static let edge = 160
    /// Pixels per point of the strip's bitmaps, 2x whatever the display.
    private static let edgeScale = CGFloat(edge) / FilmStripGeometry.cellSize
    /// How long after the last key press the strip's loads may start again.
    private static let resumeDelay: Duration = .milliseconds(100)

    private struct AttachedView {
        let scrollView: FilmStripScrollView
        let collectionView: NSCollectionView
        let layout: NSCollectionViewFlowLayout
        let bands: BurstBandsBackgroundView
        let boundsObserver: Any
    }

    private let folder: FolderModel
    private weak var lightTable: LightTableModel?
    private let loader = GridThumbnailLoader(store: FrameLoader.sharedThumbnails, concurrency: 2,
                                             priority: .utility, budget: 16 << 20,
                                             sourceAtLeast: 512)
    private let videoLoader = VideoThumbnailLoader(concurrency: 2, priority: .utility, budget: 16 << 20)
    private var attached: AttachedView?

    private var photos: [Photo] = []
    private var burstMarks: [BurstMark?] = []
    private var indexByURL: [URL: Int] = [:]
    private var indexByShownURL: [URL: Int] = [:]
    private var shownCurrent: URL?
    private var shownSelection: Set<URL> = []
    private var shownFolder: URL?
    private var shownLightTableRevision = -1
    private var wantedRange: Range<Int> = 0..<0
    private var scrolledAway = false
    private var resumeTask: Task<Void, Never>?
    private var refreshToken: Perf.Token?
    private(set) var isDecodingAllowed = true
    /// The active cell's thumbnail seen through the glass lens, made once per photo that becomes active (V-20).
    private let glass = GlassCellLens()
    var onContextMenu: ((URL) -> NSMenu?)?
    var onBeginDrag: (([URL], NSEvent, NSView) -> Bool)?

    var gridThumbnailsCachedBytes: Int { loader.cachedBytes }
    var videoThumbnailsCachedBytes: Int { videoLoader.cachedBytes }

    func cachedThumbnail(for photo: Photo) -> CGImage? {
        let k = key(for: photo)
        return photo.isVideo ? videoLoader.image(for: k) : loader.image(for: k)
    }

    init(folder: FolderModel, lightTable: LightTableModel? = nil) {
        self.folder = folder
        self.lightTable = lightTable
        super.init()
        loader.onResolved = { [weak self] key in self?.resolved(key) }
        videoLoader.onResolved = { [weak self] key in self?.resolved(key) }
    }

    // MARK: building

    func makeView() -> NSScrollView {
        detach()
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = FilmStripGeometry.spacing
        layout.itemSize = NSSize(width: FilmStripGeometry.cellSize, height: FilmStripGeometry.cellSize)

        let bands = BurstBandsBackgroundView()
        let collection = FilmStripCollectionView()
        bands.collectionView = collection
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.isSelectable = false
        collection.backgroundView = bands
        collection.register(FilmStripItem.self, forItemWithIdentifier: FilmStripItem.identifier)

        let scroll = FilmStripScrollView()
        scroll.onLayout = { [weak self] in self?.widthChanged() }
        scroll.onScroll = { [weak self] in self?.scrolledAway = true }
        scroll.documentView = collection
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(white: LoupeView.canvasGray, alpha: 1)
        scroll.contentView.postsBoundsChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshWanted() }
        }
        attached = AttachedView(scrollView: scroll, collectionView: collection, layout: layout, bands: bands, boundsObserver: observer)

        photos = folder.visible
        burstMarks = folder.burstMarks(for: photos)
        reindex()
        shownCurrent = folder.currentURL
        shownSelection = folder.loupeSelection.urls
        if shownFolder != folder.folder {
            loader.reset()
            videoLoader.reset()
            shownFolder = folder.folder
        }
        applyInsets()
        observe()
        DispatchQueue.main.async { [weak self] in
            self?.recenter()
            self?.refreshWanted(force: true)
            self?.updateBurstBands()
        }
        return scroll
    }

    func detach() {
        resumeTask?.cancel()
        resumeTask = nil
        loader.setPaused(false)
        videoLoader.setPaused(false)
        if let attached { NotificationCenter.default.removeObserver(attached.boundsObserver) }
        attached = nil
        if let token = refreshToken { Perf.end(token) }
        refreshToken = nil
        wantedRange = 0..<0
    }

    // MARK: keys

    /// Every key press, held keys included: strip loads wait until the keys stop, so they never compete with the
    /// frame load (V-20). A scrolled strip goes back to the active photo.
    func keyPressed() {
        guard attached != nil else { return }
        loader.setPaused(true)
        videoLoader.setPaused(true)
        resumeTask?.cancel()
        resumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.resumeDelay)
            guard !Task.isCancelled else { return }
            self?.loader.setPaused(false)
            self?.videoLoader.setPaused(false)
        }
        if scrolledAway { recenter() }
    }

    // MARK: geometry

    private var geometry: FilmStripGeometry { FilmStripGeometry(width: attached?.scrollView.contentView.bounds.width ?? 800) }

    private func applyInsets() {
        guard let layout = attached?.layout else { return }
        let g = geometry
        let lead = g.leading(count: photos.count)
        layout.sectionInset = NSEdgeInsets(top: FilmStripGeometry.verticalInset, left: lead,
                                           bottom: FilmStripGeometry.verticalInset, right: lead)
        layout.invalidateLayout()
    }

    private func widthChanged() {
        guard attached != nil else { return }
        applyInsets()
        if !scrolledAway { recenter() }
        refreshWanted()
        updateBurstBands()
    }

    private func updateBurstBands() {
        guard let attached else { return }
        let origin = attached.scrollView.contentView.bounds.origin
        let g = geometry
        let range = g.visibleRange(offset: origin.x, count: photos.count)
        let segments = BurstGrouping.filmStripSegments(photos: photos, marks: burstMarks, visible: range, geometry: g)
        attached.bands.update(segments: segments, scrollOrigin: origin)
    }

    /// A cut to the active photo: no animation.
    private func recenter() {
        guard let attached else { return }
        attached.collectionView.layoutSubtreeIfNeeded()
        scrolledAway = false
        let g = geometry
        let x = g.offset(centering: folder.currentIndex ?? 0, count: photos.count)
        guard x != attached.scrollView.contentView.bounds.origin.x else { return }
        attached.scrollView.contentView.scroll(to: NSPoint(x: x, y: 0))
        attached.scrollView.reflectScrolledClipView(attached.scrollView.contentView)
    }

    // MARK: thumbnails

    private func key(for photo: Photo) -> GridThumbnailLoader.Key {
        .init(frame: FrameLoader.key(for: photo), edge: Self.edge)
    }

    private func isResolved(_ photo: Photo) -> Bool {
        let k = key(for: photo)
        return photo.isVideo ? videoLoader.isResolved(k) : loader.isResolved(k)
    }

    #if OXYS_DEV_HOOKS
    var areVisibleThumbnailsReady: Bool {
        guard attached != nil else { return false }
        if photos.isEmpty { return true }
        guard !wantedRange.isEmpty else { return loader.isIdle && videoLoader.isIdle }
        return wantedRange.allSatisfy { isResolved(photos[$0]) }
    }
    #endif

    private func refreshWanted(force: Bool = false) {
        updateBurstBands()
        guard isDecodingAllowed, let scrollView = attached?.scrollView, !photos.isEmpty else { return }
        let g = geometry
        let range = g.visibleRange(offset: scrollView.contentView.bounds.origin.x, count: photos.count)
        let photoStarved = loader.isIdle && !range.allSatisfy {
            let p = photos[$0]
            return p.isVideo || loader.isResolved(key(for: p))
        }
        let videoStarved = videoLoader.isIdle && !range.allSatisfy {
            let p = photos[$0]
            return !p.isVideo || videoLoader.isResolved(key(for: p))
        }
        let starved = photoStarved || videoStarved
        guard force || starved || range != wantedRange else { return }
        wantedRange = range
        if let token = refreshToken { Perf.end(token) }
        refreshToken = Perf.begin(.filmstripRefresh)
        let center = scrolledAway ? (range.lowerBound + range.upperBound) / 2 : (folder.currentIndex ?? range.lowerBound)
        let order = g.order(visible: range, count: photos.count, center: center)
        var photoKeys: [GridThumbnailLoader.Key] = []
        var videoKeys: [GridThumbnailLoader.Key] = []
        for idx in order {
            let p = photos[idx]
            let k = key(for: p)
            if p.isVideo { videoKeys.append(k) } else { photoKeys.append(k) }
        }
        loader.want(photoKeys)
        videoLoader.want(videoKeys)
        // Everything visible is cached already: the cells were drawn with the cut.
        if range.allSatisfy({ isResolved(photos[$0]) }) { endRefresh() }
    }

    private func endRefresh() {
        guard let token = refreshToken else { return }
        Perf.end(token)
        refreshToken = nil
    }

    private func resolved(_ key: GridThumbnailLoader.Key) {
        if let index = indexByShownURL[key.frame.url] { refresh(index: index) }
        if wantedRange.contains(where: { indexByShownURL[key.frame.url] == $0 }) { endRefresh() }
    }

    // MARK: observation

    private func observe() {
        guard attached != nil else { return }
        withObservationTracking {
            _ = folder.visible
            _ = folder.currentURL
            _ = folder.loupeSelection
            _ = folder.stackRule
            _ = folder.filter
            _ = lightTable?.revision
        } onChange: { [weak self] in
            // Runs before the change lands; look at the folder once it has.
            Task { @MainActor in self?.folderChanged() }
        }
    }

    private func folderChanged() {
        guard let attached else { return }
        defer { observe() }
        let new = folder.visible
        let old = photos
        let sameList = new.count == old.count && zip(new, old).allSatisfy { $0.url == $1.url }
        photos = new
        let newMarks = folder.burstMarks(for: new)
        let marksChanged = newMarks != burstMarks
        burstMarks = newMarks
        let ltRev = lightTable?.revision ?? -1
        let ltChanged = ltRev != shownLightTableRevision
        shownLightTableRevision = ltRev
        if shownFolder != folder.folder {
            loader.reset()
            videoLoader.reset()
            shownFolder = folder.folder
        }
        if !sameList {
            reindex()
            applyInsets()
            attached.collectionView.reloadData()
            shownCurrent = folder.currentURL
            shownSelection = folder.loupeSelection.urls
            recenter()
            refreshWanted(force: true)
            updateBurstBands()
            return
        }
        var decisionChanged = false
        for i in new.indices where new[i].decision != old[i].decision {
            decisionChanged = true
            refresh(index: i)
        }
        if marksChanged || ltChanged {
            for item in attached.collectionView.visibleItems() {
                if let cell = item.view as? GridCellView, let path = attached.collectionView.indexPath(for: item) {
                    configure(cell, index: path.item)
                }
            }
        }
        if shownCurrent != folder.currentURL {
            let previous = shownCurrent
            shownCurrent = folder.currentURL
            if let previous, let i = indexByURL[previous] { refresh(index: i) }
            if let current = shownCurrent, let i = indexByURL[current] { refresh(index: i) }
            recenter()
            refreshWanted(force: true)
        }
        let selection = folder.loupeSelection.urls
        if selection != shownSelection {
            for url in selection.symmetricDifference(shownSelection) {
                if let i = indexByURL[url] { refresh(index: i) }
            }
            shownSelection = selection
            announceSelection(selection.count)
        }
        if marksChanged || decisionChanged { updateBurstBands() }
    }

    private func reindex() {
        indexByURL = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.url, $0) })
        indexByShownURL = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.shownURL, $0) })
    }

    // MARK: cells

    private func refresh(index: Int) {
        guard let item = attached?.collectionView.item(at: IndexPath(item: index, section: 0)), let cell = item.view as? GridCellView
        else { return }
        configure(cell, index: index)
    }

    private func refreshAllVisible() {
        guard let collectionView = attached?.collectionView else { return }
        for item in collectionView.visibleItems() {
            if let cell = item.view as? GridCellView, let path = collectionView.indexPath(for: item) {
                configure(cell, index: path.item)
            }
        }
    }

    func shedDecodedBuffers() {
        isDecodingAllowed = false
        wantedRange = 0..<0
        resumeTask?.cancel()
        resumeTask = nil
        loader.shedMemory()
        videoLoader.shedMemory()
        refreshAllVisible()
    }

    func handleMemoryPressure(_ level: MemoryPressure) {
        if !isDecodingAllowed || level == .critical {
            videoLoader.shedMemory()
            if !isDecodingAllowed {
                refreshAllVisible()
            }
            return
        }
        var keep: Set<GridThumbnailLoader.Key> = []
        for index in wantedRange where photos.indices.contains(index) {
            let photo = photos[index]
            if photo.isVideo {
                keep.insert(key(for: photo))
            }
        }
        videoLoader.trim(retaining: keep)
    }

    func restoreIfNeeded() {
        isDecodingAllowed = true
        refreshWanted(force: true)
        refreshAllVisible()
    }

    private func configure(_ cell: GridCellView, index: Int) {
        let photo = photos[index]
        let key = key(for: photo)
        let isVideo = photo.isVideo
        let isCurrent = photo.url == folder.currentURL
        let isSelected = folder.loupeSelection.contains(photo.url)
        let image = isVideo ? videoLoader.image(for: key) : loader.image(for: key)
        let failed = isVideo ? videoLoader.isFailed(key) : loader.isFailed(key)
        let duration = isVideo ? (photo.videoDuration ?? videoLoader.duration(for: key.frame)) : nil
        // A photo without a preview keeps "No preview" in the badge view, so its lens carries no marks.
        let onLightTable = lightTable?.contains(photo: photo) ?? false
        let look = GlassCellLens.Look.bevel
        let lens = isCurrent ? glass.image(
            plain: image, imageKey: key, decision: failed ? .none : photo.decision, isPair: !failed && photo.isPair,
            isOnLightTable: !failed && onLightTable,
            isSelected: isSelected, points: FilmStripGeometry.cellSize, scale: Self.edgeScale,
            tile: GridCellView.tileGray, look: look, appearance: attached?.scrollView.effectiveAppearance,
            signpost: .glassLens) : nil
        let surface: GridCellView.Surface = lens.map { .glass($0, corner: look.corner) } ?? .tile(image)
        let status: GridCellView.Status = failed ? .failed : .normal(decision: photo.decision, isPair: photo.isPair, isOnLightTable: onLightTable)
        let baseLabel = photo.cellLabel(burst: folder.burstMember(for: photo.url), videoDuration: duration, isOnLightTable: onLightTable)
        let content = GridCellView.Content(
            url: photo.url, surface: surface, status: status,
            isCurrent: isCurrent, isSelected: isSelected,
            label: FileActionTargets.filmStripAccessibilityLabel(base: baseLabel, isCurrent: isCurrent, isSelected: isSelected),
            livePhoto: photo.isLivePhoto ? .collapsed(stillURL: photo.url) : nil,
            isVideo: isVideo, videoDuration: duration)
        cell.configure(content, onPointerAction: { [weak self] action, event, view in
            guard let self else { return false }
            switch action {
            case .open(let url), .activatePlain(let url):
                folder.setCurrent(url)
                folder.clearLoupeSelection()
                return true
            case .click(let url, let mode):
                folder.clickInLoupe(url, mode: mode)
                return true
            case .beginDrag(let url):
                let targets = FileActionTargets.dragTargets(anchorURL: url, selection: folder.loupeSelection, visible: photos)
                return onBeginDrag?(targets, event, view) ?? false
            }
        }, onContextMenu: { [weak self] url in
            self?.onContextMenu?(url)
        })
    }

    private func announceSelection(_ count: Int) {
        guard let scrollView = attached?.scrollView else { return }
        let phrase = count == 0 ? "Selection cleared" : count == 1 ? "1 photo selected" : "\(count.formatted()) photos selected"
        NSAccessibility.post(element: scrollView, notification: .announcementRequested, userInfo: [
            .announcement: phrase, .priority: NSAccessibilityPriorityLevel.low.rawValue,
        ])
    }

    // MARK: NSCollectionViewDataSource

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { photos.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FilmStripItem.identifier, for: indexPath)
        if let cell = item.view as? GridCellView { configure(cell, index: indexPath.item) }
        return item
    }
}
