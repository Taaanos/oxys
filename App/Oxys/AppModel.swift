import Canvas
import AppKit
import Commands
import Imaging
import Library
import Metadata
import Observation
import Sidecar
import SwiftUI

/// Bridges AppKit lifecycle, Finder document opens, macOS Services, and quit confirmation into `AppModel`.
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

/// App-wide state: the open folder and the Open Recent list.
@MainActor @Observable
final class AppModel {
    let folder = FolderModel()
    let loupe = LoupeController()
    let grid: GridController
    let compare: CompareController
    let filmStrip: FilmStripController
    let commands: CommandCenter
    /// The keymap file and its editor (V-14). Settings → Keys edits through it.
    let keymapStore = KeymapStore()
    /// What Settings → Keys is doing: the key being recorded, and the note on the row that was edited.
    let keysModel: KeysModel
    /// Focus mode (V-24, `⇥`): hides every panel but the RAW badge and the decision, on top of each panel's saved state, so `⇥` again restores the layout. Not remembered across launches. The pointer at the top edge brings nothing back (M-13).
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
    /// At most one modal overlay (Command Bar, Editor Chooser, or Select By) may be open at a time, carrying only its own state.
    enum ModalOverlay: Equatable {
        case none
        case cheatSheet(search: String = "", selectedID: CommandID? = nil)
        case editorChooser(index: Int)
        case selectBy(criteria: SelectionCriteria = SelectionCriteria())
    }

    /// Keyboard focus inside the inspector sidebar: when active it always names a concrete row ID; when inactive
    /// it remembers the last focused row for restoration.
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

