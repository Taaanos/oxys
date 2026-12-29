import AppKit
import Commands
import Library

/// Builds AppKit context-menu items backed by `CommandCenter` titles, availability, state, and actions (ADR-016).
@MainActor
final class CommandMenuBuilder: NSObject {
    private unowned let commands: CommandCenter
    private let editors: EditorStore
    private let onOpenInEditor: @MainActor (ExternalEditor) -> Void

    init(
        commands: CommandCenter,
        editors: EditorStore,
        onOpenInEditor: @escaping @MainActor (ExternalEditor) -> Void
    ) {
        self.commands = commands
        self.editors = editors
        self.onOpenInEditor = onOpenInEditor
    }

    func commandItem(
        _ id: CommandID,
        symbolOverride: String? = nil,
        fallbackSymbol: String? = nil
    ) -> NSMenuItem {
        guard let cmd = commands.table[id] else {
            let missing = NSMenuItem(title: id.rawValue, action: nil, keyEquivalent: "")
            missing.isEnabled = false
            return missing
        }
        let item = NSMenuItem(title: commands.title(for: cmd), action: #selector(runCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id
        if let symbol = symbolOverride ?? cmd.symbol ?? fallbackSymbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        item.isEnabled = commands.isEnabled(cmd)
        item.state = commands.isOn(cmd) ? .on : .off
        return item
    }

    func rateSubmenu() -> NSMenuItem {
        let rateMenu = NSMenu()
        rateMenu.autoenablesItems = false
        for id in CullCommand.starRatingIDs {
            rateMenu.addItem(commandItem(id))
        }
        rateMenu.addItem(.separator())
        rateMenu.addItem(commandItem(CullCommand.clearRatingID))
        return Self.submenuItem(title: "Rate", symbol: "star", menu: rateMenu)
    }

    func labelSubmenu() -> NSMenuItem {
        let labelMenu = NSMenu()
        labelMenu.autoenablesItems = false
        for id in CullCommand.labelIDs {
            labelMenu.addItem(commandItem(id))
        }
        return Self.submenuItem(title: "Label", symbol: "tag", menu: labelMenu)
    }

    func editInSubmenu(hasTargets: Bool) -> NSMenuItem {
        let editInMenu = NSMenu()
        editInMenu.autoenablesItems = false
        for editor in editors.editors {
            editInMenu.addItem(Self.actionItem(
                title: editor.name,
                symbol: nil,
                target: self,
                action: #selector(openInEditor(_:)),
                isEnabled: hasTargets && editors.isInstalled(editor),
                representedObject: editor.id
            ))
        }
        return Self.submenuItem(title: "Edit In", symbol: "square.and.pencil", menu: editInMenu, isEnabled: hasTargets)
    }

    static func submenuItem(title: String, symbol: String, menu: NSMenu, isEnabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = menu
        item.isEnabled = isEnabled
        return item
    }

    static func actionItem(
        title: String,
        symbol: String?,
        target: AnyObject,
        action: Selector,
        isEnabled: Bool = true,
        representedObject: Any? = nil,
        isOn: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = representedObject
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        item.isEnabled = isEnabled
        item.state = isOn ? .on : .off
        return item
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? CommandID else { return }
        commands.perform(id)
    }

    @objc private func openInEditor(_ sender: NSMenuItem) {
        guard let editorID = sender.representedObject as? String,
              let editor = editors.editors.first(where: { $0.id == editorID }) else { return }
        onOpenInEditor(editor)
    }
}
