import AppKit
import Canvas
import Commands
import Foundation
import Imaging
import Library
import Observation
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
    }

    let folderRegistry = FolderSourceRegistry()
    let imageCache = SharedImageCache()
    let keymapStore = KeymapStore()
    let keysModel: KeysModel
    let editors = EditorStore()
    let fallbackCommands: CommandCenter

    private(set) var recentFolders: [URL] = NSDocumentController.shared.recentDocumentURLs
    @ObservationIgnored private(set) var openSessions: [SessionModel] = []
    @ObservationIgnored weak var activeSession: SessionModel?
    @ObservationIgnored weak var settingsWindow: NSWindow?
    @ObservationIgnored var openSwiftUIWindow: (() -> Void)?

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
        keysModel = KeysModel(store: keymapStore, center: center)

        keymapStore.onChange = { [weak self] resolved in
            guard let self else { return }
            fallbackCommands.applyKeymap(resolved)
            for session in openSessions {
                session.commands.applyKeymap(resolved)
            }
        }

        imageCache.onMemoryPressure = { [weak self] _ in
            guard let self else { return }
            let keep = (activeSession?.loupe.shown).map(FrameLoader.key(for:))
            imageCache.rawCache.trim(keeping: keep)
            for session in openSessions {
                session.loupe.releaseIdleMasks()
                for view in session.compare.canvases {
                    view.releaseIdleMasks()
                }
            }
        }

        registerFallbackCommands()
        fallbackCommands.start(installKeyMonitor: false)
        startKeyMonitor()
        startLifecycleObservers()
        startSessionResume()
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

    func openInNewTab(_ target: OpenTarget?, relativeTo parent: NSWindow? = nil) {
        let anchor = parent ?? activeSession?.attachedWindow ?? openSessions.first?.attachedWindow
        pendingOpens.append(PendingOpen(destination: target.map(PendingOpen.Destination.target), placement: .newTab(parent: anchor)))
        openSwiftUIWindow?()
        NSApp.activate()
    }

    func openInNewWindow(_ target: OpenTarget?) {
        pendingOpens.append(PendingOpen(destination: target.map(PendingOpen.Destination.target), placement: .newWindow))
        openSwiftUIWindow?()
        NSApp.activate()
    }

    func openFoldersInNewTab(_ urls: [URL], relativeTo parent: NSWindow? = nil) {
        let anchor = parent ?? activeSession?.attachedWindow ?? openSessions.first?.attachedWindow
        pendingOpens.append(PendingOpen(destination: .folders(urls), placement: .newTab(parent: anchor)))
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
                for session in self.openSessions {
                    session.commands.bumpLayoutRevision()
                }
            }
        })
    }

    private func cancelAllHeldKeys() {
        fallbackCommands.cancelHeldKeys()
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
                for source in self.folderRegistry.activeSources where source.unsavedCount > 0 {
                    source.retryUnsaved()
                }
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for session in self.openSessions {
                    session.saveSession()
                }
            }
        })
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for source in self.folderRegistry.activeSources {
                    source.flushSidecarWrites()
                }
                (self.activeSession ?? self.openSessions.first)?.saveSession()
                UserDefaults.standard.set(false, forKey: Self.runningKey)
            }
        })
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
        AppDelegate.onResumeSession = { [weak self] in
            guard let self, let last = sessions.lastFolder else { return }
            if let first = self.openSessions.first {
                first.open(last)
            } else {
                self.openInNewWindow(OpenTarget(folder: last))
            }
        }
        let shouldResume = DevHooks.environment["OXYS_OPEN"] == nil && Self.reopensLastFolder && quitCleanly && sessions.lastFolder != nil
        AppDelegate.attachModel(shouldResumeSession: shouldResume)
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
