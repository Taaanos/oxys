import AppKit
import Commands
import Library
import SwiftUI

/// The window's content: the empty state until a folder is open, then the folder.
/// An opened folder lands in Grid; Return, Space or a double-click opens the active photo in Loupe.
struct FolderView: View {
    let model: SessionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let folder = model.folder
        Group {
            switch folder.content {
            case .none:
                if let prompt = model.store.pendingRestorePrompt {
                    EmptyStateView(
                        kind: .restorePrompt(folderCount: prompt.folderCount, summary: prompt.summary),
                        openFolder: { model.commands.perform("file.open") },
                        restoreSession: { model.store.restorePendingSession(in: model) },
                        startFresh: { model.store.dismissPendingRestore() }
                    )
                } else {
                    EmptyStateView(kind: .welcome(keyHint: model.commands.keyText("file.open")),
                                   openFolder: { model.commands.perform("file.open") })
                }
            case .opening:
                EmptyStateView(kind: .opening, openFolder: {})
            case .empty(let hasSubfolderPhotos):
                EmptyStateView(kind: .empty(hasSubfolderPhotos: hasSubfolderPhotos),
                               openFolder: { model.commands.perform("file.open") },
                               chooseSubfolders: folder.folders.isEmpty ? nil : {
                                   model.presentSubfolderSelector(for: folder.folders, mode: .replaceOrTabs)
                               })
            case .failed(let reason):
                EmptyStateView(kind: .failed(reason: reason),
                               openFolder: { model.commands.perform("file.open") })
            case .photos:
                let mode = model.commands.mode
                let loupeActive = mode == .loupe
                let transition = model.modeTransition
                // The strip is layout under the picture, not a layer on it: the Loupe view's bounds shrink by the band.
                VStack(spacing: 0) {
                    ZStack {
                        LoupeScreen(model: model, active: loupeActive, keepsCanvasFrame: transition.keepsLoupeVisible)
                            .opacity(transition.keepsLoupeVisible ? 1 : 0)
                            .allowsHitTesting(loupeActive)
                            .accessibilityHidden(!loupeActive)
                        if mode == .compare { CompareScreen(model: model) }
                        if transition.isGridMounted {
                            GridScreen(controller: model.grid)
                                .opacity(transition.gridOpacity)
                                .allowsHitTesting(mode == .grid)
                                .accessibilityHidden(mode != .grid)
                                .animation(reduceMotion || !transition.animatesGridOpacity ? nil : .easeOut(duration: 0.12), value: transition.gridOpacity)
                        }
                        if case .ready(let snapshot) = model.similarity.state, folder.visible.isEmpty, mode != .compare {
                            EmptySimilarityView(
                                totalGroupCount: snapshot.groups.count,
                                skippedVideoCount: snapshot.skippedVideoCount,
                                hideResolved: snapshot.hideResolved,
                                isNearby: snapshot.matchMode != .anywhere,
                                canLoosen: snapshot.threshold.rawValue > 0.72,
                                showResolved: { model.similarity.setHideResolved(false) },
                                loosenThreshold: {
                                    let next = max(0.72, snapshot.threshold.rawValue - 0.06)
                                    model.similarity.setThreshold(SimilarityThreshold(next))
                                },
                                switchToAnywhere: { model.similarity.setMatchMode(.anywhere) },
                                exitSimilar: { model.commands.perform("view.exitSimilar") }
                            )
                            .simultaneousGesture(TapGesture().onEnded { model.releaseKeyboardFromFilterBar() })
                        } else if folder.visible.isEmpty, folder.filter.isNarrowing, !model.similarity.isShowingResults, mode != .compare {
                            EmptyFilterView(summary: folder.filter.summary) {
                                model.commands.perform("filter.clear")
                            }
                            .simultaneousGesture(TapGesture().onEnded { model.releaseKeyboardFromFilterBar() })
                        }
                    }
                    // With the chrome hidden the photo reclaims the titlebar strip unless the filter, similarity, or tab bar needs it.
                    .ignoresSafeArea(.container, edges: !model.toolbarVisible && !model.filterBarVisible && !model.similarityBarVisible && !model.isTabBarVisible ? .top : [])
                    .safeAreaBar(edge: .top, spacing: 0) {
                        if model.filterBarVisible || model.similarityBarVisible {
                            VStack(spacing: 0) {
                                if model.filterBarVisible { FilterBar(model: model) }
                                if model.filterBarVisible && model.similarityBarVisible { Divider() }
                                if model.similarityBarVisible { SimilarityBar(model: model) }
                            }
                        }
                    }
                    if model.filmStripVisible {
                        FilmStripView(controller: model.filmStrip)
                            .transition(reduceMotion ? .identity : .opacity)
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if !model.toolbarVisible && model.showStackingPopover {
                GlassEffectContainer {
                    StackingPopover { model.showStackingPopover = false }
                        .glassPlate(in: .rect(cornerRadius: 14), transition: reduceMotion ? .identity : .materialize)
                }
                .padding(.top, 12)
            }
            if !model.toolbarVisible && model.showSelectionSetPopover {
                GlassEffectContainer {
                    SelectionSetPopover(model: model) {
                        model.showSelectionSetPopover = false
                        model.releaseKeyboardFromFilterBar()
                    }
                    .glassPlate(in: .rect(cornerRadius: 14), transition: reduceMotion ? .identity : .materialize)
                }
                .padding(.top, 12)
            }
        }
        .overlay(alignment: .top) {
            if let banner = folder.banner {
                WriteBanner(banner: banner, unsaved: folder.unsavedCount, model: model)
            }
        }
        .inspector(isPresented: Binding(
            get: { model.inspectorVisible },
            set: { if model.inspectorVisible { model.setInspector($0) } })) {
            Group {
                if model.inspectorVisible {
                    InspectorView(model: model)
                }
            }
            .inspectorColumnWidth(min: 240, ideal: 280, max: 420)
        }
        .overlay(alignment: .bottomTrailing) {
            if model.autoAdvance, folder.content == .photos, model.commands.mode == .grid {
                GlassEffectContainer { AutoAdvanceBadge() }.padding(.horizontal, 12).padding(.bottom, 4).allowsHitTesting(false)
            }
        }
        .overlay { HUDView(hud: .shared) }
        .overlay {
            switch model.modalOverlay {
            case .none: EmptyView()
            case .cheatSheet: CheatSheetView(model: model)
            case .editorChooser:
                EditorChooserView(
                    editors: model.store.editors,
                    selectedIndex: model.editorChooserIndex,
                    onSelect: { model.chooseEditor(at: $0) },
                    onClose: { model.closeEditorChooser() }
                )
            case .selectBy: SelectByView(model: model)
            case .openChoice(let target, _): OpenChoiceView(model: model, target: target)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if model.airDrop.isShowing || model.extract.isShowing {
                VStack(alignment: .leading, spacing: 8) {
                    if model.airDrop.isShowing { AirDropPlate(job: model.airDrop) }
                    if model.extract.isShowing { ExtractPlate(job: model.extract) }
                }
                .padding(.leading, 12)
                .padding(.bottom, 44)
            }
        }
        // The panels materialize (D-03); with Reduce Motion they cut, both by their transition and by no animation.
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showCheatSheet)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showEditorChooser)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showSelectBy)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showOpenChoice)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.airDrop.isShowing)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.extract.isShowing)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: folder.banner != nil)
        .toolbar(id: "oxys.main") { ToolbarItems(model: model) }
        .toolbarVisibility(model.toolbarVisible ? .visible : .hidden, for: .windowToolbar)
        .background(WindowToolbarCollapser(hidden: !model.toolbarVisible,
                                           showsTitle: !folder.folders.isEmpty && folder.content != .none,
                                           folderURL: folder.folders.count == 1 ? folder.folder : nil,
                                           onWindow: { model.attachWindow($0) }))
        .navigationTitle(folder.displayTitle)
        .navigationSubtitle(Self.subtitle(folder, similarityState: model.similarity.state, selectedCount: model.activeSelectionCount))
        .focusedSceneValue(\.activeSession, model)
        .dropDestination(for: URL.self) { (urls: [URL], _: CGPoint) -> Bool in model.handleDrop(urls) }
        .sheet(item: Binding(
            get: { model.subfolderSelector },
            set: { if $0 == nil { model.dismissSubfolderSelector() } }
        )) { request in
            SubfolderSelectorSheet(model: model, request: request)
        }
    }

    static func subtitle(_ folder: FolderModel, similarityState: SimilaritySessionState, selectedCount: Int) -> String {
        guard let counts = TimelineSubtitle.Counts(
            folder: folder,
            similarityState: similarityState,
            selectedCount: selectedCount
        ) else { return "" }
        return TimelineSubtitle.format(counts)
    }
}

