import AppKit
import Canvas
import Commands
import Diagnostics
import Foundation
import Imaging
import Library
import Observation
import os
import SwiftUI

/// Bridges AppKit lifecycle, Finder document opens, macOS Services, and quit confirmation into `AppStore`.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var confirmQuit: (() -> NSApplication.TerminateReply)?
    @MainActor static var onOpenTarget: ((OpenTarget) -> Void)?
    @MainActor static var onResumeSession: (() -> Void)?
    @MainActor static var onHandleReopen: ((Bool) -> Bool)?

    @MainActor private static var router = LaunchOpenRouter()
    @MainActor private static var shouldResumeSession = false

    @MainActor static func attachModel(shouldResumeSession: Bool) {
        self.shouldResumeSession = shouldResumeSession
        dispatch(router.attach())
    }

    @MainActor private static func dispatch(_ action: LaunchOpenRouter.Action) {
        switch action {
        case .open(let target): onOpenTarget?(target)
        case .resumeLastFolder: onResumeSession?()
        case .none: break
        }
    }

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        // Yield one run-loop turn so cold-launch `application(_:open:)` or Service deliveries beat session resume.
        DispatchQueue.main.async {
            Self.dispatch(Self.router.finishLaunch(shouldResumeSession: Self.shouldResumeSession))
        }
    }

    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        guard let target = OpenTarget.resolve(urls) else { return }
        Self.dispatch(Self.router.receiveExternalOpen(target))
    }

    @MainActor @objc func openFolderFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        var urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if urls.isEmpty,
           let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            urls = [URL(fileURLWithPath: text)]
        }
        guard let target = OpenTarget.resolve(urls) else {
            error.pointee = "Select a folder to open in Oxys." as NSString
            return
        }
        Self.dispatch(Self.router.receiveExternalOpen(target))
    }

    @MainActor func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.onHandleReopen?(flag) ?? true
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.confirmQuit?() ?? .terminateNow
    }
}

/// App-wide state shared across all windows and tabs: keymaps, editors, recents, live folder sources,
/// the shared budgeted image cache, and the single local key monitor.
@MainActor @Observable
final class AppStore {
    enum WindowPlacement {
        case newTab(parent: NSWindow?)
        case newWindow
    }

    struct PendingOpen {
        enum Destination {
            case target(OpenTarget)
            case folders([URL])
        }

        let destination: Destination?
        let placement: WindowPlacement
        let followUpTabs: [[URL]]

        init(destination: Destination?, placement: WindowPlacement, followUpTabs: [[URL]] = []) {
            self.destination = destination
            self.placement = placement
            self.followUpTabs = followUpTabs
        }
    }

    struct RestorePrompt: Equatable {
        let workspace: WorkspaceSession
        let folderCount: Int
        let summary: String
    }

    let folderRegistry = FolderSourceRegistry()
    let imageCache = SharedImageCache()
    let featurePrintCache = FeaturePrintCache(
        directory: FeaturePrintCache.standardDirectory(
            bundleID: Bundle.main.bundleIdentifier ?? "com.thanosam.Oxys"
        )
    )
    let airDropCache = AirDropShareCache(
        rootDirectory: AirDropShareCache.standardRootDirectory(
            bundleID: Bundle.main.bundleIdentifier ?? "com.thanosam.Oxys"
        )
    )
    let keymapStore = KeymapStore()
    let commandSearch = CommandSearchEngine(embedding: SystemWordEmbedding())
    let keysModel: KeysModel
    let editors = EditorStore()
    let localSend = LocalSendSupport()
    let fallbackCommands: CommandCenter
    @ObservationIgnored private(set) var lightTable: LightTableModel

