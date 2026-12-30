import AppKit
import Canvas
import Commands
import Diagnostics
import Imaging
import Library
import Metadata
import Observation
import os
import Sidecar
import SwiftUI

/// Per-window or per-tab state: folder view, controllers, selection, filter/sort, per-tab undo stack,
/// Focus Mode, modal overlays, and occlusion-driven pixel buffer lifecycle.
@MainActor @Observable
final class SessionModel: Identifiable {
    /// At most one modal overlay (Command Bar, Editor Chooser, Select By, or Open Choice) may be open at a time.
    enum ModalOverlay: Equatable {
        case none
        case cheatSheet(search: String = "", selectedID: CommandID? = nil)
        case editorChooser(index: Int)
        case selectBy(criteria: SelectionCriteria = SelectionCriteria())
        case openChoice(target: OpenTarget, selectedIndex: Int = 0)
    }

    struct SubfolderSelectorRequest: Identifiable, Equatable {
        enum Mode: Equatable {
            case replaceOrTabs
            case addToCurrentView
        }
        let id = UUID()
        let rootURLs: [URL]
        var rootURL: URL { rootURLs[0] }
        let mode: Mode
    }

    let id = UUID()
    @ObservationIgnored unowned let store: AppStore
    let folder: FolderModel
    let loupe: LoupeController
    let grid: GridController
    let compare: CompareController
    let filmStrip: FilmStripController
    let similarity: SimilarityController
    let commands: CommandCenter
    let extract = ExtractJob()
    let airDrop: AirDropShareJob

    /// Focus mode (V-24, `⇥`): hides every panel but the RAW badge and the decision, on top of each panel's saved state.
    private(set) var focus = FocusMode()
    /// Cut-only slideshow mode on top of Loupe: hides chrome and steps frames on left/right mouse clicks.
    var slideshow = SlideshowMode()
    /// The toolbar's own saved state (`⌥⌘T`), remembered across launches.
    private(set) var showToolbar = UserDefaults.standard.object(forKey: "showToolbar") as? Bool ?? true
    var toolbarVisible: Bool { !slideshow.isActive && focus.isVisible(.toolbar, saved: showToolbar) }
    var inspectorVisible: Bool { !slideshow.isActive && focus.isVisible(.inspector, saved: showInspector) }
    var filterBarVisible: Bool { !slideshow.isActive && focus.isVisible(.filterBar, saved: showFilterBar) }
    /// The info strip and, at its deeper levels, the EXIF panel.
    var infoVisible: Bool { !slideshow.isActive && focus.isVisible(.info, saved: loupe.showInfoStrip) }
    var exifVisible: Bool { infoVisible && loupe.showExif }
    var histogramVisible: Bool { !slideshow.isActive && focus.isVisible(.histogram, saved: loupe.showHistogram) }

    /// True while this window's native macOS tab bar is visible (prevents Focus Mode from overlapping tabs).
    private(set) var isTabBarVisible = false
    var thumbnailMemory: TabThumbnailMemory {
        TabThumbnailMemory(
            gridBytes: grid.gridThumbnailsCachedBytes,
            videoBytes: grid.videoThumbnailsCachedBytes,
            filmStripBytes: filmStrip.gridThumbnailsCachedBytes + filmStrip.videoThumbnailsCachedBytes
        )
    }
    private(set) var memoryLifecycle = SessionMemoryLifecycle()
    private(set) var modeTransition: ModeTransition

    private(set) var modalOverlay: ModalOverlay = .none {
        didSet {
            if oldValue == .none, modalOverlay != .none {
                // Cancel held keys so key-ups swallowed by the modal cannot strand KeyRouter.held.
                commands.cancelHeldKeys()
                (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil)
            }
        }
    }
    private(set) var subfolderSelector: SubfolderSelectorRequest?
    var showCheatSheet: Bool { if case .cheatSheet = modalOverlay { true } else { false } }
    var cheatSearch: String {
        get { if case .cheatSheet(let search, _) = modalOverlay { search } else { "" } }
        set {
            if case .cheatSheet(_, let selectedID) = modalOverlay {
                modalOverlay = .cheatSheet(search: newValue, selectedID: selectedID)
            }
        }
    }
    var cheatSelectedID: CommandID? {
        get { if case .cheatSheet(_, let id) = modalOverlay { id } else { nil } }
        set {
            if case .cheatSheet(let search, _) = modalOverlay {
                modalOverlay = .cheatSheet(search: search, selectedID: newValue)
            }
        }
    }
    var showEditorChooser: Bool { if case .editorChooser = modalOverlay { true } else { false } }
    var editorChooserIndex: Int { if case .editorChooser(let index) = modalOverlay { index } else { 0 } }
    var showSelectBy: Bool { if case .selectBy = modalOverlay { true } else { false } }
    var selectByCriteria: SelectionCriteria { if case .selectBy(let criteria) = modalOverlay { criteria } else { SelectionCriteria() } }
    var showOpenChoice: Bool { if case .openChoice = modalOverlay { true } else { false } }
    var openChoiceTarget: OpenTarget? { if case .openChoice(let target, _) = modalOverlay { target } else { nil } }
    var openChoiceIndex: Int { if case .openChoice(_, let index) = modalOverlay { index } else { 0 } }

    /// Auto-advance (V-11): rating, label and reject keys move to the next photo, and `⇧` turns that around.
    var autoAdvance = UserDefaults.standard.bool(forKey: "autoAdvance") {
        didSet { if autoAdvance != UserDefaults.standard.bool(forKey: "autoAdvance") { UserDefaults.standard.set(autoAdvance, forKey: "autoAdvance") } }
    }
    /// The inspector sidebar (`⌥⌘I`), remembered across launches.
    private(set) var showInspector = UserDefaults.standard.bool(forKey: "showInspector")
    /// The film strip under the picture in Loupe (V-20, `⌥⌘F`), remembered across launches.
    private(set) var showFilmStrip = UserDefaults.standard.bool(forKey: "showFilmStrip")
    var filmStripVisible: Bool { !slideshow.isActive && focus.isVisible(.filmStrip, saved: showFilmStrip) && commands.mode == .loupe && folder.content == .photos }

    private(set) var inspectorFocus: InspectorFocus = .inactive()
    private var currentInspectorRows: [(id: String, label: String, value: String)] {
        folder.currentPhoto == nil ? [] : inspectorRows
    }
    var inspectorActive: Bool { inspectorFocusID != nil }
    var inspectorFocusID: String? {
        inspectorFocus.activeRowID(isVisible: inspectorVisible, mode: commands.mode, rowIDs: currentInspectorRows.map(\.id))
    }
    var inspectorRows: [(id: String, label: String, value: String)] = [] {
        didSet { inspectorFocus.sync(rowIDs: inspectorRows.map(\.id)) }
    }
    var inspectorValue: String? {
        guard let id = inspectorFocusID else { return nil }
        return currentInspectorRows.first { $0.id == id }?.value
    }

