import AppKit
import Canvas
import Commands
import Diagnostics
import Imaging
import Library
import SwiftUI

extension NSPasteboard.PasteboardType {
    static let lightTableReorder = NSPasteboard.PasteboardType("com.thanosam.oxys.light-table-reorder")
}

/// Fast O(visible) `NSCollectionViewLayout` backed by `LightTableLayoutGeometry`.
final class LightTableCollectionLayout: NSCollectionViewLayout {
    var geometry = LightTableLayoutGeometry(columnsMode: .auto, width: 800) {
        didSet { if geometry != oldValue { invalidateLayout() } }
    }

    private var count: Int { collectionView?.numberOfItems(inSection: 0) ?? 0 }

    override var collectionViewContentSize: NSSize {
        let width = collectionView?.bounds.width ?? geometry.width
        return NSSize(width: width, height: geometry.contentHeight(count: count))
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        geometry.indices(in: rect, count: count).map { index in
            let attr = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
            attr.frame = geometry.frame(of: index)
            return attr
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item >= 0, indexPath.item < count else { return nil }
        let attr = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attr.frame = geometry.frame(of: indexPath.item)
        return attr
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }
}

private final class LightTableScrollView: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

private final class LightTableCollectionView: NSCollectionView {
    var onValidateDrop: ((any NSDraggingInfo) -> NSDragOperation)?
    var onPerformDrop: ((any NSDraggingInfo) -> Bool)?
    var onDropExited: (() -> Void)?
    var onPinchToPreview: ((NSPoint) -> Void)?
    var onBackgroundClick: (() -> Void)?
    private var pinchTracker = PinchNavigationTracker()

    override func mouseDown(with event: NSEvent) {
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        } else if window?.firstResponder is NSControl {
            window?.makeFirstResponder(nil)
        }
        let point = convert(event.locationInWindow, from: nil)
        if indexPathForItem(at: point) == nil,
           event.modifierFlags.isDisjoint(with: [.shift, .command]) {
            onBackgroundClick?()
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
            onPinchToPreview?(convert(event.locationInWindow, from: nil))
            return
        }
        super.magnify(with: event)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        onValidateDrop?(sender) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let clipView = enclosingScrollView?.contentView {
            let pointInClip = clipView.convert(sender.draggingLocation, from: nil)
            let yInViewport = pointInClip.y - clipView.bounds.minY
            let edgeMargin: CGFloat = 36
            let scrollStep: CGFloat = 18
            if yInViewport < edgeMargin {
                let targetY = max(0, clipView.bounds.minY - scrollStep)
                clipView.scroll(to: NSPoint(x: 0, y: targetY))
                enclosingScrollView?.reflectScrolledClipView(clipView)
            } else if yInViewport > clipView.bounds.height - edgeMargin {
                let maxY = max(0, bounds.height - clipView.bounds.height)
                let targetY = min(maxY, clipView.bounds.minY + scrollStep)
                clipView.scroll(to: NSPoint(x: 0, y: targetY))
                enclosingScrollView?.reflectScrolledClipView(clipView)
            }
        }
        return onValidateDrop?(sender) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropExited?()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onPerformDrop?(sender) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onDropExited?()
    }
}