    private(set) var recentFolders: [URL] = NSDocumentController.shared.recentDocumentURLs
    private(set) var pendingRestorePrompt: RestorePrompt?
    @ObservationIgnored private(set) var openSessions: [SessionModel] = []
    @ObservationIgnored private(set) var isTerminating = false
    @ObservationIgnored private var isRestoringWorkspace = false
    @ObservationIgnored weak var activeSession: SessionModel?
    @ObservationIgnored weak var settingsWindow: NSWindow?
    @ObservationIgnored var openSwiftUIWindow: (() -> Void)?
    @ObservationIgnored var openLightTableWindow: (() -> Void)?

    /// Per-folder state in Application Support. Nil while a script drives the app (`OXYS_OPEN`, `OXYS_REPORT_LAUNCH`).
    let sessions: SessionStore? = {
        let env = DevHooks.environment
        if let dir = env["OXYS_SESSION_DIR"] { return SessionStore(directory: URL(fileURLWithPath: dir, isDirectory: true)) }
        return env["OXYS_OPEN"] == nil && env["OXYS_REPORT_LAUNCH"] == nil ? SessionStore.standard : nil
    }()

    /// Settings -> General: open the folder from last time at launch (on until switched off).
    static var reopensLastFolder: Bool { UserDefaults.standard.object(forKey: "reopenLastFolder") as? Bool ?? true }

    /// True from launch until a normal quit.
    private static let runningKey = "appIsRunning"

    @ObservationIgnored private var pendingOpens: [PendingOpen] = []
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private var didStartDevHooks = false

    init() {
        let center = CommandCenter(folder: nil, keymap: keymapStore.resolved)
        center.mainWindowOpen = false
        fallbackCommands = center
        keysModel = KeysModel(store: keymapStore, center: center, searchEngine: commandSearch)

        let env = DevHooks.environment
        let lightTableStore: LightTableStore? = (env["OXYS_OPEN"] == nil && env["OXYS_REPORT_LAUNCH"] == nil && env["OXYS_SESSION_DIR"] == nil)
            ? LightTableStore.standard
            : nil
        let lightTable = LightTableModel(
            folderRegistry: folderRegistry,
            editors: editors,
            localSend: localSend,
            keymap: keymapStore.resolved,
            fallbackCommands: center,
            store: lightTableStore
        )
        self.lightTable = lightTable
        lightTable.onShowWindow = { [weak self] in self?.showLightTableWindow() }
        lightTable.onOpenFolder = { [weak self] in
            guard let self, let url = chooseFolderURL() else { return }
            openInNewWindow(OpenTarget(folder: url))
        }
        lightTable.onOpenInNewTab = { [weak self] in
            guard let self, let url = chooseFolderURL(prompt: "Open in New Tab") else { return }
            openInNewTab(OpenTarget(folder: url))
        }
        lightTable.onOpenInNewWindow = { [weak self] in
            guard let self, let url = chooseFolderURL(prompt: "Open in New Window") else { return }
            openInNewWindow(OpenTarget(folder: url))
        }
        folderRegistry.onPhotosUpdated = { [weak self] photos in
            self?.lightTable.syncMetadata(from: photos)
        }

        keymapStore.onChange = { [weak self] resolved in
            guard let self else { return }
            fallbackCommands.applyKeymap(resolved)
            lightTable.commands.applyKeymap(resolved)
            for session in openSessions {
                session.commands.applyKeymap(resolved)
            }
        }

        imageCache.onMemoryPressure = { [weak self] level in
            guard let self else { return }
            let keep = (activeSession?.loupe.shown).map(FrameLoader.key(for:))
            imageCache.rawCache.trim(keeping: keep)
            lightTable.handleMemoryPressure(level)
            for session in openSessions {
                session.loupe.releaseIdleMasks()
                for view in session.compare.canvases {
                    view.releaseIdleMasks()
                }
                session.grid.handleMemoryPressure(level)
                session.filmStrip.handleMemoryPressure(level)
            }
            let summary = memoryTelemetrySnapshot().logSummary
            OxysLog.pipeline.info("memory pressure trimmed level=\(String(describing: level), privacy: .public) \(summary, privacy: .public)")
        }

        imageCache.onBudgetChanged = { [weak self] in
            guard let self else { return }
            let summary = memoryTelemetrySnapshot().logSummary
            OxysLog.pipeline.info("memory budget updated \(summary, privacy: .public)")
        }

        registerFallbackCommands()
        fallbackCommands.start(installKeyMonitor: false)
        startKeyMonitor()
        startLifecycleObservers()
        startSessionResume()

        let staleAirDropCache = airDropCache
        Task.detached(priority: .background) {
            _ = staleAirDropCache.prunePreviousSessions()
        }
    }