    /// Whether Loupe auto-shows the compact stack mini-filmstrip when the full Film Strip is hidden.
    private(set) var showBurstStrip = BurstSettings.showBurstStrip
    /// Live stacking popover (`⌥B`), shared across Grid, Loupe, and Compare.
    var showStackingPopover = false
    /// Active named selection set toggled by `B` (ADR-021).
    var activeSelectionSet: SelectionSet = SelectionSetSettings.activeTarget {
        didSet {
            guard activeSelectionSet != oldValue else { return }
            SelectionSetSettings.select(activeSelectionSet)
            recentSelectionSets = SelectionSetSettings.recentSets
        }
    }
    /// Recent selection set names persisted across sessions.
    var recentSelectionSets: [SelectionSet] = SelectionSetSettings.recentSets
    /// Target selection set popover (`⌘B`), shared across Grid, Loupe, and Compare.
    var showSelectionSetPopover = false
    /// Optional folder section headers in Grid when sorted by Folder.
    private(set) var showFolderHeaders = UserDefaults.standard.object(forKey: "showFolderHeaders") as? Bool ?? true

    /// The filter and sort bar (`\`, M-20).
    private(set) var showFilterBar = false
    /// Whether the Similar Photos bar is visible across Grid, Loupe, and Compare (`ADR-020`, `BUG-06`).
    var similarityBarVisible: Bool { similarity.isActive }
    /// Bumped by `⌘F`; the bar focuses its search field when it changes.
    private(set) var findRequest = 0

    @ObservationIgnored private var contextMenu: PhotoContextMenu?
    @ObservationIgnored private let dragSource = PhotoDragSource()
    @ObservationIgnored weak var attachedWindow: NSWindow?
    @ObservationIgnored private weak var observedTabGroup: NSWindowTabGroup?
    @ObservationIgnored private var selectedWindowObservation: NSKeyValueObservation?
    @ObservationIgnored private var visibilityReconcileTask: Task<Void, Never>?
    @ObservationIgnored private var windowObservers: [Any] = []
    @ObservationIgnored private var defaultsObserver: Any?
    @ObservationIgnored private var lastSavedSession: SessionState?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var addFolderTask: Task<Void, Never>?
    @ObservationIgnored private var modeTransitionTask: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false

    /// The sidecar naming style chosen in Settings (`name.xmp` until changed).
    static var configuredNaming: SidecarNaming {
        SidecarNaming(rawValue: UserDefaults.standard.string(forKey: "sidecarNaming") ?? "") ?? .stem
    }

    /// Settings -> General: a RAW and its camera JPEG are one frame (on until switched off).
    static var pairsRawAndJpeg: Bool {
        UserDefaults.standard.object(forKey: "pairRawJpeg") as? Bool ?? true
    }

