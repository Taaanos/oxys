import AppKit
import Commands
import Library

/// Builds and handles the right-click context menu on photo items in Grid, Loupe, Compare, and FilmStrip (V-32).
@MainActor
final class PhotoContextMenu: NSObject {
    private unowned let model: SessionModel
    private var sharePicker: NSSharingServicePicker?

    init(model: SessionModel) {
        self.model = model
    }

    /// Returns a populated context menu for `clickedURL` (or the active photo when nil).
    /// In Grid, right-clicking an unselected photo selects only that photo; right-clicking inside an existing
    /// selection preserves the selection. In FilmStrip, right-clicking inside `loupeSelection` preserves it;
    /// otherwise it clears `loupeSelection` and makes the clicked photo current.
    func menu(clicking clickedURL: URL? = nil, inGrid: Bool = false) -> NSMenu? {
        if let clickedURL {
            if inGrid {
                if !model.folder.selection.contains(clickedURL) {
                    model.folder.clickInGrid(clickedURL, mode: .replace)
                }
            } else if !(model.filmStripVisible && model.folder.loupeSelection.contains(clickedURL)) {
                model.folder.clearLoupeSelection()
                model.folder.setCurrent(clickedURL)
            }
        }
        let targets = model.fileActionTargets
        guard !targets.isEmpty else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let rateMenu = NSMenu()
        let rateIDs: [CommandID] = ["cull.rate.1", "cull.rate.2", "cull.rate.3", "cull.rate.4", "cull.rate.5"]
        for id in rateIDs {
            rateMenu.addItem(commandItem(id))
        }
        rateMenu.addItem(.separator())
        rateMenu.addItem(commandItem("cull.rate.0"))
        let rateRoot = NSMenuItem(title: "Rate", action: nil, keyEquivalent: "")
        rateRoot.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
        rateRoot.submenu = rateMenu
        menu.addItem(rateRoot)

        menu.addItem(commandItem("cull.reject"))
        menu.addItem(commandItem("cull.rejectBurstRest"))
        let clearGroupItem = commandItem("cull.clearGroupStars")
        if clearGroupItem.isEnabled {
            menu.addItem(clearGroupItem)
        }
        let demoteGroupItem = commandItem("cull.demoteGroupStars")
        if demoteGroupItem.isEnabled {
            menu.addItem(demoteGroupItem)
        }

        let labelMenu = NSMenu()
        let labelIDs: [CommandID] = ["cull.label.red", "cull.label.yellow", "cull.label.green", "cull.label.blue", "cull.label.purple"]
        for id in labelIDs {
            labelMenu.addItem(commandItem(id))
        }
        let labelRoot = NSMenuItem(title: "Label", action: nil, keyEquivalent: "")
        labelRoot.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)
        labelRoot.submenu = labelMenu
        menu.addItem(labelRoot)

        let setsMenu = NSMenu()
        setsMenu.autoenablesItems = false
        setsMenu.addItem(commandItem("cull.toggleSet"))
        let availableSets = model.folder.availableSelectionSets(
            activeTarget: model.activeSelectionSet,
            knownSets: model.recentSelectionSets
        )
        if !availableSets.isEmpty {
            setsMenu.addItem(.separator())
            for set in availableSets {
                let action = model.folder.selectionSetAction(for: targets, target: set)
                let item = NSMenuItem(title: set.name, action: #selector(toggleNamedSet(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = set.name
                if case .removeFromSet = action { item.state = .on }
                setsMenu.addItem(item)
            }
        }
        setsMenu.addItem(.separator())
        setsMenu.addItem(commandItem("cull.chooseSet"))
        let setsRoot = NSMenuItem(title: "Sets", action: nil, keyEquivalent: "")
        setsRoot.image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: nil)
        setsRoot.submenu = setsMenu
        menu.addItem(setsRoot)
        menu.addItem(commandItem("cull.toggleLightTable"))

        menu.addItem(.separator())
        menu.addItem(commandItem("file.reveal"))
        menu.addItem(commandItem("file.copyOriginals"))
        menu.addItem(commandItem("file.copyPath"))

