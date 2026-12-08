import AppKit
import Commands
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The state of Settings → Keys (V-14): which key is being recorded, and what the row that was edited says.
/// Recording works through the command center's `keyCapture` hook. That hook sits in front of the menus and the
/// responder chain, so `⌘` chords, `Esc` and bare letters all reach `captured(_:)`, and none of them runs a command.
@MainActor @Observable
final class KeysModel {
    struct Target: Equatable {
        var command: CommandID
        /// The key a new one takes the place of; nil adds a key.
        var replacing: Shortcut?
    }

    /// A key that clashes with another command's, waiting for the user to say "Reassign" or cancel.
    struct Pending: Equatable {
        var shortcut: Shortcut
        var target: Target
    }

    struct Notice: Equatable {
        var command: CommandID
        var text: String
        var pending: Pending?
    }

    /// The single editing interaction active in Settings → Keys: idle, recording a key (optionally with an inline
    /// rejection message while still recording), or waiting for confirmation to reassign a conflicting shortcut.
    enum Interaction: Equatable {
        case idle
        case recording(Target, error: String? = nil)
        case confirmingReassign(Pending, message: String)
    }

    let store: KeymapStore
    let center: CommandCenter
    let searchEngine: CommandSearchEngine
    private(set) var interaction: Interaction = .idle
    /// What the search field holds; the list shows the commands that match every word.
    var search = ""
    @ObservationIgnored private var observers: [Any] = []

    var recording: Target? {
        if case .recording(let target, _) = interaction { return target }
        return nil
    }

    var notice: Notice? {
        switch interaction {
        case .idle: nil
        case .recording(let target, let error): error.map { Notice(command: target.command, text: $0) }
        case .confirmingReassign(let pending, let message):
            Notice(command: pending.target.command, text: message, pending: pending)
        }
    }

    init(store: KeymapStore, center: CommandCenter, searchEngine: CommandSearchEngine = CommandSearchEngine()) {
        self.store = store
        self.center = center
        self.searchEngine = searchEngine
    }

    func startRecording(_ target: Target) {
        releaseCapture()
        interaction = .recording(target)
        center.keyCapture = { [weak self] input in self?.captured(input) }
        // A key press the window never sees (another window, another app) must not leave the keyboard captured.
        let names: [Notification.Name] = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopRecording() }
            }
        }
    }

    func stopRecording() {
        releaseCapture()
        if case .recording = interaction { interaction = .idle }
    }

    private func releaseCapture() {
        center.keyCapture = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    func dismissNotice() {
        switch interaction {
        case .idle: break
        case .recording(let target, _): interaction = .recording(target)
        case .confirmingReassign: interaction = .idle
        }
    }

    private func captured(_ input: KeyInput) {
        guard case .recording(let target, _) = interaction else { return }
        switch Shortcut.capture(input) {
        case .cancel:
            stopRecording()
        case .unsupported:
            interaction = .recording(target, error: "Oxys can’t use this key. Press another key.")
        case .shortcut(let shortcut):
            attempt(shortcut, target: target, reassign: false)
        }
    }

    func reassign() {
        guard case .confirmingReassign(let pending, _) = interaction else { return }
        attempt(pending.shortcut, target: pending.target, reassign: true)
    }

    private func attempt(_ shortcut: Shortcut, target: Target, reassign: Bool) {
        // Nil: the file is blocked or could not be written. The banner above the list says why.
        guard let result = store.assign(shortcut, to: target.command, replacing: target.replacing, reassign: reassign) else {
            releaseCapture()
            interaction = .idle
            return
        }
        let key = KeyLabels.label(for: shortcut)
        let name = center.table[target.command]?.title ?? target.command.rawValue
        switch result {
        case .ok:
            releaseCapture()
            interaction = .idle
        case .duplicate:
            interaction = .recording(target, error: "\(name) already has \(key). Press another key.")
        case .reserved(let reason):
            interaction = .recording(target, error: "\(reason) Press another key.")
        case .conflicts(let list):
            let owners = list.map { "\($0.title) (\(Self.modesText($0.modes)))" }.formatted(.list(type: .and))
            if let twin = list.first(where: \.isShiftTwin) {
                // The twin is made from the other command's own key. Only that key can free it.
                interaction = .recording(target, error: "\(key) is the apply-and-move key of \(twin.title). Change its own key first, or press another key.")
            } else {
                releaseCapture()
                interaction = .confirmingReassign(Pending(shortcut: shortcut, target: target),
                                                  message: "\(key) already runs \(owners).")
            }
        }
    }

    /// "Grid, Loupe" for a command that works in some modes; nil for one that works in all.
    static func limitedModesText(_ modes: Set<ViewMode>) -> String? {
        modes.isEmpty || modes.count == ViewMode.allCases.count ? nil : modesText(modes)
    }

    /// "Grid, Loupe", or "every mode".
    static func modesText(_ modes: Set<ViewMode>) -> String {
        if modes.isEmpty || modes.count == ViewMode.allCases.count { return "every mode" }
        return ViewMode.allCases.filter(modes.contains).map { $0.rawValue.capitalized }.formatted(.list(type: .and))
    }
}

