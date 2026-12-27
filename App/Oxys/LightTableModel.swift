import AppKit
import Commands
import Foundation
import Imaging
import Library
import Observation

/// App-wide state and controller for the single Light Table sequencing window (B-49, B-50, ADR-024).
/// Persists to Application Support only; never writes non-sidecar files into photo folders.
@MainActor @Observable
final class LightTableModel {
    private(set) var state: LightTableState
    private(set) var undoTimeline = LightTableUndoTimeline()
    /// Monotonically incremented on every membership, order, or metadata change so Grid/Loupe badges refresh immediately.
    private(set) var revision = 0
    private(set) var thumbnailStep: Int
    /// Non-nil when the full-window Sequence Preview is open.
    private(set) var previewItemID: LightTableItemID?
    private(set) var showEditorChooser = false
    private(set) var editorChooserIndex = 0
    private(set) var cullPulse = 0

    let commands: CommandCenter
    let extract = ExtractJob()
    let video = LoupeVideoController()

    let folderRegistry: FolderSourceRegistry
    let editors: EditorStore
    let localSend: LocalSendSupport
    let fallbackCommands: CommandCenter
    @ObservationIgnored var onShowWindow: (() -> Void)?
    @ObservationIgnored var onOpenFolder: (() -> Void)?
    @ObservationIgnored var onOpenInNewTab: (() -> Void)?
    @ObservationIgnored var onOpenInNewWindow: (() -> Void)?
    @ObservationIgnored weak var attachedWindow: NSWindow?
    @ObservationIgnored let photoLoader = GridThumbnailLoader(store: FrameLoader.sharedThumbnails, budget: 64 << 20)
    @ObservationIgnored let videoLoader = VideoThumbnailLoader(budget: 32 << 20)

    private let store: LightTableStore?
    private let sidecarBridge: LightTableSidecarBridge
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var fileStatsCache: [URL: (size: Int, modified: Date)] = [:]
    @ObservationIgnored private var currentGridGeometry = LightTableLayoutGeometry(columnsMode: .auto, width: 900)

    init(
        folderRegistry: FolderSourceRegistry,
        editors: EditorStore,
        localSend: LocalSendSupport,
        keymap: ResolvedKeymap,
        fallbackCommands: CommandCenter,
        store: LightTableStore?
    ) {
        self.folderRegistry = folderRegistry
        self.editors = editors
        self.localSend = localSend
        self.fallbackCommands = fallbackCommands
        self.store = store
        self.sidecarBridge = LightTableSidecarBridge(registry: folderRegistry)
        self.state = store?.load() ?? LightTableState()
        let savedStep = UserDefaults.standard.object(forKey: "lightTableThumbnailStep") as? Int
        self.thumbnailStep = GridGeometry.clampedStep(savedStep ?? GridGeometry.defaultStep)

        let center = CommandCenter(folder: nil, keymap: keymap)
        center.mode = .grid
        center.mainWindowOpen = false
        self.commands = center
        center.hasPhotosOverride = { [unowned self] in !self.state.isEmpty }
        center.modalActive = { [unowned self] in self.showEditorChooser }
        center.modalKey = { [unowned self] input in self.handleModalKey(input) }
        center.shouldPassThroughSpace = { [unowned self] in
            self.currentPreviewItem?.isVideo != true
        }

        registerCommands()
        center.start(installKeyMonitor: false)
    }

    // MARK: - Window Lifecycle

    func attachWindow(_ window: NSWindow) {
        attachedWindow = window
        window.tabbingMode = .disallowed
        commands.mainWindowOpen = true
        if state.activeID == nil, let first = state.displayedIDs.first {
            state = state.activating(first, clearSelection: false)
        }
        reconcileAvailability()
    }

    func windowWillClose() {
        closePreview()
        showEditorChooser = false
        attachedWindow = nil
        commands.mainWindowOpen = false
        save()
        flushSidecarWrites()
    }

    func handleMemoryPressure(_ level: MemoryPressure) {
        if level == .critical {
            photoLoader.shedMemory()
            videoLoader.shedMemory()
        } else if attachedWindow?.isVisible != true {
            photoLoader.shedMemory()
            videoLoader.shedMemory()
        }
    }

    func updateGridGeometry(_ geometry: LightTableLayoutGeometry) {
        currentGridGeometry = geometry
    }

    // MARK: - Queries

    var displayedIDs: [LightTableItemID] { state.displayedIDs }
    var displayedItems: [LightTableItem] { state.displayedItems }
    var isEmpty: Bool { state.isEmpty }
    var count: Int { state.count }