    init(store: AppStore) {
        self.store = store
        self.airDrop = AirDropShareJob(cache: store.airDropCache, localSend: store.localSend)
        self.folder = FolderModel(registry: store.folderRegistry)
        self.loupe = LoupeController(cache: store.imageCache)
        let commands = CommandCenter(folder: folder, keymap: store.keymapStore.resolved)
        self.commands = commands
        self.modeTransition = ModeTransition(initial: commands.mode)
        self.grid = GridController(folder: folder, loupe: loupe, lightTable: store.lightTable)
        self.compare = CompareController(folder: folder, loupe: loupe)
        self.filmStrip = FilmStripController(folder: folder, lightTable: store.lightTable)
        self.similarity = SimilarityController(
            folder: folder,
            cache: store.featurePrintCache,
            thumbnails: FrameLoader.sharedThumbnails
        )

        similarity.onProjectionChange = { [weak self] in
            guard let self else { return }
            if self.commands.mode == .compare {
                self.compare.listChanged()
            }
        }
        commands.onModeChange = { [unowned self] from, to in handleModeChange(from: from, to: to) }
        grid.onInitialLayoutReady = { [weak self] in self?.advanceGridFadeIfPreparing() }

        loupe.compareCanvases = { [compare] in compare.canvases }
        loupe.compareExifLoaded = { [compare] in compare.anyExifLoaded }
        loupe.onLensCorrectionChange = { [compare] in compare.lensCorrectionChanged() }
        compare.onExitToLoupe = { [unowned self] in self.commands.mode = .loupe }
        grid.onOpen = { [unowned self] in self.commands.mode = .loupe }
        grid.onContextMenu = { [unowned self] url in photoContextMenu(clicking: url, inGrid: true) }
        grid.onBeginDrag = { [unowned self] urls, event, view in beginPhotoDrag(targets: urls, event: event, in: view) }
        filmStrip.onContextMenu = { [unowned self] url in photoContextMenu(clicking: url, inGrid: false) }
        filmStrip.onBeginDrag = { [unowned self] urls, event, view in beginPhotoDrag(targets: urls, event: event, in: view) }

        folder.sidecarNaming = Self.configuredNaming
        folder.pairsRawAndJpeg = Self.pairsRawAndJpeg
        folder.stackRule = BurstSettings.configuredRule
        folder.burstExpansion = BurstExpansionState(defaultMode: BurstSettings.defaultExpansionMode)
        folder.livePhotoExpansion = LivePhotoExpansionState(defaultMode: LivePhotoSettings.defaultExpansionMode)
        folder.onEmptyWithSubfolders = { [weak self] urls in
            self?.presentSubfolderSelector(for: urls, mode: .replaceOrTabs)
        }
        grid.showFolderHeaders = showFolderHeaders

        registerCommands()

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let auto = UserDefaults.standard.bool(forKey: "autoAdvance")
                if self.autoAdvance != auto { self.autoAdvance = auto }
                let naming = Self.configuredNaming
                if self.folder.sidecarNaming != naming { self.folder.sidecarNaming = naming }
                let pairing = Self.pairsRawAndJpeg
                if self.folder.pairsRawAndJpeg != pairing {
                    self.folder.pairsRawAndJpeg = pairing
                    self.similarity.exit()
                    self.folder.flushSidecarWrites()
                    self.folder.reload()
                }
                let rule = BurstSettings.configuredRule
                if self.folder.stackRule != rule {
                    self.folder.stackRule = rule
                    if self.commands.mode == .grid { self.folder.normalizeForGridEntry() }
                }
                let livePhotoMode = LivePhotoSettings.defaultExpansionMode
                if self.folder.livePhotoExpansion.defaultMode != livePhotoMode {
                    self.folder.setLivePhotoDefaultExpansionMode(livePhotoMode)
                }
            }
        }

        if store.sessions != nil {
            watchSession()
        }
    }

    // MARK: window & tab lifecycle

    func updateTabBarVisibility() {
        let visible = attachedWindow?.tabGroup?.isTabBarVisible ?? false
        if isTabBarVisible != visible {
            isTabBarVisible = visible
        }
        if let window = attachedWindow {
            syncTabGroupObserver(for: window)
        }
    }

    private func syncTabGroupObserver(for window: NSWindow) {
        let tabGroup = window.tabGroup
        if tabGroup === observedTabGroup {
            return
        }
        selectedWindowObservation?.invalidate()
        selectedWindowObservation = nil
        observedTabGroup = tabGroup
        if let tabGroup {
            selectedWindowObservation = tabGroup.observe(\.selectedWindow, options: [.new]) { [weak self, weak window] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let window, !self.isClosed else { return }
                    self.store.syncTabBarVisibility()
                    self.reconcileWindowVisibility(for: window)
                    self.scheduleDeferredVisibilityReconcile()
                }
            }
        }
    }

    func reconcileWindowVisibility() {
        guard !isClosed, let window = attachedWindow else { return }
        reconcileWindowVisibility(for: window)
    }

    func scheduleDeferredVisibilityReconcile() {
        visibilityReconcileTask?.cancel()
        visibilityReconcileTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            self.visibilityReconcileTask = nil
            self.reconcileWindowVisibility()
        }
    }

    private func reconcileWindowVisibility(for window: NSWindow) {
        guard !isClosed else { return }
        let snapshot = SessionMemoryLifecycle.VisibilitySnapshot(
            isMiniaturized: window.isMiniaturized,
            isSelectedTab: window.tabGroup == nil || window.tabGroup?.selectedWindow === window,
            isOcclusionVisible: window.occlusionState.contains(.visible),
            isActiveWindow: window.isKeyWindow || window.isMainWindow,
            isOnActiveSpace: window.isOnActiveSpace
        )
        let effect = memoryLifecycle.reconcile(snapshot)
        applyMemoryEffect(effect, description: "snapshot=\(String(describing: snapshot))")
    }

    func presentWindow(activateApp: Bool) {
        guard let window = attachedWindow else {
            if activateApp { NSApp.activate() }
            return
        }
        if activateApp {
            if NSApp.isHidden { NSApp.unhide(nil) }
            NSApp.activate()
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func attachWindow(_ window: NSWindow) {
        if attachedWindow === window {
            updateTabBarVisibility()
            return
        }
        let center = NotificationCenter.default
        for observer in windowObservers {
            center.removeObserver(observer)
        }
        windowObservers.removeAll()
        selectedWindowObservation?.invalidate()
        selectedWindowObservation = nil
        observedTabGroup = nil
        visibilityReconcileTask?.cancel()
        visibilityReconcileTask = nil

        attachedWindow = window
        window.tabbingMode = .preferred
        commands.mainWindowOpen = true

        if let pending = store.consumePendingOpen() {
            switch pending.placement {
            case .newTab(let parent):
                if let parent, parent !== window, window.tabGroup !== parent.tabGroup {
                    parent.addTabbedWindow(window, ordered: .above)
                }
                window.makeKeyAndOrderFront(nil)
            case .newWindow:
                if (window.tabGroup?.windows.count ?? 0) > 1 {
                    window.moveTabToNewWindow(nil)
                }
                window.makeKeyAndOrderFront(nil)
            }
            for tabURLs in pending.followUpTabs where !tabURLs.isEmpty {
                if tabURLs.count == 1, let only = tabURLs.first {
                    store.openInNewTab(OpenTarget(folder: only), relativeTo: window)
                } else {
                    store.openFoldersInNewTab(tabURLs, relativeTo: window)
                }
            }
            if let destination = pending.destination {
                switch destination {
                case .target(let target): open(target)
                case .folders(let urls): openMerged(urls)
                }
            }
        }

        windowObservers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowWillClose() }
            }
        )
        for name in [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didResignMainNotification,
        ] {
            windowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.store.syncTabBarVisibility()
                        self.reconcileWindowVisibility(for: window)
                    }
                }
            )
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            windowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.store.activeSession = self
                        self.store.syncTabBarVisibility()
                        self.reconcileWindowVisibility(for: window)
                        self.scheduleDeferredVisibilityReconcile()
                    }
                }
            )
        }
        syncTabGroupObserver(for: window)

        let isInitiallyVisible = !window.isMiniaturized
            && (window.tabGroup == nil || window.tabGroup?.selectedWindow === window)
        if isInitiallyVisible {
            handleMemoryEvent(.becameVisible)
        } else {
            syncDecodingPermissions(allowed: memoryLifecycle.allowsDecoding)
        }

        store.sessionDidAttach(self)
    }

    private func handleMemoryEvent(_ event: SessionMemoryLifecycle.Event) {
        let effect = memoryLifecycle.handle(event)
        applyMemoryEffect(effect, description: "event=\(String(describing: event))")
    }

    private func applyMemoryEffect(_ effect: SessionMemoryLifecycle.Effect, description: String) {
        OxysLog.navigation.info("memory lifecycle \(description, privacy: .public) effect=\(String(describing: effect), privacy: .public)")
        switch effect {
        case .none:
            break
        case .shedBuffers:
            shedDecodedBuffers()
        case .loadOrRestore:
            restoreIfNeeded()
        }
    }

    private func syncDecodingPermissions(allowed: Bool) {
        if !allowed {
            shedDecodedBuffers()
        }
    }

    private func shedDecodedBuffers() {
        similarity.shedBuffers()
        loupe.shedDecodedBuffers()
        compare.shedDecodedBuffers()
        grid.shedDecodedBuffers()
        filmStrip.shedDecodedBuffers()
    }

    private func restoreIfNeeded() {
        loupe.restoreIfNeeded(folder: folder)
        compare.restoreIfNeeded()
        grid.restoreIfNeeded()
        filmStrip.restoreIfNeeded()
    }

    private func windowWillClose() {
        OxysLog.navigation.info("session window closing folders=\(self.folder.folders.count, privacy: .public)")
        isClosed = true
        watchTask?.cancel()
        watchTask = nil
        addFolderTask?.cancel()
        addFolderTask = nil
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        let center = NotificationCenter.default
        for observer in windowObservers {
            center.removeObserver(observer)
        }
        windowObservers.removeAll()
        selectedWindowObservation?.invalidate()
        selectedWindowObservation = nil
        observedTabGroup = nil
        visibilityReconcileTask?.cancel()
        visibilityReconcileTask = nil
        attachedWindow = nil
        commands.mainWindowOpen = false
        commands.cancelHeldKeys()
        modalOverlay = .none
        subfolderSelector = nil
        if commands.mode == .compare {
            compare.end()
            commands.mode = .loupe
        }
        shedDecodedBuffers()
        folder.flushSidecarWrites()
        saveSession()
        store.unregisterSession(self)
        if !store.isTerminating {
            store.saveWorkspaceSession()
        }
    }

    // MARK: opening & adding folders

    func open(_ url: URL) {
        openFolder(url, forcedMode: nil, focusing: [])
    }

    /// Opens a folder or photo target received from Finder, Services, or drag-and-drop.
    func open(_ target: OpenTarget) {
        if target.isPhotoLaunch {
            if folder.content == .photos,
               folder.folder.map(CanonicalURL.resolve) == CanonicalURL.resolve(target.folder),
               folder.focus(names: target.focusedNames) {
                commands.mode = .grid
        resetModeTransition(to: .grid)
                return
            }
            openFolder(target.folder, forcedMode: .grid, focusing: target.focusedNames)
        } else if target.folders.count == 1 {
            openFolder(target.folder, forcedMode: nil, focusing: [])
        } else {
            openFolders(target.folders)
        }
    }

    private func openFolder(_ url: URL, forcedMode: ViewMode?, focusing focusedNames: [String]) {
        similarity.exit()
        addFolderTask?.cancel()
        store.clearPendingRestorePrompt()
        subfolderSelector = nil
        saveSession()
        loupe.reset()
        let session = store.sessions?.load(for: url)
        commands.mode = forcedMode ?? session.flatMap { ViewMode(rawValue: $0.mode) }.flatMap { $0 == .compare ? nil : $0 } ?? .grid
        resetModeTransition(to: commands.mode)
        OxysLog.navigation.info("openFolder mode=\(self.commands.mode.rawValue, privacy: .public) folder=\(url.lastPathComponent)")
        grid.noteOpening()
        folder.open(url, restoring: session, focusing: focusedNames)
        store.sessions?.setLastFolder(FolderIdentity(url))
        store.saveWorkspaceSession()
        store.noteRecent(url)
    }

    private func openFolders(_ urls: [URL]) {
        store.clearPendingRestorePrompt()
        subfolderSelector = nil
        addFolderTask?.cancel()
        addFolderTask = Task { @MainActor [weak self] in
            let needsSelector = await Task.detached(priority: .userInitiated) {
                FolderTreeScanner.needsSubfolderSelector(for: urls)
            }.value
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            if needsSelector {
                self.presentSubfolderSelector(for: urls, mode: .replaceOrTabs)
            } else {
                self.openMerged(urls)
            }
        }
    }

    func chooseFolder() {
        guard let url = store.chooseFolderURL() else { return }
        open(url)
    }

    func addFolder(_ url: URL) {
        addFolders([url])
    }

    func addFolders(_ urls: [URL]) {
        let openCanonicals = Set(folder.folders.map(FolderSourceRegistry.canonicalURL(for:)))
        let newURLs = urls.filter { !openCanonicals.contains(FolderSourceRegistry.canonicalURL(for: $0)) }
        guard !newURLs.isEmpty else { return }

        store.clearPendingRestorePrompt()
        addFolderTask?.cancel()
        addFolderTask = Task { @MainActor [weak self] in
            let needsSelector = await Task.detached(priority: .userInitiated) {
                FolderTreeScanner.needsSubfolderSelector(for: newURLs)
            }.value
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            if needsSelector {
                self.presentSubfolderSelector(for: newURLs, mode: .addToCurrentView)
            } else {
                self.similarity.exit()
                self.saveSession()
                self.grid.noteOpening()
                self.folder.open(self.folder.folders + newURLs)
                self.store.saveWorkspaceSession()
                for url in newURLs {
                    self.store.noteRecent(url)
                }
            }
        }
    }

    func openMerged(_ urls: [URL]) {
        similarity.exit()
        addFolderTask?.cancel()
        store.clearPendingRestorePrompt()
        subfolderSelector = nil
        saveSession()
        loupe.reset()
        commands.mode = .grid
        resetModeTransition(to: .grid)
        OxysLog.navigation.info("openMerged folders=\(urls.count, privacy: .public)")
        grid.noteOpening()
        folder.open(urls)
        store.saveWorkspaceSession()
        for url in urls {
            store.noteRecent(url)
        }
    }

    func removeFolder(_ url: URL) {
        let label = folder.folderLabels[url] ?? url.lastPathComponent
        guard folder.removeFolder(url) else { return }
        similarity.exit()
        let phrase = "Removed \(label)"
        HUD.shared.show(phrase)
        announce(phrase)
        store.saveWorkspaceSession()
    }

    func receiveIncoming(_ target: OpenTarget) {
        if FolderOpenChoice.shouldPrompt(
            target: target,
            currentFolders: folder.folders,
            hasOpenContent: folder.content == .photos
        ) {
            modalOverlay = .openChoice(target: target, selectedIndex: 0)
        } else {
            open(target)
        }
    }

    /// Asks for a folder and writes the unsaved decisions' sidecars there (M-11). True when everything was saved.
    @discardableResult
    func saveDecisionsElsewhere() async -> Bool {
        guard let url = store.chooseFolderURL(
            prompt: "Save Here",
            message: "Choose where to save the sidecars. Move them next to the photos later."
        ) else { return false }
        _ = await folder.saveUnsaved(to: url)
        return !folder.hasUnsavedDecisions
    }

    /// Accepts dropped folders or supported photo files; anything else is ignored.
    func handleDrop(_ urls: [URL]) -> Bool {
        guard !PhotoDragSource.isInternalDragActive else { return false }
        guard let target = OpenTarget.resolve(urls) else { return false }
        receiveIncoming(target)
        return true
    }

    // MARK: session resume (V-15)

    func saveSession() {
        guard let sessions = store.sessions,
              let state = folder.sessionState(mode: commands.mode == .grid ? "grid" : "loupe")
        else { return }
        if let lastSavedSession, lastSavedSession.sameContent(as: state) { return }
        if sessions.save(state) { lastSavedSession = state }
    }

    private func watchSession() {
        guard !isClosed else { return }
        withObservationTracking {
            _ = commands.mode
            _ = folder.sessionState(mode: "grid")
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isClosed else { return }
                self.watchTask?.cancel()
                self.watchTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    guard let self, !Task.isCancelled, !self.isClosed else { return }
                    self.saveSession()
                    self.watchSession()
                }
            }
        }
    }

    // MARK: inspector & modal overlays

    func activateInspector(at id: String? = nil) {
        releaseKeyboardFromFilterBar()
        let rows = currentInspectorRows
        let rowIDs = rows.map(\.id)
        guard let target = inspectorFocus.activate(at: id, isVisible: inspectorVisible, mode: commands.mode, rowIDs: rowIDs) else { return }
        if id == nil, let row = rows.first(where: { $0.id == target }) {
            announce("\(row.label), \(row.value)")
        }
    }

    var cheatSections: [CheatSection] {
        CheatSheet.sections(
            table: commands.table,
            keymap: commands.keymap,
            mode: commands.mode,
            title: { commands.title(for: $0) },
            isEnabled: { commands.isEnabled($0, ignoringModal: true) },
            isOn: { commands.isOn($0) },
            isIncluded: { commands.isVisible($0) }
        )
    }

    var cheatVisibleEntries: [CheatSection.Entry] {
        let sections = cheatSections
        if cheatSearch.trimmingCharacters(in: .whitespaces).isEmpty {
            return sections.flatMap(\.entries)
        }
        return CheatSheet.search(sections: sections, query: cheatSearch, using: store.commandSearch)
    }

    func openCheatSheet() {
        let initial = cheatSections.flatMap(\.entries).first(where: \.isEnabled)?.id
        modalOverlay = .cheatSheet(search: "", selectedID: initial)
    }

    func closeCheatSheet() {
        guard case .cheatSheet = modalOverlay else { return }
        modalOverlay = .none
        (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil)
    }

    func closeEditorChooser() {
        guard case .editorChooser = modalOverlay else { return }
        modalOverlay = .none
    }

    func toggleSelectBy() {
        if showSelectBy { closeSelectBy() } else { modalOverlay = .selectBy() }
    }

    func closeSelectBy() {
        guard case .selectBy = modalOverlay else { return }
        modalOverlay = .none
    }

    func closeOpenChoice() {
        guard case .openChoice = modalOverlay else { return }
        modalOverlay = .none
    }

    func presentSubfolderSelector(for url: URL, mode: SubfolderSelectorRequest.Mode) {
        presentSubfolderSelector(for: [url], mode: mode)
    }

    func presentSubfolderSelector(for urls: [URL], mode: SubfolderSelectorRequest.Mode) {
        guard !urls.isEmpty else { return }
        modalOverlay = .none
        subfolderSelector = SubfolderSelectorRequest(rootURLs: urls, mode: mode)
    }

    func dismissSubfolderSelector() {
        subfolderSelector = nil
    }

    func openSubfoldersAsTabs(_ urls: [URL], mode: SubfolderSelectorRequest.Mode) {
        dismissSubfolderSelector()
        guard !urls.isEmpty else { return }
        if mode == .replaceOrTabs, folder.content != .photos {
            open(urls[0])
            for url in urls.dropFirst() {
                store.openInNewTab(OpenTarget(folder: url), relativeTo: attachedWindow)
            }
        } else {
            for url in urls {
                store.openInNewTab(OpenTarget(folder: url), relativeTo: attachedWindow)
            }
        }
    }

    func openSubfoldersMerged(_ urls: [URL], mode: SubfolderSelectorRequest.Mode) {
        dismissSubfolderSelector()
        guard !urls.isEmpty else { return }
        if mode == .addToCurrentView {
            let combined = folder.folders + urls
            if combined.count == 1 {
                open(combined[0])
            } else {
                openMerged(combined)
            }
        } else if urls.count == 1 {
            open(urls[0])
        } else {
            openMerged(urls)
        }
    }

    func performOpenChoice(_ choice: FolderOpenChoice, target: OpenTarget) {
        guard choice.isEnabled(for: target, currentFolders: folder.folders) else { return }
        closeOpenChoice()
        switch choice {
        case .openInNewTab:
            store.openInNewTab(target, relativeTo: attachedWindow)
        case .openInNewWindow:
            store.openInNewWindow(target)
        case .addToCurrentView:
            addFolders(target.folders)
        case .replaceCurrentTab:
            open(target)
        }
    }

    func updateSelectBy(_ transform: (inout SelectionCriteria) -> Void) {
        guard case .selectBy(var criteria) = modalOverlay else { return }
        transform(&criteria)
        modalOverlay = .selectBy(criteria: criteria)
        if commands.mode == .grid {
            if criteria.isEmpty { folder.selectNone() } else { folder.select(matching: criteria) }
        } else if filmStripVisible {
            if criteria.isEmpty { folder.clearLoupeSelection() } else { folder.selectInLoupe(matching: criteria) }
        }
        announceSelection()
    }

    func toggleCheatSheet() {
        if showCheatSheet { closeCheatSheet() } else { openCheatSheet() }
    }

    func runCheatCommand(_ id: CommandID) {
        guard let command = commands.table[id], commands.isEnabled(command, ignoringModal: true) else { return }
        closeCheatSheet()
        commands.perform(id, phase: .perform)
    }

    func openEditorChooser() {
        modalOverlay = .editorChooser(index: store.editors.initialChooserIndex)
    }

    func selectTargetSet(_ set: SelectionSet) {
        activeSelectionSet = set
        SelectionSetSettings.select(set)
        recentSelectionSets = SelectionSetSettings.recentSets
        let phrase = "Target set: \(set.name)"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func createAndSelectTargetSet(_ set: SelectionSet) {
        SelectionSetSettings.add(set)
        activeSelectionSet = set
        recentSelectionSets = SelectionSetSettings.recentSets
        let phrase = "Target set: \(set.name)"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func performCull(targets: [URL]? = nil, advance: Bool, resolveAction: ([URL]) -> CullAction) {
        if commands.mode == .compare {
            guard let activeURL = compare.pair?.activeURL else { return }
            let action = resolveAction([activeURL])
            compare.cull(action, advance: advance)
            return
        }
        if commands.mode == .grid {
            let resolvedTargets = targets ?? folder.cullTargets
            let collapsed = folder.collapsedBurstIDs(for: resolvedTargets)
            if !collapsed.isEmpty {
                folder.expandBursts(collapsed)
                let phrase = collapsed.count == 1 ? "Expanded stack" : "Expanded \(collapsed.count) stacks"
                HUD.shared.show(phrase)
                announce(phrase)
                return
            }
            let advanceTarget = SessionCommandRules.cullAdvanceTarget(
                in: .grid,
                autoAdvanceSetting: false,
                isShiftAdvancing: advance,
                targetCount: resolvedTargets.count
            )
            let action = resolveAction(resolvedTargets)
            loupe.cull(action, advance: advanceTarget, folder: folder, targets: resolvedTargets)
            grid.syncAfterDecisionChange()
            return
        }
        let resolvedTargets = targets ?? folder.currentURL.map { [$0] } ?? []
        let advanceTarget = SessionCommandRules.cullAdvanceTarget(
            in: commands.mode,
            autoAdvanceSetting: false,
            isShiftAdvancing: advance,
            targetCount: resolvedTargets.count
        )
        let action = resolveAction(resolvedTargets)
        loupe.cull(action, advance: advanceTarget, folder: folder, targets: targets)
    }

    func toggleSelectionSet(_ set: SelectionSet, targets: [URL]? = nil, advance: Bool = false) {
        performCull(targets: targets, advance: advance) { resolvedTargets in
            folder.selectionSetAction(for: resolvedTargets, target: set)
        }
    }

    func handleModalKey(_ input: KeyInput) -> Bool {
        switch modalOverlay {
        case .none: false
        case .cheatSheet: cheatSheetKey(input)
        case .editorChooser(let index): editorChooserKey(input, currentIndex: index)
        case .selectBy: selectByKey(input)
        case .openChoice(let target, let index): openChoiceKey(input, target: target, currentIndex: index)
        }
    }

    private func cheatSheetKey(_ input: KeyInput) -> Bool {
        let mapped = commands.keymap.command(for: input, mode: commands.mode)
        let window = attachedWindow ?? NSApp.keyWindow
        let isEditingText = (window?.firstResponder as? NSTextView).map { $0.isEditable || $0.isFieldEditor } ?? false
        let action = ModalKeyRules.cheatSheetAction(
            for: input,
            mappedCommand: mapped,
            isSearchEmpty: cheatSearch.isEmpty,
            isEditingText: isEditingText
        )
        switch action {
        case .close:
            closeCheatSheet()
        case .stepSelection(let delta):
            cheatSelectedID = CheatSheet.stepSelection(in: cheatVisibleEntries, from: cheatSelectedID, by: delta)
        case .runSelected:
            if let id = cheatSelectedID { runCheatCommand(id) }
        case .consume, .passThrough:
            break
        }
        return action.consumed
    }

    private func editorChooserKey(_ input: KeyInput, currentIndex: Int) -> Bool {
        let list = store.editors.editors
        let enabledFlags = list.map { store.editors.isInstalled($0) }
        let action = ModalKeyRules.choiceListAction(for: input, currentIndex: currentIndex, enabledFlags: enabledFlags)
        switch action {
        case .close:
            closeEditorChooser()
        case .select(let index):
            modalOverlay = .editorChooser(index: index)
        case .confirm(let index):
            chooseEditor(at: index)
        case .consume, .passThrough:
            break
        }
        return action.consumed
    }

    private func selectByKey(_ input: KeyInput) -> Bool {
        let mapped = commands.keymap.command(for: input, mode: commands.mode)
        let action = ModalKeyRules.selectByAction(for: input, mappedCommand: mapped)
        switch action {
        case .close:
            closeSelectBy()
        case .toggleStars(let count, let comparison):
            let rating: SelectionCriteria.Rating = switch comparison {
            case .exactly: .exactly(count)
            case .atMost: .atMost(count)
            case .atLeast: .atLeast(count)
            }
            updateSelectBy { $0.rating = $0.rating == rating ? nil : rating }
        case .toggleUnrated:
            updateSelectBy { $0.rating = $0.rating == .unrated ? nil : .unrated }
        case .toggleRejected:
            updateSelectBy { $0.rating = $0.rating == .rejected ? nil : .rejected }
        case .toggleLabel(let color):
            let mappedColor: ColorLabel = switch color {
            case .red: .red
            case .yellow: .yellow
            case .green: .green
            case .blue: .blue
            }
            let label = SelectionCriteria.Label.color(mappedColor)
            updateSelectBy { $0.label = $0.label == label ? nil : label }
        case .toggleUnlabeled:
            updateSelectBy { $0.label = $0.label == .unlabeled ? nil : .unlabeled }
        case .consume, .passThrough:
            break
        }
        return action.consumed
    }

    private func openChoiceKey(_ input: KeyInput, target: OpenTarget, currentIndex: Int) -> Bool {
        let choices = FolderOpenChoice.allCases
        let enabledFlags = choices.map { $0.isEnabled(for: target, currentFolders: folder.folders) }
        let action = ModalKeyRules.choiceListAction(for: input, currentIndex: currentIndex, enabledFlags: enabledFlags)
        switch action {
        case .close:
            closeOpenChoice()
        case .select(let index):
            modalOverlay = .openChoice(target: target, selectedIndex: index)
        case .confirm(let index):
            if choices.indices.contains(index) {
                performOpenChoice(choices[index], target: target)
            }
        case .consume, .passThrough:
            break
        }
        return action.consumed
    }

    // MARK: editors, export, transfer

    func chooseEditor(at index: Int) {
        guard let editor = FileHandoffActions.installedEditor(at: index, in: store.editors) else { return }
        closeEditorChooser()
        edit(in: editor)
    }

    func edit(in editor: ExternalEditor) {
        FileHandoffActions.openInEditor(
            fileActionTargets,
            editor: editor,
            editors: store.editors,
            flushSidecars: { folder.flushSidecarWrites() },
            announce: { [weak self] message in self?.announce(message) }
        )
    }

    func exportPhotos() {
        let sources = MediaActionPolicy.exportablePhotoURLs(from: fileActionTargets, in: folder.photos)
        guard !sources.isEmpty, !extract.isRunning else { return }
        let wanted = Set(sources)
        let sidecars = Dictionary(folder.photos.compactMap { p in wanted.contains(p.url) ? p.sidecar.file.map { (p.url, $0) } : nil },
                                  uniquingKeysWith: { first, _ in first })
        guard let selection = FileHandoffActions.runExportPanel(
            sources: sources,
            sessionFolders: folder.folders,
            sidecars: sidecars
        ) else { return }
        let noun = selection.format.noun(plural: sources.count != 1)
        announce(sources.count == 1 ? "Exporting 1 \(noun)" : "Exporting \(sources.count.formatted()) \(noun)")
        folder.flushSidecarWrites()
        extract.start(sources, into: selection.destination, format: selection.format,
                      exactBytes: ExportSettings.exactBytes(),
                      sizing: selection.sizing, layout: selection.layout, sessionFolders: folder.folders,
                      sidecars: sidecars, removePrivate: selection.removePrivate) { [weak self] summary in
            self?.announce(summary)
        }
    }

    var fileActionScope: FileActionScope {
        switch commands.mode {
        case .grid: .grid
        case .loupe: .loupe(filmStripVisible: filmStripVisible)
        case .compare: .compare(activeURL: compare.pair?.activeURL)
        }
    }

    var fileActionTargets: [URL] {
        folder.fileActionTargets(in: fileActionScope)
    }

    var activeSelectionCount: Int {
        switch commands.mode {
        case .grid: folder.selection.count
        case .loupe: filmStripVisible ? folder.loupeSelection.count : 0
        case .compare: 0
        }
    }

    var canSelectInCurrentMode: Bool {
        SessionCommandRules.canSelect(in: commands.mode, filmStripVisible: filmStripVisible)
    }

    var copyTargetPhotos: [URL] {
        fileActionTargets
    }

    /// Resolves targets for `cull.toggleLightTable`. On collapsed stacks in Grid, only the cover photo is returned.
    var lightTableTargetPhotos: [Photo] {
        switch commands.mode {
        case .grid:
            let projection = folder.gridProjection
            let targetURLs: [URL] = folder.selection.isEmpty
                ? (folder.currentURL.map { [$0] } ?? [])
                : folder.cullTargets
            return projection.coverPhotos(for: targetURLs) { folder.photo(for: $0) }
        case .loupe:
            return fileActionTargets.compactMap { folder.photo(for: $0) }
        case .compare:
            return compare.pair.flatMap { folder.photo(for: $0.activeURL) }.map { [$0] } ?? []
        }
    }

    func copyOriginals() {
        let targets = copyTargetPhotos
        let urls = folder.transferURLs(for: targets)
        FileHandoffActions.copyOriginals(urls: urls, itemCount: targets.count, announce: announce)
    }

    func beginPhotoDrag(targets: [URL], event: NSEvent, in sourceView: NSView) -> Bool {
        guard !targets.isEmpty else { return false }
        let fileURLs = folder.transferURLs(for: targets)
        guard !fileURLs.isEmpty else { return false }
        let byURL = Dictionary(folder.photos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return dragSource.begin(photoTargets: targets, fileURLs: fileURLs, event: event, in: sourceView) { [unowned self] url in
            dragThumbnail(for: url, byURL: byURL)
        }
    }

    private func dragThumbnail(for url: URL, byURL: [URL: Photo]) -> NSImage? {
        guard let photo = byURL[url] else { return NSWorkspace.shared.icon(forFile: url.path) }
        let diskCache = photo.isVideo ? VideoThumbnailLoader.sharedDiskCache : FrameLoader.sharedThumbnails
        let cached: CGImage? =
            grid.cachedThumbnail(for: photo)
            ?? filmStrip.cachedThumbnail(for: photo)
            ?? diskCache.thumbnail(
                path: photo.shownURL.path,
                size: photo.shownFileSize,
                modified: photo.shownModificationDate,
                longEdge: FrameLoader.thumbnailEdge
            ).map { $0.image.upright($0.orientation) ?? $0.image }
        guard let cgImage = cached else { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    func photoContextMenu(clicking url: URL? = nil, inGrid: Bool = false) -> NSMenu? {
        let menuBuilder = contextMenu ?? PhotoContextMenu(model: self)
        contextMenu = menuBuilder
        return menuBuilder.menu(clicking: url, inGrid: inGrid)
    }

    var burstKeepTargets: Set<URL> {
        switch commands.mode {
        case .grid: Set(folder.cullTargets)
        case .loupe: Set(folder.currentURL.map { [$0] } ?? [])
        case .compare: Set(compare.pair.map { [$0.activeURL] } ?? [])
        }
    }

    func deactivateInspector() {
        inspectorFocus.deactivate()
    }

    func inspectorKey(code: UInt16, shift: Bool, option: Bool) -> Bool {
        let rows = currentInspectorRows
        let isCanvasZoomed = commands.mode == .loupe && !loupe.presented.isVideo && loupe.zoomInfo?.level.isFit == false
        let outcome = inspectorFocus.handleKey(
            code: code,
            shift: shift,
            option: option,
            isVisible: inspectorVisible,
            mode: commands.mode,
            isCanvasZoomed: isCanvasZoomed,
            rowIDs: rows.map(\.id)
        )
        switch outcome {
        case .focused(let rowID):
            if let row = rows.first(where: { $0.id == rowID }) {
                announce("\(row.label), \(row.value)")
            }
        case .ignored, .deactivated:
            break
        }
        return outcome.consumed
    }

    private func confirmBulkAction(_ copy: BulkActionConfirmation) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.title
        alert.informativeText = copy.message
        alert.addButton(withTitle: copy.confirmButtonTitle)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func performUndoOrRedo(_ direction: UndoDirection) {
        let decisionVisible = !slideshow.isActive && loupe.showDecision
        switch commands.mode {
        case .compare:
            if direction == .undo {
                compare.undo(decisionVisible: decisionVisible)
            } else {
                compare.redo(decisionVisible: decisionVisible)
            }
        case .loupe:
            if direction == .undo {
                loupe.undo(folder: folder, decisionVisible: decisionVisible)
            } else {
                loupe.redo(folder: folder, decisionVisible: decisionVisible)
            }
        case .grid:
            let previousURL = folder.currentURL
            let result = direction == .undo ? folder.undoRestore() : folder.redoRestore()
            guard let result, let photo = folder.photo(for: result.primaryURL) else { return }
            grid.syncAfterDecisionChange()
            let plan = UndoFeedbackPolicy.plan(
                direction: direction,
                mode: .grid,
                stepName: result.stepName,
                affectedCount: result.count,
                photoChanged: result.primaryURL != previousURL,
                decisionVisible: decisionVisible,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                photoName: photo.name,
                decisionSummary: photo.decision.summary
            )
            if plan.pulseInPlace {
                grid.highlightRestored(urls: result.affectedURLs)
            }
            if let hud = plan.hud {
                HUD.shared.show(hud.phrase, systemImage: hud.systemImage)
            }
            announce(plan.announcement)
        }
    }

    func rejectRestOfBurst(advance: Bool = false) {
        let keepers = burstKeepTargets
        let plan = folder.planRejectRestOfBurst(keeping: keepers)
        if plan.requiresConfirmation {
            guard confirmBulkAction(.rejectRestOfStack(count: plan.rejected.count, keptStarred: plan.keptStarredCount)) else { return }
        }
        let result = folder.rejectRestOfBurst(keeping: keepers)
        let target = SessionCommandRules.cullAdvanceTarget(
            in: commands.mode,
            autoAdvanceSetting: false,
            isShiftAdvancing: advance,
            targetCount: keepers.count
        )
        let advanced: Bool
        switch commands.mode {
        case .compare:
            compare.listChanged()
            advanced = advance ? compare.stepAfterBurst() : false
        case .grid:
            advanced = target == .grid ? folder.moveAfterBurstInGrid() : false
            grid.syncAfterDecisionChange()
        case .loupe:
            let beforeURL = folder.currentURL
            if target == .loupe {
                loupe.navigateAfterBurst(folder: folder)
            }
            advanced = folder.currentURL != beforeURL
        }
        if !result.rejected.isEmpty || !advanced {
            HUD.shared.show(result.summary)
            announce(result.summary)
        }
    }

    func performSimilaritySiblingAction(_ action: SimilarityAction, advance: Bool = false) {
        let keepers = burstKeepTargets
        let plan = folder.planSimilarityAction(action, keeping: keepers)
        if plan.requiresConfirmation {
            guard confirmBulkAction(.similarity(action, count: plan.changes.count, keptStarred: plan.keptStarredCount)) else { return }
        }
        let result = folder.applySimilarityAction(action, keeping: keepers)
        let advanced: Bool
        switch commands.mode {
        case .compare:
            compare.listChanged()
            let beforeURL = compare.pair?.activeURL
            if action == .reject && advance {
                compare.stepBurst(direction: 1)
            }
            advanced = compare.pair?.activeURL != beforeURL
        case .grid:
            advanced = (action == .reject && advance && keepers.count == 1) ? folder.moveSimilarityGroup(direction: 1) : false
            grid.syncAfterDecisionChange()
        case .loupe:
            let beforeURL = folder.currentURL
            if action == .reject && advance {
                loupe.navigateBurst(direction: 1, folder: folder)
            }
            advanced = folder.currentURL != beforeURL
        }
        if !result.changes.isEmpty || !advanced {
            HUD.shared.show(result.summary)
            announce(result.summary)
        }
    }

    func moveToTrashSelectedPhotos() {
        let targets = copyTargetPhotos
        let plan = folder.trashPlan(for: targets)
        guard !plan.isEmpty else { return }

        let action: LivePhotoDeleteAction
        let preference = LivePhotoSettings.deletePreference
        if plan.needsPrompt(preference: preference) {
            guard let chosen = confirmLivePhotoDelete(plan: plan, currentPreference: preference) else { return }
            action = chosen
        } else {
            action = plan.resolvedAction(preference: preference) ?? .both
        }

        let urlsToTrash = plan.urlsToTrash(livePhotoAction: action)
        guard !urlsToTrash.isEmpty else { return }
        let trashSet = Set(urlsToTrash)
        if let shownURL = loupe.shown?.url, trashSet.contains(shownURL) || loupe.shown?.livePhotoVideo.map({ trashSet.contains($0.url) }) == true {
            loupe.livePhoto.cancelPlayback()
            loupe.video.clear()
        }

        var trashedURLs = Set<URL>()
        var firstError: Error?
        for url in urlsToTrash {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                trashedURLs.insert(url)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if !trashedURLs.isEmpty {
            folder.removeTrashedURLs(trashedURLs)
            let itemCount = plan.totalItemCount
            let phrase = itemCount == 1 ? "Moved to Trash" : "Moved \(itemCount.formatted()) items to Trash"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        if let firstError {
            let alert = NSAlert(error: firstError)
            alert.runModal()
        }
    }

    private func confirmLivePhotoDelete(
        plan: LivePhotoTrashPlan,
        currentPreference: LivePhotoDeletePreference
    ) -> LivePhotoDeleteAction? {
        let copy = LivePhotoDeleteDialogCopy(plan: plan)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.messageText
        alert.informativeText = copy.informativeText
        alert.addButton(withTitle: copy.moveBothTitle)
        alert.addButton(withTitle: copy.movePhotoOnlyTitle)
        let cancelButton = alert.addButton(withTitle: copy.cancelTitle)
        cancelButton.keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = copy.dontAskAgainTitle

        let response = alert.runModal()
        let choice: LivePhotoDeleteDialogCopy.Choice = switch response {
        case .alertFirstButtonReturn: .moveBoth
        case .alertSecondButtonReturn: .movePhotoOnly
        default: .cancel
        }
        let dontAskAgain = alert.suppressionButton?.state == .on
        let resolution = LivePhotoDeleteDialogCopy.resolve(
            choice: choice,
            dontAskAgain: dontAskAgain,
            currentPreference: currentPreference
        )
        if resolution.nextPreference != currentPreference {
            LivePhotoSettings.setDeletePreference(resolution.nextPreference)
        }
        return resolution.action
    }

    #if OXYS_DEV_HOOKS
    @ObservationIgnored var onAnnounce: ((String) -> Void)?
    #endif

    func announce(_ phrase: String) {
        #if OXYS_DEV_HOOKS
        onAnnounce?(phrase)
        #endif
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: filter and sort (M-20)

    func setFilterBar(_ on: Bool) { showFilterBar = on }

    func toggleFilterBar() {
        showFilterBar.toggle()
        if !showFilterBar { (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil) }
    }

    func requestFilterFind() {
        showFilterBar = true
        revealInFocus(.filterBar)
        findRequest += 1
    }

    func revealInFocus(_ panel: Panel) {
        guard focus.isOn else { return }
        var next = focus
        next.reveal(panel)
        if next != focus { focus = next }
    }

    func toggleBurstStrip() {
        showBurstStrip.toggle()
        BurstSettings.setShowBurstStrip(showBurstStrip)
        let phrase = showBurstStrip ? "Stack strip on" : "Stack strip off"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    func setFilter(hud: Bool = false, _ change: (inout PhotoFilter) -> Void) {
        folder.updateFilter { change(&$0); $0.isOn = true }
        let willRebuild = similarity.handleFilterChange()
        announceFilter(nil, hud: hud, willRebuildSimilarity: willRebuild)
        releaseKeyboardFromFilterBar()
    }

    func releaseKeyboardFromFilterBar() {
        let window = attachedWindow
        DispatchQueue.main.async {
            guard let window = window ?? NSApp.keyWindow,
                  let editor = window.firstResponder as? NSTextView,
                  editor.isFieldEditor
            else { return }
            window.makeFirstResponder(nil)
        }
    }

    func releaseControlFocus() {
        guard !NSApp.isFullKeyboardAccessEnabled else { return }
        let window = attachedWindow
        DispatchQueue.main.async {
            guard let window = window ?? NSApp.keyWindow,
                  window.firstResponder is NSControl
            else { return }
            window.makeFirstResponder(nil)
        }
    }

    func refreshSimilarPhotos() {
        guard folder.content == .photos else { return }
        if commands.mode == .compare {
            compare.end()
        }
        commands.mode = .grid
        resetModeTransition(to: .grid)
        similarity.start()
    }

    func rebuildSimilarPhotos() {
        guard folder.content == .photos else { return }
        similarity.start()
    }

    func cancelSimilarPhotos() {
        similarity.cancel()
    }

    func announceFilter(_ lead: String?, hud: Bool = false, willRebuildSimilarity: Bool = false) {
        let phrase = FilterAnnouncement.format(
            lead: lead,
            filter: folder.filter,
            shownCount: folder.visible.count,
            totalCount: folder.photos.count,
            similarityState: similarity.state,
            willRebuildSimilarity: willRebuildSimilarity
        )
        announce(phrase)
        if hud { HUD.shared.show(phrase) }
    }

    func announceSelection() {
        guard commands.mode != .grid, !filmStripVisible else { return }
        let count = activeSelectionCount
        announce(count == 0 ? "Selection cleared" : count == 1 ? "1 photo selected" : "\(count.formatted()) photos selected")
    }

    func setInspector(_ on: Bool) {
        showInspector = on
        UserDefaults.standard.set(on, forKey: "showInspector")
        if !on { deactivateInspector() }
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var activeZoomInfo: ZoomInfo? {
        guard commands.mode == .compare else { return loupe.zoomInfo }
        return compare.pair.flatMap { compare.pane($0.active).zoomInfo }
    }

    func toggleFocus() {
        focus.toggle()
        if focus.isOn, showFilterBar { (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil) }
        if focus.isOn {
            deactivateInspector()
            loupe.clearExifFocus()
        }
    }

    func panelKey(_ panel: Panel, saved: Bool, toggle: () -> Void, turnOn: () -> Void) {
        guard focus.isOn else {
            toggle()
            return
        }
        var next = focus
        let outcome = next.press(panel, saved: saved)
        if next != focus { focus = next }
        switch outcome {
        case .toggle: toggle()
        case .reveal: break
        case .turnOnAndReveal: turnOn()
        }
    }

    func setToolbar(_ on: Bool) {
        showToolbar = on
        UserDefaults.standard.set(on, forKey: "showToolbar")
    }

    func setFilmStrip(_ on: Bool) {
        showFilmStrip = on
        UserDefaults.standard.set(on, forKey: "showFilmStrip")
    }

    func setFolderHeaders(_ on: Bool) {
        showFolderHeaders = on
        UserDefaults.standard.set(on, forKey: "showFolderHeaders")
        grid.showFolderHeaders = on
    }

    // MARK: mode transitions

    private func handleModeChange(from: ViewMode, to: ViewMode) {
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
        if to != .loupe {
            exitSlideshow()
            loupe.clearExifFocus()
        }
        inspectorFocus.handleModeChange(from: from, to: to)
        if from == .grid, to == .loupe, folder.content == .photos, let photo = folder.currentPhoto {
            loupe.seedFromGrid(thumbnail: grid.cachedThumbnail(for: photo), for: photo, in: folder)
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard let generation = modeTransition.switchTo(to, reduceMotion: reduceMotion) else {
            if modeTransition.activeMode != .loupe { loupe.clearCanvasIfInactive() }
            return
        }
        switch to {
        case .loupe:
            modeTransitionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: ModeTransition.dissolveDuration)
                guard !Task.isCancelled else { return }
                self?.completeModeTransition(generation: generation)
            }
        case .grid:
            modeTransitionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: ModeTransition.prepareTimeout)
                guard !Task.isCancelled else { return }
                self?.advanceGridFadeIfPreparing()
            }
        case .compare:
            break
        }
    }

    private func advanceGridFadeIfPreparing() {
        guard let generation = modeTransition.generation, modeTransition.beginFade(generation: generation) else { return }
        modeTransitionTask?.cancel()
        modeTransitionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: ModeTransition.dissolveDuration)
            guard !Task.isCancelled else { return }
            self?.completeModeTransition(generation: generation)
        }
    }

    private func completeModeTransition(generation: UInt64) {
        guard modeTransition.complete(generation: generation) else { return }
        modeTransitionTask = nil
        if modeTransition.activeMode != .loupe { loupe.clearCanvasIfInactive() }
    }

    func cancelModeTransition() {
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
        guard modeTransition.cancel() else { return }
        if modeTransition.activeMode != .loupe { loupe.clearCanvasIfInactive() }
    }

    func resetModeTransition(to mode: ViewMode) {
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
        modeTransition.reset(to: mode)
        if mode != .loupe { loupe.clearCanvasIfInactive() }
    }
}