    private(set) var modalOverlay: ModalOverlay = .none
    /// The `⌘K` Command Bar (M-23).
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
    /// External editors (V-12) and the `⌥⌘E` chooser.
    let editors = EditorStore()
    var showEditorChooser: Bool { if case .editorChooser = modalOverlay { true } else { false } }
    var editorChooserIndex: Int { if case .editorChooser(let index) = modalOverlay { index } else { 0 } }
    /// `⌥⌘A` Select by Rating or Label overlay.
    var showSelectBy: Bool { if case .selectBy = modalOverlay { true } else { false } }
    var selectByCriteria: SelectionCriteria { if case .selectBy(let criteria) = modalOverlay { criteria } else { SelectionCriteria() } }
    /// Extract embedded JPEGs (V-13).
    let extract = ExtractJob()
    /// Auto-advance (V-11): rating, label and reject keys move to the next photo, and `⇧` turns that around.
    /// Set by `A` and by Settings → General; remembered across launches, off by default.
    var autoAdvance = UserDefaults.standard.bool(forKey: "autoAdvance") {
        didSet { if autoAdvance != UserDefaults.standard.bool(forKey: "autoAdvance") { UserDefaults.standard.set(autoAdvance, forKey: "autoAdvance") } }
    }
    /// The inspector sidebar (⌥⌘I), remembered across launches. Hidden by focus mode.
    private(set) var showInspector = UserDefaults.standard.bool(forKey: "showInspector")
    /// The film strip under the picture in Loupe (V-20, `⌥⌘F`), remembered across launches, off at first launch. Hidden by focus mode.
    private(set) var showFilmStrip = UserDefaults.standard.bool(forKey: "showFilmStrip")
    /// Whether the strip is on screen: Loupe only, and not while focus mode hides it.
    var filmStripVisible: Bool { focus.isVisible(.filmStrip, saved: showFilmStrip) && commands.mode == .loupe && folder.content == .photos }
    /// True after "Move Focus to Inspector" until `Esc`: `⇥`, `⇧⇥`, `↑` and `↓` walk the inspector's rows and
    /// `⌘C` copies the focused one. Driven by our own key handling, not SwiftUI focus, which cannot take the
    /// keyboard from the image view.
    private(set) var inspectorFocus: InspectorFocus = .inactive()
    var inspectorActive: Bool { if case .active = inspectorFocus { true } else { false } }
    var inspectorFocusID: String? { if case .active(let id) = inspectorFocus { id } else { nil } }
    /// The inspector's rows in order, kept up to date by the view.
    var inspectorRows: [(id: String, label: String, value: String)] = []
    var inspectorValue: String? {
        guard case .active(let id) = inspectorFocus else { return nil }
        return inspectorRows.first { $0.id == id }?.value
    }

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
        return CheatSheet.search(sections: sections, query: cheatSearch)
    }

    func openCheatSheet() {
        let initial = cheatSections.flatMap(\.entries).first(where: \.isEnabled)?.id
        modalOverlay = .cheatSheet(search: "", selectedID: initial)
    }

    func closeCheatSheet() {
        guard case .cheatSheet = modalOverlay else { return }
        modalOverlay = .none
        NSApp.keyWindow?.makeFirstResponder(nil)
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

    func updateSelectBy(_ transform: (inout SelectionCriteria) -> Void) {
        guard case .selectBy(var criteria) = modalOverlay else { return }
        transform(&criteria)
        modalOverlay = .selectBy(criteria: criteria)
        if criteria.isEmpty { folder.selectNone() } else { folder.select(matching: criteria) }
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

    /// Keys while the Command Bar is up: `Esc` or the key of "Command Bar" (`⌘K`) closes it;
    /// `↑`/`↓` step across enabled commands; `↵` runs the selected command; typing goes to the search field.
    private func cheatSheetKey(_ input: KeyInput) -> Bool {
        if commands.keymap.command(for: input, mode: commands.mode) == "help.cheatsheet" {
            // `⌘K` always toggles closed; bare `?` closes when the search field is empty, otherwise types into it.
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
            let isEditing = (NSApp.keyWindow?.firstResponder as? NSTextView).map { $0.isEditable || $0.isFieldEditor } ?? false
            return !isEditing
        }
    }

    /// Keys while the editor chooser is up.
    private func editorChooserKey(_ input: KeyInput, currentIndex: Int) -> Bool {
        if input.modifiers.contains(.command) { return false }
        let code = input.keyCode
        let list = editors.editors
        func move(_ step: Int) {
            guard !list.isEmpty else { return }
            var i = currentIndex
            for _ in list {
                i = (i + step + list.count) % list.count
                if editors.isInstalled(list[i]) { modalOverlay = .editorChooser(index: i); return }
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

    /// Keys while the `⌥⌘A` Select By overlay is up. Uses physical key codes so it works under non-Latin layouts.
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
            if code == 78 { toggleLabel(.unlabeled) } // Keypad minus
        }
        return true
    }

    /// Opens the selection in the chooser's `index`th editor, then closes the chooser. A missing editor does nothing.
    func chooseEditor(at index: Int) {
        let list = editors.editors
        guard list.indices.contains(index), editors.isInstalled(list[index]) else { return }
        closeEditorChooser()
        edit(in: list[index])
    }

    /// Flushes the sidecar writes, so the editor reads the newest values, then opens the selection (or the active
    /// photo) in one call. A RAW+JPEG pair opens its RAW: the frame's own URL (V-10).
    func edit(in editor: ExternalEditor) {
        let urls = folder.cullTargets
        guard !urls.isEmpty else { return }
        folder.flushSidecarWrites()
        let count = urls.count
        editors.open(urls, in: editor) { [unowned self] error in
            announce(error ?? (count == 1 ? "Opened 1 file in \(editor.name)" : "Opened \(count.formatted()) files in \(editor.name)"))
        }
    }

    /// `⇧⌘E`: asks for a folder and a format, then writes each selected RAW there in the background: its largest
    /// embedded JPEG, or the RAW developed to a JPEG or a HEIC (V-21). A RAW+JPEG pair uses its RAW. JPEG and HEIC
    /// originals are skipped and listed in the summary. The folder cannot be one that holds the photos.
    func exportPhotos() {
        let sources = folder.cullTargets
        guard !sources.isEmpty, !extract.isRunning else { return }
        let defaults = UserDefaults.standard
        // The sidecar's rating and label go into the file's XMP. A DNG's own XMP is used when it has no sidecar.
        let wanted = Set(sources)
        let sidecars = Dictionary(folder.photos.compactMap { p in wanted.contains(p.url) ? p.sidecar.file.map { (p.url, $0) } : nil },
                                  uniquingKeysWith: { first, _ in first })
        let picker = ExportPanel(sources: sources, sidecars: sidecars, remembered: defaults.string(forKey: "exportFormat"),
                                 rememberedRemovePrivate: defaults.bool(forKey: "exportRemovePrivate"))
        guard let selection = picker.run(lastFolder: defaults.string(forKey: "extractFolder")) else { return }
        defaults.set(selection.destination.path, forKey: "extractFolder")
        defaults.set(selection.format.rawValue, forKey: "exportFormat")
        defaults.set(selection.removePrivate, forKey: "exportRemovePrivate")
        let noun = ExtractJob.noun(selection.format, plural: sources.count != 1)
        announce(sources.count == 1 ? "Exporting 1 \(noun)" : "Exporting \(sources.count.formatted()) \(noun)")
        // A queued rating must be in its sidecar before the sidecar is read.
        folder.flushSidecarWrites()
        extract.start(sources, into: selection.destination, format: selection.format, exactBytes: defaults.bool(forKey: "extractExactBytes"),
                      sizing: selection.sizing, sidecars: sidecars, removePrivate: selection.removePrivate) { [unowned self] summary in
            announce(summary)
        }
    }

    @ObservationIgnored private var contextMenu: PhotoContextMenu?
    @ObservationIgnored private let dragSource = PhotoDragSource()

    /// Photo URLs targeted by Copy Originals (`⌘C` / context menu): selection in Grid, active photo in Loupe/Compare.
    var copyTargetPhotos: [URL] {
        switch commands.mode {
        case .grid: folder.cullTargets
        case .loupe: folder.currentURL.map { [$0] } ?? []
        case .compare: (compare.pair?.activeURL ?? folder.currentURL).map { [$0] } ?? []
        }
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
        let cached: CGImage? =
            grid.cachedThumbnail(for: photo)
            ?? filmStrip.cachedThumbnail(for: photo)
            ?? FrameLoader.sharedThumbnails.thumbnail(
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

    /// The photo(s) preserved by "Reject Rest of Burst": the selection in Grid (so selected keepers are never rejected),
    /// the active side in Compare, and the current photo in Loupe.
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

    /// Keys while the inspector is active; true when consumed.
    func inspectorKey(code: UInt16, shift: Bool, option: Bool) -> Bool {
        // `⌥↑` and `⌥↓` walk the rows whenever the inspector is open, like chat apps' message navigation.
        // They take over Loupe's pan keys then; `⌥⇧` still pans a whole view.
        if option, !shift, inspectorVisible, commands.mode != .compare,
           code == PhysicalKey.upArrow.rawValue || code == PhysicalKey.downArrow.rawValue {
            let step = code == PhysicalKey.downArrow.rawValue ? 1 : -1
            // A first press lands on the first or last row, as `moveInspectorFocus` does with no row focused.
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

    private func announce(_ phrase: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// Whether Loupe auto-shows the compact stack mini-filmstrip when the full Film Strip is hidden.
    private(set) var showBurstStrip = BurstSettings.showBurstStrip
    /// Live stacking popover (`⌥B`), shared across Grid, Loupe, and Compare.
    var showStackingPopover = false

    /// The filter and sort bar (`\`, M-20). Hiding it keeps the filter; the subtitle still says what is shown.
    private(set) var showFilterBar = false
    /// Bumped by ⌘F; the bar focuses its search field when it changes.
    private(set) var findRequest = 0
    private(set) var recentFolders: [URL] = NSDocumentController.shared.recentDocumentURLs

    /// The sidecar naming style chosen in Settings (`name.xmp` until changed).
    static var configuredNaming: SidecarNaming {
        SidecarNaming(rawValue: UserDefaults.standard.string(forKey: "sidecarNaming") ?? "") ?? .stem
    }

    /// Settings → General: a RAW and its camera JPEG are one frame (on until switched off).
    static var pairsRawAndJpeg: Bool {
        UserDefaults.standard.object(forKey: "pairRawJpeg") as? Bool ?? true
    }

    init() {
        commands = CommandCenter(folder: folder, keymap: keymapStore.resolved)
        keymapStore.onChange = { [commands] in commands.applyKeymap($0) }
        keysModel = KeysModel(store: keymapStore, center: commands)
        grid = GridController(folder: folder, loupe: loupe)
        compare = CompareController(folder: folder, loupe: loupe)
        filmStrip = FilmStripController(folder: folder)
        loupe.compareCanvases = { [compare] in compare.canvases }
        loupe.compareExifLoaded = { [compare] in compare.anyExifLoaded }
        loupe.onLensCorrectionChange = { [compare] in compare.lensCorrectionChanged() }
        grid.onOpen = { [unowned self] in commands.mode = .loupe }
        grid.onContextMenu = { [unowned self] url in photoContextMenu(clicking: url, inGrid: true) }
        grid.onBeginDrag = { [unowned self] urls, event, view in beginPhotoDrag(targets: urls, event: event, in: view) }
        filmStrip.onContextMenu = { [unowned self] url in photoContextMenu(clicking: url, inGrid: false) }
        filmStrip.onBeginDrag = { [unowned self] url, event, view in beginPhotoDrag(targets: [url], event: event, in: view) }
        commands.register("file.open") { [unowned self] _ in chooseFolder() }
        commands.register("file.reload") { [unowned self] _ in folder.reload() }
        commands.register("file.saveDecisions", isAvailable: { [unowned self] in folder.unsavedCount > 0 }) { [unowned self] _ in
            Task { _ = await saveDecisionsElsewhere() }
        }
        AppDelegate.confirmQuit = { [unowned self] in confirmQuit() }
        AppDelegate.onHandleReopen = { [unowned self] flag in handleDockReopen(hasVisibleWindows: flag) }
        // Settings (M-22): the sidecar naming style applies at once. Existing sidecars are never renamed (M-22/Q1).
        folder.sidecarNaming = Self.configuredNaming
        folder.pairsRawAndJpeg = Self.pairsRawAndJpeg
        folder.stackRule = BurstSettings.configuredRule
        folder.burstExpansion = BurstExpansionState(defaultMode: BurstSettings.defaultExpansionMode)
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [unowned self, folder] _ in
            MainActor.assumeIsolated {
                let auto = UserDefaults.standard.bool(forKey: "autoAdvance")
                if autoAdvance != auto { autoAdvance = auto }
                let naming = AppModel.configuredNaming
                if folder.sidecarNaming != naming { folder.sidecarNaming = naming }
                // Pairing changes what the list is made of, so the open folder is read again (V-10/Q4).
                let pairing = AppModel.pairsRawAndJpeg
                if folder.pairsRawAndJpeg != pairing { folder.pairsRawAndJpeg = pairing; folder.flushSidecarWrites(); folder.reload() }
                let rule = BurstSettings.configuredRule
                if folder.stackRule != rule { folder.stackRule = rule }
            }
        }
        // A card that was reseated or a share that came back: try the failed writes again when the app returns.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [folder] _ in
            MainActor.assumeIsolated { if folder.unsavedCount > 0 { folder.retryUnsaved() } }
        }
        for (id, step) in [("nav.next", FolderModel.Step.next), ("nav.previous", .previous),
                           ("nav.first", .first), ("nav.last", .last)] {
            // Grid has no canvas to time a frame on; Loupe's navigate also starts the key-to-frame interval.
            // In Compare the arrows step the active side (V-08).
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in
                switch commands.mode {
                case .grid: folder.moveInGrid(step)
                case .loupe: loupe.navigate(step, folder: folder)
                case .compare: compare.step(step)
                }
            }
        }
        commands.register("nav.up") { [unowned self] _ in grid.move(.up) }
        commands.register("nav.down") { [unowned self] _ in grid.move(.down) }
        for (id, direction) in [("nav.burstNext", 1), ("nav.burstPrevious", -1)] {
            commands.register(CommandID(rawValue: id),
                              isAvailable: { [unowned self] in folder.isBurstGroupingEnabled && folder.filter.sortKey == .captureTime }) { [unowned self] _ in
                switch commands.mode {
                case .grid: folder.moveBurstInGrid(direction: direction)
                case .loupe: loupe.navigateBurst(direction: direction, folder: folder)
                case .compare: compare.stepBurst(direction: direction)
                }
            }
        }
        commands.register("view.burstGrouping", isOn: { [unowned self] in folder.isBurstGroupingEnabled }) { [unowned self] _ in
            let next = BurstSettings.toggle()
            folder.stackRule = next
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
        commands.register("cull.rejectBurstRest", isAvailable: { [unowned self] in
            burstKeepTargets.contains { folder.burstMember(for: $0) != nil }
        }) { [unowned self] _ in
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
        registerSelection()
        commands.register("file.reveal", isAvailable: { [unowned self] in !folder.cullTargets.isEmpty }) { [unowned self] _ in
            let urls = folder.revealURLs   // a RAW+JPEG pair reveals both files (V-10)
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            announce(urls.count == 1 ? "Revealed 1 file in Finder" : "Revealed \(urls.count.formatted()) files in Finder")
        }
        commands.register("file.copyOriginals", isAvailable: { [unowned self] in !copyTargetPhotos.isEmpty }) { [unowned self] _ in
            copyOriginals()
        }
        commands.register("file.copyPath", isAvailable: { [unowned self] in !folder.cullTargets.isEmpty }) { [unowned self] _ in
            let paths = folder.cullTargets.map(\.path)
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
            }
        }
        // Edit (V-12): `⌘E` opens in the default editor, `⌥⌘E` asks which.
        commands.register("file.edit", isAvailable: { [unowned self] in !folder.cullTargets.isEmpty && editors.defaultEditor != nil },
                          title: { [unowned self] in editors.defaultEditor.map { "Edit in \($0.name)" } ?? "Edit in External Editor" }) { [unowned self] _ in
            if let editor = editors.defaultEditor { edit(in: editor) }
        }
        commands.register("file.editIn", isAvailable: { [unowned self] in !folder.cullTargets.isEmpty && editors.defaultEditor != nil }) { [unowned self] _ in
            let list = editors.editors
            let index = editors.defaultEditor.flatMap { d in list.firstIndex { $0.id == d.id } } ?? 0
            modalOverlay = .editorChooser(index: index)
        }
        // Export (V-13, V-21): `⇧⌘E` picks a folder and a format and starts; `⌘.` cancels a running job, or closes its summary.
        commands.register("file.extract", isAvailable: { [unowned self] in !folder.cullTargets.isEmpty && !extract.isRunning }) { [unowned self] _ in
            exportPhotos()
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
        commands.keyActivity = { [unowned self] in if filmStripVisible { filmStrip.keyPressed() } }
        commands.register("view.loupe") { [unowned self] _ in commands.mode = .loupe }
        commands.register("view.grid") { [unowned self] _ in commands.mode = .grid }
        commands.register("view.chrome", title: { [unowned self] in toolbarVisible ? "Hide Toolbar" : "Show Toolbar" }) { [unowned self] _ in
            panelKey(.toolbar, saved: showToolbar, toggle: { setToolbar(!showToolbar) }, turnOn: { setToolbar(true) })
        }
        commands.register("view.focus", title: { [unowned self] in focus.isOn ? "Exit Focus Mode" : "Enter Focus Mode" }) { [unowned self] _ in
            toggleFocus()
        }
        commands.register("view.fullscreen", title: {
            NSApp.keyWindow?.styleMask.contains(.fullScreen) == true ? "Exit Full Screen" : "Enter Full Screen"
        }) { _ in NSApp.keyWindow?.toggleFullScreen(nil) }
        // Compare (V-08). Entering makes the pair first, so a refusal (fewer than two photos) leaves the mode alone.
        commands.register("compare.enter") { [unowned self] _ in
            if compare.begin(from: commands.mode) { commands.mode = .compare }
        }
        commands.register("compare.switchSide") { [unowned self] _ in compare.switchSide() }
        commands.register("compare.swap") { [unowned self] _ in compare.swap() }
        commands.register("compare.advance") { [unowned self] _ in compare.advance() }
        commands.register("grid.smaller") { [unowned self] _ in grid.resize(by: -1) }
        commands.register("grid.larger") { [unowned self] _ in grid.resize(by: 1) }
        // Zoom, pan and RAW work in Compare too (V-09): they act on the active pane, and the other follows while linked.
        commands.register("zoom.toggle", isOn: { [unowned self] in activeZoomInfo?.isActualSize == true }) { [unowned self] _ in
            if commands.mode == .compare { compare.toggleZoom() } else { loupe.toggleZoom() }
        }
        commands.register("zoom.actual") { [unowned self] _ in
            if commands.mode == .compare { compare.setZoom(.actual) } else { loupe.setZoom(.actual) }
        }
        commands.register("zoom.fit") { [unowned self] _ in
            if commands.mode == .compare { compare.setZoom(.fit) } else { loupe.setZoom(.fit) }
        }
        commands.register("zoom.in") { [unowned self] _ in
            if commands.mode == .compare { compare.stepZoom(.in) } else { loupe.stepZoom(.in) }
        }
        commands.register("zoom.out") { [unowned self] _ in
            if commands.mode == .compare { compare.stepZoom(.out) } else { loupe.stepZoom(.out) }
        }
        commands.register("zoom.link", isOn: { [unowned self] in compare.linked }) { [unowned self] _ in compare.toggleLink() }
        commands.register("zoom.raw", isOn: { [unowned self] in commands.mode == .compare ? compare.anyDeveloped : loupe.developState != .preview },
                          isAvailable: { [unowned self] in loupe.canDevelop }) { [unowned self] _ in
            if commands.mode == .compare { compare.toggleRaw() } else { loupe.toggleRaw() }
        }
        commands.register("zoom.rawAlways", isOn: { [unowned self] in loupe.rawMode == .always },
                          isAvailable: { [unowned self] in loupe.canDevelop }) { [unowned self] _ in
            loupe.toggleAlwaysRaw()
        }
        commands.register("zoom.lensCorrection", isOn: { LoupeController.lensCorrection },
                          isAvailable: { [unowned self] in loupe.canDevelop }) { [unowned self] _ in
            guard loupe.canDevelop else { return }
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
        commands.register("overlay.peaking", isOn: { [unowned self] in loupe.peakingOn }) { [unowned self] _ in
            loupe.togglePeaking()
        }
        commands.register("overlay.peakingEdges", isOn: { [unowned self] in loupe.peakingOn && loupe.peakingMode == .edges }) { [unowned self] _ in
            loupe.setPeakingMode(.edges)
        }
        commands.register("overlay.peakingDetail", isOn: { [unowned self] in loupe.peakingOn && loupe.peakingMode == .fineDetail }) { [unowned self] _ in
            loupe.setPeakingMode(.fineDetail)
        }
        commands.register("overlay.peakingMode") { [unowned self] _ in
            loupe.switchPeakingMode()
        }
        commands.register("overlay.highlights", isOn: { [unowned self] in loupe.highlightsOn }) { [unowned self] _ in
            loupe.toggleHighlights()
        }
        commands.register("overlay.shadows", isOn: { [unowned self] in loupe.shadowsOn }) { [unowned self] _ in
            loupe.toggleShadows()
        }
        commands.register("overlay.clippingThresholds") { [unowned self] _ in
            loupe.toggleClippingPopover()
        }
        commands.register("overlay.focusPoints", isOn: { [unowned self] in loupe.focusPointsOn }) { [unowned self] phase in
            loupe.toggleFocusPoints(isReleaseHold: phase == .releaseHold)
        }
        // In focus mode `I` first shows the info alone (turning it on if it was off), then cycles as usual.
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
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in
                if commands.mode == .compare { compare.pan(direction, page: page) } else { loupe.pan(direction, page: page) }
            }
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
                // Grid acts on the whole selection when there is one (G-5); Loupe and Compare on the active photo.
                // In Compare that is the active side's, and `⇧` moves that side on, not the folder's cursor (V-08).
                // With auto-advance on, `⇧` is the opposite: apply and stay (V-11/Q1).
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
        commands.start()
        // Decisions are written as they are made; this waits for the last ones to land before the process exits.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [unowned self] _ in
            MainActor.assumeIsolated {
                folder.flushSidecarWrites()
                saveSession()
                UserDefaults.standard.set(false, forKey: Self.runningKey)
            }
        }
        // Developer hook, like OXYS_REPORT_LAUNCH: open a folder at launch for scripted checks.
        #if OXYS_DEV_HOOKS
        if let path = DevHooks.environment["OXYS_OPEN"] {
            if KeysSelfTest.enabled { KeysSelfTest.start(model: self, folder: URL(fileURLWithPath: path)) }
            else if PerfBench.scenario != nil { PerfBench.start(model: self, folder: URL(fileURLWithPath: path)) } else { open(URL(fileURLWithPath: path)) }
        }
        #endif
        startSessionResume()
    }

    // MARK: filter and sort (M-20)

    func setFilterBar(_ on: Bool) { showFilterBar = on }

    private func registerFilter() {
        commands.register("filter.bar", title: { [unowned self] in filterBarVisible ? "Hide Filter Bar" : "Show Filter Bar" }) { [unowned self] _ in
            panelKey(.filterBar, saved: showFilterBar, toggle: {
                showFilterBar.toggle()
                if !showFilterBar { NSApp.keyWindow?.makeFirstResponder(nil) }
            }, turnOn: { showFilterBar = true })
        }
        commands.register("filter.enabled", isOn: { [unowned self] in folder.filter.isOn }) { [unowned self] _ in
            folder.toggleFilter()
            announceFilter(folder.filter.isOn ? "Filter on" : "Filter off", hud: true)
            releaseKeyboardFromFilterBar()
        }
        commands.register("filter.find") { [unowned self] _ in
            showFilterBar = true
            focus.reveal(.filterBar)
            findRequest += 1
        }
        commands.register("filter.clear", isAvailable: { [unowned self] in folder.filter.hasCriteria }) { [unowned self] _ in
            folder.updateFilter { $0.setMinimumStars(0); $0.labels = []; $0.noLabel = false; $0.rejects = .showAll; $0.search = "" }
            announceFilter("Filter cleared", hud: true)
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
        commands.register("filter.sort.time", isOn: { [unowned self] in folder.filter.sortKey == .captureTime }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .captureTime }
        }
        commands.register("filter.sort.name", isOn: { [unowned self] in folder.filter.sortKey == .filename }) { [unowned self] _ in
            setFilter(hud: true) { $0.sortKey = .filename }
        }
        commands.register("filter.sort.reverse", isOn: { [unowned self] in !folder.filter.ascending }) { [unowned self] _ in
            setFilter(hud: true) { $0.ascending.toggle() }
        }
    }

    /// Changes the filter and says what is showing now. Turns filtering on, so a key never seems to do nothing.
    func setFilter(hud: Bool = false, _ change: (inout PhotoFilter) -> Void) {
        folder.updateFilter { change(&$0); $0.isOn = true }
        announceFilter(nil, hud: hud)
        releaseKeyboardFromFilterBar()
    }

    /// A click on the bar's stars, labels or pickers must not leave the keyboard in the search field: the keys belong
    /// to the photo unless `⌘F` or a click in the field asked. Runs after SwiftUI has moved focus.
    func releaseKeyboardFromFilterBar() {
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return }
            window.makeFirstResponder(nil)
        }
    }

    private func announceFilter(_ lead: String?, hud: Bool = false) {
        let shown = folder.visible.count, total = folder.photos.count
        let state = folder.filter.isNarrowing ? "\(shown.formatted()) of \(total.formatted()) shown, \(folder.filter.summary)" : "\(total.formatted()) shown"
        let phrase = [lead, state].compactMap { $0 }.joined(separator: ". ")
        announce(phrase)
        if hud { HUD.shared.show(phrase) }
    }

    // MARK: selection (M-19)

    private func registerSelection() {
        commands.register("select.all") { [unowned self] _ in folder.selectAll(); announceSelection() }
        commands.register("select.none", isAvailable: { [unowned self] in !folder.selection.isEmpty }) { [unowned self] _ in
            folder.selectNone(); announceSelection()
        }
        commands.register("select.cancel", isAvailable: { [unowned self] in !folder.selection.isEmpty }) { [unowned self] _ in
            folder.selectNone(); announceSelection()
        }
        commands.register("select.invert") { [unowned self] _ in folder.invertSelection(); announceSelection() }
        commands.register("select.deselectActive", isAvailable: { [unowned self] in
            folder.currentURL.map(folder.selection.contains) == true
        }) { [unowned self] _ in folder.deselectCurrent(); announceSelection() }
        commands.register("select.by") { [unowned self] _ in toggleSelectBy() }
        for (id, move) in [("select.extendNext", GridGeometry.Move.right), ("select.extendPrevious", .left),
                           ("select.extendUp", .up), ("select.extendDown", .down)] {
            commands.register(CommandID(rawValue: id)) { [unowned self] _ in grid.extend(move) }
        }
    }

    /// Grid announces its own changes; Loupe has no list, so say it here.
    private func announceSelection() {
        guard commands.mode != .grid else { return }
        let count = folder.selection.count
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

    /// The zoom on screen that `Z` and the menu check mark speak of: the active pane's in Compare.
    private var activeZoomInfo: ZoomInfo? {
        guard commands.mode == .compare else { return loupe.zoomInfo }
        return compare.pair.flatMap { compare.pane($0.active).zoomInfo }
    }

    /// `⇥`, in every mode. Moving the pointer to the top edge does nothing, so a pointer that drifts there cannot shift the canvas while the photographer judges a frame.
    func toggleFocus() {
        focus.toggle()
        // A search field the bar had focused must not keep the keys once the bar is gone.
        if focus.isOn, showFilterBar { NSApp.keyWindow?.makeFirstResponder(nil) }
        if focus.isOn { deactivateInspector() }
    }

    /// A panel's own key (V-24). `FocusMode` decides whether it toggles the saved state, shows a hidden panel, or turns on one that was saved off.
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

    var openSwiftUIMainWindow: (() -> Void)?
    @ObservationIgnored private weak var mainWindow: NSWindow?
    @ObservationIgnored private var mainWindowObservers: [Any] = []
    @ObservationIgnored private var windowLifecycle = MainWindowLifecycle()

    func openMainWindow() {
        presentMainWindow(activateApp: true)
    }

    func handleDockReopen(hasVisibleWindows: Bool) -> Bool {
        reconcileWindowLifecycle()
        switch windowLifecycle.actionForDockReopen(hasVisibleWindows: hasVisibleWindows) {
        case .useSystemDefault:
            return true
        case .focusExisting, .openNewWindow:
            presentMainWindow(activateApp: true)
            return false
        }
    }

    private func syncMainWindowOpen() {
        let open = windowLifecycle.isWindowOpen
        if commands.mainWindowOpen != open {
            commands.mainWindowOpen = open
        }
    }

    private func reconcileWindowLifecycle() {
        guard let window = mainWindow else {
            if case .open = windowLifecycle.state {
                windowLifecycle.willClose()
                syncMainWindowOpen()
            } else if case .miniaturized = windowLifecycle.state {
                windowLifecycle.willClose()
                syncMainWindowOpen()
            }
            return
        }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if window.isMiniaturized {
            if windowLifecycle.state != .miniaturized {
                windowLifecycle.didMiniaturize()
            }
        } else if windowLifecycle.state == .miniaturized {
            windowLifecycle.didDeminiaturize(isFullScreen: isFullScreen)
        } else if case .open(let wasFullScreen) = windowLifecycle.state, wasFullScreen != isFullScreen {
            if isFullScreen {
                windowLifecycle.didEnterFullScreen()
            } else {
                windowLifecycle.didExitFullScreen()
            }
        }
    }

    private func presentMainWindow(activateApp: Bool) {
        reconcileWindowLifecycle()
        switch windowLifecycle.actionForPresent() {
        case .awaitInitialWindow:
            if activateApp { NSApp.activate() }
        case .focusExisting:
            if let window = mainWindow {
                if activateApp {
                    if NSApp.isHidden { NSApp.unhide(nil) }
                    NSApp.activate()
                }
                window.makeKeyAndOrderFront(nil)
            }
        case .deminiaturizeAndFocus:
            if let window = mainWindow {
                if activateApp {
                    if NSApp.isHidden { NSApp.unhide(nil) }
                    NSApp.activate()
                }
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
            }
        case .openNewWindow:
            openSwiftUIMainWindow?()
            if activateApp { NSApp.activate() }
        }
    }

    func attachMainWindow(_ window: NSWindow) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
        let isMiniaturized = window.isMiniaturized
        if mainWindow === window {
            windowLifecycle.attach(isFullScreen: isFullScreen, isMiniaturized: isMiniaturized)
            syncMainWindowOpen()
            return
        }
        let center = NotificationCenter.default
        for observer in mainWindowObservers {
            center.removeObserver(observer)
        }
        mainWindowObservers.removeAll()
        mainWindow = window
        windowLifecycle.attach(isFullScreen: isFullScreen, isMiniaturized: isMiniaturized)
        syncMainWindowOpen()
        mainWindowObservers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.mainWindowWillClose() }
            }
        )
        mainWindowObservers.append(
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowLifecycle.didEnterFullScreen() }
            }
        )
        mainWindowObservers.append(
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowLifecycle.didExitFullScreen() }
            }
        )
        mainWindowObservers.append(
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowLifecycle.didMiniaturize() }
            }
        )
        mainWindowObservers.append(
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.windowLifecycle.didDeminiaturize(isFullScreen: window.styleMask.contains(.fullScreen))
                }
            }
        )
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            mainWindowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.windowLifecycle.attach(
                            isFullScreen: window.styleMask.contains(.fullScreen),
                            isMiniaturized: window.isMiniaturized
                        )
                        self.syncMainWindowOpen()
                    }
                }
            )
        }
    }

    private func mainWindowWillClose() {
        let center = NotificationCenter.default
        for observer in mainWindowObservers {
            center.removeObserver(observer)
        }
        mainWindowObservers.removeAll()
        mainWindow = nil
        windowLifecycle.willClose()
        syncMainWindowOpen()
        commands.cancelHeldKeys()
        modalOverlay = .none
        if commands.mode == .compare {
            compare.end()
            commands.mode = .loupe
        }
        folder.flushSidecarWrites()
        saveSession()
    }

    func open(_ url: URL) {
        presentMainWindow(activateApp: false)
        openFolder(url, forcedMode: nil, focusing: [])
    }

    /// Opens a folder or photo target received from Finder, Services, or drag-and-drop.
    func open(_ target: OpenTarget) {
        presentMainWindow(activateApp: true)
        if target.isPhotoLaunch {
            if folder.content == .photos,
               folder.folder?.resolvingSymlinksInPath().standardizedFileURL == target.folder.resolvingSymlinksInPath().standardizedFileURL,
               folder.focus(names: target.focusedNames) {
                commands.mode = .grid
                return
            }
            openFolder(target.folder, forcedMode: .grid, focusing: target.focusedNames)
        } else {
            openFolder(target.folder, forcedMode: nil, focusing: [])
        }
    }

    private func openFolder(_ url: URL, forcedMode: ViewMode?, focusing focusedNames: [String]) {
        saveSession()
        let session = sessions?.load(for: url)
        // Compare needs a live pair, so a session never reopens in it; a folder with no session starts in Grid.
        commands.mode = forcedMode ?? session.flatMap { ViewMode(rawValue: $0.mode) }.flatMap { $0 == .compare ? nil : $0 } ?? .grid
        grid.noteOpening()
        folder.open(url, restoring: session, focusing: focusedNames)
        sessions?.setLastFolder(FolderIdentity(url))
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        recentFolders = NSDocumentController.shared.recentDocumentURLs
    }

    /// ⌘O. Choosing a folder replaces the current one.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder of photos"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    /// Asks for a folder and writes the unsaved decisions' sidecars there (M-11). True when everything was saved.
    @discardableResult
    func saveDecisionsElsewhere() async -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.message = "Choose where to save the sidecars. Move them next to the photos later."
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        await folder.saveUnsaved(to: url)
        return !folder.hasUnsavedDecisions
    }

    /// The quit prompt (M-11): the one modal, shown only when decisions exist that are not on disk.
    func confirmQuit() -> NSApplication.TerminateReply {
        folder.retryAndFlush()
        guard folder.hasUnsavedDecisions else { return .terminateNow }
        let count = folder.photos.filter(\.sidecar.unsaved).count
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
                NSApp.reply(toApplicationShouldTerminate: await saveDecisionsElsewhere())
            }
            return .terminateLater
        case .alertThirdButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    /// Accepts dropped folders or supported photo files; anything else is ignored.
    func handleDrop(_ urls: [URL]) -> Bool {
        guard let target = OpenTarget.resolve(urls) else { return false }
        open(target)
        return true
    }

    // MARK: session resume (V-15)

    /// Per-folder state in Application Support. Nil while a script drives the app (`OXYS_OPEN`, `OXYS_REPORT_LAUNCH`),
    /// so benches and checks neither read nor change the photographer's sessions; `OXYS_SESSION_DIR` turns it back on.
    private let sessions: SessionStore? = {
        let env = DevHooks.environment
        if let dir = env["OXYS_SESSION_DIR"] { return SessionStore(directory: URL(fileURLWithPath: dir, isDirectory: true)) }
        return env["OXYS_OPEN"] == nil && env["OXYS_REPORT_LAUNCH"] == nil ? SessionStore.standard : nil
    }()
    private var lastSavedSession: SessionState?

    /// Settings → General: open the folder from last time at launch (on until switched off).
    static var reopensLastFolder: Bool { UserDefaults.standard.object(forKey: "reopenLastFolder") as? Bool ?? true }

    /// True from launch until a normal quit. Still true at the next launch means the app crashed or was killed, so it
    /// starts empty instead of reopening the folder that may have caused it (a crafted file would crash it again at once).
    private static let runningKey = "appIsRunning"

    /// Writes the open folder's session if it changed since the last write. Cheap, so it runs on a timer, when the
    /// app loses focus, when another folder opens and at quit.
    func saveSession() {
        guard let sessions, let state = folder.sessionState(mode: commands.mode == .grid ? "grid" : "loupe") else { return }
        if let lastSavedSession, lastSavedSession.sameContent(as: state) { return }
        if sessions.save(state) { lastSavedSession = state }
    }

    /// A save at most 15 s after the session state changes (P-09). The state is read once under observation tracking,
    /// so nothing runs, not even a timer, while the window is still. The first change arms one delayed save; that save
    /// reads the state again and re-arms the tracking.
    private func watchSession() {
        withObservationTracking {
            _ = commands.mode
            _ = folder.sessionState(mode: "grid")
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard let self else { return }
                saveSession()
                watchSession()
            }
        }
    }

    private func startSessionResume() {
        AppDelegate.onOpenTarget = { [unowned self] target in open(target) }
        guard let sessions else {
            AppDelegate.attachModel(shouldResumeSession: false)
            return
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [unowned self] _ in
            MainActor.assumeIsolated { saveSession() }
        }
        watchSession()
        Task.detached { sessions.prune() }
        let defaults = UserDefaults.standard
        let quitCleanly = !defaults.bool(forKey: Self.runningKey)
        defaults.set(true, forKey: Self.runningKey)
        AppDelegate.onResumeSession = { [unowned self] in
            if let last = sessions.lastFolder { open(last) }
        }
        let shouldResume = DevHooks.environment["OXYS_OPEN"] == nil && Self.reopensLastFolder && quitCleanly && sessions.lastFolder != nil
        AppDelegate.attachModel(shouldResumeSession: shouldResume)
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentFolders = []
    }
}
