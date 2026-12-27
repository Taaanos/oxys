import AppKit
import Canvas
import Commands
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
final class LightTableGridController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let model: LightTableModel
    private let layout = LightTableCollectionLayout()
    private let dropIndicator = CALayer()
    private var contextMenu: LightTableContextMenu?

    private struct Attached {
        let scrollView: LightTableScrollView
        let collectionView: NSCollectionView
        let boundsObserver: Any
    }

    private var attached: Attached?
    private var items: [LightTableItem] = []
    private var indexByShownPath: [String: Int] = [:]
    private var wantedRange: Range<Int> = 0..<0
    private var wantedEdge = 0
    private var draggedIDs: [LightTableItemID] = []
    private var shownRevision = -1
    private var shownStep = -1
    private var shownSelection: Set<LightTableItemID> = []
    private var shownActive: LightTableItemID?

    init(model: LightTableModel) {
        self.model = model
        super.init()
        model.photoLoader.onResolved = { [weak self] key in self?.resolved(key) }
        model.videoLoader.onResolved = { [weak self] key in self?.resolved(key) }
    }

    func makeView() -> NSScrollView {
        detach()

        let collection = NSCollectionView()
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = false
        collection.allowsMultipleSelection = false
        collection.backgroundColors = [NSColor(white: LoupeView.canvasGray, alpha: 1)]
        collection.register(LightTableGridItem.self, forItemWithIdentifier: LightTableGridItem.identifier)
        collection.registerForDraggedTypes([.lightTableReorder, PhotoDragSource.lightTablePhotoType, .fileURL])
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        collection.setAccessibilityLabel("Light Table")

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

        let listOrLayoutChanged = forceReload || newRevision != shownRevision || newStep != shownStep
        shownRevision = newRevision
        shownStep = newStep

        if listOrLayoutChanged {
            let oldIDs = items.map(\.id)
            items = model.displayedItems
            let newIDs = items.map(\.id)
            indexByShownPath = Dictionary(
                items.enumerated().map { ($1.shownURL.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            syncGeometry()
            if forceReload || oldIDs != newIDs {
                attached.collectionView.reloadData()
            } else {
                refreshAllVisible()
            }
            wantedRange = 0..<0
            viewportChanged(force: true)
        }

        if newSelection != shownSelection || newActive != shownActive {
            let changedIDs = newSelection.symmetricDifference(shownSelection)
            shownSelection = newSelection
            let previousActive = shownActive
            shownActive = newActive
            for (index, item) in items.enumerated() {
                if changedIDs.contains(item.id) || item.id == previousActive || item.id == newActive {
                    refresh(index: index)
                }
            }
            if let newActive, let idx = items.firstIndex(where: { $0.id == newActive }) {
                scrollToIndex(idx)
            }
        }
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
            layout.geometry = g
            model.updateGridGeometry(g)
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

    private func cachedImage(for item: LightTableItem, primary: GridThumbnailLoader.Key, fallbacks: [GridThumbnailTier]) -> CGImage? {
        if item.isVideo {
            if let img = model.videoLoader.image(for: primary) { return img }
            for tier in fallbacks {
                let candidate = model.thumbnailKey(for: item, edge: tier.longEdge)
                if let img = model.videoLoader.image(for: candidate) { return img }
            }
            return nil
        }
        if let img = model.photoLoader.image(for: primary) { return img }
        for tier in fallbacks {
            let candidate = model.thumbnailKey(for: item, edge: tier.longEdge)
            if let img = model.photoLoader.image(for: candidate) { return img }
        }
        return nil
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
        let tier = activeTier
        let key = model.thumbnailKey(for: item, edge: tier.longEdge)
        let image = item.availability == .available ? cachedImage(for: item, primary: key, fallbacks: tier.fallbackTiers) : nil
        let duration = item.isVideo ? (item.videoDuration ?? model.videoLoader.duration(for: key.frame)) : nil
        let content = LightTableCellView.Content(
            item: item,
            sequenceIndex: index,
            totalCount: items.count,
            image: image,
            videoDuration: duration,
            isActive: model.state.activeID == item.id,
            isSelected: model.state.selectedIDs.contains(item.id)
        )
        cell.configure(
            content,
            onClick: { [weak self] id, mode in self?.model.click(id, mode: mode) },
            onDoubleClick: { [weak self] id in self?.model.openPreview(id: id) },
            onContextMenu: { [weak self] id in self?.menu(for: id) }
        )
    }

    private func menu(for id: LightTableItemID) -> NSMenu? {
        if !model.state.selectedIDs.contains(id) {
            model.click(id, mode: .replace)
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

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        !indexPaths.isEmpty
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard items.indices.contains(indexPath.item) else { return nil }
        let item = items[indexPath.item]
        let pb = NSPasteboardItem()
        pb.setString(item.id.canonicalPath, forType: .lightTableReorder)
        if item.availability == .available {
            pb.setString(item.primaryURL.absoluteString, forType: .fileURL)
        }
        return pb
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        let paths = indexPaths.compactMap { items.indices.contains($0.item) ? items[$0.item].id : nil }
        if let first = paths.first, model.state.selectedIDs.contains(first) {
            draggedIDs = items.filter { model.state.selectedIDs.contains($0.id) }.map(\.id)
        } else {
            draggedIDs = paths
        }
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        draggedIDs = []
        hideDropIndicator()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        validateDrop draggingInfo: any NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        let pasteboard = draggingInfo.draggingPasteboard
        let isReorder = pasteboard.types?.contains(.lightTableReorder) == true
        let isPhotoDrag = pasteboard.types?.contains(PhotoDragSource.lightTablePhotoType) == true
        let isFileURL = pasteboard.types?.contains(.fileURL) == true
        guard isReorder || isPhotoDrag || isFileURL else {
            hideDropIndicator()
            return []
        }

        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        let slot = layout.geometry.dropIndex(at: point, count: items.count)
        showDropIndicator(at: slot)
        proposedDropOperation.pointee = .before
        if slot < items.count {
            proposedDropIndexPath.pointee = IndexPath(item: slot, section: 0) as NSIndexPath
        }
        return isReorder ? .move : .copy
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        acceptDrop draggingInfo: any NSDraggingInfo,
        indexPath: IndexPath,
        dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        defer { hideDropIndicator() }
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        let slot = layout.geometry.dropIndex(at: point, count: items.count)
        let pasteboard = draggingInfo.draggingPasteboard

        if pasteboard.types?.contains(.lightTableReorder) == true {
            var moving = draggedIDs
            if moving.isEmpty, let raw = pasteboard.string(forType: .lightTableReorder),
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

/// Right-click context menu for Light Table items.
@MainActor
private final class LightTableContextMenu: NSObject {
    private unowned let model: LightTableModel

    init(model: LightTableModel) {
        self.model = model
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let preview = NSMenuItem(title: "Preview", action: #selector(openPreview), keyEquivalent: "")
        preview.target = self
        preview.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
        preview.isEnabled = !model.actionItems.isEmpty
        menu.addItem(preview)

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

        menu.addItem(.separator())

        let back = NSMenuItem(title: "Move Backward", action: #selector(moveBackward), keyEquivalent: "")
        back.target = self
        back.image = NSImage(systemSymbolName: "arrow.left", accessibilityDescription: nil)
        menu.addItem(back)

        let forward = NSMenuItem(title: "Move Forward", action: #selector(moveForward), keyEquivalent: "")
        forward.target = self
        forward.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)
        menu.addItem(forward)

        menu.addItem(.separator())

        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(reveal), keyEquivalent: "")
        reveal.target = self
        reveal.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        reveal.isEnabled = !model.availableActionItems.isEmpty
        menu.addItem(reveal)

        let editItem = NSMenuItem(
            title: SessionCommandRules.editInDefaultTitle(editorName: model.editors.defaultEditor?.name),
            action: #selector(editDefault),
            keyEquivalent: ""
        )
        editItem.target = self
        editItem.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editItem.isEnabled = !model.availableActionItems.isEmpty && model.editors.defaultEditor != nil
        menu.addItem(editItem)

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
    @objc private func setRating(_ sender: NSMenuItem) { model.applyCull(.setRating(sender.tag)) }
    @objc private func toggleReject() { model.applyCull(.toggleReject) }
    @objc private func toggleLabel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let label = ColorLabel(rawValue: raw) else { return }
        model.applyCull(.toggleLabel(label))
    }
    @objc private func moveBackward() { model.nudge(.backward) }
    @objc private func moveForward() { model.nudge(.forward) }
    @objc private func reveal() { model.revealInFinder() }
    @objc private func editDefault() {
        if let editor = model.editors.defaultEditor { model.edit(in: editor) }
    }
    @objc private func export() { model.exportSequence() }
    @objc private func remove() { model.removeSelectedOrActive() }
}