    func memoryTelemetrySnapshot() -> MemoryTelemetrySnapshot {
        MemoryTelemetrySnapshot(
            budget: imageCache.memory.snapshot,
            tabs: openSessions.map(\.thumbnailMemory)
        )
    }

    func exactMemoryTelemetrySnapshot() async -> MemoryTelemetrySnapshot {
        let budget = imageCache.memory.snapshot
        let framesBytes = await imageCache.pipeline.cachedBytes
        let rawBytes = imageCache.rawCache.totalCost
        return MemoryTelemetrySnapshot(
            budget: budget,
            framesBytes: framesBytes,
            rawBytes: rawBytes,
            tabs: openSessions.map(\.thumbnailMemory)
        )
    }

    func makeSession() -> SessionModel {
        let session = SessionModel(store: self)
        openSessions.append(session)
        if activeSession == nil {
            activeSession = session
        }
        return session
    }

    func unregisterSession(_ session: SessionModel) {
        openSessions.removeAll { $0 === session }
        if activeSession === session {
            activeSession = openSessions.first { $0.attachedWindow?.isKeyWindow == true } ?? openSessions.first
        }
        syncTabBarVisibility()
        for remaining in openSessions {
            remaining.scheduleDeferredVisibilityReconcile()
        }
    }

    func sessionDidAttach(_ session: SessionModel) {
        if activeSession == nil || session.attachedWindow?.isKeyWindow == true {
            activeSession = session
        }
        syncTabBarVisibility()

        #if OXYS_DEV_HOOKS
        if !didStartDevHooks, let path = DevHooks.environment["OXYS_OPEN"] {
            didStartDevHooks = true
            let url = URL(fileURLWithPath: path)
            if KeysSelfTest.enabled {
                KeysSelfTest.start(store: self, session: session, folder: url)
            } else if PerfBench.scenario != nil {
                PerfBench.start(store: self, session: session, folder: url)
            } else {
                session.open(url)
            }
        }
        #endif
    }

    func syncTabBarVisibility() {
        for session in openSessions {
            session.updateTabBarVisibility()
        }
    }

    func consumePendingOpen() -> PendingOpen? {
        guard !pendingOpens.isEmpty else { return nil }
        return pendingOpens.removeFirst()
    }