/// The toolbar (M-13): a mode picker, the inspector toggle and a filter placeholder (M-20). Customizable from the
/// toolbar's context menu; every item is also a command in the menu bar.
private struct ToolbarItems: CustomizableToolbarContent {
    let model: SessionModel

    /// The symbol the command table gives a command (D-10), so the toolbar and the menu show the same one.
    private func symbol(_ id: CommandID) -> String { model.commands.table[id]?.symbol ?? "questionmark" }

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "mode", placement: .principal) {
            Picker("Mode", selection: Binding(
                get: { model.commands.mode },
                set: { mode in
                    guard mode != model.commands.mode else { return }
                    let command: CommandID = switch mode {
                    case .grid: "view.grid"
                    case .loupe: "view.loupe"
                    case .compare: "compare.enter"
                    }
                    model.commands.perform(command)
                })) {
                Text("Grid").tag(ViewMode.grid)
                Text("Loupe").tag(ViewMode.loupe)
                Text("Compare").tag(ViewMode.compare)
            }
            .pickerStyle(.segmented)
            .help("Grid\(model.commands.hint("view.grid")), Loupe\(model.commands.hint("view.loupe")), or Compare\(model.commands.hint("compare.enter"))")
            .accessibilityLabel("View mode")
            .disabled(model.folder.content != .photos)
        }
        ToolbarSpacer(.flexible)
        // A Toggle with the button style: the system draws the on state on the glass, so the symbol does not have to.
        // The command still decides, so the menu item and the key stay the one way in.
        ToolbarItem(id: "filter") {
            // The table has the plain symbol; the filled one says that a filter is narrowing the folder.
            Toggle("Filter Bar", systemImage: model.folder.filter.isNarrowing ? "\(symbol("filter.bar")).fill" : symbol("filter.bar"),
                   isOn: Binding(
                    get: { model.filterBarVisible },
                    set: { on in
                        guard on != model.filterBarVisible else { return }
                        model.commands.perform("filter.bar")
                    }))
                .toggleStyle(.button)
                .help("Filter bar\(model.commands.hint("filter.bar"))")
                .disabled(model.folder.content != .photos)
        }
        ToolbarItem(id: "stacking") {
            Button {
                model.commands.perform("view.stackingOptions")
            } label: {
                Label("Stacking", systemImage: model.folder.isBurstGroupingEnabled ? "square.stack.fill" : "square.stack")
            }
            .help("Stacking (\(model.folder.stackRule.title))\(model.commands.hint("view.stackingOptions"))")
            .disabled(model.folder.content != .photos)
            .popover(isPresented: Binding(
                get: { model.toolbarVisible && model.showStackingPopover },
                set: { model.showStackingPopover = $0 }), arrowEdge: .bottom) {
                StackingPopover { model.showStackingPopover = false }
            }
        }
        ToolbarItem(id: "sets") {
            let active = model.activeSelectionSet
            let isFiltered = model.folder.filter.sets.contains(active)
            Button {
                model.commands.perform("cull.chooseSet")
            } label: {
                Label(active.name, systemImage: isFiltered ? "bookmark.fill" : "bookmark")
            }
            .help("Target set: \(active.name)\(model.commands.hint("cull.chooseSet"))")
            .disabled(model.folder.content != .photos)
            .popover(isPresented: Binding(
                get: { model.toolbarVisible && model.showSelectionSetPopover },
                set: {
                    model.showSelectionSetPopover = $0
                    if !$0 { model.releaseKeyboardFromFilterBar() }
                }
            ), arrowEdge: .bottom) {
                SelectionSetPopover(model: model) {
                    model.showSelectionSetPopover = false
                    model.releaseKeyboardFromFilterBar()
                }
            }
        }
        ToolbarItem(id: "similar") {
            Toggle(
                "Similar Photos",
                systemImage: model.similarity.isActive ? "photo.stack.fill" : symbol("view.findSimilar"),
                isOn: Binding(
                    get: { model.similarity.isActive },
                    set: { on in
                        guard on != model.similarity.isActive else { return }
                        model.commands.perform(on ? "view.findSimilar" : "view.exitSimilar")
                    }
                )
            )
            .toggleStyle(.button)
            .help("Find Similar Photos\(model.commands.hint("view.findSimilar"))")
            .disabled(model.folder.content != .photos)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(id: "inspector", placement: .primaryAction) {
            Toggle("Inspector", systemImage: symbol("info.inspector"), isOn: Binding(
                get: { model.inspectorVisible },
                set: { on in
                    guard on != model.inspectorVisible else { return }
                    model.commands.perform("info.inspector")
                }))
                .toggleStyle(.button)
                .help("Inspector\(model.commands.hint("info.inspector"))")
                .disabled(model.folder.content != .photos)
        }
    }
}