    var currentPreviewItem: LightTableItem? {
        previewItemID.flatMap { state.itemsByID[$0] }
    }

    var previewPosition: PhotoPosition? {
        previewItemID.flatMap { state.position(of: $0) }
    }

    var canNudgeBackward: Bool {
        let targets = state.selectedIDs.isEmpty ? (state.activeID.map { Set([$0]) } ?? []) : state.selectedIDs
        return state.canNudge(ids: targets, direction: .backward)
    }

    var canNudgeForward: Bool {
        let targets = state.selectedIDs.isEmpty ? (state.activeID.map { Set([$0]) } ?? []) : state.selectedIDs
        return state.canNudge(ids: targets, direction: .forward)
    }

    func contains(photo: Photo) -> Bool {
        _ = revision
        return state.contains(photo: photo)
    }

    func contains(url: URL) -> Bool {
        _ = revision
        return state.contains(url: url)
    }

    func allOnLightTable(photos: [Photo]) -> Bool {
        guard !photos.isEmpty else { return false }
        return photos.allSatisfy { state.contains(photo: $0) }
    }

    /// Items targeted by cull, reveal, external editor, and context-menu commands.
    var actionItems: [LightTableItem] {
        if let previewItem = currentPreviewItem {
            return [previewItem]
        }
        let displayed = state.displayedItems
        if !state.selectedIDs.isEmpty {
            return displayed.filter { state.selectedIDs.contains($0.id) }
        }
        if let activeID = state.activeID, let active = state.itemsByID[activeID] {
            return [active]
        }
        return []
    }

    var availableActionItems: [LightTableItem] {
        actionItems.filter { $0.availability == .available }
    }

    func thumbnailKey(for item: LightTableItem, edge: Int) -> GridThumbnailLoader.Key {
        let url = item.shownURL
        let stats: (size: Int, modified: Date)
        if let cached = fileStatsCache[url] {
            stats = cached
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let modified = (attrs?[.modificationDate] as? Date) ?? item.modificationDate
            stats = (size, modified)
            fileStatsCache[url] = stats
        }
        let frame = FrameKey(
            url: url,
            fileSize: stats.size,
            modified: stats.modified,
            isRaw: item.format.isRaw && item.companionURL == nil
        )
        return GridThumbnailLoader.Key(frame: frame, edge: edge)
    }

    // MARK: - Live Sync & Persistence

    func syncMetadata(from photos: [Photo]) {
        guard !photos.isEmpty else { return }
        var next = state
        for photo in photos {
            if next.contains(photo: photo) {
                next = next.updatingMetadata(from: photo)
                fileStatsCache.removeValue(forKey: photo.shownURL)
            }
        }
        guard next != state else { return }
        state = next
        bumpRevision()
        scheduleSave()
    }

    func reconcileAvailability() {
        let fm = FileManager.default
        let next = state.reconcilingAvailability { fm.fileExists(atPath: $0.path) }
        guard next != state else { return }
        state = next
        bumpRevision()
    }

    func save() {
        saveTask?.cancel()
        saveTask = nil
        store?.save(state)
    }

    func flushSidecarWrites() {
        sidecarBridge.flushSidecarWrites()
    }

    func retryAndFlush() {
        sidecarBridge.retryAndFlush()
    }

    var hasUnsavedDecisions: Bool {
        sidecarBridge.hasUnsavedDecisions
    }