/// Settings → Keys: every command with its keys. Press `+` to add a key, a key to change or remove it. A key that
/// another command has in the same modes is offered for reassignment before anything is saved.
struct KeysPane: View {
    @Bindable var keys: KeysModel
    /// At most one alert or confirmation dialog can be presented at a time.
    @State private var dialog: ActiveDialog?

    private enum ActiveDialog {
        case resetAll
        case importConfirm(ImportRequest)
        case fileError(title: String, message: String)
        case presetConfirm(PresetChoice)

        var importRequest: ImportRequest? { if case .importConfirm(let r) = self { r } else { nil } }
        var fileError: (title: String, message: String)? {
            if case .fileError(let title, let message) = self { (title, message) } else { nil }
        }
        var presetChoice: PresetChoice? { if case .presetConfirm(let c) = self { c } else { nil } }
        var isResetAll: Bool { if case .resetAll = self { true } else { false } }
    }

    /// A preset the user picked while own changes exist: waits for the confirmation. `id` nil is the Default keys.
    private struct PresetChoice { var id: String?; var name: String }

    private struct ImportRequest {
        var name: String
        var preview: KeymapStore.ImportPreview
    }

    init(store: AppStore) { keys = store.keysModel }

    var body: some View {
        let store = keys.store
        VStack(alignment: .leading, spacing: 10) {
            presetPicker
            HStack {
                InlineSearchField(prompt: "Search commands and keys", text: $keys.search)
                fileMenu
            }
            banner(store)
            let isSearching = !keys.search.trimmingCharacters(in: .whitespaces).isEmpty
            if isSearching {
                let results = searchResults
                if results.isEmpty {
                    ContentUnavailableView.search(text: keys.search)
                } else {
                    List {
                        ForEach(results) { command in
                            KeyRow(command: command, keys: keys)
                        }
                    }
                    .listStyle(.inset)
                    // With a file Oxys cannot read, nothing here writes: Start Over comes first.
                    .disabled(store.isBlocked)
                }
            } else {
                let groups = allGroups
                List {
                    ForEach(groups, id: \.group) { section in
                        Section {
                            ForEach(section.commands) { command in
                                KeyRow(command: command, keys: keys)
                            }
                        } header: {
                            Text(section.group.title).accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                .listStyle(.inset)
                // With a file Oxys cannot read, nothing here writes: Start Over comes first.
                .disabled(store.isBlocked)
            }
        }
        .frame(height: 470)
        .onDisappear { keys.stopRecording() }
        .alert("Import \(dialog?.importRequest?.name ?? "keys")?",
               isPresented: Binding(get: { dialog?.importRequest != nil }, set: { if !$0 { dialog = nil } }),
               presenting: dialog?.importRequest) { request in
            Button("Import") { store.commitImport(request.preview) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(importMessage(request, current: store.editor.customizedCount))
        }
        .alert(dialog?.fileError?.title ?? "",
               isPresented: Binding(get: { dialog?.fileError != nil }, set: { if !$0 { dialog = nil } })) {
            Button("OK") {}
        } message: {
            Text(dialog?.fileError?.message ?? "")
        }
        .confirmationDialog("Reset all keys?",
                            isPresented: Binding(get: { dialog?.isResetAll == true }, set: { if !$0 { dialog = nil } })) {
            Button("Reset All", role: .destructive) { store.resetAll() }
        } message: {
            let n = store.editor.customizedCount
            Text("\(n.formatted()) changed \(n == 1 ? "command resets" : "commands reset") to the \(store.editor.presetID == nil ? "default" : "preset") shortcuts. Export your keymap first to keep them.")
        }
        .confirmationDialog("Use \(dialog?.presetChoice?.name ?? "this key set")?",
                            isPresented: Binding(get: { dialog?.presetChoice != nil }, set: { if !$0 { dialog = nil } }),
                            presenting: dialog?.presetChoice) { choice in
            Button("Use \(choice.name)", role: .destructive) { store.selectPreset(choice.id) }
        } message: { _ in
            let n = store.editor.customizedCount
            Text("Your \(n.formatted()) changed \(n == 1 ? "command will be" : "commands will be") removed. Export your keymap first to keep them.")
        }
    }

    // MARK: pieces

    /// The key set under your changes: the Default keys, or a bundled preset.
    private var presetPicker: some View {
        let store = keys.store
        let names = Dictionary(uniqueKeysWithValues: store.editor.presets.map { ($0.id, $0.name) })
        return HStack {
            Text("Key set")
            Picker("Key set", selection: Binding(
                get: { store.editor.presetID ?? "" },
                set: { choose($0.isEmpty ? nil : $0, names: names) })) {
                Text("Default").tag("")
                ForEach(store.editor.presets) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Key set")
            Spacer()
        }
        .disabled(store.isBlocked)
    }

    private func choose(_ id: String?, names: [String: String]) {
        let store = keys.store
        guard id != store.editor.presetID else { return }
        if store.editor.customizedCount == 0 {
            store.selectPreset(id)
        } else {
            dialog = .presetConfirm(PresetChoice(id: id, name: id.flatMap { names[$0] } ?? "Default Keys"))
        }
    }

    private var fileMenu: some View {
        let store = keys.store
        return Menu {
            Button("Import…") { chooseImport() }
                .disabled(store.isBlocked)
            Button("Export…") { chooseExport() }
                .disabled(store.isBlocked)
            Button("Show File in Finder") { store.revealInFinder() }
            Divider()
            Button("Reset All…", role: .destructive) { dialog = .resetAll }
                .disabled(store.editor.customizedCount == 0 || store.isBlocked)
        } label: {
            Label("Keymap file", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Keymap file")
    }

    /// What is wrong with the file, or with the last save. Nothing shows when all is well.
    @ViewBuilder private func banner(_ store: KeymapStore) -> some View {
        switch store.state {
        case .blocked(let reason, let recoveryError):
            VStack(alignment: .leading, spacing: 6) {
                Label("Oxys can’t use Keymap.json, so the default shortcuts are active.", systemImage: "exclamationmark.triangle")
                    .font(.callout.bold())
                Text(reason).font(.callout).foregroundStyle(.secondary)
                if let recoveryError {
                    Text(recoveryError).font(.callout).foregroundStyle(.red)
                }
                HStack {
                    Button("Show File in Finder") { store.revealInFinder() }
                    Button("Start Over") { store.startOver() }
                        .help("Moves the file to Keymap.json.bak and restores the default shortcuts")
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: .rect(cornerRadius: 8))
            .accessibilityElement(children: .combine)
        case .ready(let error?) :
            Label(error, systemImage: "exclamationmark.triangle").font(.callout)
        case .ready(nil):
            if !store.problems.isEmpty {
                DisclosureGroup {
                    ForEach(store.problems, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                } label: {
                    Label("Oxys ignored \(store.problems.count.formatted()) \(store.problems.count == 1 ? "entry" : "entries") of Keymap.json.",
                          systemImage: "exclamationmark.triangle").font(.callout)
                }
            }
        }
    }

    private var allGroups: [(group: CheatGroup, commands: [Command])] {
        CheatGroup.allCases.compactMap { group in
            let commands = keys.center.table.commands.filter { $0.cheatGroup == group }
            return commands.isEmpty ? nil : (group, commands)
        }
    }

    private var searchResults: [Command] {
        CheatSheet.search(
            commands: keys.center.table.commands,
            shortcuts: { keys.store.editor.shortcuts(for: $0) },
            modesText: KeysModel.modesText,
            query: keys.search,
            using: keys.searchEngine
        )
    }

    private func importMessage(_ request: ImportRequest, current: Int) -> String {
        var lines = [current == 0 ? "The shortcuts in the file will be used from now on."
                                  : "This replaces your \(current.formatted()) changed \(current == 1 ? "command" : "commands") with the shortcuts in the file."]
        if !request.preview.problems.isEmpty {
            lines.append("Oxys will ignore \(request.preview.problems.count.formatted()) \(request.preview.problems.count == 1 ? "entry" : "entries"):")
            lines += request.preview.problems.prefix(5)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: files

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a keymap file"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                switch keys.store.previewImport(from: url) {
                case .success(let preview): dialog = .importConfirm(ImportRequest(name: url.lastPathComponent, preview: preview))
                case .failure(let error): dialog = .fileError(title: "Can’t Import Keymap", message: error.message)
                }
            }
        }
    }

    private func chooseExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Oxys Keymap.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                do { try keys.store.export(to: url) } catch {
                    dialog = .fileError(title: "Can’t Export Keymap", message: "The keymap couldn’t be exported: \(error.localizedDescription)")
                }
            }
        }
    }
}

/// One command: its title and modes, one control per key, and a `+` to add a key.
private struct KeyRow: View {
    let command: Command
    let keys: KeysModel

    var body: some View {
        let store = keys.store
        let shortcuts = store.editor.shortcuts(for: command.id)
        let customized = store.editor.isCustomized(command.id)
        let recording = keys.recording?.command == command.id ? keys.recording : nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(command.title).lineLimit(1)
                    // Only a command that works in some modes says which; "every mode" under 80 rows would be noise.
                    if let modes = KeysModel.limitedModesText(command.modes) {
                        Text(modes).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if shortcuts.isEmpty, recording == nil {
                    Text("No key").foregroundStyle(.tertiary)
                }
                ForEach(shortcuts, id: \.self) { shortcut in
                    if recording?.replacing == shortcut {
                        waiting
                    } else {
                        keyMenu(shortcut)
                    }
                }
                if recording != nil, recording?.replacing == nil { waiting }
                Button { keys.startRecording(.init(command: command.id, replacing: nil)) } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a key")
                .accessibilityLabel("Add a key for \(command.title)")
                if customized {
                    Button { store.reset(command.id) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .help(store.editor.presetID == nil ? "Reset to default shortcut" : "Reset to preset shortcut")
                        .accessibilityLabel("Reset the keys of \(command.title)")
                }
            }
            if recording != nil {
                Text("Press the new key. Esc cancels.").font(.caption).foregroundStyle(.tint)
            }
            if let notice = keys.notice, notice.command == command.id {
                noticeView(notice)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(command.title)
        .accessibilityValue(customized ? "Changed" : "")
    }

    private var waiting: some View {
        Text("Press a key…")
            .font(.callout)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 1.5))
    }

    private func keyMenu(_ shortcut: Shortcut) -> some View {
        let label = KeyLabels.label(for: shortcut)
        return Menu {
            Button("Change Key…") { keys.startRecording(.init(command: command.id, replacing: shortcut)) }
            Button("Remove Key", role: .destructive) { keys.store.remove(shortcut, from: command.id) }
        } label: {
            Text(label).font(.body.monospaced())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(command.title), key \(label)")
        .accessibilityHint("Changes or removes this shortcut")
    }

    private func noticeView(_ notice: KeysModel.Notice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(notice.text, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            if notice.pending != nil {
                HStack {
                    Button("Reassign") { keys.reassign() }
                    Button("Cancel") { keys.dismissNotice() }
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