    func showLightTableWindow() {
        if let window = lightTable.attachedWindow {
            if NSApp.isHidden { NSApp.unhide(nil) }
            NSApp.activate()
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        openLightTableWindow?()
        NSApp.activate()
    }

    func openInNewTab(_ target: OpenTarget?, relativeTo parent: NSWindow? = nil) {
        if !isRestoringWorkspace { clearPendingRestorePrompt() }
        let anchor = parent ?? activeSession?.attachedWindow ?? openSessions.first?.attachedWindow
        pendingOpens.append(PendingOpen(destination: target.map(PendingOpen.Destination.target), placement: .newTab(parent: anchor)))
        openSwiftUIWindow?()
        NSApp.activate()
    }

    func openInNewWindow(_ target: OpenTarget?, followUpTabs: [[URL]] = []) {
        if !isRestoringWorkspace { clearPendingRestorePrompt() }
        pendingOpens.append(PendingOpen(destination: target.map(PendingOpen.Destination.target), placement: .newWindow, followUpTabs: followUpTabs))
        openSwiftUIWindow?()
        NSApp.activate()
    }

    func openFoldersInNewTab(_ urls: [URL], relativeTo parent: NSWindow? = nil) {
        if !isRestoringWorkspace { clearPendingRestorePrompt() }
        let anchor = parent ?? activeSession?.attachedWindow ?? openSessions.first?.attachedWindow
        pendingOpens.append(PendingOpen(destination: .folders(urls), placement: .newTab(parent: anchor)))
        openSwiftUIWindow?()
        NSApp.activate()
    }

    func openFoldersInNewWindow(_ urls: [URL], followUpTabs: [[URL]] = []) {
        if !isRestoringWorkspace { clearPendingRestorePrompt() }
        pendingOpens.append(PendingOpen(destination: .folders(urls), placement: .newWindow, followUpTabs: followUpTabs))
        openSwiftUIWindow?()
        NSApp.activate()
    }

    func mergeCandidateSessions(for active: SessionModel) -> [SessionModel] {
        if let windows = active.attachedWindow?.tabGroup?.windows {
            let tabSessions = windows.compactMap { win in openSessions.first { $0.attachedWindow === win } }
                .filter { !$0.folder.folders.isEmpty }
            if tabSessions.count >= 2 {
                return tabSessions
            }
        }
        return openSessions.filter { !$0.folder.folders.isEmpty }
    }

    func canMergeTabs(for active: SessionModel) -> Bool {
        let candidates = mergeCandidateSessions(for: active)
        let snapshots = candidates.map { TabMergePlanner.SessionSnapshot(id: $0.id, folders: $0.folder.folders) }
        return TabMergePlanner.planMerge(sessions: snapshots, activeID: active.id) != nil
    }

    func mergeTabs(into active: SessionModel) {
        let candidates = mergeCandidateSessions(for: active)
        let snapshots = candidates.map { TabMergePlanner.SessionSnapshot(id: $0.id, folders: $0.folder.folders) }
        guard let plan = TabMergePlanner.planMerge(sessions: snapshots, activeID: active.id) else { return }

        // Open merged view first so FolderSourceRegistry retains live sources while source tabs close.
        active.openMerged(plan.mergedFolders)
        for id in plan.closeSessionIDs {
            if let victim = openSessions.first(where: { $0.id == id }) {
                victim.attachedWindow?.close()
            }
        }
    }

    func openMergedView(from active: SessionModel) {
        let candidates = mergeCandidateSessions(for: active)
        let snapshots = candidates.map { TabMergePlanner.SessionSnapshot(id: $0.id, folders: $0.folder.folders) }
        guard let plan = TabMergePlanner.planMerge(sessions: snapshots, activeID: active.id) else { return }
        openFoldersInNewTab(plan.mergedFolders, relativeTo: active.attachedWindow)
    }

    func separateTabs(from active: SessionModel) {
        guard let plan = TabMergePlanner.planSeparate(folders: active.folder.folders) else { return }
        active.open(plan.keep)
        for url in plan.openInNewTabs {
            openInNewTab(OpenTarget(folder: url), relativeTo: active.attachedWindow)
        }
    }

    func openFromCommand(_ url: URL, in session: SessionModel?) {
        if let session {
            session.open(url)
        } else {
            openInNewWindow(OpenTarget(folder: url))
        }
    }

    func chooseFolderURL(prompt: String = "Open", message: String = "Choose a folder of photos") -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func noteRecent(_ url: URL) {
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        recentFolders = NSDocumentController.shared.recentDocumentURLs
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentFolders = []
    }

    // MARK: key monitor

    private func startKeyMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            // SAFETY: Local NSEvent monitors always run on the main thread; the closure signature is non-isolated.
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { self?.routeKeyEvent(event) == true }
            return consumed ? nil : event
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelAllHeldKeys() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fallbackCommands.bumpLayoutRevision()
                self.lightTable.commands.bumpLayoutRevision()
                for session in self.openSessions {
                    session.commands.bumpLayoutRevision()
                }
            }
        })
    }

    private func cancelAllHeldKeys() {
        fallbackCommands.cancelHeldKeys()
        lightTable.commands.cancelHeldKeys()
        for session in openSessions {
            session.commands.cancelHeldKeys()
        }
    }

    private func isKey(_ window: NSWindow) -> Bool {
        #if OXYS_DEV_HOOKS
        if fallbackCommands.selfTestTakesAnyWindowAsKey || openSessions.contains(where: { $0.commands.selfTestTakesAnyWindowAsKey }) {
            return true
        }
        #endif
        return window.isKeyWindow
    }

    private func routeKeyEvent(_ event: NSEvent) -> Bool {
        guard let window = event.window, isKey(window), !(window is NSPanel), window.sheetParent == nil,
              let input = KeyInput(event: event, layout: KeyLayout.asciiCapable())
        else { return false }

        if let capture = fallbackCommands.keyCapture ?? openSessions.compactMap(\.commands.keyCapture).first {
            if event.type == .keyDown, !event.isARepeat { capture(input) }
            return true
        }

        if window === settingsWindow {
            return !event.modifierFlags.contains(.command)
                && !(window.firstResponder is NSControl)
                && !((window.firstResponder as? NSTextView)?.isEditable == true)
                && ViewMode.allCases.contains { keymapStore.resolved.keymap.command(for: input, mode: $0) != nil }
        }

        if let ltWindow = lightTable.attachedWindow, window === ltWindow {
            return lightTable.routeKeyEvent(event)
        }

        if let session = openSessions.first(where: { $0.attachedWindow === window }) {
            return session.commands.route(event)
        }
        return false
    }

    // MARK: fallback commands

    private func registerFallbackCommands() {
        fallbackCommands.register("file.open") { [unowned self] _ in
            guard let url = chooseFolderURL() else { return }
            openInNewWindow(OpenTarget(folder: url))
        }
        fallbackCommands.register("file.openInNewTab") { [unowned self] _ in
            guard let url = chooseFolderURL(prompt: "Open in New Tab") else { return }
            openInNewTab(OpenTarget(folder: url))
        }
        fallbackCommands.register("file.openInNewWindow") { [unowned self] _ in
            guard let url = chooseFolderURL(prompt: "Open in New Window") else { return }
            openInNewWindow(OpenTarget(folder: url))
        }
        fallbackCommands.register("file.saveDecisions", isAvailable: { false }) { _ in }
        fallbackCommands.register("help.cheatsheet") { _ in }
        fallbackCommands.register("window.lightTable") { [unowned self] _ in showLightTableWindow() }
        fallbackCommands.setVisibility("file.localSend") { [unowned self] in localSend.isInstalled }
        fallbackCommands.setVisibility("file.localSendOriginals") { [unowned self] in localSend.isInstalled }
    }

    // MARK: app lifecycle

    private func startLifecycleObservers() {
        AppDelegate.confirmQuit = { [unowned self] in confirmQuit() }
        AppDelegate.onHandleReopen = { [unowned self] flag in handleDockReopen(hasVisibleWindows: flag) }
        AppDelegate.onOpenTarget = { [unowned self] target in openExternalTarget(target) }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lightTable.reconcileAvailability()
                for source in self.folderRegistry.activeSources where source.unsavedCount > 0 {
                    source.retryUnsaved()
                }
                for session in self.openSessions {
                    session.reconcileWindowVisibility()
                }
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for session in self.openSessions {
                    session.reconcileWindowVisibility()
                }
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lightTable.save()
                for session in self.openSessions {
                    session.saveSession()
                }
                self.saveWorkspaceSession()
            }
        })
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isTerminating = true
                self.lightTable.flushSidecarWrites()
                self.lightTable.save()
                for source in self.folderRegistry.activeSources {
                    source.flushSidecarWrites()
                }
                for session in self.openSessions {
                    session.saveSession()
                }
                self.saveWorkspaceSession()
                UserDefaults.standard.set(false, forKey: Self.runningKey)
            }
        })
    }

    func saveWorkspaceSession() {
        guard let sessions, !isRestoringWorkspace, pendingOpens.isEmpty else { return }
        var seenSessions = Set<UUID>()
        var seenTabGroups = Set<ObjectIdentifier>()
        var windows: [SavedWindow] = []

        for session in openSessions {
            guard !seenSessions.contains(session.id) else { continue }
            if let window = session.attachedWindow, let tabGroup = window.tabGroup {
                let groupID = ObjectIdentifier(tabGroup)
                guard seenTabGroups.insert(groupID).inserted else { continue }
                let selectedWindow = tabGroup.selectedWindow
                var tabs: [SavedTab] = []
                for tabWindow in tabGroup.windows {
                    guard let tabSession = openSessions.first(where: { $0.attachedWindow === tabWindow }) else { continue }
                    seenSessions.insert(tabSession.id)
                    let folders = tabSession.folder.folders
                    guard !folders.isEmpty else { continue }
                    tabs.append(SavedTab(
                        folders: folders.map(FolderIdentity.init),
                        isSelected: selectedWindow === tabWindow
                    ))
                }
                if !tabs.isEmpty {
                    windows.append(SavedWindow(tabs: tabs))
                }
            } else {
                seenSessions.insert(session.id)
                let folders = session.folder.folders
                if !folders.isEmpty {
                    windows.append(SavedWindow(tabs: [
                        SavedTab(folders: folders.map(FolderIdentity.init), isSelected: true)
                    ]))
                }
            }
        }

        guard !windows.isEmpty else { return }
        _ = sessions.saveWorkspace(WorkspaceSession(windows: windows))
    }

    func clearPendingRestorePrompt() {
        pendingRestorePrompt = nil
    }

    func dismissPendingRestore() {
        pendingRestorePrompt = nil
        sessions?.clearWorkspace()
    }

    func restorePendingSession(in primarySession: SessionModel) {
        guard let prompt = pendingRestorePrompt else { return }
        pendingRestorePrompt = nil
        let windows = prompt.workspace.windows
        guard let firstWindow = windows.first, let firstTab = firstWindow.tabs.first else { return }

        isRestoringWorkspace = true
        defer {
            isRestoringWorkspace = false
            if pendingOpens.isEmpty {
                saveWorkspaceSession()
            }
        }

        for tab in firstWindow.tabs.dropFirst() {
            let urls = tab.folders.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
            guard !urls.isEmpty else { continue }
            if urls.count == 1, let only = urls.first {
                openInNewTab(OpenTarget(folder: only), relativeTo: primarySession.attachedWindow)
            } else {
                openFoldersInNewTab(urls, relativeTo: primarySession.attachedWindow)
            }
        }

        for window in windows.dropFirst() {
            guard let leadTab = window.tabs.first else { continue }
            let leadURLs = leadTab.folders.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
            guard !leadURLs.isEmpty else { continue }
            let followUps = window.tabs.dropFirst()
                .map { $0.folders.map { URL(fileURLWithPath: $0.path, isDirectory: true) } }
                .filter { !$0.isEmpty }
            if leadURLs.count == 1, let only = leadURLs.first {
                openInNewWindow(OpenTarget(folder: only), followUpTabs: followUps)
            } else {
                openFoldersInNewWindow(leadURLs, followUpTabs: followUps)
            }
        }

        let firstURLs = firstTab.folders.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        if firstURLs.count == 1, let only = firstURLs.first {
            primarySession.open(only)
        } else if firstURLs.count >= 2 {
            primarySession.openMerged(firstURLs)
        }
    }

    private func startSessionResume() {
        guard let sessions else {
            AppDelegate.attachModel(shouldResumeSession: false)
            return
        }
        Task.detached { sessions.prune() }
        let defaults = UserDefaults.standard
        let quitCleanly = !defaults.bool(forKey: Self.runningKey)
        defaults.set(true, forKey: Self.runningKey)
        let plan = sessions.launchRestorePlan()
        AppDelegate.onResumeSession = { [weak self] in
            guard let self else { return }
            switch plan {
            case .none:
                break
            case .automaticSingleFolder(let url):
                if let first = self.openSessions.first {
                    first.open(url)
                } else {
                    self.openInNewWindow(OpenTarget(folder: url))
                }
            case .prompt(let workspace, let folderCount):
                self.pendingRestorePrompt = RestorePrompt(
                    workspace: workspace,
                    folderCount: folderCount,
                    summary: Self.restoreSummary(for: workspace, folderCount: folderCount)
                )
            }
        }
        let shouldResume: Bool = if DevHooks.environment["OXYS_OPEN"] == nil, Self.reopensLastFolder, quitCleanly {
            if case .none = plan { false } else { true }
        } else {
            false
        }
        AppDelegate.attachModel(shouldResumeSession: shouldResume)
    }

    private static func restoreSummary(for workspace: WorkspaceSession, folderCount: Int) -> String {
        let folderWord = folderCount == 1 ? "folder" : "folders"
        if workspace.windows.count > 1 {
            return "Your previous session had \(workspace.windows.count) windows, \(workspace.tabCount) tabs, and \(folderCount) \(folderWord)."
        }
        if workspace.tabCount > 1 {
            return "Your previous session had \(workspace.tabCount) tabs across \(folderCount) \(folderWord)."
        }
        return "Your previous session had a merged view of \(folderCount) \(folderWord)."
    }

    private func openExternalTarget(_ target: OpenTarget) {
        if let session = activeSession ?? openSessions.first {
            session.presentWindow(activateApp: true)
            session.receiveIncoming(target)
        } else {
            openInNewWindow(target)
        }
    }

    private func handleDockReopen(hasVisibleWindows: Bool) -> Bool {
        if let session = activeSession ?? openSessions.first, let window = session.attachedWindow {
            if window.isMiniaturized {
                if NSApp.isHidden { NSApp.unhide(nil) }
                NSApp.activate()
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
                return false
            }
            if !hasVisibleWindows {
                if NSApp.isHidden { NSApp.unhide(nil) }
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                return false
            }
            return true
        }
        if !hasVisibleWindows {
            openSwiftUIWindow?()
            NSApp.activate()
            return false
        }
        return true
    }

    func confirmQuit() -> NSApplication.TerminateReply {
        lightTable.retryAndFlush()
        let sources = folderRegistry.activeSources
        for source in sources {
            source.retryAndFlush()
        }
        let unsavedSources = sources.filter(\.hasUnsavedDecisions)
        guard !unsavedSources.isEmpty else { return .terminateNow }

        let count = unsavedSources.reduce(0) { total, source in
            total + source.photos.filter(\.sidecar.unsaved).count
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "1 Unsaved Decision" : "\(count.formatted()) Unsaved Decisions"
        alert.informativeText = count == 1
            ? "Its sidecar couldn’t be written to the photo folder. Save it to another folder, or quit now—Oxys keeps it and will try again when you reopen this folder."
            : "Their sidecars couldn’t be written to the photo folder. Save them to another folder, or quit now—Oxys keeps them and will try again when you reopen this folder."
        alert.addButton(withTitle: "Save Decisions To…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { @MainActor in
                let savedAll = await saveAllUnsavedElsewhere(sources: unsavedSources)
                NSApp.reply(toApplicationShouldTerminate: savedAll)
            }
            return .terminateLater
        case .alertThirdButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    private func saveAllUnsavedElsewhere(sources: [FolderSource]) async -> Bool {
        guard let destination = chooseFolderURL(
            prompt: "Save Here",
            message: "Choose where to save the sidecars. Move them next to the photos later."
        ) else { return false }
        for source in sources {
            _ = await source.saveUnsaved(to: destination)
        }
        return !sources.contains(where: \.hasUnsavedDecisions)
    }
}
