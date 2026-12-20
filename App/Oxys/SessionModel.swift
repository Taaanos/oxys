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

    /// Keyboard focus inside the inspector sidebar.
    enum InspectorFocus: Equatable {
        case inactive(lastID: String? = nil)
        case active(rowID: String)

        var lastID: String? {
            switch self {
            case .inactive(let id): id
            case .active(let id): id
            }
        }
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

    /// Focus mode (V-24, `⇥`): hides every panel but the RAW badge and the decision, on top of each panel's saved state.
    private(set) var focus = FocusMode()
    /// The toolbar's own saved state (`⌥⌘T`), remembered across launches.
    private(set) var showToolbar = UserDefaults.standard.object(forKey: "showToolbar") as? Bool ?? true
    var toolbarVisible: Bool { focus.isVisible(.toolbar, saved: showToolbar) }
    var inspectorVisible: Bool { focus.isVisible(.inspector, saved: showInspector) }
    var filterBarVisible: Bool { focus.isVisible(.filterBar, saved: showFilterBar) }
    /// The info strip and, at its deeper levels, the EXIF panel.
    var infoVisible: Bool { focus.isVisible(.info, saved: loupe.showInfoStrip) }
    var exifVisible: Bool { infoVisible && loupe.showExif }
    var histogramVisible: Bool { focus.isVisible(.histogram, saved: loupe.showHistogram) }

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

    private(set) var modalOverlay: ModalOverlay = .none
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
    var filmStripVisible: Bool { focus.isVisible(.filmStrip, saved: showFilmStrip) && commands.mode == .loupe && folder.content == .photos }

    private(set) var inspectorFocus: InspectorFocus = .inactive()
    var inspectorActive: Bool { if case .active = inspectorFocus { true } else { false } }
    var inspectorFocusID: String? { if case .active(let id) = inspectorFocus { id } else { nil } }
    var inspectorRows: [(id: String, label: String, value: String)] = []
    var inspectorValue: String? {
        guard case .active(let id) = inspectorFocus else { return nil }
        return inspectorRows.first { $0.id == id }?.value
    }

    /// Whether Loupe auto-shows the compact stack mini-filmstrip when the full Film Strip is hidden.
    private(set) var showBurstStrip = BurstSettings.showBurstStrip
    /// Live stacking popover (`⌥B`), shared across Grid, Loupe, and Compare.
    var showStackingPopover = false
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
        self.folder = FolderModel(registry: store.folderRegistry)
        self.loupe = LoupeController(cache: store.imageCache)
        let commands = CommandCenter(folder: folder, keymap: store.keymapStore.resolved)
        self.commands = commands
        self.modeTransition = ModeTransition(initial: commands.mode)
        self.grid = GridController(folder: folder, loupe: loupe)
        self.compare = CompareController(folder: folder, loupe: loupe)
        self.filmStrip = FilmStripController(folder: folder)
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
        commands.start(installKeyMonitor: false)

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
        windowObservers.append(
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.store.syncTabBarVisibility()
                    guard !window.isMiniaturized else { return }
                    let visible = window.occlusionState.contains(.visible)
                    self.handleMemoryEvent(visible ? .becameVisible : .becameOccluded)
                }
            }
        )
        windowObservers.append(
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleMemoryEvent(.didMiniaturize)
                }
            }
        )
        windowObservers.append(
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.handleMemoryEvent(.didDeminiaturize(isVisible: window.occlusionState.contains(.visible)))
                }
            }
        )
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            windowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.store.activeSession = self
                        self.store.syncTabBarVisibility()
                        if !window.isMiniaturized,
                           window.tabGroup == nil || window.tabGroup?.selectedWindow === window {
                            self.handleMemoryEvent(.becameVisible)
                        }
                    }
                }
            )
        }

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
        OxysLog.navigation.info("memory lifecycle event=\(String(describing: event), privacy: .public) effect=\(String(describing: effect), privacy: .public)")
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
               folder.folder?.resolvingSymlinksInPath().standardizedFileURL == target.folder.resolvingSymlinksInPath().standardizedFileURL,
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
                urls.contains { url in
                    !FolderTreeScanner.hasDirectPhotos(in: url)
                        && FolderTreeScanner.hasPhotoBearingSubfolder(in: url)
                }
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
                newURLs.contains { url in
                    !FolderTreeScanner.hasDirectPhotos(in: url)
                        && FolderTreeScanner.hasPhotoBearingSubfolder(in: url)
                }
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
        let remembered = inspectorFocus.lastID.flatMap { last in inspectorRows.contains { $0.id == last } ? last : nil }
        guard let target = id ?? remembered ?? inspectorRows.first?.id else {
            inspectorFocus = .inactive(lastID: inspectorFocus.lastID)
            return
        }
        inspectorFocus = .active(rowID: target)
        if id == nil, let row = inspectorRows.first(where: { $0.id == target }) { announce("\(row.label), \(row.value)") }
    }

    var cheatSections: [CheatSection] {
        CheatSheet.sections(
            table: commands.table,
            keymap: commands.keymap,
            mode: commands.mode,
            title: { commands.title(for: $0) },
            isEnabled: { commands.isEnabled($0) },
            isOn: { commands.isOn($0) }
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
        guard let command = commands.table[id], commands.isEnabled(command) else { return }
        closeCheatSheet()
        commands.perform(id, phase: .perform)
    }

    private func cheatSheetKey(_ input: KeyInput) -> Bool {
        if commands.keymap.command(for: input, mode: commands.mode) == "help.cheatsheet" {
            if !input.modifiers.isDisjoint(with: [.command, .control, .option]) || cheatSearch.isEmpty {
                closeCheatSheet()
                return true
            }
            return false
        }
        let code = input.keyCode
        switch code {
        case PhysicalKey.escape.rawValue:
            closeCheatSheet()
            return true
        case PhysicalKey.downArrow.rawValue:
            cheatSelectedID = CheatSheet.stepSelection(in: cheatVisibleEntries, from: cheatSelectedID, by: 1)
            return true
        case PhysicalKey.upArrow.rawValue:
            cheatSelectedID = CheatSheet.stepSelection(in: cheatVisibleEntries, from: cheatSelectedID, by: -1)
            return true
        case PhysicalKey.return.rawValue, 76:
            if let id = cheatSelectedID { runCheatCommand(id) }
            return true
        default:
            if input.modifiers.contains(.command) { return false }
            let window = attachedWindow ?? NSApp.keyWindow
            let isEditing = (window?.firstResponder as? NSTextView).map { $0.isEditable || $0.isFieldEditor } ?? false
            return !isEditing
        }
    }

    private func editorChooserKey(_ input: KeyInput, currentIndex: Int) -> Bool {
        if input.modifiers.contains(.command) { return false }
        let code = input.keyCode
        let list = store.editors.editors
        func move(_ step: Int) {
            guard !list.isEmpty else { return }
            var i = currentIndex
            for _ in list {
                i = (i + step + list.count) % list.count
                if store.editors.isInstalled(list[i]) { modalOverlay = .editorChooser(index: i); return }
            }
        }
        switch code {
        case PhysicalKey.escape.rawValue: closeEditorChooser()
        case PhysicalKey.downArrow.rawValue: move(1)
        case PhysicalKey.upArrow.rawValue: move(-1)
        case PhysicalKey.return.rawValue, 76: chooseEditor(at: currentIndex)
        default:
            let digits: [PhysicalKey] = [.digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9]
            if let n = digits.firstIndex(where: { $0.rawValue == code }) { chooseEditor(at: n) }
        }
        return true
    }

    private func selectByKey(_ input: KeyInput, criteria: SelectionCriteria) -> Bool {
        if commands.keymap.command(for: input, mode: commands.mode) == "select.by" {
            closeSelectBy()
            return true
        }
        let code = input.keyCode
        if code == PhysicalKey.escape.rawValue || code == PhysicalKey.return.rawValue || code == 76 {
            closeSelectBy()
            return true
        }
        if input.modifiers.contains(.command) { return false }

        func toggleRating(_ rating: SelectionCriteria.Rating) {
            updateSelectBy { $0.rating = $0.rating == rating ? nil : rating }
        }
        func toggleLabel(_ label: SelectionCriteria.Label) {
            updateSelectBy { $0.label = $0.label == label ? nil : label }
        }
        func chooseStars(_ n: Int) {
            let rating: SelectionCriteria.Rating = input.modifiers.contains(.shift) ? .atMost(n)
                : input.modifiers.contains(.option) ? .atLeast(n) : .exactly(n)
            toggleRating(rating)
        }

        switch PhysicalKey(rawValue: code) {
        case .digit1, .keypad1: chooseStars(1)
        case .digit2, .keypad2: chooseStars(2)
        case .digit3, .keypad3: chooseStars(3)
        case .digit4, .keypad4: chooseStars(4)
        case .digit5, .keypad5: chooseStars(5)
        case .digit0, .keypad0: toggleRating(.unrated)
        case .x: toggleRating(.rejected)
        case .digit6, .keypad6: toggleLabel(.color(.red))
        case .digit7, .keypad7: toggleLabel(.color(.yellow))
        case .digit8, .keypad8: toggleLabel(.color(.green))
        case .digit9, .keypad9: toggleLabel(.color(.blue))
        case .minus: toggleLabel(.unlabeled)
        default:
            if code == 78 { toggleLabel(.unlabeled) }
        }
        return true
    }

    private func openChoiceKey(_ input: KeyInput, target: OpenTarget, currentIndex: Int) -> Bool {
        if input.modifiers.contains(.command) { return false }
        let choices = FolderOpenChoice.allCases
        func move(_ step: Int) {
            guard !choices.isEmpty else { return }
            var i = currentIndex
            for _ in choices {
                i = (i + step + choices.count) % choices.count
                if choices[i].isEnabled(for: target, currentFolders: folder.folders) {
                    modalOverlay = .openChoice(target: target, selectedIndex: i)
                    return
                }
            }
        }
        switch input.keyCode {
        case PhysicalKey.escape.rawValue:
            closeOpenChoice()
        case PhysicalKey.downArrow.rawValue:
            move(1)
        case PhysicalKey.upArrow.rawValue:
            move(-1)
        case PhysicalKey.return.rawValue, 76:
            if choices.indices.contains(currentIndex) {
                performOpenChoice(choices[currentIndex], target: target)
            }
        default:
            let digits: [PhysicalKey] = [.digit1, .digit2, .digit3, .digit4]
            if let idx = digits.firstIndex(where: { $0.rawValue == input.keyCode }) {
                performOpenChoice(choices[idx], target: target)
            }
        }
        return true
    }

    // MARK: editors, export, transfer

    func chooseEditor(at index: Int) {
        let list = store.editors.editors
        guard list.indices.contains(index), store.editors.isInstalled(list[index]) else { return }
        closeEditorChooser()
        edit(in: list[index])
    }

    func edit(in editor: ExternalEditor) {
        let urls = fileActionTargets
        guard !urls.isEmpty else { return }
        folder.flushSidecarWrites()
        let count = urls.count
        store.editors.open(urls, in: editor) { [weak self] error in
            self?.announce(error ?? (count == 1 ? "Opened 1 file in \(editor.name)" : "Opened \(count.formatted()) files in \(editor.name)"))
        }
    }

    func exportPhotos() {
        let sources = MediaActionPolicy.exportablePhotoURLs(from: fileActionTargets, in: folder.photos)
        guard !sources.isEmpty, !extract.isRunning else { return }
        let defaults = UserDefaults.standard
        let wanted = Set(sources)
        let sidecars = Dictionary(folder.photos.compactMap { p in wanted.contains(p.url) ? p.sidecar.file.map { (p.url, $0) } : nil },
                                  uniquingKeysWith: { first, _ in first })
        let picker = ExportPanel(sources: sources, sessionFolders: folder.folders, sidecars: sidecars,
                                 remembered: defaults.string(forKey: "exportFormat"),
                                 rememberedRemovePrivate: defaults.bool(forKey: "exportRemovePrivate"),
                                 rememberedLayout: defaults.string(forKey: "exportLayout"))
        guard let selection = picker.run(lastFolder: defaults.string(forKey: "extractFolder")) else { return }
        defaults.set(selection.destination.path, forKey: "extractFolder")
        defaults.set(selection.format.rawValue, forKey: "exportFormat")
        defaults.set(selection.removePrivate, forKey: "exportRemovePrivate")
        if folder.folders.count >= 2 {
            defaults.set(selection.layout.rawValue, forKey: "exportLayout")
        }
        let noun = ExtractJob.noun(selection.format, plural: sources.count != 1)
        announce(sources.count == 1 ? "Exporting 1 \(noun)" : "Exporting \(sources.count.formatted()) \(noun)")
        folder.flushSidecarWrites()
        extract.start(sources, into: selection.destination, format: selection.format, exactBytes: defaults.bool(forKey: "extractExactBytes"),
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

    private var canSelectInCurrentMode: Bool {
        commands.mode == .grid || filmStripVisible
    }

    var copyTargetPhotos: [URL] {
        fileActionTargets
    }

    func copyOriginals() {
        let targets = copyTargetPhotos
        let urls = folder.transferURLs(for: targets)
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
        let phrase = targets.count == 1 ? "Copied original" : "Copied \(targets.count.formatted()) originals"
        HUD.shared.show(phrase)
        announce(phrase)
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

    private var burstKeepTargets: Set<URL> {
        switch commands.mode {
        case .grid: Set(folder.cullTargets)
        case .loupe: Set(folder.currentURL.map { [$0] } ?? [])
        case .compare: Set(compare.pair.map { [$0.activeURL] } ?? [])
        }
    }

    func deactivateInspector() {
        if case .active(let id) = inspectorFocus { inspectorFocus = .inactive(lastID: id) }
    }

    func inspectorKey(code: UInt16, shift: Bool, option: Bool) -> Bool {
        if option, !shift, inspectorVisible, commands.mode != .compare,
           code == PhysicalKey.upArrow.rawValue || code == PhysicalKey.downArrow.rawValue {
            let step = code == PhysicalKey.downArrow.rawValue ? 1 : -1
            moveInspectorFocus(step, wraps: false, startingFresh: !inspectorActive)
            return true
        }
        guard inspectorActive, !option else { return false }
        switch code {
        case PhysicalKey.escape.rawValue: deactivateInspector()
        case PhysicalKey.downArrow.rawValue: moveInspectorFocus(1, wraps: false)
        case PhysicalKey.upArrow.rawValue: moveInspectorFocus(-1, wraps: false)
        default: return false
        }
        return true
    }

    private func moveInspectorFocus(_ step: Int, wraps: Bool, startingFresh: Bool = false) {
        let rows = inspectorRows
        guard !rows.isEmpty else { return }
        let current = startingFresh ? nil : inspectorFocusID.flatMap { id in rows.firstIndex { $0.id == id } }
        var next = current.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
        next = wraps ? (next + rows.count) % rows.count : min(max(next, 0), rows.count - 1)
        inspectorFocus = .active(rowID: rows[next].id)
        announce("\(rows[next].label), \(rows[next].value)")
    }

    private func confirmRejectRestOfStack(count: Int, keptStarred: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reject \(count.formatted()) unstarred frames in this stack?"
        if keptStarred > 0 {
            let keptLabel = keptStarred == 1 ? "1 starred frame" : "\(keptStarred.formatted()) starred frames"
            alert.informativeText = "\(keptLabel) will be kept. You can undo this with ⌘Z."
        } else {
            alert.informativeText = "You can undo this with ⌘Z."
        }
        alert.addButton(withTitle: "Reject \(count.formatted()) Frames")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmSimilarityAction(_ action: SimilarityAction, count: Int, keptStarred: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch action {
        case .reject:
            alert.messageText = "Reject \(count.formatted()) unstarred frames in this group?"
            if keptStarred > 0 {
                let keptLabel = keptStarred == 1 ? "1 starred frame" : "\(keptStarred.formatted()) starred frames"
                alert.informativeText = "\(keptLabel) will be kept. You can undo this with ⌘Z."
            } else {
                alert.informativeText = "You can undo this with ⌘Z."
            }
            alert.addButton(withTitle: "Reject \(count.formatted()) Frames")
        case .clearStars:
            alert.messageText = "Clear stars on \(count.formatted()) frames in this group?"
            alert.informativeText = "You can undo this with ⌘Z."
            alert.addButton(withTitle: "Clear Stars on \(count.formatted()) Frames")
        case .demoteOneStar:
            alert.messageText = "Demote \(count.formatted()) frames in this group by 1 star?"
            alert.informativeText = "You can undo this with ⌘Z."
            alert.addButton(withTitle: "Demote \(count.formatted()) Frames")
        }
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func performSimilaritySiblingAction(_ action: SimilarityAction) {
        let keepers = burstKeepTargets
        let plan = folder.planSimilarityAction(action, keeping: keepers)
        if plan.requiresConfirmation {
            guard confirmSimilarityAction(action, count: plan.changes.count, keptStarred: plan.keptStarredCount) else { return }
        }
        let result = folder.applySimilarityAction(action, keeping: keepers)
        if commands.mode == .compare {
            compare.listChanged()
        } else if commands.mode == .grid {
            grid.syncAfterDecisionChange()
        }
        HUD.shared.show(result.summary)
        announce(result.summary)
    }

    private func moveToTrashSelectedPhotos() {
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

    private func announce(_ phrase: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: filter and sort (M-20)

    func setFilterBar(_ on: Bool) { showFilterBar = on }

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

    private func announceFilter(_ lead: String?, hud: Bool = false, willRebuildSimilarity: Bool = false) {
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

    private func announceSelection() {
        guard commands.mode != .grid, !filmStripVisible else { return }
        let count = activeSelectionCount
        announce(count == 0 ? "Selection cleared" : count == 1 ? "1 photo selected" : "\(count.formatted()) photos selected")
    }

    func setInspector(_ on: Bool) {
        showInspector = on
        UserDefaults.standard.set(on, forKey: "showInspector")
        if !on { deactivateInspector() }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var activeZoomInfo: ZoomInfo? {
        guard commands.mode == .compare else { return loupe.zoomInfo }
        return compare.pair.flatMap { compare.pane($0.active).zoomInfo }
    }

    func toggleFocus() {
        focus.toggle()
        if focus.isOn, showFilterBar { (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil) }
        if focus.isOn { deactivateInspector() }
    }

    private func panelKey(_ panel: Panel, saved: Bool, toggle: () -> Void, turnOn: () -> Void) {
        switch focus.press(panel, saved: saved) {
        case .toggle: toggle()
        case .reveal: break
        case .turnOnAndReveal: turnOn()
        }
    }

    private func setToolbar(_ on: Bool) {
        showToolbar = on
        UserDefaults.standard.set(on, forKey: "showToolbar")
    }

    private func setFilmStrip(_ on: Bool) {
        showFilmStrip = on
        UserDefaults.standard.set(on, forKey: "showFilmStrip")
    }

    private func setFolderHeaders(_ on: Bool) {
        showFolderHeaders = on
        UserDefaults.standard.set(on, forKey: "showFolderHeaders")
        grid.showFolderHeaders = on
    }

    // MARK: command registration

    private func registerCommands() {
        commands.register("file.open") { [unowned self] _ in chooseFolder() }
        commands.register("file.openInNewTab") { [unowned self] _ in
            guard let url = store.chooseFolderURL(prompt: "Open in New Tab") else { return }
            store.openInNewTab(OpenTarget(folder: url), relativeTo: attachedWindow)
        }
        commands.register("file.openInNewWindow") { [unowned self] _ in
            guard let url = store.chooseFolderURL(prompt: "Open in New Window") else { return }
            store.openInNewWindow(OpenTarget(folder: url))
        }
        commands.register("file.addFolder", isAvailable: { [unowned self] in folder.content == .photos }) { [unowned self] _ in
            guard let url = store.chooseFolderURL(prompt: "Add Folder", message: "Choose a folder to add to this view") else { return }
            addFolder(url)
        }
        commands.register("file.reload") { [unowned self] _ in
            similarity.exit()
            folder.reload()
        }
        commands.register("file.saveDecisions", isAvailable: { [unowned self] in folder.unsavedCount > 0 }) { [unowned self] _ in
            Task { _ = await saveDecisionsElsewhere() }
        }

        for (id, step) in [("nav.next", FolderModel.Step.next), ("nav.previous", .previous),
                           ("nav.first", .first), ("nav.last", .last)] {
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in
                switch commands.mode {
                case .grid: grid.step(step)
                case .loupe: loupe.navigate(step, folder: folder)
                case .compare: compare.step(step)
                }
            }
        }
        commands.register("nav.up") { [unowned self] _ in grid.move(.up) }
        commands.register("nav.down") { [unowned self] _ in grid.move(.down) }
        for (id, direction) in [("nav.burstNext", 1), ("nav.burstPrevious", -1)] {
            commands.register(
                CommandID(rawValue: id),
                isAvailable: { [unowned self] in
                    if folder.isSimilarityActive {
                        return !(folder.activeSimilarityGroups ?? []).isEmpty
                    }
                    return folder.isBurstGroupingEnabled && folder.filter.sortKey == .captureTime
                },
                title: { [unowned self] in
                    if direction > 0 {
                        return folder.isSimilarityActive ? "Next Group" : "Next Stack"
                    }
                    return folder.isSimilarityActive ? "Previous Group" : "Previous Stack"
                }
            ) { [unowned self] _ in
                switch commands.mode {
                case .grid:
                    if folder.isSimilarityActive {
                        folder.moveSimilarityGroup(direction: direction)
                    } else {
                        folder.moveBurstInGrid(direction: direction)
                    }
                case .loupe: loupe.navigateBurst(direction: direction, folder: folder)
                case .compare: compare.stepBurst(direction: direction)
                }
            }
        }
        commands.register("view.burstGrouping", isOn: { [unowned self] in folder.isBurstGroupingEnabled }) { [unowned self] _ in
            let next = BurstSettings.toggle()
            folder.stackRule = next
            if commands.mode == .grid { folder.normalizeForGridEntry() }
            let phrase = next.isEnabled ? "Stacking on (\(next.title))" : "Stacking off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("view.stackingOptions") { [unowned self] _ in
            showStackingPopover.toggle()
        }
        commands.register("view.burstCollapseAll",
                          isAvailable: { [unowned self] in folder.canCollapseBursts && !folder.visibleBurstIDs.isEmpty },
                          title: { [unowned self] in folder.areAllBurstsCollapsed ? "Expand All Stacks" : "Collapse All Stacks" }) { [unowned self] _ in
            let next = folder.toggleAllBursts()
            BurstSettings.setDefaultExpansionMode(next)
            let phrase = next == .collapsed ? "Collapsed all stacks" : "Expanded all stacks"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register(
            "cull.rejectBurstRest",
            isAvailable: { [unowned self] in
                if folder.isSimilarityActive {
                    return folder.hasActiveSimilarityGroup(for: burstKeepTargets)
                }
                return burstKeepTargets.contains { folder.burstMember(for: $0) != nil }
            },
            title: { [unowned self] in
                folder.isSimilarityActive ? "Reject Rest of Group" : "Reject Rest of Stack"
            }
        ) { [unowned self] _ in
            if folder.isSimilarityActive {
                performSimilaritySiblingAction(.reject)
                return
            }
            let keepers = burstKeepTargets
            let plan = folder.planRejectRestOfBurst(keeping: keepers)
            if plan.requiresConfirmation {
                guard confirmRejectRestOfStack(count: plan.rejected.count, keptStarred: plan.keptStarredCount) else { return }
            }
            let result = folder.rejectRestOfBurst(keeping: keepers)
            if commands.mode == .compare { compare.listChanged() }
            HUD.shared.show(result.summary)
            announce(result.summary)
        }
        commands.register("cull.clearGroupStars", isAvailable: { [unowned self] in
            folder.isSimilarityActive && folder.hasActiveSimilarityGroup(for: burstKeepTargets)
        }) { [unowned self] _ in
            performSimilaritySiblingAction(.clearStars)
        }
        commands.register("cull.demoteGroupStars", isAvailable: { [unowned self] in
            folder.isSimilarityActive && folder.hasActiveSimilarityGroup(for: burstKeepTargets)
        }) { [unowned self] _ in
            performSimilaritySiblingAction(.demoteOneStar)
        }
        registerSelection()
        commands.register("file.reveal", isAvailable: { [unowned self] in !fileActionTargets.isEmpty }) { [unowned self] _ in
            let urls = folder.revealURLs(for: fileActionTargets)
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            announce(urls.count == 1 ? "Revealed 1 file in Finder" : "Revealed \(urls.count.formatted()) files in Finder")
        }
        commands.register("file.copyOriginals", isAvailable: { [unowned self] in !copyTargetPhotos.isEmpty }) { [unowned self] _ in
            copyOriginals()
        }
        commands.register("file.copyPath", isAvailable: { [unowned self] in !fileActionTargets.isEmpty }) { [unowned self] _ in
            let paths = fileActionTargets.map(\.path)
            guard !paths.isEmpty else { return }
            copyToPasteboard(paths.joined(separator: "\n"))
            let phrase = paths.count == 1 ? "Copied path" : "Copied \(paths.count.formatted()) paths"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        registerFilter()
        commands.modalActive = { [unowned self] in modalOverlay != .none }
        commands.modalKey = { [unowned self] input in
            switch modalOverlay {
            case .none: false
            case .cheatSheet: cheatSheetKey(input)
            case .editorChooser(let index): editorChooserKey(input, currentIndex: index)
            case .selectBy(let criteria): selectByKey(input, criteria: criteria)
            case .openChoice(let target, let index): openChoiceKey(input, target: target, currentIndex: index)
            }
        }
        commands.register("file.edit", isAvailable: { [unowned self] in !fileActionTargets.isEmpty && store.editors.defaultEditor != nil },
                          title: { [unowned self] in store.editors.defaultEditor.map { "Edit in \($0.name)" } ?? "Edit in External Editor" }) { [unowned self] _ in
            if let editor = store.editors.defaultEditor { edit(in: editor) }
        }
        commands.register("file.editIn", isAvailable: { [unowned self] in !fileActionTargets.isEmpty && store.editors.defaultEditor != nil }) { [unowned self] _ in
            let list = store.editors.editors
            let index = store.editors.defaultEditor.flatMap { d in list.firstIndex { $0.id == d.id } } ?? 0
            modalOverlay = .editorChooser(index: index)
        }
        commands.register("file.extract", isAvailable: { [unowned self] in
            !extract.isRunning && MediaActionPolicy.allowsExport(targets: fileActionTargets) { folder.photo(for: $0) }
        }) { [unowned self] _ in
            exportPhotos()
        }
        commands.register("file.moveToTrash", isAvailable: { [unowned self] in !copyTargetPhotos.isEmpty }) { [unowned self] _ in
            moveToTrashSelectedPhotos()
        }
        commands.register("file.extractCancel", isAvailable: { [unowned self] in extract.isShowing },
                          title: { [unowned self] in extract.isRunning ? "Cancel Export" : "Close Export Summary" }) { [unowned self] _ in
            if extract.isRunning { extract.cancel() } else { extract.dismiss() }
        }
        commands.register("help.cheatsheet") { [unowned self] _ in toggleCheatSheet() }
        commands.register("view.filmstrip",
                          title: { [unowned self] in (commands.mode == .loupe ? filmStripVisible : showFilmStrip) ? "Hide Film Strip" : "Show Film Strip" }) { [unowned self] _ in
            panelKey(.filmStrip, saved: showFilmStrip, toggle: { setFilmStrip(!showFilmStrip) }, turnOn: { setFilmStrip(true) })
        }
        commands.register("view.burstStrip", isOn: { [unowned self] in showBurstStrip }) { [unowned self] _ in
            showBurstStrip.toggle()
            BurstSettings.setShowBurstStrip(showBurstStrip)
            let phrase = showBurstStrip ? "Stack strip on" : "Stack strip off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.keyActivity = { [unowned self] in
            cancelModeTransition()
            if filmStripVisible { filmStrip.keyPressed() }
        }
        commands.register("view.loupe") { [unowned self] _ in commands.mode = .loupe }
        commands.register("view.grid") { [unowned self] _ in
            folder.normalizeForGridEntry()
            commands.mode = .grid
        resetModeTransition(to: .grid)
        }
        commands.register("view.chrome", title: { [unowned self] in toolbarVisible ? "Hide Toolbar" : "Show Toolbar" }) { [unowned self] _ in
            panelKey(.toolbar, saved: showToolbar, toggle: { setToolbar(!showToolbar) }, turnOn: { setToolbar(true) })
        }
        commands.register("view.tabBar", title: { [unowned self] in isTabBarVisible ? "Hide Tab Bar" : "Show Tab Bar" }) { [unowned self] _ in
            guard let window = attachedWindow ?? NSApp.keyWindow else { return }
            window.toggleTabBar(nil)
            store.syncTabBarVisibility()
        }
        commands.register("view.focus", title: { [unowned self] in focus.isOn ? "Exit Focus Mode" : "Enter Focus Mode" }) { [unowned self] _ in
            toggleFocus()
        }
        commands.register("view.fullscreen", title: { [unowned self] in
            (attachedWindow ?? NSApp.keyWindow)?.styleMask.contains(.fullScreen) == true ? "Exit Full Screen" : "Enter Full Screen"
        }) { [unowned self] _ in (attachedWindow ?? NSApp.keyWindow)?.toggleFullScreen(nil) }
        commands.register("view.folderHeaders", isOn: { [unowned self] in showFolderHeaders }) { [unowned self] _ in
            setFolderHeaders(!showFolderHeaders)
        }
        commands.register("view.findSimilar", isAvailable: { [unowned self] in folder.content == .photos }) { [unowned self] _ in
            refreshSimilarPhotos()
        }
        commands.register("view.exitSimilar", isAvailable: { [unowned self] in similarity.isActive }) { [unowned self] _ in
            similarity.exit()
            if commands.mode == .compare { compare.listChanged() }
        }
        commands.register("window.mergeTabs", isAvailable: { [unowned self] in store.canMergeTabs(for: self) }) { [unowned self] _ in
            store.mergeTabs(into: self)
        }
        commands.register("window.openMergedView", isAvailable: { [unowned self] in store.canMergeTabs(for: self) }) { [unowned self] _ in
            store.openMergedView(from: self)
        }
        commands.register("window.separateTabs", isAvailable: { [unowned self] in folder.folders.count >= 2 }) { [unowned self] _ in
            store.separateTabs(from: self)
        }
        commands.register("compare.enter", isAvailable: { [unowned self] in
            MediaActionPolicy.canEnterCompare(
                inGrid: commands.mode == .grid,
                current: folder.currentPhoto,
                selection: folder.selection.urls,
                visible: folder.visible,
                hasAtLeastTwoPhotos: (!folder.filter.isNarrowing && !folder.isSimilarityActive) ? (folder.photos.count - folder.videoCount >= 2) : nil
            )
        }) { [unowned self] _ in
            if compare.begin(from: commands.mode) { commands.mode = .compare }
        }
        commands.register("compare.switchSide") { [unowned self] _ in compare.switchSide() }
        commands.register("compare.swap") { [unowned self] _ in compare.swap() }
        commands.register("compare.advance") { [unowned self] _ in compare.advance() }
        commands.register("compare.exit") { [unowned self] _ in
            switch compare.origin ?? .grid {
            case .grid:
                folder.normalizeForGridEntry()
                commands.mode = .grid
        resetModeTransition(to: .grid)
            case .loupe:
                commands.mode = .loupe
            }
        }
        commands.register("grid.smaller") { [unowned self] _ in grid.resize(by: -1) }
        commands.register("grid.larger") { [unowned self] _ in grid.resize(by: 1) }
        let allowsLoupeInspection: @MainActor () -> Bool = { [unowned self] in
            commands.mode == .compare || MediaActionPolicy.allowsPhotoInspection(for: folder.currentPhoto)
        }
        commands.register("zoom.toggle", isOn: { [unowned self] in activeZoomInfo?.isActualSize == true },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.toggleZoom() } else { loupe.toggleZoom() }
        }
        commands.register("zoom.actual", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.setZoom(.actual) } else { loupe.setZoom(.actual) }
        }
        commands.register("zoom.fit", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.setZoom(.fit) } else { loupe.setZoom(.fit) }
        }
        commands.register("zoom.in", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.stepZoom(.in) } else { loupe.stepZoom(.in) }
        }
        commands.register("zoom.out", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            if commands.mode == .compare { compare.stepZoom(.out) } else { loupe.stepZoom(.out) }
        }
        commands.register("zoom.link", isOn: { [unowned self] in compare.linked }) { [unowned self] _ in compare.toggleLink() }
        commands.register("zoom.raw", isOn: { [unowned self] in commands.mode == .compare ? compare.anyDeveloped : loupe.developState != .preview },
                          isAvailable: { [unowned self] in loupe.canDevelop && allowsLoupeInspection() }) { [unowned self] _ in
            if commands.mode == .compare { compare.toggleRaw() } else { loupe.toggleRaw() }
        }
        commands.register("zoom.rawAlways", isOn: { [unowned self] in loupe.rawMode == .always },
                          isAvailable: { [unowned self] in loupe.canDevelop && allowsLoupeInspection() }) { [unowned self] _ in
            loupe.toggleAlwaysRaw()
        }
        commands.register("zoom.lensCorrection", isOn: { LoupeController.lensCorrection },
                          isAvailable: { [unowned self] in loupe.canDevelop && allowsLoupeInspection() }) { [unowned self] _ in
            guard loupe.canDevelop, allowsLoupeInspection() else { return }
            let next = !LoupeController.lensCorrection
            UserDefaults.standard.set(next, forKey: "rawLensCorrection")
            let phrase = next ? "Lens correction on" : "Lens correction off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("cull.autoAdvance", isOn: { [unowned self] in autoAdvance }) { [unowned self] _ in
            autoAdvance.toggle()
            announce(autoAdvance ? "Auto-advance on" : "Auto-advance off")
        }
        commands.register("zoom.sticky", isOn: { [unowned self] in loupe.stickyZoom }) { [unowned self] _ in
            loupe.stickyZoom.toggle()
        }
        commands.register("overlay.peaking", isOn: { [unowned self] in loupe.peakingOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.togglePeaking()
        }
        commands.register("overlay.peakingEdges", isOn: { [unowned self] in loupe.peakingOn && loupe.peakingMode == .edges },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.setPeakingMode(.edges)
        }
        commands.register("overlay.peakingDetail", isOn: { [unowned self] in loupe.peakingOn && loupe.peakingMode == .fineDetail },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.setPeakingMode(.fineDetail)
        }
        commands.register("overlay.peakingMode", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.switchPeakingMode()
        }
        commands.register("overlay.highlights", isOn: { [unowned self] in loupe.highlightsOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.toggleHighlights()
        }
        commands.register("overlay.shadows", isOn: { [unowned self] in loupe.shadowsOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.toggleShadows()
        }
        commands.register("overlay.clippingThresholds", isAvailable: allowsLoupeInspection) { [unowned self] _ in
            loupe.toggleClippingPopover()
        }
        commands.register("overlay.focusPoints", isOn: { [unowned self] in loupe.focusPointsOn },
                          isAvailable: allowsLoupeInspection) { [unowned self] phase in
            loupe.toggleFocusPoints(isReleaseHold: phase == .releaseHold)
        }
        commands.register("info.level.off", isOn: { [unowned self] in !infoVisible }) { [unowned self] _ in
            loupe.setInfoLevel(.off)
        }
        commands.register("info.level.name", isOn: { [unowned self] in infoVisible && loupe.infoLevel == .name }) { [unowned self] _ in
            loupe.setInfoLevel(.name)
            focus.reveal(.info)
        }
        commands.register("info.level.exif", isOn: { [unowned self] in infoVisible && loupe.infoLevel == .exif }) { [unowned self] _ in
            loupe.setInfoLevel(.exif)
            focus.reveal(.info)
        }
        commands.register("info.cycle") { [unowned self] _ in
            panelKey(.info, saved: loupe.showInfoStrip, toggle: { loupe.cycleInfo() }, turnOn: { loupe.cycleInfo() })
        }
        commands.register("info.decision", title: { [unowned self] in loupe.showDecision ? "Hide Decision" : "Show Decision" }) { [unowned self] _ in
            loupe.toggleDecision()
        }
        commands.register("info.truthBadge", title: { [unowned self] in loupe.showTruthBadge ? "Hide RAW Badge" : "Show RAW Badge" }) { [unowned self] _ in
            loupe.toggleTruthBadge()
        }
        commands.register("info.histogram", title: { [unowned self] in histogramVisible ? "Hide Histogram" : "Show Histogram" }) { [unowned self] _ in
            panelKey(.histogram, saved: loupe.showHistogram, toggle: { loupe.toggleHistogram() },
                     turnOn: { if !loupe.showHistogram { loupe.toggleHistogram() } })
        }
        commands.register("info.inspector", title: { [unowned self] in inspectorVisible ? "Hide Inspector" : "Show Inspector" }) { [unowned self] _ in
            panelKey(.inspector, saved: showInspector, toggle: { setInspector(!showInspector) }, turnOn: { setInspector(true) })
        }
        commands.register("info.fieldNext", isAvailable: { [unowned self] in exifVisible && !inspectorActive }) { [unowned self] _ in
            loupe.moveExifFocus(1)
        }
        commands.register("info.fieldPrevious", isAvailable: { [unowned self] in exifVisible && !inspectorActive }) { [unowned self] _ in
            loupe.moveExifFocus(-1)
        }
        commands.register("info.copy", isAvailable: { [unowned self] in inspectorValue != nil || (exifVisible && loupe.exif != nil) }) { [unowned self] _ in
            if let inspectorValue { copyToPasteboard(inspectorValue); HUD.shared.show("Copied") } else { loupe.copyExif() }
        }
        commands.register("info.maps", isAvailable: { [unowned self] in loupe.exif?.gps != nil }) { [unowned self] _ in
            loupe.showInMaps()
        }
        let pans: [(String, PanDirection, Bool)] = [
            ("pan.left", .left, false), ("pan.right", .right, false), ("pan.up", .up, false), ("pan.down", .down, false),
            ("pan.pageLeft", .left, true), ("pan.pageRight", .right, true), ("pan.pageUp", .up, true), ("pan.pageDown", .down, true),
        ]
        for (id, direction, page) in pans {
            commands.register(CommandID(rawValue: id), isAvailable: allowsLoupeInspection) { [unowned self] _ in
                if commands.mode == .compare { compare.pan(direction, page: page) } else { loupe.pan(direction, page: page) }
            }
        }
        let allowsVideoPlayback: @MainActor () -> Bool = { [unowned self] in
            commands.mode == .loupe && folder.currentPhoto?.isVideo == true && !loupe.video.state.isUnsupported
        }
        commands.register("video.playPause",
                          isAvailable: allowsVideoPlayback,
                          title: { [unowned self] in loupe.video.state.isPlaying ? "Pause" : "Play" }) { [unowned self] _ in
            loupe.video.togglePlayPause()
        }
        commands.register("video.seekBackward", isAvailable: allowsVideoPlayback) { [unowned self] _ in
            loupe.video.seek(by: -VideoPlaybackState.seekStepSeconds)
        }
        commands.register("video.seekForward", isAvailable: allowsVideoPlayback) { [unowned self] _ in
            loupe.video.seek(by: VideoPlaybackState.seekStepSeconds)
        }
        commands.register("video.livePhotoAutoplay", isOn: { LivePhotoSettings.autoplayInLoupe }) { [unowned self] _ in
            let next = !LivePhotoSettings.autoplayInLoupe
            LivePhotoSettings.setAutoplayInLoupe(next)
            let phrase = next ? "Live Photo autoplay on" : "Live Photo autoplay off"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("video.livePhotoReplay", isAvailable: { [unowned self] in
            commands.mode == .loupe && folder.currentPhoto?.isLivePhoto == true && !loupe.presented.isVideo && loupe.failure == nil
        }) { [unowned self] _ in
            loupe.replayLivePhoto()
        }
        let targetLivePhotoStillURLs: @MainActor () -> Set<URL> = { [unowned self] in
            let visibleExpandable = folder.visibleLivePhotoStillURLs
            return Set(folder.cullTargets.compactMap { url in
                guard let still = folder.livePhotoStillURL(for: url), visibleExpandable.contains(still) else { return nil }
                return still
            })
        }
        commands.register("view.livePhotoToggleExpand",
                          isAvailable: { !targetLivePhotoStillURLs().isEmpty },
                          title: { [unowned self] in
                              let targets = targetLivePhotoStillURLs()
                              let allExpanded = !targets.isEmpty && targets.allSatisfy { folder.livePhotoExpansion.isExpanded($0) }
                              if targets.count > 1 {
                                  return allExpanded ? "Collapse Live Photos" : "Expand Live Photos"
                              }
                              return allExpanded ? "Collapse Live Photo" : "Expand Live Photo"
                          }) { [unowned self] _ in
            let targets = targetLivePhotoStillURLs()
            guard !targets.isEmpty else { return }
            let allExpanded = targets.allSatisfy { folder.livePhotoExpansion.isExpanded($0) }
            folder.toggleLivePhotos(targets)
            let phrase = allExpanded
                ? (targets.count == 1 ? "Collapsed Live Photo" : "Collapsed \(targets.count) Live Photos")
                : (targets.count == 1 ? "Expanded Live Photo" : "Expanded \(targets.count) Live Photos")
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("view.livePhotoExpandAll",
                          isAvailable: { [unowned self] in !folder.visibleLivePhotoStillURLs.isEmpty },
                          title: { [unowned self] in folder.areAllLivePhotosExpanded ? "Collapse All Live Photos" : "Expand All Live Photos" }) { [unowned self] _ in
            let next = folder.toggleAllLivePhotos()
            LivePhotoSettings.setDefaultExpansionMode(next)
            let phrase = next == .expanded ? "Expanded all Live Photos" : "Collapsed all Live Photos"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("photo.livePhotoSplit",
                          isAvailable: { [unowned self] in !folder.splittableLivePhotoStillURLs(for: copyTargetPhotos).isEmpty },
                          title: { [unowned self] in
                              let count = folder.splittableLivePhotoStillURLs(for: copyTargetPhotos).count
                              return count > 1 ? "Split Live Photos" : "Split Live Photo"
                          }) { [unowned self] _ in
            let stills = folder.splittableLivePhotoStillURLs(for: copyTargetPhotos)
            let count = folder.splitLivePhotos(stills)
            guard count > 0 else { return }
            let phrase = count == 1 ? "Split Live Photo" : "Split \(count) Live Photos"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        commands.register("photo.livePhotoRejoin",
                          isAvailable: { [unowned self] in !folder.rejoinableLivePhotoStillURLs(for: copyTargetPhotos).isEmpty },
                          title: { [unowned self] in
                              let count = folder.rejoinableLivePhotoStillURLs(for: copyTargetPhotos).count
                              return count > 1 ? "Rejoin Live Photos" : "Rejoin Live Photo"
                          }) { [unowned self] _ in
            let stills = folder.rejoinableLivePhotoStillURLs(for: copyTargetPhotos)
            let count = folder.rejoinLivePhotos(stills)
            guard count > 0 else { return }
            let phrase = count == 1 ? "Rejoined Live Photo" : "Rejoined \(count) Live Photos"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        let cullActions: [(String, CullAction)] = [
            ("cull.rate.0", .setRating(0)), ("cull.rate.1", .setRating(1)), ("cull.rate.2", .setRating(2)),
            ("cull.rate.3", .setRating(3)), ("cull.rate.4", .setRating(4)), ("cull.rate.5", .setRating(5)),
            ("cull.rate.down", .stepRating(-1)), ("cull.rate.up", .stepRating(1)), ("cull.reject", .toggleReject),
            ("cull.label.red", .toggleLabel(.red)), ("cull.label.yellow", .toggleLabel(.yellow)),
            ("cull.label.green", .toggleLabel(.green)), ("cull.label.blue", .toggleLabel(.blue)),
            ("cull.label.purple", .toggleLabel(.purple)),
        ]
        for (id, action) in cullActions {
            commands.register(CommandID(rawValue: id)) { [unowned self] phase in
                let advance = autoAdvance != (phase == .performAdvancing)
                if commands.mode == .compare {
                    compare.cull(action, advance: advance)
                    return
                }
                if commands.mode == .grid {
                    let targets = folder.cullTargets
                    let collapsed = folder.collapsedBurstIDs(for: targets)
                    if !collapsed.isEmpty {
                        folder.expandBursts(collapsed)
                        let phrase = collapsed.count == 1 ? "Expanded stack" : "Expanded \(collapsed.count) stacks"
                        HUD.shared.show(phrase)
                        announce(phrase)
                        return
                    }
                    loupe.cull(action, advance: advance, folder: folder, targets: targets)
                    grid.syncAfterDecisionChange()
                    return
                }
                loupe.cull(action, advance: advance, folder: folder, targets: nil)
            }
        }
        commands.register("edit.undo", isAvailable: { [unowned self] in folder.undoName != nil },
                          title: { [unowned self] in folder.undoName.map { "Undo \($0)" } ?? "Undo" }) { [unowned self] _ in
            if commands.mode == .compare { compare.undo() } else { loupe.undo(folder: folder) }
        }
        commands.register("edit.redo", isAvailable: { [unowned self] in folder.redoName != nil },
                          title: { [unowned self] in folder.redoName.map { "Redo \($0)" } ?? "Redo" }) { [unowned self] _ in
            if commands.mode == .compare { compare.redo() } else { loupe.redo(folder: folder) }
        }
        commands.shouldPassThroughSpace = { [unowned self] in
            !(folder.currentPhoto?.isVideo == true)
        }
        commands.inspectorKey = { [unowned self] code, shift, option in inspectorKey(code: code, shift: shift, option: option) }
        commands.contextualCopy = { [unowned self] in
            if let inspectorValue {
                copyToPasteboard(inspectorValue)
                HUD.shared.show("Copied")
                announce("Copied")
                return true
            }
            if commands.mode == .loupe && exifVisible && loupe.focusedExifField != nil {
                loupe.copyExif()
                return true
            }
            return false
        }
        commands.gridEscapeFallback = { [unowned self] in
            guard similarity.isActive else { return false }
            commands.perform("view.exitSimilar")
            return true
        }
    }

    private func registerFilter() {
        commands.register("filter.bar", title: { [unowned self] in filterBarVisible ? "Hide Filter Bar" : "Show Filter Bar" }) { [unowned self] _ in
            panelKey(.filterBar, saved: showFilterBar, toggle: {
                showFilterBar.toggle()
                if !showFilterBar { (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil) }
            }, turnOn: { showFilterBar = true })
        }
        commands.register("filter.enabled", isOn: { [unowned self] in folder.filter.isOn }) { [unowned self] _ in
            folder.toggleFilter()
            let willRebuild = similarity.handleFilterChange()
            announceFilter(folder.filter.isOn ? "Filter on" : "Filter off", hud: true, willRebuildSimilarity: willRebuild)
            releaseKeyboardFromFilterBar()
        }
        commands.register("filter.find") { [unowned self] _ in
            showFilterBar = true
            focus.reveal(.filterBar)
            findRequest += 1
        }
        commands.register("filter.clear", isAvailable: { [unowned self] in folder.filter.hasCriteria }) { [unowned self] _ in
            folder.updateFilter { $0.clearCriteria() }
            let willRebuild = similarity.handleFilterChange()
            announceFilter("Filter cleared", hud: true, willRebuildSimilarity: willRebuild)
            releaseKeyboardFromFilterBar()
        }
        for n in 0...5 {
            commands.register(CommandID(rawValue: "filter.stars.\(n)"), isOn: { [unowned self] in folder.filter.stars == (n > 0 ? Set(n...5) : []) }) { [unowned self] _ in
                setFilter { $0.setMinimumStars(n) }
            }
        }
        commands.register("filter.stars.unrated", isOn: { [unowned self] in folder.filter.stars.contains(0) }) { [unowned self] _ in
            setFilter { $0.clickStar(0, toggle: true) }
        }
        commands.register("filter.label.any", isOn: { [unowned self] in folder.filter.labels.isEmpty && !folder.filter.noLabel }) { [unowned self] _ in
            setFilter { $0.labels = []; $0.noLabel = false }
        }
        commands.register("filter.label.none", isOn: { [unowned self] in folder.filter.noLabel }) { [unowned self] _ in
            setFilter { $0.noLabel.toggle() }
        }
        for label in ColorLabel.allCases {
            commands.register(CommandID(rawValue: "filter.label.\(label.rawValue)"),
                              isOn: { [unowned self] in folder.filter.labels.contains(label) }) { [unowned self] _ in
                setFilter { if !$0.labels.insert(label).inserted { $0.labels.remove(label) } }
            }
        }
        for (id, mode) in [("showAll", RejectFilter.showAll), ("hide", .hideRejected), ("only", .onlyRejected)] {
            commands.register(CommandID(rawValue: "filter.rejects.\(id)"), isOn: { [unowned self] in folder.filter.rejects == mode }) { [unowned self] _ in
                setFilter { $0.rejects = mode }
            }
        }
        commands.register("filter.rejects.cycle") { [unowned self] _ in
            setFilter {
                $0.rejects = switch $0.rejects {
                case .showAll: .hideRejected
                case .hideRejected: .onlyRejected
                case .onlyRejected: .showAll
                }
            }
        }
        for (id, media) in [("all", MediaTypeFilter.all), ("photos", .photos), ("videos", .videos)] {
            commands.register(CommandID(rawValue: "filter.media.\(id)"), isOn: { [unowned self] in folder.filter.mediaType == media }) { [unowned self] _ in
                setFilter { $0.mediaType = media }
            }
        }
        commands.register("filter.sort.time", isOn: { [unowned self] in folder.filter.sortKey == .captureTime }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .captureTime }
        }
        commands.register("filter.sort.name", isOn: { [unowned self] in folder.filter.sortKey == .filename }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .filename }
        }
        commands.register("filter.sort.folder",
                          isOn: { [unowned self] in folder.filter.sortKey == .folder },
                          isAvailable: { [unowned self] in folder.folders.count >= 2 }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .folder }
        }
        commands.register("filter.sort.folderTime",
                          isOn: { [unowned self] in folder.filter.sortKey == .folderThenCaptureTime },
                          isAvailable: { [unowned self] in folder.folders.count >= 2 }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .folderThenCaptureTime }
        }
        commands.register("filter.sort.duration",
                          isOn: { [unowned self] in folder.filter.sortKey == .duration },
                          isAvailable: { [unowned self] in folder.filter.mediaType == .videos }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .duration }
        }
        commands.register("filter.sort.reverse", isOn: { [unowned self] in !folder.filter.ascending }) { [unowned self] _ in
            setFilter(hud: true) { $0.ascending.toggle() }
        }
    }

    private func registerSelection() {
        commands.register("select.all", isAvailable: { [unowned self] in canSelectInCurrentMode }) { [unowned self] _ in
            if commands.mode == .grid { folder.selectAll() } else if filmStripVisible { folder.selectAllInLoupe() }
            announceSelection()
        }
        commands.register("select.none", isAvailable: { [unowned self] in activeSelectionCount > 0 }) { [unowned self] _ in
            if commands.mode == .grid { folder.selectNone() } else if filmStripVisible { folder.clearLoupeSelection() }
            announceSelection()
        }
        commands.register("select.cancel", isAvailable: { [unowned self] in !folder.selection.isEmpty }) { [unowned self] _ in
            folder.selectNone(); announceSelection()
        }
        commands.register("select.invert", isAvailable: { [unowned self] in canSelectInCurrentMode }) { [unowned self] _ in
            if commands.mode == .grid { folder.invertSelection() } else if filmStripVisible { folder.invertLoupeSelection() }
            announceSelection()
        }
        commands.register("select.deselectActive", isAvailable: { [unowned self] in
            guard canSelectInCurrentMode, let current = folder.currentURL else { return false }
            return commands.mode == .grid ? folder.selection.contains(current) : folder.loupeSelection.contains(current)
        }) { [unowned self] _ in
            if commands.mode == .grid { folder.deselectCurrent() } else if filmStripVisible { folder.deselectCurrentInLoupe() }
            announceSelection()
        }
        commands.register("select.by", isAvailable: { [unowned self] in canSelectInCurrentMode }) { [unowned self] _ in toggleSelectBy() }
        for (id, move) in [("select.extendNext", GridGeometry.Move.right), ("select.extendPrevious", .left),
                           ("select.extendUp", .up), ("select.extendDown", .down)] {
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in grid.extend(move) }
        }
    }

    private func handleModeChange(from: ViewMode, to: ViewMode) {
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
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

    private func cancelModeTransition() {
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
        guard modeTransition.cancel() else { return }
        if modeTransition.activeMode != .loupe { loupe.clearCanvasIfInactive() }
    }

    private func resetModeTransition(to mode: ViewMode) {
        modeTransitionTask?.cancel()
        modeTransitionTask = nil
        modeTransition.reset(to: mode)
        if mode != .loupe { loupe.clearCanvasIfInactive() }
    }
}
