import Commands
import Library
import SwiftUI

extension FocusedValues {
    @Entry var activeSession: SessionModel?
    @Entry var activeLightTable: LightTableModel?
}

/// The menu bar, generated from the command table: app, File, Edit, View, Photo, Filter, Window, Help.
/// Items are disabled, never hidden. System menus (Edit, View, Window, Help) get the table's items added
/// to them; Photo and Filter are ours and appear once they have items.
struct TableCommands: Commands {
    let store: AppStore
    @FocusedValue(\.activeSession) private var session
    @FocusedValue(\.activeLightTable) private var lightTable

    private var center: CommandCenter {
        lightTable?.commands ?? session?.commands ?? store.fallbackCommands
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) { TableItems(center: center, menu: .app) }
        CommandGroup(replacing: .newItem) {
            TableItems(center: center, menu: .file)
            OpenRecentMenu(store: store, session: session, disabled: center.isModalActive)
        }
        CommandGroup(replacing: .undoRedo) { TableItems(center: center, menu: .edit) }
        CommandGroup(after: .toolbar) { TableItems(center: center, menu: .view) }
        if center.table.hasItems(in: .photo) {
            CommandMenu("Photo") {
                TableItems(center: center, menu: .photo)
                EditInMenu(store: store, session: session, lightTable: lightTable, disabled: center.isModalActive)
            }
        }
        if center.table.hasItems(in: .filter) {
            CommandMenu("Filter") { TableItems(center: center, menu: .filter) }
        }
        CommandGroup(after: .windowArrangement) {
            TableItems(center: center, menu: .window)
            RemoveFolderMenu(session: session, disabled: center.isModalActive)
        }
        CommandGroup(after: .help) { TableItems(center: center, menu: .help) }
    }
}

private extension CommandTable {
    func hasItems(in menu: AppMenu) -> Bool { !groups(in: menu).isEmpty }
}

private struct TableItems: View {
    let center: CommandCenter
    let menu: AppMenu

    var body: some View {
        let groups = filteredGroups
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(Array(group.enumerated()), id: \.offset) { _, node in
                switch node {
                case .item(let command):
                    item(command)
                case .submenu(let title, let subGroups):
                    Menu(title) {
                        ForEach(Array(subGroups.enumerated()), id: \.offset) { subIndex, subGroup in
                            if subIndex > 0 { Divider() }
                            ForEach(subGroup) { command in item(command) }
                        }
                    }
                }
            }
        }
    }

    private var filteredGroups: [[CommandTable.MenuNode]] {
        center.table.menuNodes(in: menu).compactMap { group in
            let visibleNodes: [CommandTable.MenuNode] = group.compactMap { node in
                switch node {
                case .item(let command):
                    return center.isVisible(command) ? node : nil
                case .submenu(let title, let subGroups):
                    let visibleSubGroups = subGroups.compactMap { subGroup -> [Command]? in
                        let filtered = subGroup.filter { center.isVisible($0) }
                        return filtered.isEmpty ? nil : filtered
                    }
                    return visibleSubGroups.isEmpty ? nil : .submenu(title: title, groups: visibleSubGroups)
                }
            }
            return visibleNodes.isEmpty ? nil : visibleNodes
        }
    }

    @ViewBuilder private func item(_ command: Command) -> some View {
        let shortcut = center.shortcut(for: command)
        let enabled = center.isEnabled(command)
        switch command.kind {
        case .action:
            Button { center.perform(command.id) } label: { MenuTitle(title: center.title(for: command), symbol: command.symbol) }
                .keyboardShortcut(shortcut)
                .disabled(!enabled)
        case .toggle, .toggleOrHold:
            Toggle(isOn: Binding(get: { center.isOn(command) }, set: { _ in center.perform(command.id) })) {
                MenuTitle(title: center.title(for: command), symbol: command.symbol)
            }
                .keyboardShortcut(shortcut)
                .disabled(!enabled)
        }
    }
}

/// A menu item's title with its symbol (D-10). Without a symbol it is the plain text, so the item is as before.
private struct MenuTitle: View {
    let title: String
    let symbol: String?

    var body: some View {
        if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
    }
}

private struct OpenRecentMenu: View {
    let store: AppStore
    let session: SessionModel?
    let disabled: Bool

    var body: some View {
        Menu("Open Recent") {
            ForEach(store.recentFolders, id: \.self) { url in
                Button(url.lastPathComponent) { store.openFromCommand(url, in: session) }
            }
            if !store.recentFolders.isEmpty { Divider() }
            Button("Clear Menu") { store.clearRecents() }
                .disabled(store.recentFolders.isEmpty)
        }
        .disabled(disabled)
    }
}

/// "Edit In" (V-12): one item per editor; the ones whose app is not installed are disabled, not hidden.
private struct EditInMenu: View {
    let store: AppStore
    let session: SessionModel?
    let lightTable: LightTableModel?
    let disabled: Bool

    var body: some View {
        let hasTargets: Bool = if let lightTable {
            !lightTable.availableActionItems.isEmpty
        } else {
            !(session?.fileActionTargets.isEmpty ?? true)
        }
        Menu("Edit In") {
            ForEach(store.editors.editors) { editor in
                Button(editor.name) {
                    if let lightTable {
                        lightTable.edit(in: editor)
                    } else {
                        session?.edit(in: editor)
                    }
                }
                .disabled(!hasTargets || !store.editors.isInstalled(editor))
            }
        }
        .disabled(disabled)
    }
}

/// "Remove Folder from View" (B-27): disabled until two or more folders are open in the active view.
private struct RemoveFolderMenu: View {
    let session: SessionModel?
    let disabled: Bool

    var body: some View {
        let folders = session?.folder.folders ?? []
        let labels = session?.folder.folderLabels ?? [:]
        Menu("Remove Folder from View") {
            ForEach(folders, id: \.self) { url in
                Button(labels[url] ?? url.lastPathComponent) {
                    session?.removeFolder(url)
                }
            }
        }
        .disabled(disabled || folders.count < 2)
    }
}
