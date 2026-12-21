/// The menus of the menu bar, in the standard order.
public enum AppMenu: Int, CaseIterable, Sendable, Comparable {
    case app, file, edit, view, photo, filter, window, help

    public static func < (a: AppMenu, b: AppMenu) -> Bool { a.rawValue < b.rawValue }
}

/// Where a command sits in the menu bar. Groups in one menu are separated by a divider.
/// Commands in the same group sharing a non-nil `submenu` title coalesce into a submenu.
public struct MenuPlacement: Sendable, Hashable {
    public var menu: AppMenu
    public var group: Int
    public var submenu: String?

    public init(_ menu: AppMenu, group: Int = 0, submenu: String? = nil) {
        self.menu = menu
        self.group = group
        self.submenu = submenu
    }
}

/// How a non-toggle action behaves when pressed with auto-repeat or `⇧`.
/// Mutually exclusive by construction: a command cannot both repeat and generate `⇧`-advancing twins.
public enum ActionBehavior: Sendable, Equatable {
    /// Fires once per physical press; auto-repeat is swallowed (G-12).
    case once
    /// Navigation and zoom steps: repeats while held.
    case repeating
    /// Cull actions (M-06): fires once per press and generates a `⇧` twin that also advances.
    case shiftAdvancing
}

public enum CommandKind: Sendable, Equatable {
    /// Runs and is done.
    case action(ActionBehavior)
    /// Flips a state; the menu item shows a checkmark. Never repeats (G-12).
    case toggle
    /// A toggle that is momentary when its key is held (`Z` for 1:1); the handler gets `.releaseHold`. Never repeats.
    case toggleOrHold

    public static let action = CommandKind.action(.once)
}

/// What a command needs before it can run. Items whose needs are not met are disabled, never hidden.
public struct Requirements: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// A folder with photos is showing.
    public static let photos = Requirements(rawValue: 1)
}

/// The state enablement is decided from.
public struct CommandContext: Sendable, Equatable {
    public var mode: ViewMode
    public var hasPhotos: Bool
    public var hasWindow: Bool
    public var hasModal: Bool

    public init(mode: ViewMode, hasPhotos: Bool, hasWindow: Bool = true, hasModal: Bool = false) {
        self.mode = mode
        self.hasPhotos = hasPhotos
        self.hasWindow = hasWindow
        self.hasModal = hasModal
    }
}

/// A key and modifiers: one way to trigger a command.
public struct Shortcut: Sendable, Hashable {
    public var key: KeySpec
    public var modifiers: KeyModifiers

    public init(_ key: KeySpec, _ modifiers: KeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// One entry of the command table. The menu item, the cheat sheet, the key binding and Help search all
/// come from this value; the handler is registered by the app.
public struct Command: Sendable, Identifiable, Equatable {
    public let id: CommandID
    public var title: String
    /// Nil for a command that is not in the menu bar (rare; every command should be).
    public var menu: MenuPlacement?
    /// Empty means every mode. Applies to the command's keys too.
    public var modes: Set<ViewMode>
    /// Optional per-shortcut mode overrides; when absent, `modes` applies.
    public var shortcutModes: [Shortcut: Set<ViewMode>]
    public var requires: Requirements
    public var requiresWindow: Bool
    public var kind: CommandKind
    /// The bundled Default preset's keys for this command. The first one is shown in the menu.
    public var defaultKeys: [Shortcut]
    /// An SF Symbol name for the menu item, the same one the screen shows for this command (D-10). Nil shows none.
    public var symbol: String?
    /// Curated photography and workflow synonyms matched after title, category, and key bindings.
    public var searchAliases: [String]

    /// Navigation and zoom steps: the key repeats while held. Everything else ignores auto-repeat (G-12).
    public var repeats: Bool { kind == .action(.repeating) }
    /// Every key of this command also has a `⇧` twin that runs it and then moves to the next photo (M-06).
    public var shiftAdvances: Bool { kind == .action(.shiftAdvancing) }

    public init(_ id: CommandID, _ title: String, menu: MenuPlacement?, modes: Set<ViewMode> = [],
                shortcutModes: [Shortcut: Set<ViewMode>] = [:],
                requires: Requirements = [], requiresWindow: Bool = true, kind: CommandKind = .action,
                symbol: String? = nil, keys: [Shortcut] = [], aliases: [String] = []) {
        self.id = id
        self.title = title
        self.menu = menu
        self.modes = modes
        self.shortcutModes = shortcutModes
        self.requires = requires
        self.requiresWindow = requiresWindow
        self.kind = kind
        self.defaultKeys = keys
        self.symbol = symbol
        self.searchAliases = aliases
    }

    public var behavior: KeyBehavior {
        switch kind {
        case .action(.once), .toggle: .once
        case .action(.repeating): .repeating
        case .action(.shiftAdvancing): .once
        case .toggleOrHold: .toggleOrHold
        }
    }

    public func isEnabled(in context: CommandContext) -> Bool {
        !context.hasModal
            && (!requiresWindow || context.hasWindow)
            && (modes.isEmpty || modes.contains(context.mode))
            && (!requires.contains(.photos) || context.hasPhotos)
    }

    public func modes(for shortcut: Shortcut) -> Set<ViewMode> {
        shortcutModes[shortcut] ?? modes
    }

    /// The binding for a shortcut, plus its `⇧` twin when the command has one. A character key cannot carry
    /// `⇧`, so its twin is the character `⇧` types on a US layout (`[` becomes `{`); keys without a known
    /// shifted character get no twin.
    func bindings(for shortcut: Shortcut) -> [KeyBinding] {
        let bindingModes = modes(for: shortcut)
        var result = [KeyBinding(shortcut.key, shortcut.modifiers, modes: bindingModes, command: id, behavior: behavior)]
        guard shiftAdvances, !shortcut.modifiers.contains(.shift) else { return result }
        let twin: KeySpec? = switch shortcut.key {
        case .position: shortcut.key
        case .character(let c): Self.shifted[c].map(KeySpec.character)
        }
        if let twin {
            let modifiers: KeyModifiers = if case .position = twin { shortcut.modifiers.union(.shift) } else { shortcut.modifiers }
            result.append(KeyBinding(twin, modifiers, modes: bindingModes, command: id, behavior: .shiftAdvancing))
        }
        return result
    }

    private static let shifted: [Character: Character] = ["[": "{", "]": "}"]
}