        if inGrid {
            let toggleItem = commandItem("view.livePhotoToggleExpand")
            if toggleItem.isEnabled {
                menu.addItem(toggleItem)
            }
        } else if model.commands.mode == .loupe {
            let replayItem = commandItem("video.livePhotoReplay")
            if replayItem.isEnabled {
                menu.addItem(replayItem)
            }
        }
        let splitItem = commandItem("photo.livePhotoSplit")
        if splitItem.isEnabled {
            menu.addItem(splitItem)
        }
        let rejoinItem = commandItem("photo.livePhotoRejoin")
        if rejoinItem.isEnabled {
            menu.addItem(rejoinItem)
        }

        let airDropItem = commandItem("file.airDrop")
        // AppKit defaults NSMenuItem(keyEquivalent: "") to [.command], which prevents Option alternates from activating.
        airDropItem.keyEquivalentModifierMask = []
        if airDropItem.image == nil {
            airDropItem.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        }
        menu.addItem(airDropItem)

        let airDropOriginalsItem = commandItem("file.airDropOriginals")
        airDropOriginalsItem.isAlternate = true
        airDropOriginalsItem.keyEquivalentModifierMask = [.option]
        if airDropOriginalsItem.image == nil {
            airDropOriginalsItem.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        }
        menu.addItem(airDropOriginalsItem)

        if model.store.localSend.isInstalled {
            let localSendItem = commandItem("file.localSend")
            // AppKit defaults NSMenuItem(keyEquivalent: "") to [.command], which prevents Option alternates from activating.
            localSendItem.keyEquivalentModifierMask = []
            if localSendItem.image == nil {
                localSendItem.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: nil)
            }
            menu.addItem(localSendItem)

            let localSendOriginalsItem = commandItem("file.localSendOriginals")
            localSendOriginalsItem.isAlternate = true
            localSendOriginalsItem.keyEquivalentModifierMask = [.option]
            if localSendOriginalsItem.image == nil {
                localSendOriginalsItem.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: nil)
            }
            menu.addItem(localSendOriginalsItem)
        }

        if targets.isEmpty {
            sharePicker = nil
            let shareItem = NSMenuItem(title: "Share", action: nil, keyEquivalent: "")
            shareItem.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            shareItem.isEnabled = false
            menu.addItem(shareItem)
        } else {
            let picker = NSSharingServicePicker(items: targets)
            sharePicker = picker
            let shareItem = picker.standardShareMenuItem
            if shareItem.image == nil {
                shareItem.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            }
            menu.addItem(shareItem)
        }

        menu.addItem(.separator())
        menu.addItem(commandItem("file.edit"))

        let editInMenu = NSMenu()
        for editor in model.store.editors.editors {
            let item = NSMenuItem(title: editor.name, action: #selector(openInEditor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = editor.id
            item.isEnabled = !targets.isEmpty && model.store.editors.isInstalled(editor)
            editInMenu.addItem(item)
        }
        let editInRoot = NSMenuItem(title: "Edit In", action: nil, keyEquivalent: "")
        editInRoot.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editInRoot.submenu = editInMenu
        editInRoot.isEnabled = !targets.isEmpty
        menu.addItem(editInRoot)

        if MediaActionPolicy.allowsExport(targets: targets, in: model.folder.photos) {
            menu.addItem(.separator())
            menu.addItem(commandItem("file.extract"))
        }
        menu.addItem(.separator())
        menu.addItem(commandItem("file.moveToTrash"))
        return menu
    }

    private func commandItem(_ id: CommandID) -> NSMenuItem {
        let center = model.commands
        guard let cmd = CommandTable.standard[id] else {
            return NSMenuItem(title: id.rawValue, action: nil, keyEquivalent: "")
        }
        let item = NSMenuItem(title: center.title(for: cmd), action: #selector(runCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id
        if let symbol = cmd.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        item.isEnabled = center.isEnabled(cmd)
        if center.isOn(cmd) { item.state = NSControl.StateValue.on }
        return item
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? CommandID else { return }
        model.commands.perform(id)
    }

    @objc private func openInEditor(_ sender: NSMenuItem) {
        guard let editorID = sender.representedObject as? String,
              let editor = model.store.editors.editors.first(where: { $0.id == editorID }) else { return }
        model.edit(in: editor)
    }

    @objc private func toggleNamedSet(_ sender: NSMenuItem) {
        guard let rawName = sender.representedObject as? String,
              let set = SelectionSet(rawName) else { return }
        model.toggleSelectionSet(set, targets: model.fileActionTargets)
    }
}
