/// The headings of the cheat sheet, in the PRD's order. A command's group comes from the prefix of its ID
/// (`cull.rate.3` is Cull), so a new command needs no extra entry; a prefix not listed here fails a test.
public enum CheatGroup: Int, CaseIterable, Sendable, Comparable {
    case cull, navigation, compare, playback, zoom, overlays, info, selection, filter, file, help

    public static func < (a: CheatGroup, b: CheatGroup) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .cull: "Rate, Label, and Reject"
        case .navigation: "Move and Switch View"
        case .compare: "Compare"
        case .playback: "Video Playback"
        case .zoom: "Zoom and Pan"
        case .overlays: "Overlays"
        case .info: "Info"
        case .selection: "Select"
        case .filter: "Filter and Sort"
        case .file: "Files"
        case .help: "Help"
        }
    }

    static let prefixes: [String: CheatGroup] = [
        "cull": .cull, "nav": .navigation, "view": .navigation, "grid": .navigation, "window": .navigation,
        "compare": .compare, "video": .playback, "zoom": .zoom, "pan": .zoom, "overlay": .overlays, "info": .info, "select": .selection, "filter": .filter,
        "file": .file, "edit": .file, "photo": .file, "help": .help,
    ]
}

extension Command {
    /// Nil only for an ID whose prefix has no cheat-sheet group (a test catches that).
    public var cheatGroup: CheatGroup? {
        CheatGroup.prefixes[String(id.rawValue.prefix { $0 != "." })]
    }
}

import Foundation

public struct CheatSection: Sendable {
    public var group: CheatGroup
    public var entries: [Entry]

    public struct Entry: Sendable, Identifiable {
        public var id: CommandID
        public var group: CheatGroup
        public var title: String
        public var symbol: String?
        /// Every key of the command in the current keymap; empty when the user unbound it.
        public var shortcuts: [Shortcut]
        public var advances: Bool
        public var isEnabled: Bool
        public var isOn: Bool
        public var searchAliases: [String]

        public init(
            id: CommandID,
            group: CheatGroup,
            title: String,
            symbol: String?,
            shortcuts: [Shortcut],
            advances: Bool,
            isEnabled: Bool,
            isOn: Bool,
            searchAliases: [String] = []
        ) {
            self.id = id
            self.group = group
            self.title = title
            self.symbol = symbol
            self.shortcuts = shortcuts
            self.advances = advances
            self.isEnabled = isEnabled
            self.isOn = isOn
            self.searchAliases = searchAliases
        }
    }
}

public enum CheatSheet {
    /// The commands that work in `mode`, grouped, in table order; commands without a key are listed too
    /// (they are in the menu), since the command bar shows what exists.
    public static func sections(
        table: CommandTable,
        keymap: Keymap,
        mode: ViewMode,
        title: (Command) -> String = \.title,
        isEnabled: (Command) -> Bool = { _ in true },
        isOn: (Command) -> Bool = { _ in false },
        isIncluded: (Command) -> Bool = { _ in true }
    ) -> [CheatSection] {
        let relevant = table.commands.filter { ($0.modes.isEmpty || $0.modes.contains(mode)) && isIncluded($0) }
        return CheatGroup.allCases.compactMap { group in
            let entries = relevant.filter { $0.cheatGroup == group }.map { command in
                CheatSection.Entry(
                    id: command.id,
                    group: group,
                    title: title(command),
                    symbol: command.symbol,
                    shortcuts: keymap.shortcuts(for: command.id, in: mode),
                    advances: command.shiftAdvances,
                    isEnabled: isEnabled(command),
                    isOn: isOn(command),
                    searchAliases: command.searchAliases
                )
            }
            return entries.isEmpty ? nil : CheatSection(group: group, entries: entries)
        }
    }

    /// Searches and ranks `sections` by `query` using lexical matching only.
    @MainActor public static func search(sections: [CheatSection], query: String) -> [CheatSection.Entry] {
        search(sections: sections, query: query, using: CommandSearchEngine(embedding: nil))
    }

    /// Searches and ranks `sections` by `query` using the shared `CommandSearchEngine`.
    @MainActor public static func search(
        sections: [CheatSection],
        query: String,
        using engine: CommandSearchEngine
    ) -> [CheatSection.Entry] {
        let entries = sections.flatMap(\.entries)
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items = entries.map { entry in
            CommandSearchItem(
                id: entry.id,
                title: entry.title,
                category: entry.group.title,
                shortcutLabels: entry.shortcuts.map { KeyLabels.label(for: $0) },
                aliases: entry.searchAliases,
                isEnabled: entry.isEnabled
            )
        }
        return engine.search(items: items, query: query).compactMap { byID[$0.id] }
    }

    /// Searches and ranks `commands` for Settings -> Keys using the shared `CommandSearchEngine`.
    @MainActor public static func search(
        commands: [Command],
        shortcuts: (CommandID) -> [Shortcut],
        modesText: (Set<ViewMode>) -> String,
        query: String,
        using engine: CommandSearchEngine
    ) -> [Command] {
        let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items = commands.map { command in
            CommandSearchItem(
                id: command.id,
                title: command.title,
                category: command.cheatGroup?.title ?? "",
                shortcutLabels: shortcuts(command.id).map { KeyLabels.label(for: $0) },
                modesText: modesText(command.modes),
                aliases: command.searchAliases,
                isEnabled: true
            )
        }
        return engine.search(items: items, query: query).compactMap { byID[$0.id] }
    }

    /// Moves selection across enabled entries in `entries` by `delta` (`+1` or `-1`), wrapping around.
    public static func stepSelection(in entries: [CheatSection.Entry], from current: CommandID?, by delta: Int) -> CommandID? {
        let enabled = entries.filter(\.isEnabled)
        guard !enabled.isEmpty else { return nil }
        guard let current, let idx = enabled.firstIndex(where: { $0.id == current }) else {
            return delta >= 0 ? enabled.first?.id : enabled.last?.id
        }
        let next = ((idx + delta) % enabled.count + enabled.count) % enabled.count
        return enabled[next].id
    }
}