/// Custom dragging source for Light Table reordering (internal `.move`) and Finder export drags (external `.copy`).
/// Carries ordered canonical IDs under `.lightTableReorder` even when dragging missing placeholders.
@MainActor
private final class LightTableDragSource: NSObject, NSDraggingSource {
    private static let previewLimit = 5
    private static let previewBoxEdge: CGFloat = 96

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication: .copy
        case .withinApplication: [.move, .copy]
        @unknown default: .copy
        }
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func begin(
        movingItems: [LightTableItem],
        fileURLs: [URL],
        event: NSEvent,
        in sourceView: NSView,
        thumbnailForItem: (LightTableItem) -> NSImage?
    ) -> Bool {
        guard !movingItems.isEmpty else { return false }
        let origin = sourceView.convert(event.locationInWindow, from: nil)
        let encodedIDs = try? JSONEncoder().encode(movingItems.map(\.id.canonicalPath))
        let emptyFrame = NSRect(
            x: origin.x - Self.previewBoxEdge / 2,
            y: origin.y - Self.previewBoxEdge / 2,
            width: Self.previewBoxEdge,
            height: Self.previewBoxEdge
        )

        var draggingItems: [NSDraggingItem] = []

        if !fileURLs.isEmpty {
            let previewURLs = Set(movingItems.prefix(Self.previewLimit).map(\.primaryURL))
            let itemsByPrimary = Dictionary(
                movingItems.map { ($0.primaryURL, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for (index, url) in fileURLs.enumerated() {
                let pbItem = NSPasteboardItem()
                pbItem.setString(url.absoluteString, forType: .fileURL)
                if index == 0, let encodedIDs {
                    pbItem.setData(encodedIDs, forType: .lightTableReorder)
                }
                let item = NSDraggingItem(pasteboardWriter: pbItem)
                if previewURLs.contains(url), let ltItem = itemsByPrimary[url] {
                    let image = thumbnailForItem(ltItem) ?? NSWorkspace.shared.icon(forFile: url.path)
                    let frame = Self.aspectFitRect(for: image.size, centeredAt: origin, maxEdge: Self.previewBoxEdge)
                    item.setDraggingFrame(frame, contents: image)
                } else {
                    item.draggingFrame = emptyFrame
                    item.imageComponentsProvider = { [] }
                }
                draggingItems.append(item)
            }
        } else {
            // Missing placeholders have no file URL on disk, so emit a reorder-only dragging item.
            let pbItem = NSPasteboardItem()
            if let encodedIDs {
                pbItem.setData(encodedIDs, forType: .lightTableReorder)
            } else {
                pbItem.setString(movingItems[0].id.canonicalPath, forType: .lightTableReorder)
            }
            let item = NSDraggingItem(pasteboardWriter: pbItem)
            let image = thumbnailForItem(movingItems[0])
                ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                ?? NSImage(size: NSSize(width: 48, height: 48))
            let frame = Self.aspectFitRect(for: image.size, centeredAt: origin, maxEdge: Self.previewBoxEdge)
            item.setDraggingFrame(frame, contents: image)
            draggingItems.append(item)
        }

        let session = sourceView.beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = movingItems.count > 1 ? .pile : .none
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }

    private static func aspectFitRect(for size: NSSize, centeredAt origin: NSPoint, maxEdge: CGFloat) -> NSRect {
        guard size.width > 0, size.height > 0 else {
            return NSRect(x: origin.x - maxEdge / 2, y: origin.y - maxEdge / 2, width: maxEdge, height: maxEdge)
        }
        let scale = min(maxEdge / size.width, maxEdge / size.height)
        let width = max(24, (size.width * scale).rounded())
        let height = max(24, (size.height * scale).rounded())
        return NSRect(x: origin.x - width / 2, y: origin.y - height / 2, width: width, height: height)
    }
}

/// SwiftUI wrapper for the AppKit Light Table grid.
struct LightTableGridView: NSViewRepresentable {
    let model: LightTableModel

    func makeCoordinator() -> LightTableGridController {
        LightTableGridController(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeView()
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}

    static func dismantleNSView(_ view: NSScrollView, coordinator: LightTableGridController) {
        coordinator.detach()
    }
}

@MainActor
final class LightTableGridController: NSObject, NSCollectionViewDataSource {
    private let model: LightTableModel
    private let layout = LightTableCollectionLayout()
    private let glass = GlassCellLens()
    private let dragSource = LightTableDragSource()
    private let dropIndicator = CALayer()
    private var contextMenu: LightTableContextMenu?

    private struct Attached {
        let scrollView: LightTableScrollView
        let collectionView: LightTableCollectionView
        let boundsObserver: Any
    }

    private var attached: Attached?
    private var items: [LightTableItem] = []
    private var indexByShownPath: [String: Int] = [:]
    private var wantedRange: Range<Int> = 0..<0
    private var wantedEdge = 0
    private var shownRevision = -1
    private var shownStep = -1
    private var shownColumns: LightTableColumns?
    private var shownSelection: Set<LightTableItemID> = []
    private var shownActive: LightTableItemID?
    private var shownActiveIndex: Int?

    init(model: LightTableModel) {
        self.model = model
        super.init()
        model.photoLoader.onResolved = { [weak self] key in self?.resolved(key) }
        model.videoLoader.onResolved = { [weak self] key in self?.resolved(key) }
    }

    func makeView() -> NSScrollView {
        detach()

        let collection = LightTableCollectionView()
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.isSelectable = false
        collection.allowsMultipleSelection = false
        collection.backgroundColors = [NSColor(white: LoupeView.canvasGray, alpha: 1)]
        collection.register(LightTableGridItem.self, forItemWithIdentifier: LightTableGridItem.identifier)
        collection.registerForDraggedTypes([.lightTableReorder, PhotoDragSource.lightTablePhotoType, .fileURL])
        collection.setAccessibilityLabel("Light Table")

        collection.onValidateDrop = { [weak self] info in self?.validateDrop(info) ?? [] }
        collection.onPerformDrop = { [weak self] info in self?.performDrop(info) ?? false }
        collection.onDropExited = { [weak self] in self?.hideDropIndicator() }
        collection.onBackgroundClick = { [weak self] in
            if self?.model.state.selectedIDs.isEmpty == false {
                self?.model.selectNone()
            }
        }
        collection.onPinchToPreview = { [weak self, weak collection] point in
            guard let self, let collection else { return }
            if let indexPath = collection.indexPathForItem(at: point),
               items.indices.contains(indexPath.item) {
                model.openPreview(id: items[indexPath.item].id)
            } else {
                model.openPreview()
            }
        }

        dropIndicator.backgroundColor = NSColor.controlAccentColor.cgColor
        dropIndicator.cornerRadius = 1.5
        dropIndicator.isHidden = true
        collection.wantsLayer = true
        collection.layer?.addSublayer(dropIndicator)

        let scroll = LightTableScrollView()
        scroll.onLayout = { [weak self] in self?.syncGeometry() }
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(white: LoupeView.canvasGray, alpha: 1)
        scroll.contentView.postsBoundsChangedNotifications = true

        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewportChanged() }
        }

        attached = Attached(scrollView: scroll, collectionView: collection, boundsObserver: observer)
        model.photoLoader.batchHost = scroll
        model.videoLoader.batchHost = scroll

        reloadFromModel(forceReload: true)
        observe()
        DispatchQueue.main.async { [weak self] in
            self?.syncGeometry()
            self?.viewportChanged(force: true)
        }
        return scroll
    }

    func detach() {
        if let attached {
            NotificationCenter.default.removeObserver(attached.boundsObserver)
        }
        attached = nil
        model.photoLoader.batchHost = nil
        model.videoLoader.batchHost = nil
    }

    // MARK: - Observation & Sync

    private func observe() {
        guard attached != nil else { return }
        withObservationTracking {
            _ = model.revision
            _ = model.thumbnailStep
            _ = model.state.selectedIDs
            _ = model.state.activeID
            _ = model.state.columns
        } onChange: { [weak self] in
            Task { @MainActor in self?.modelChanged() }
        }
    }

    private func modelChanged() {
        guard attached != nil else { return }
        defer { observe() }
        reloadFromModel(forceReload: false)
    }

    private func reloadFromModel(forceReload: Bool) {
        guard let attached else { return }
        let newRevision = model.revision
        let newStep = model.thumbnailStep
        let newSelection = model.state.selectedIDs
        let newActive = model.state.activeID

        let stepChanged = newStep != shownStep
        let columnsChanged = model.state.columns != shownColumns
        let listOrLayoutChanged = forceReload || newRevision != shownRevision || stepChanged || columnsChanged
        shownRevision = newRevision
        shownStep = newStep
        shownColumns = model.state.columns

        var listReordered = false
        if listOrLayoutChanged {
            let oldIDs = items.map(\.id)
            items = model.displayedItems
            let newIDs = items.map(\.id)
            listReordered = oldIDs != newIDs
            indexByShownPath = Dictionary(
                items.enumerated().map { ($1.shownURL.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            syncGeometry()
            if forceReload || listReordered {
                attached.collectionView.reloadData()
            } else {
                refreshAllVisible()
            }
            wantedRange = 0..<0
            viewportChanged(force: true)
        }

        let newActiveIndex = newActive.flatMap { id in items.firstIndex { $0.id == id } }
        let selectionOrActiveChanged = newSelection != shownSelection || newActive != shownActive

        if selectionOrActiveChanged {
            let changedIDs = newSelection.symmetricDifference(shownSelection)
            shownSelection = newSelection
            let previousActive = shownActive
            shownActive = newActive
            for (index, item) in items.enumerated() {
                if changedIDs.contains(item.id) || item.id == previousActive || item.id == newActive {
                    refresh(index: index)
                }
            }
        }

        if let newActiveIndex,
           (selectionOrActiveChanged || stepChanged || columnsChanged || (listReordered && newActiveIndex != shownActiveIndex)) {
            scrollToIndex(newActiveIndex)
        }
        shownActiveIndex = newActiveIndex
    }

    private func syncGeometry() {
        guard let attached else { return }
        let width = attached.scrollView.contentView.bounds.width
        let g = LightTableLayoutGeometry(
            columnsMode: model.state.columns,
            step: model.thumbnailStep,
            width: width
        )
        if layout.geometry != g {
            let sizeChanged = layout.geometry.itemSize != g.itemSize
            layout.geometry = g
            model.updateGridGeometry(g)
            if sizeChanged {
                if let activeID = model.state.activeID,
                   let idx = items.firstIndex(where: { $0.id == activeID }) {
                    refresh(index: idx)
                }
                viewportChanged()
            }
        }
    }

    private func scrollToIndex(_ index: Int) {
        guard let collectionView = attached?.collectionView else { return }
        collectionView.layoutSubtreeIfNeeded()
        let rect = layout.geometry.frame(of: index).insetBy(dx: 0, dy: -8)
        collectionView.scrollToVisible(rect)
    }

    // MARK: - Thumbnails

    private var activeTier: GridThumbnailTier {
        let scale = attached?.scrollView.window?.backingScaleFactor ?? 2
        return GridThumbnailTier.forDisplay(itemSize: layout.geometry.itemSize, backingScale: scale)
    }

    private func viewportChanged(force: Bool = false) {
        guard let scrollView = attached?.scrollView, !items.isEmpty else { return }
        let bounds = scrollView.contentView.bounds
        let g = layout.geometry
        let range = g.visibleRange(offset: bounds.minY, height: bounds.height, count: items.count)
        let edge = activeTier.longEdge
        guard force || range != wantedRange || edge != wantedEdge else { return }
        wantedRange = range
        wantedEdge = edge

        let order = GridPrefetch.order(visible: range, count: items.count, columns: g.columns, direction: .down)
        var photoKeys: [GridThumbnailLoader.Key] = []
        var videoKeys: [GridThumbnailLoader.Key] = []
        for idx in order {
            let item = items[idx]
            guard item.availability == .available else { continue }
            let key = model.thumbnailKey(for: item, edge: edge)
            if item.isVideo {
                videoKeys.append(key)
            } else {
                photoKeys.append(key)
            }
        }
        model.photoLoader.want(photoKeys)
        model.videoLoader.want(videoKeys)
    }

    private func resolved(_ key: GridThumbnailLoader.Key) {
        if let idx = indexByShownPath[key.frame.url.path] {
            let item = items[idx]
            if item.isVideo, let duration = model.videoLoader.duration(for: key.frame), item.videoDuration == nil {
                model.cacheVideoDuration(duration, for: item.id)
            }
            refresh(index: idx)
        }
    }

    private func cachedThumbnailEntry(
        for item: LightTableItem,
        primary: GridThumbnailLoader.Key,
        fallbacks: [GridThumbnailTier]
    ) -> (key: GridThumbnailLoader.Key, image: CGImage)? {
        if item.isVideo {
            if let img = model.videoLoader.image(for: primary) { return (primary, img) }
            for tier in fallbacks {
                let candidate = model.thumbnailKey(for: item, edge: tier.longEdge)
                if let img = model.videoLoader.image(for: candidate) { return (candidate, img) }
            }
            return nil
        }
        if let img = model.photoLoader.image(for: primary) { return (primary, img) }
        for tier in fallbacks {
            let candidate = model.thumbnailKey(for: item, edge: tier.longEdge)
            if let img = model.photoLoader.image(for: candidate) { return (candidate, img) }
        }
        return nil
    }

    private func dragThumbnail(for item: LightTableItem) -> NSImage? {
        guard item.availability == .available else {
            return NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        }
        let tier = activeTier
        let primary = model.thumbnailKey(for: item, edge: tier.longEdge)
        if let cgImage = cachedThumbnailEntry(for: item, primary: primary, fallbacks: tier.fallbackTiers)?.image {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return NSWorkspace.shared.icon(forFile: item.primaryURL.path)
    }

    // MARK: - Cells

    private func refresh(index: Int) {
        guard let item = attached?.collectionView.item(at: IndexPath(item: index, section: 0)),
              let cell = item.view as? LightTableCellView,
              items.indices.contains(index) else { return }
        configure(cell, at: index)
    }

    private func refreshAllVisible() {
        guard let collectionView = attached?.collectionView else { return }
        for item in collectionView.visibleItems() {
            if let cell = item.view as? LightTableCellView,
               let path = collectionView.indexPath(for: item),
               items.indices.contains(path.item) {
                configure(cell, at: path.item)
            }
        }
    }

    private func configure(_ cell: LightTableCellView, at index: Int) {
        let item = items[index]
        let isMissing = item.availability == .missing
        let tier = activeTier
        let primary = model.thumbnailKey(for: item, edge: tier.longEdge)
        let hit = isMissing ? nil : cachedThumbnailEntry(for: item, primary: primary, fallbacks: tier.fallbackTiers)
        let shownKey = hit?.key
        let plain = hit?.image
        let failed = !isMissing && (item.isVideo ? model.videoLoader.isFailed(primary) : model.photoLoader.isFailed(primary))
        let duration = item.isVideo ? (item.videoDuration ?? model.videoLoader.duration(for: primary.frame)) : nil
        let isActive = model.state.activeID == item.id
        let isSelected = model.state.selectedIDs.contains(item.id)

        let surface: GridCellView.Surface
        if isActive {
            let points = max(layout.geometry.itemSize, 8)
            let backingScale = attached?.scrollView.window?.backingScaleFactor ?? 2
            let glassScale = min(backingScale, CGFloat(GridThumbnailTier.large.longEdge) / points)
            let look = GlassCellLens.Look.bevel
            let lens = glass.image(
                plain: isMissing ? nil : plain,
                imageKey: isMissing ? nil : shownKey,
                decision: (isMissing || failed) ? .none : item.decision,
                isPair: !isMissing && !failed && item.isPair,
                isOnLightTable: false,
                isSelected: isSelected,
                points: points,
                scale: glassScale,
                tile: GridCellView.tileGray,
                look: look,
                appearance: attached?.scrollView.effectiveAppearance,
                signpost: .glassLens
            )
            surface = lens.map { .glass($0, corner: look.corner) } ?? .tile(isMissing ? nil : plain)
        } else {
            surface = .tile(isMissing ? nil : plain)
        }

        let content = LightTableCellView.Content(
            item: item,
            sequenceIndex: index,
            totalCount: items.count,
            surface: surface,
            isFailed: failed,
            videoDuration: duration,
            isActive: isActive,
            isSelected: isSelected
        )
        cell.configure(
            content,
            onPointerAction: { [weak self] action, event, view in
                self?.handlePointerAction(action, event: event, in: view) ?? false
            },
            onContextMenu: { [weak self] id in self?.menu(for: id) }
        )
    }

    private func handlePointerAction(_ action: GridPointerTracker.Action, event: NSEvent, in view: NSView) -> Bool {
        switch action {
        case .open(let url):
            let id = model.state.resolveID(for: url) ?? LightTableItemID(url: url)
            model.openPreview(id: id)
            return true
        case .click(let url, let mode):
            let id = model.state.resolveID(for: url) ?? LightTableItemID(url: url)
            model.click(id, mode: mode)
            return true
        case .activatePlain(let url):
            let id = model.state.resolveID(for: url) ?? LightTableItemID(url: url)
            model.activatePlain(id)
            return true
        case .beginDrag(let anchorURL):
            let anchorID = model.state.resolveID(for: anchorURL) ?? LightTableItemID(url: anchorURL)
            let movingItems: [LightTableItem]
            if model.state.selectedIDs.contains(anchorID) {
                movingItems = items.filter { model.state.selectedIDs.contains($0.id) }
            } else if let single = items.first(where: { $0.id == anchorID }) {
                movingItems = [single]
            } else {
                return false
            }
            guard !movingItems.isEmpty else { return false }
            let fileURLs = model.transferURLs(for: movingItems)
            return dragSource.begin(
                movingItems: movingItems,
                fileURLs: fileURLs,
                event: event,
                in: view
            ) { [weak self] item in
                self?.dragThumbnail(for: item)
            }
        }
    }

    private func menu(for id: LightTableItemID) -> NSMenu? {
        if !model.state.selectedIDs.contains(id) {
            model.activatePlain(id)
        }
        let builder = contextMenu ?? LightTableContextMenu(model: model)
        contextMenu = builder
        return builder.menu()
    }

    // MARK: - NSCollectionViewDataSource

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: LightTableGridItem.identifier, for: indexPath)
        if let cell = item.view as? LightTableCellView, items.indices.contains(indexPath.item) {
            configure(cell, at: indexPath.item)
        }
        return item
    }

    // MARK: - Drag-and-Drop Reorder & External Insert

    private func validateDrop(_ draggingInfo: any NSDraggingInfo) -> NSDragOperation {
        guard let collectionView = attached?.collectionView else {
            hideDropIndicator()
            return []
        }
        let pasteboard = draggingInfo.draggingPasteboard
        let isReorder = pasteboard.types?.contains(.lightTableReorder) == true
        let isPhotoDrag = pasteboard.types?.contains(PhotoDragSource.lightTablePhotoType) == true
        let isFileURL = pasteboard.types?.contains(.fileURL) == true
        guard isReorder || isPhotoDrag || isFileURL else {
            hideDropIndicator()
            return []
        }

        if items.isEmpty {
            hideDropIndicator()
            return isReorder ? .move : .copy
        }
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        let slot = layout.geometry.dropIndex(at: point, count: items.count)
        showDropIndicator(at: slot)
        return isReorder ? .move : .copy
    }

    private func performDrop(_ draggingInfo: any NSDraggingInfo) -> Bool {
        defer { hideDropIndicator() }
        guard let collectionView = attached?.collectionView else { return false }
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        let slot = layout.geometry.dropIndex(at: point, count: items.count)
        let pasteboard = draggingInfo.draggingPasteboard

        if pasteboard.types?.contains(.lightTableReorder) == true {
            var moving: [LightTableItemID] = []
            if let data = pasteboard.data(forType: .lightTableReorder),
               let paths = try? JSONDecoder().decode([String].self, from: data) {
                moving = paths.compactMap(LightTableItemID.init(canonicalPath:))
            } else if let raw = pasteboard.string(forType: .lightTableReorder),
                      let id = LightTableItemID(canonicalPath: raw) {
                moving = [id]
            }
            guard !moving.isEmpty else { return false }
            model.move(ids: moving, to: slot)
            return true
        }

        if let data = pasteboard.data(forType: PhotoDragSource.lightTablePhotoType),
           let paths = try? JSONDecoder().decode([String].self, from: data),
           !paths.isEmpty {
            model.insert(urls: paths.map { URL(fileURLWithPath: $0) }, at: slot)
            return true
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            model.insert(urls: urls, at: slot)
            return true
        }

        return false
    }

    private func showDropIndicator(at slot: Int) {
        let frame = layout.geometry.dropIndicatorFrame(for: slot, count: items.count)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropIndicator.frame = frame
        dropIndicator.isHidden = false
        dropIndicator.zPosition = 100
        CATransaction.commit()
    }

    private func hideDropIndicator() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropIndicator.isHidden = true
        CATransaction.commit()
    }
}

/// Right-click context menu for Light Table items (grid and Sequence Preview).
@MainActor
final class LightTableContextMenu: NSObject {
    private unowned let model: LightTableModel

    init(model: LightTableModel) {
        self.model = model
    }

    func menu(inPreview: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if inPreview {
            let back = NSMenuItem(title: "Back to Light Table", action: #selector(closePreview), keyEquivalent: "")
            back.target = self
            back.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)
            menu.addItem(back)
        } else {
            let preview = NSMenuItem(title: "Preview", action: #selector(openPreview), keyEquivalent: "")
            preview.target = self
            preview.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
            preview.isEnabled = !model.actionItems.isEmpty
            menu.addItem(preview)
        }

        menu.addItem(.separator())

        let rateMenu = NSMenu()
        for stars in 1...5 {
            let item = NSMenuItem(title: stars == 1 ? "1 Star" : "\(stars) Stars", action: #selector(setRating(_:)), keyEquivalent: "")
            item.target = self
            item.tag = stars
            item.isEnabled = !model.availableActionItems.isEmpty
            rateMenu.addItem(item)
        }
        rateMenu.addItem(.separator())
        let clearRating = NSMenuItem(title: "Clear Rating", action: #selector(setRating(_:)), keyEquivalent: "")
        clearRating.target = self
        clearRating.tag = 0
        clearRating.isEnabled = !model.availableActionItems.isEmpty
        rateMenu.addItem(clearRating)
        let rateRoot = NSMenuItem(title: "Rate", action: nil, keyEquivalent: "")
        rateRoot.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
        rateRoot.submenu = rateMenu
        menu.addItem(rateRoot)

        let reject = NSMenuItem(title: "Reject", action: #selector(toggleReject), keyEquivalent: "")
        reject.target = self
        reject.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        reject.isEnabled = !model.availableActionItems.isEmpty
        menu.addItem(reject)

        let labelMenu = NSMenu()
        for label in ColorLabel.allCases {
            let item = NSMenuItem(title: "\(label.name) Label", action: #selector(toggleLabel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = label.rawValue
            item.isEnabled = !model.availableActionItems.isEmpty
            labelMenu.addItem(item)
        }
        let labelRoot = NSMenuItem(title: "Label", action: nil, keyEquivalent: "")
        labelRoot.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        labelRoot.submenu = labelMenu
        menu.addItem(labelRoot)

        if !inPreview {
            menu.addItem(.separator())

            let back = NSMenuItem(title: "Move Backward", action: #selector(moveBackward), keyEquivalent: "")
            back.target = self
            back.image = NSImage(systemSymbolName: "arrow.left", accessibilityDescription: nil)
            back.isEnabled = model.canNudgeBackward
            menu.addItem(back)

            let forward = NSMenuItem(title: "Move Forward", action: #selector(moveForward), keyEquivalent: "")
            forward.target = self
            forward.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)
            forward.isEnabled = model.canNudgeForward
            menu.addItem(forward)
        }

        menu.addItem(.separator())

        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(reveal), keyEquivalent: "")
        reveal.target = self
        reveal.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        reveal.isEnabled = !model.availableActionItems.isEmpty
        menu.addItem(reveal)

        let copyOriginals = NSMenuItem(title: "Copy Originals", action: #selector(copyOriginals), keyEquivalent: "")
        copyOriginals.target = self
        copyOriginals.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyOriginals.isEnabled = !model.availableActionItems.isEmpty
        menu.addItem(copyOriginals)

        let copyPath = NSMenuItem(title: "Copy Path", action: #selector(copyPath), keyEquivalent: "")
        copyPath.target = self
        copyPath.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        copyPath.isEnabled = !model.availableActionItems.isEmpty
        menu.addItem(copyPath)

        let editItem = NSMenuItem(
            title: SessionCommandRules.editInDefaultTitle(editorName: model.editors.defaultEditor?.name),
            action: #selector(editDefault),
            keyEquivalent: ""
        )
        editItem.target = self
        editItem.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editItem.isEnabled = !model.availableActionItems.isEmpty && model.editors.defaultEditor != nil
        menu.addItem(editItem)

        let editInMenu = NSMenu()
        for editor in model.editors.editors {
            let item = NSMenuItem(title: editor.name, action: #selector(openInEditor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = editor.id
            item.isEnabled = !model.availableActionItems.isEmpty && model.editors.isInstalled(editor)
            editInMenu.addItem(item)
        }
        let editInRoot = NSMenuItem(title: "Edit In", action: nil, keyEquivalent: "")
        editInRoot.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editInRoot.submenu = editInMenu
        editInRoot.isEnabled = !model.availableActionItems.isEmpty
        menu.addItem(editInRoot)

        let exportItem = NSMenuItem(title: "Export…", action: #selector(export), keyEquivalent: "")
        exportItem.target = self
        exportItem.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        exportItem.isEnabled = !model.isEmpty && !model.extract.isRunning
        menu.addItem(exportItem)

        menu.addItem(.separator())

        let remove = NSMenuItem(title: "Remove from Light Table", action: #selector(remove), keyEquivalent: "")
        remove.target = self
        remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
        remove.isEnabled = !model.actionItems.isEmpty
        menu.addItem(remove)

        return menu
    }

    @objc private func openPreview() { model.openPreview() }
    @objc private func closePreview() { model.closePreview() }
    @objc private func setRating(_ sender: NSMenuItem) { model.applyCull(.setRating(sender.tag)) }
    @objc private func toggleReject() { model.applyCull(.toggleReject) }
    @objc private func toggleLabel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let label = ColorLabel(rawValue: raw) else { return }
        model.applyCull(.toggleLabel(label))
    }
    @objc private func moveBackward() { model.nudge(.backward) }
    @objc private func moveForward() { model.nudge(.forward) }
    @objc private func reveal() { model.revealInFinder() }
    @objc private func copyOriginals() { model.copyOriginals() }
    @objc private func copyPath() { model.copyPath() }
    @objc private func editDefault() {
        if let editor = model.editors.defaultEditor { model.edit(in: editor) }
    }
    @objc private func openInEditor(_ sender: NSMenuItem) {
        guard let editorID = sender.representedObject as? String,
              let editor = model.editors.editors.first(where: { $0.id == editorID }) else { return }
        model.edit(in: editor)
    }
    @objc private func export() { model.exportSequence() }
    @objc private func remove() { model.removeSelectedOrActive() }
}