/// The non-modal notice for a read-only folder or a failed write. It never takes focus and never blocks a key.
private struct WriteBanner: View {
    let banner: FolderModel.Banner
    let unsaved: Int
    let model: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer {
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if case .writeFailed = banner {
                            Button("Retry") { model.folder.retryUnsaved() }
                        }
                        if showsSave {
                            Button("Save Decisions To…") { Task { await model.saveDecisionsElsewhere() } }
                        }
                        Button("Dismiss") { model.folder.dismissBanner() }
                    }
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            // Dark glass like the other notices on the photo, so the text keeps its contrast over any frame (D-01).
            .glassPlate(in: .rect(cornerRadius: 14), transition: reduceMotion ? .identity : .materialize)
        }
        .frame(maxWidth: 640)
        // The overlay sits below the toolbar; with the chrome hidden the safe area is empty and the inset is the same.
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message)
        .onAppear { announce() }
        .onChange(of: message) { announce() }
    }

    private var showsSave: Bool {
        if case .savedCopy = banner { return false }
        return true
    }

    /// The warning is a yellow triangle with a black mark, so it reads by shape and not by color alone.
    @ViewBuilder private var icon: some View {
        if case .savedCopy = banner {
            Image(systemName: "checkmark.circle").accessibilityHidden(true)
        } else {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, Plate.warning)
                .accessibilityHidden(true)
        }
    }

    private var message: String {
        switch banner {
        case .readOnly:
            "This folder is read-only. Your decisions are kept in memory; save them to another folder, then move the .xmp files next to the photos."
        case .writeFailed(let reason):
            "\(unsaved == 1 ? "1 decision isn’t" : "\(unsaved.formatted()) decisions aren’t") saved: \(reason). Kept in memory."
        case .savedCopy(let folder, let count):
            "Saved \(count == 1 ? "1 sidecar" : "\(count.formatted()) sidecars") to \(folder.lastPathComponent). Move them next to the photos to reunite them."
        }
    }

    private func announce() {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// Collapses the window's toolbar strip itself and bridges window title visibility and document proxy URL without
/// changing SwiftUI view identity. `.toolbarVisibility(.hidden)` hides the items, but in full screen AppKit keeps the
/// strip's height reserved, so the photo would sit under an empty band instead of reclaiming it.
private struct WindowToolbarCollapser: NSViewRepresentable {
    let hidden: Bool
    let showsTitle: Bool
    let folderURL: URL?
    let onWindow: @MainActor (NSWindow) -> Void

    @MainActor
    final class HostView: NSView {
        var onWindow: (@MainActor (NSWindow) -> Void)?
        private var sync = WindowChromeSync()
        private var pendingPlan: WindowChromeSync.ApplyPlan?
        private var syncScheduled = false
        private var windowObservers: [NSObjectProtocol] = []
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observedWindow else { return }
            removeObservers()
            observedWindow = window
            guard let window else {
                handle(.detach)
                return
            }
            installObservers(for: window)
            onWindow?(window)
            handle(.attach(isFullScreen: window.styleMask.contains(.fullScreen)))
        }

        func updateDesired(_ state: WindowChromeState) {
            handle(.updateDesired(state))
        }

        func detach() {
            removeObservers()
            observedWindow = nil
            handle(.detach)
        }

        private func installObservers(for window: NSWindow) {
            let center = NotificationCenter.default
            let transitions: [(Notification.Name, WindowChromeSync.Event)] = [
                (NSWindow.willEnterFullScreenNotification, .willEnterFullScreen),
                (NSWindow.didEnterFullScreenNotification, .didEnterFullScreen),
                (NSWindow.willExitFullScreenNotification, .willExitFullScreen),
                (NSWindow.didExitFullScreenNotification, .didExitFullScreen),
            ]
            windowObservers = transitions.map { name, event in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handle(event)
                    }
                }
            }
        }

        private func removeObservers() {
            let center = NotificationCenter.default
            for observer in windowObservers {
                center.removeObserver(observer)
            }
            windowObservers.removeAll()
        }

        private func handle(_ event: WindowChromeSync.Event) {
            switch event {
            case .detach, .willEnterFullScreen, .willExitFullScreen:
                pendingPlan = nil
            case .attach, .updateDesired, .didEnterFullScreen, .didExitFullScreen:
                break
            }
            guard let plan = sync.handle(event) else { return }
            pendingPlan = pendingPlan?.merged(with: plan) ?? plan
            guard !syncScheduled else { return }
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.flushPendingPlan()
            }
        }

        private func flushPendingPlan() {
            syncScheduled = false
            guard let plan = pendingPlan, let window = self.window else { return }
            pendingPlan = nil
            onWindow?(window)
            if let toolbarVisible = plan.toolbarVisible, let toolbar = window.toolbar, toolbar.isVisible != toolbarVisible {
                toolbar.isVisible = toolbarVisible
            }
            let visibility: NSWindow.TitleVisibility = plan.showsTitle ? .visible : .hidden
            if window.titleVisibility != visibility {
                window.titleVisibility = visibility
            }
            if window.representedURL != plan.representedURL {
                window.representedURL = plan.representedURL
            }
        }
    }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.onWindow = onWindow
        view.updateDesired(WindowChromeState(toolbarHidden: hidden, showsTitle: showsTitle, representedURL: folderURL))
    }

    static func dismantleNSView(_ view: HostView, coordinator: ()) {
        view.detach()
    }
}
