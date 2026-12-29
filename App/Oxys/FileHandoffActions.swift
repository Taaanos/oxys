import AppKit
import Commands
import Library

extension CullAction {
    init(_ action: CullCommand.Action) {
        switch action {
        case .setRating(let stars):
            self = .setRating(stars)
        case .stepRating(let delta):
            self = .stepRating(delta)
        case .toggleReject:
            self = .toggleReject
        case .toggleLabel(let label):
            switch label {
            case .red: self = .toggleLabel(.red)
            case .yellow: self = .toggleLabel(.yellow)
            case .green: self = .toggleLabel(.green)
            case .blue: self = .toggleLabel(.blue)
            case .purple: self = .toggleLabel(.purple)
            }
        }
    }
}

/// Shared Finder reveal, clipboard, external editor, and export-panel actions for main windows and Light Table.
@MainActor
enum FileHandoffActions {
    static func revealInFinder(_ urls: [URL], announce: (String) -> Void) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        announce(urls.count == 1 ? "Revealed 1 file in Finder" : "Revealed \(urls.count.formatted()) files in Finder")
    }

    static func copyOriginals(urls: [URL], itemCount: Int, announce: (String) -> Void) {
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
        let phrase = itemCount == 1 ? "Copied original" : "Copied \(itemCount.formatted()) originals"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    static func copyPaths(_ paths: [String], announce: (String) -> Void) {
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        let phrase = paths.count == 1 ? "Copied path" : "Copied \(paths.count.formatted()) paths"
        HUD.shared.show(phrase)
        announce(phrase)
    }

    static func installedEditor(at index: Int, in editors: EditorStore) -> ExternalEditor? {
        let list = editors.editors
        guard list.indices.contains(index), editors.isInstalled(list[index]) else { return nil }
        return list[index]
    }

    static func openInEditor(
        _ urls: [URL],
        editor: ExternalEditor,
        editors: EditorStore,
        flushSidecars: () -> Void,
        announce: @escaping @MainActor (String) -> Void
    ) {
        guard !urls.isEmpty else { return }
        flushSidecars()
        let count = urls.count
        editors.open(urls, in: editor) { error in
            announce(error ?? (count == 1 ? "Opened 1 file in \(editor.name)" : "Opened \(count.formatted()) files in \(editor.name)"))
        }
    }

    static func runExportPanel(
        sources: [URL],
        sessionFolders: [URL],
        sidecars: [URL: URL],
        showsSequencePrefix: Bool = false
    ) -> ExportPanel.ExportSelection? {
        let defaults = UserDefaults.standard
        let rememberedLayout = showsSequencePrefix ? nil : defaults.string(forKey: "exportLayout")
        let rememberedSequencePrefix = showsSequencePrefix
            ? (defaults.object(forKey: "lightTableExportSequencePrefix") as? Bool ?? true)
            : true
        let picker = ExportPanel(
            sources: sources,
            sessionFolders: sessionFolders,
            sidecars: sidecars,
            remembered: defaults.string(forKey: "exportFormat"),
            rememberedRemovePrivate: defaults.bool(forKey: "exportRemovePrivate"),
            rememberedLayout: rememberedLayout,
            showsSequencePrefix: showsSequencePrefix,
            rememberedSequencePrefix: rememberedSequencePrefix
        )
        guard let selection = picker.run(lastFolder: defaults.string(forKey: "extractFolder")) else {
            return nil
        }
        defaults.set(selection.destination.path, forKey: "extractFolder")
        defaults.set(selection.format.rawValue, forKey: "exportFormat")
        defaults.set(selection.removePrivate, forKey: "exportRemovePrivate")
        if showsSequencePrefix {
            defaults.set(selection.prefixWithSequenceNumber, forKey: "lightTableExportSequencePrefix")
        } else if sessionFolders.count >= 2 {
            defaults.set(selection.layout.rawValue, forKey: "exportLayout")
        }
        return selection
    }

    static func registerEditorCommands(
        on commands: CommandCenter,
        editors: EditorStore,
        hasTargets: @escaping @MainActor () -> Bool,
        onEditDefault: @escaping @MainActor (ExternalEditor) -> Void,
        onOpenChooser: @escaping @MainActor () -> Void
    ) {
        commands.register(
            "file.edit",
            isAvailable: {
                SessionCommandRules.allowsExternalEdit(
                    hasFileTargets: hasTargets(),
                    hasDefaultEditor: editors.defaultEditor != nil
                )
            },
            title: {
                SessionCommandRules.editInDefaultTitle(editorName: editors.defaultEditor?.name)
            }
        ) { _ in
            if let editor = editors.defaultEditor {
                onEditDefault(editor)
            }
        }
        commands.register(
            "file.editIn",
            isAvailable: {
                SessionCommandRules.allowsEditInChooser(
                    hasFileTargets: hasTargets(),
                    hasInstalledEditor: editors.hasInstalledEditor
                )
            }
        ) { _ in
            onOpenChooser()
        }
    }
}