    private func scheduleSave() {
        guard store != nil else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func bumpRevision() {
        revision &+= 1
    }

    // MARK: - Table Mutations

    /// Toggles the given photos in or out of the Light Table and returns a user-facing summary message.
    @discardableResult
    func toggle(photos: [Photo]) -> String? {
        guard !photos.isEmpty else { return nil }
        let items = photos.map { LightTableItem(photo: $0) }
        let previousCount = state.count
        let transition = state.applying(.toggle(items))
        guard let step = transition.undoStep else { return nil }
        state = transition.state
        undoTimeline.recordTable(step)
        if let previewItemID, state.itemsByID[previewItemID] == nil {
            if let fallback = state.activeID {
                self.previewItemID = fallback
            } else {
                closePreview()
            }
        }
        bumpRevision()
        scheduleSave()

        let delta = abs(state.count - previousCount)
        if state.count > previousCount {
            return delta == 1 ? "Added to Light Table" : "Added \(delta.formatted()) to Light Table"
        }
        return delta == 1 ? "Removed from Light Table" : "Removed \(delta.formatted()) from Light Table"
    }

    func insert(urls: [URL], at destinationIndex: Int?) {
        let items = resolveDroppedURLs(urls)
        guard !items.isEmpty else { return }
        let previousCount = state.count
        let transition = state.applying(.insert(items, at: destinationIndex))
        guard let step = transition.undoStep else { return }
        state = transition.state
        undoTimeline.recordTable(step)
        bumpRevision()
        scheduleSave()
        let added = state.count - previousCount
        let phrase = added == 1 ? "Added to Light Table" : "Added \(added.formatted()) to Light Table"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func move(ids: [LightTableItemID], to destinationIndex: Int) {
        let transition = state.applying(.move(ids: ids, to: destinationIndex))
        guard let step = transition.undoStep else { return }
        state = transition.state
        undoTimeline.recordTable(step)
        bumpRevision()
        scheduleSave()
    }

    func nudge(_ direction: LightTableNudgeDirection) {
        let targets = state.selectedIDs.isEmpty ? (state.activeID.map { Set([$0]) } ?? []) : state.selectedIDs
        guard !targets.isEmpty else { return }
        let transition = state.applying(.nudge(ids: targets, direction: direction))
        guard let step = transition.undoStep else { return }
        state = transition.state
        undoTimeline.recordTable(step)
        bumpRevision()
        scheduleSave()
        if let activeID = state.activeID, let pos = state.displayedIDs.firstIndex(of: activeID) {
            announce("Moved to position \(pos + 1) of \(state.count)")
        }
    }

    func removeSelectedOrActive() {
        let targets: Set<LightTableItemID>
        if let previewItemID {
            targets = [previewItemID]
        } else if !state.selectedIDs.isEmpty {
            targets = state.selectedIDs
        } else if let activeID = state.activeID {
            targets = [activeID]
        } else {
            return
        }
        let transition = state.applying(.remove(targets))
        guard let step = transition.undoStep else { return }
        state = transition.state
        undoTimeline.recordTable(step)
        if previewItemID != nil {
            if let nextActive = state.activeID {
                previewItemID = nextActive
            } else {
                closePreview()
            }
        }
        bumpRevision()
        scheduleSave()
        let removedCount = targets.count
        let phrase = removedCount == 1 ? "Removed from Light Table" : "Removed \(removedCount.formatted()) from Light Table"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func requestClear() {
        guard !state.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear Light Table?"
        alert.informativeText = "Remove all \(state.count.formatted()) items from the Light Table? Original files and XMP sidecars are not changed."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        let confirmed: Bool
        if let window = attachedWindow {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    Task { @MainActor in self?.clearNow() }
                }
            }
            return
        } else {
            confirmed = alert.runModal() == .alertFirstButtonReturn
        }
        if confirmed { clearNow() }
    }

    private func clearNow() {
        let transition = state.applying(.clear)
        guard let step = transition.undoStep else { return }
        closePreview()
        state = transition.state
        undoTimeline.recordTable(step)
        bumpRevision()
        scheduleSave()
        HUD.shared.show("Cleared Light Table")
        announce("Cleared Light Table")
    }

    func setColumns(_ columns: LightTableColumns) {
        clearControlFocus()
        guard state.columns != columns else { return }
        state = state.applying(.setColumns(columns)).state
        bumpRevision()
        scheduleSave()
        let label: String = switch columns {
        case .one: "1 column"
        case .two: "2 columns"
        case .three: "3 columns"
        case .auto: "Auto columns"
        }
        announce(label)
    }

    func setSort(_ sort: LightTableSort) {
        clearControlFocus()
        guard state.sort != sort else { return }
        state = state.applying(.setSort(sort)).state
        bumpRevision()
        scheduleSave()
    }

    func resizeThumbnails(by delta: Int) {
        let next = GridGeometry.clampedStep(thumbnailStep + delta)
        guard next != thumbnailStep else { return }
        thumbnailStep = next
        UserDefaults.standard.set(next, forKey: "lightTableThumbnailStep")
        let nextGeometry = LightTableLayoutGeometry(columnsMode: state.columns, step: next, width: currentGridGeometry.width)
        announce("\(Int(nextGeometry.itemSize)) point thumbnails, \(nextGeometry.columns) per row")
    }

    // MARK: - Selection & Navigation

    func activatePlain(_ id: LightTableItemID) {
        state = state.activating(id, clearSelection: true)
    }

    func click(_ id: LightTableItemID, mode: FolderModel.ClickMode) {
        state = state.clicking(id, mode: mode)
    }

    func selectAll() {
        state = state.selectingAll()
        announce("\(state.selectedIDs.count.formatted()) selected")
    }

    func selectNone() {
        state = state.clearingSelection()
        announce("Selection cleared")
    }

    func invertSelection() {
        let all = Set(state.displayedIDs)
        let inverted = all.subtracting(state.selectedIDs)
        state = state.selecting(inverted, active: state.activeID, anchor: state.selectionAnchorID)
        announce("\(state.selectedIDs.count.formatted()) selected")
    }

    func deselectActive() {
        guard let activeID = state.activeID else { return }
        var next = state.selectedIDs
        next.remove(activeID)
        state = state.selecting(next, active: activeID, anchor: state.selectionAnchorID)
    }

    func stepGrid(_ move: GridGeometry.Move) {
        let ids = state.displayedIDs
        guard !ids.isEmpty else { return }
        let currentIndex = state.activeID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let targetIndex = currentGridGeometry.moved(from: currentIndex, move, count: ids.count)
        let targetID = ids[targetIndex]
        state = state.activating(targetID, clearSelection: false)
    }

    func extendGrid(_ move: GridGeometry.Move) {
        let ids = state.displayedIDs
        guard !ids.isEmpty else { return }
        let currentIndex = state.activeID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let targetIndex = currentGridGeometry.moved(from: currentIndex, move, count: ids.count)
        let anchorID = state.selectionAnchorID ?? ids[currentIndex]
        let anchorIndex = ids.firstIndex(of: anchorID) ?? currentIndex
        let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
        state = state.selecting(Set(ids[range]), active: ids[targetIndex], anchor: anchorID)
    }

    func stepGridEdge(first: Bool) {
        let ids = state.displayedIDs
        guard let target = first ? ids.first : ids.last else { return }
        state = state.activating(target, clearSelection: false)
    }

    // MARK: - Sequence Preview

    func openPreview(id: LightTableItemID? = nil) {
        clearControlFocus()
        let ids = state.displayedIDs
        guard !ids.isEmpty else { return }
        let target = id ?? state.activeID ?? ids[0]
        guard state.itemsByID[target] != nil else { return }
        state = state.activating(target, clearSelection: false)
        previewItemID = target
        commands.mode = .loupe
    }

    func closePreview() {
        clearControlFocus()
        video.clear()
        previewItemID = nil
        commands.mode = .grid
    }

    private func clearControlFocus() {
        if attachedWindow?.firstResponder is NSControl {
            attachedWindow?.makeFirstResponder(nil)
        }
    }

    func stepPreview(by delta: Int) {
        let ids = state.displayedIDs
        guard !ids.isEmpty else { return }
        let currentIndex = previewItemID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let nextIndex = min(max(currentIndex + delta, 0), ids.count - 1)
        let target = ids[nextIndex]
        guard target != previewItemID else { return }
        previewItemID = target
        state = state.activating(target, clearSelection: false)
    }

    func jumpPreview(first: Bool) {
        let ids = state.displayedIDs
        guard let target = first ? ids.first : ids.last else { return }
        previewItemID = target
        state = state.activating(target, clearSelection: false)
    }

    func cacheVideoDuration(_ duration: VideoDuration, for id: LightTableItemID) {
        let next = state.updatingVideoDuration(duration, for: id)
        guard next != state else { return }
        state = next
        scheduleSave()
    }

    // MARK: - Culling & Undo

    func applyCull(_ action: CullAction) {
        let targets = actionItems
        guard !targets.isEmpty else { return }
        let (updated, step) = sidecarBridge.apply(action, to: targets, naming: SessionModel.configuredNaming)
        guard !updated.isEmpty, let step else { return }
        var next = state
        for item in updated {
            next = next.updatingDecision(item.decision, for: item.id)
        }
        state = next
        undoTimeline.recordCull(step)
        cullPulse += 1
        bumpRevision()
        scheduleSave()
        announce(step.name)
    }

    func undo() {
        guard let action = undoTimeline.popUndo() else { return }
        switch action {
        case .table(let step):
            state = state.restoring(step.before)
            if let previewItemID, state.itemsByID[previewItemID] == nil {
                if let fallback = state.activeID {
                    self.previewItemID = fallback
                } else {
                    closePreview()
                }
            }
            bumpRevision()
            scheduleSave()
            let phrase = "Undid \(step.name)"
            HUD.shared.show(phrase)
            announce(phrase)
        case .cull(let step):
            let byURL = Dictionary(state.itemsByID.values.map { ($0.primaryURL, $0) }, uniquingKeysWith: { first, _ in first })
            let updated = sidecarBridge.restore(step, forward: false, itemsByURL: byURL, naming: SessionModel.configuredNaming)
            var next = state
            for item in updated {
                next = next.updatingDecision(item.decision, for: item.id)
            }
            state = next
            cullPulse += 1
            bumpRevision()
            scheduleSave()
            let phrase = "Undid \(step.name)"
            HUD.shared.show(phrase)
            announce(phrase)
        }
    }

    func redo() {
        guard let action = undoTimeline.popRedo() else { return }
        switch action {
        case .table(let step):
            state = state.restoring(step.after)
            if let previewItemID, state.itemsByID[previewItemID] == nil {
                if let fallback = state.activeID {
                    self.previewItemID = fallback
                } else {
                    closePreview()
                }
            }
            bumpRevision()
            scheduleSave()
            let phrase = "Redid \(step.name)"
            HUD.shared.show(phrase)
            announce(phrase)
        case .cull(let step):
            let byURL = Dictionary(state.itemsByID.values.map { ($0.primaryURL, $0) }, uniquingKeysWith: { first, _ in first })
            let updated = sidecarBridge.restore(step, forward: true, itemsByURL: byURL, naming: SessionModel.configuredNaming)
            var next = state
            for item in updated {
                next = next.updatingDecision(item.decision, for: item.id)
            }
            state = next
            cullPulse += 1
            bumpRevision()
            scheduleSave()
            let phrase = "Redid \(step.name)"
            HUD.shared.show(phrase)
            announce(phrase)
        }
    }

    // MARK: - Hand-off (Reveal, External Editor, Export)

    func revealInFinder() {
        let urls = LightTableSidecarBridge.revealURLs(for: actionItems)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        announce(urls.count == 1 ? "Revealed 1 file in Finder" : "Revealed \(urls.count.formatted()) files in Finder")
    }

    func transferURLs(for items: [LightTableItem]) -> [URL] {
        guard !items.isEmpty else { return [] }
        for source in folderRegistry.activeSources { source.flushSidecarWrites() }
        return sidecarBridge.transferURLs(for: items, naming: SessionModel.configuredNaming)
    }

    func copyOriginals() {
        let targets = availableActionItems
        let urls = transferURLs(for: targets)
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
        let phrase = targets.count == 1 ? "Copied original" : "Copied \(targets.count.formatted()) originals"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func copyPath() {
        let paths = availableActionItems.map(\.primaryURL.path)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        let phrase = paths.count == 1 ? "Copied path" : "Copied \(paths.count.formatted()) paths"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func edit(in editor: ExternalEditor) {
        let urls = LightTableSidecarBridge.editorURLs(for: actionItems)
        guard !urls.isEmpty else { return }
        flushSidecarWrites()
        for source in folderRegistry.activeSources { source.flushSidecarWrites() }
        let count = urls.count
        editors.open(urls, in: editor) { [weak self] error in
            self?.announce(error ?? (count == 1 ? "Opened 1 file in \(editor.name)" : "Opened \(count.formatted()) files in \(editor.name)"))
        }
    }

    func chooseEditor(at index: Int) {
        let list = editors.editors
        guard list.indices.contains(index), editors.isInstalled(list[index]) else { return }
        showEditorChooser = false
        edit(in: list[index])
    }

    func closeEditorChooser() {
        showEditorChooser = false
    }

    func exportSequence() {
        clearControlFocus()
        guard !extract.isRunning else { return }
        let targets: [LightTableItem]
        if let previewItem = currentPreviewItem {
            targets = [previewItem]
        } else if !state.selectedIDs.isEmpty {
            targets = state.displayedItems.filter { state.selectedIDs.contains($0.id) }
        } else {
            targets = state.displayedItems
        }
        guard !targets.isEmpty else { return }

        let defaults = UserDefaults.standard
        let sidecars = sidecarBridge.sidecars(for: targets, naming: SessionModel.configuredNaming)
        let rememberedPrefix = defaults.object(forKey: "lightTableExportSequencePrefix") as? Bool ?? true
        let picker = ExportPanel(
            sources: targets.map(\.primaryURL),
            sessionFolders: [],
            sidecars: sidecars,
            remembered: defaults.string(forKey: "exportFormat"),
            rememberedRemovePrivate: defaults.bool(forKey: "exportRemovePrivate"),
            rememberedLayout: nil,
            showsSequencePrefix: true,
            rememberedSequencePrefix: rememberedPrefix
        )
        guard let selection = picker.run(lastFolder: defaults.string(forKey: "extractFolder")) else { return }
        defaults.set(selection.destination.path, forKey: "extractFolder")
        defaults.set(selection.format.rawValue, forKey: "exportFormat")
        defaults.set(selection.removePrivate, forKey: "exportRemovePrivate")
        defaults.set(selection.prefixWithSequenceNumber, forKey: "lightTableExportSequencePrefix")

        flushSidecarWrites()
        for source in folderRegistry.activeSources { source.flushSidecarWrites() }

        let phrase = targets.count == 1 ? "Exporting 1 item" : "Exporting \(targets.count.formatted()) items"
        announce(phrase)
        extract.startLightTable(
            targets,
            into: selection.destination,
            format: selection.format,
            exactBytes: defaults.bool(forKey: "extractExactBytes"),
            sizing: selection.sizing,
            sidecars: sidecars,
            removePrivate: selection.removePrivate,
            prefixWithSequenceNumber: selection.prefixWithSequenceNumber
        ) { [weak self] summary in
            self?.announce(summary)
        }
    }

    // MARK: - Drag-and-Drop Resolution

    func resolveDroppedURLs(_ urls: [URL]) -> [LightTableItem] {
        var result: [LightTableItem] = []
        var seenMembers = Set<LightTableItemID>()
        let fm = FileManager.default
        let activeSources = folderRegistry.activeSources

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            let canonicalID = LightTableItemID(url: url)
            if seenMembers.contains(canonicalID) { continue }

            // Prefer live metadata from an open FolderSource so pairs, Live Photos, and decisions carry over intact.
            if let photo = activeSources.lazy.compactMap({ source -> Photo? in
                if let direct = source.photo(for: url) { return direct }
                return source.photos.first { candidate in
                    (candidate.companion.map { LightTableItemID(url: $0.url) == canonicalID } ?? false)
                        || (candidate.livePhotoVideo.map { LightTableItemID(url: $0.url) == canonicalID } ?? false)
                }
            }).first {
                let item = LightTableItem(photo: photo)
                let members = item.memberIDs
                if members.isDisjoint(with: seenMembers) {
                    seenMembers.formUnion(members)
                    result.append(item)
                }
                continue
            }

            guard let format = PhotoFormat(pathExtension: url.pathExtension) else { continue }
            guard fm.fileExists(atPath: url.path) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let modified = (attrs?[.modificationDate] as? Date) ?? Date()
            let item = LightTableItem(
                primaryURL: url,
                format: format,
                modificationDate: modified,
                availability: .available
            )
            let members = item.memberIDs
            if members.isDisjoint(with: seenMembers) {
                seenMembers.formUnion(members)
                result.append(item)
            }
        }
        return result
    }

    // MARK: - Keyboard Routing

    func routeKeyEvent(_ event: NSEvent) -> Bool {
        guard let input = KeyInput(event: event, layout: KeyLayout.asciiCapable()) else { return false }

        if showEditorChooser {
            if event.type == .keyDown {
                return handleModalKey(input)
            }
            return true
        }

        if let window = attachedWindow {
            let responder = window.firstResponder
            if let tv = responder as? NSTextView, tv.isEditable || tv.isFieldEditor {
                return false
            }
            if responder is NSControl {
                if event.type == .keyDown, !event.isARepeat,
                   input.modifiers.isEmpty, PhysicalKey(rawValue: input.keyCode) == .escape {
                    window.makeFirstResponder(nil)
                    return true
                }
                if input.modifiers.isDisjoint(with: [.command, .option]) {
                    return false
                }
            }
        }

        if event.type == .keyDown, let physical = PhysicalKey(rawValue: input.keyCode) {
            if previewItemID == nil {
                if input.modifiers == [.option] {
                    if physical == .leftArrow { nudge(.backward); return true }
                    if physical == .rightArrow { nudge(.forward); return true }
                    if state.columns == .one {
                        if physical == .upArrow { nudge(.backward); return true }
                        if physical == .downArrow { nudge(.forward); return true }
                    }
                }
                if input.modifiers == [.command], !event.isARepeat {
                    switch physical {
                    case .digit1: setColumns(.one); return true
                    case .digit2: setColumns(.two); return true
                    case .digit3: setColumns(.three); return true
                    case .digit0: setColumns(.auto); return true
                    default: break
                    }
                }
                if input.modifiers.isEmpty, !event.isARepeat,
                   physical == .delete || physical == .forwardDelete {
                    removeSelectedOrActive()
                    return true
                }
                if input.modifiers.isEmpty, !event.isARepeat,
                   physical == .escape, state.selectedIDs.isEmpty {
                    return false
                }
            } else {
                if input.modifiers.isEmpty,
                   physical == .space, currentPreviewItem?.isVideo != true {
                    if !event.isARepeat { closePreview() }
                    return true
                }
                if input.modifiers.isEmpty, !event.isARepeat,
                   physical == .delete || physical == .forwardDelete {
                    removeSelectedOrActive()
                    return true
                }
            }
        }

        return commands.route(event)
    }

    private func handleModalKey(_ input: KeyInput) -> Bool {
        let list = editors.editors
        let enabledFlags = list.map { editors.isInstalled($0) }
        let action = ModalKeyRules.choiceListAction(for: input, currentIndex: editorChooserIndex, enabledFlags: enabledFlags)
        switch action {
        case .close:
            showEditorChooser = false
        case .select(let index):
            editorChooserIndex = index
        case .confirm(let index):
            chooseEditor(at: index)
        case .consume, .passThrough:
            break
        }
        return action.consumed
    }

    // MARK: - Command Registration

    private func registerCommands() {
        commands.register("file.open") { [unowned self] _ in
            onOpenFolder?()
        }
        commands.register("file.openInNewTab") { [unowned self] _ in
            onOpenInNewTab?()
        }
        commands.register("file.openInNewWindow") { [unowned self] _ in
            onOpenInNewWindow?()
        }
        commands.register("window.lightTable") { [unowned self] _ in
            onShowWindow?()
        }
        commands.setVisibility("file.localSend") { [unowned self] in localSend.isInstalled }
        commands.setVisibility("file.localSendOriginals") { [unowned self] in localSend.isInstalled }
        commands.register(
            "edit.undo",
            isAvailable: { [unowned self] in undoTimeline.canUndo },
            title: { [unowned self] in SessionCommandRules.undoTitle(actionName: undoTimeline.undoName) }
        ) { [unowned self] _ in undo() }
        commands.register(
            "edit.redo",
            isAvailable: { [unowned self] in undoTimeline.canRedo },
            title: { [unowned self] in SessionCommandRules.redoTitle(actionName: undoTimeline.redoName) }
        ) { [unowned self] _ in redo() }

        commands.register("select.all", isAvailable: { [unowned self] in !state.isEmpty && previewItemID == nil }) { [unowned self] _ in
            selectAll()
        }
        commands.register("select.none", isAvailable: { [unowned self] in !state.selectedIDs.isEmpty && previewItemID == nil }) { [unowned self] _ in
            selectNone()
        }
        commands.register("select.cancel", isAvailable: { [unowned self] in !state.selectedIDs.isEmpty }) { [unowned self] _ in
            selectNone()
        }
        commands.register("select.invert", isAvailable: { [unowned self] in !state.isEmpty && previewItemID == nil }) { [unowned self] _ in
            invertSelection()
        }
        commands.register("select.deselectActive", isAvailable: { [unowned self] in
            state.activeID.map { state.selectedIDs.contains($0) } ?? false
        }) { [unowned self] _ in
            deselectActive()
        }
        commands.register("select.extendNext") { [unowned self] _ in extendGrid(.right) }
        commands.register("select.extendPrevious") { [unowned self] _ in extendGrid(.left) }
        commands.register("select.extendUp") { [unowned self] _ in extendGrid(.up) }
        commands.register("select.extendDown") { [unowned self] _ in extendGrid(.down) }

        commands.register("nav.next") { [unowned self] _ in
            if previewItemID != nil { stepPreview(by: 1) } else { stepGrid(.right) }
        }
        commands.register("nav.previous") { [unowned self] _ in
            if previewItemID != nil { stepPreview(by: -1) } else { stepGrid(.left) }
        }
        commands.register("nav.up") { [unowned self] _ in stepGrid(.up) }
        commands.register("nav.down") { [unowned self] _ in stepGrid(.down) }
        commands.register("nav.first") { [unowned self] _ in
            if previewItemID != nil { jumpPreview(first: true) } else { stepGridEdge(first: true) }
        }
        commands.register("nav.last") { [unowned self] _ in
            if previewItemID != nil { jumpPreview(first: false) } else { stepGridEdge(first: false) }
        }

        commands.register("view.loupe", title: { "Sequence Preview" }) { [unowned self] _ in openPreview() }
        commands.register("view.grid", title: { "Back to Light Table" }) { [unowned self] _ in closePreview() }
        commands.register(
            "cull.toggleLightTable",
            isAvailable: { [unowned self] in !actionItems.isEmpty },
            title: { "Remove from Light Table" }
        ) { [unowned self] _ in
            removeSelectedOrActive()
        }
        commands.register("grid.smaller") { [unowned self] _ in resizeThumbnails(by: -1) }
        commands.register("grid.larger") { [unowned self] _ in resizeThumbnails(by: 1) }

        let cullActions: [(String, CullAction)] = [
            ("cull.rate.0", .setRating(0)), ("cull.rate.1", .setRating(1)), ("cull.rate.2", .setRating(2)),
            ("cull.rate.3", .setRating(3)), ("cull.rate.4", .setRating(4)), ("cull.rate.5", .setRating(5)),
            ("cull.rate.down", .stepRating(-1)), ("cull.rate.up", .stepRating(1)), ("cull.reject", .toggleReject),
            ("cull.label.red", .toggleLabel(.red)), ("cull.label.yellow", .toggleLabel(.yellow)),
            ("cull.label.green", .toggleLabel(.green)), ("cull.label.blue", .toggleLabel(.blue)),
            ("cull.label.purple", .toggleLabel(.purple)),
        ]
        for (id, action) in cullActions {
            commands.register(CommandID(rawValue: id), isAvailable: { [unowned self] in !availableActionItems.isEmpty }) { [unowned self] phase in
                applyCull(action)
                if phase == .performAdvancing {
                    if previewItemID != nil {
                        stepPreview(by: 1)
                    } else if state.selectedIDs.isEmpty {
                        stepGrid(.right)
                    }
                }
            }
        }

        commands.register("file.reveal", isAvailable: { [unowned self] in !availableActionItems.isEmpty }) { [unowned self] _ in
            revealInFinder()
        }
        commands.register("file.copyOriginals", isAvailable: { [unowned self] in !availableActionItems.isEmpty }) { [unowned self] _ in
            copyOriginals()
        }
        commands.register("file.copyPath", isAvailable: { [unowned self] in !availableActionItems.isEmpty }) { [unowned self] _ in
            copyPath()
        }
        commands.register(
            "view.fullscreen",
            isAvailable: { [unowned self] in attachedWindow != nil },
            title: { [unowned self] in
                SessionCommandRules.fullScreenTitle(isFullScreen: attachedWindow?.styleMask.contains(.fullScreen) == true)
            }
        ) { [unowned self] _ in
            attachedWindow?.toggleFullScreen(nil)
        }
        commands.register(
            "file.edit",
            isAvailable: { [unowned self] in
                !availableActionItems.isEmpty && editors.defaultEditor != nil
            },
            title: { [unowned self] in
                SessionCommandRules.editInDefaultTitle(editorName: editors.defaultEditor?.name)
            }
        ) { [unowned self] _ in
            if let editor = editors.defaultEditor { edit(in: editor) }
        }
        commands.register(
            "file.editIn",
            isAvailable: { [unowned self] in !availableActionItems.isEmpty }
        ) { [unowned self] _ in
            let list = editors.editors
            editorChooserIndex = list.firstIndex { $0.id == editors.defaultEditor?.id && editors.isInstalled($0) }
                ?? list.firstIndex { editors.isInstalled($0) }
                ?? 0
            showEditorChooser = true
        }
        commands.register("file.extract", isAvailable: { [unowned self] in
            !extract.isRunning && !state.isEmpty
        }) { [unowned self] _ in
            exportSequence()
        }
        commands.register("file.extractCancel", isAvailable: { [unowned self] in extract.isShowing }) { [unowned self] _ in
            if extract.isRunning { extract.cancel() } else { extract.dismiss() }
        }

        let allowsVideo: @MainActor () -> Bool = { [unowned self] in
            previewItemID != nil && currentPreviewItem?.isVideo == true && !video.state.isUnsupported
        }
        commands.register(
            "video.playPause",
            isAvailable: allowsVideo,
            title: { [unowned self] in SessionCommandRules.videoPlayPauseTitle(isPlaying: video.state.isPlaying) }
        ) { [unowned self] _ in
            video.togglePlayPause()
        }
        commands.register("video.seekBackward", isAvailable: allowsVideo) { [unowned self] _ in
            video.seek(by: -VideoPlaybackState.seekStepSeconds)
        }
        commands.register("video.seekForward", isAvailable: allowsVideo) { [unowned self] _ in
            video.seek(by: VideoPlaybackState.seekStepSeconds)
        }
    }

    func announce(_ phrase: String) {
        guard let element = attachedWindow ?? NSApp.mainWindow else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
            .announcement: phrase,
            .priority: NSAccessibilityPriorityLevel.low.rawValue,
        ])
    }
}
