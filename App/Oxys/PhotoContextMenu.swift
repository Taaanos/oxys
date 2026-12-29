import AppKit
import Commands
import Library

/// Builds and handles the right-click context menu on photo items in Grid, Loupe, Compare, and FilmStrip (V-32).
@MainActor
final class PhotoContextMenu: NSObject {
    private unowned let model: SessionModel
    private let builder: CommandMenuBuilder
    private var sharePicker: NSSharingServicePicker?

    init(model: SessionModel) {
        self.model = model
        self.builder = CommandMenuBuilder(
            commands: model.commands,
            editors: model.store.editors,
            onOpenInEditor: { [unowned model] editor in model.edit(in: editor) }
        )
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

        menu.addItem(builder.rateSubmenu())
        menu.addItem(builder.commandItem("cull.reject"))
        menu.addItem(builder.commandItem("cull.rejectBurstRest"))
        let clearGroupItem = builder.commandItem("cull.clearGroupStars")
        if clearGroupItem.isEnabled {
            menu.addItem(clearGroupItem)
        }
        let demoteGroupItem = builder.commandItem("cull.demoteGroupStars")
        if demoteGroupItem.isEnabled {
            menu.addItem(demoteGroupItem)
        }

        menu.addItem(builder.labelSubmenu())

        let setsMenu = NSMenu()
        setsMenu.autoenablesItems = false
        setsMenu.addItem(builder.commandItem("cull.toggleSet"))
        let availableSets = model.folder.availableSelectionSets(
            activeTarget: model.activeSelectionSet,
            knownSets: model.recentSelectionSets
        )
        if !availableSets.isEmpty {
            setsMenu.addItem(.separator())
            for set in availableSets {
                let action = model.folder.selectionSetAction(for: targets, target: set)
                let isInSet: Bool
                if case .removeFromSet = action {
                    isInSet = true
                } else {
                    isInSet = false
                }
                setsMenu.addItem(CommandMenuBuilder.actionItem(
                    title: set.name,
                    symbol: nil,
                    target: self,
                    action: #selector(toggleNamedSet(_:)),
                    representedObject: set.name,
                    isOn: isInSet
                ))
            }
        }
        setsMenu.addItem(.separator())
        setsMenu.addItem(builder.commandItem("cull.chooseSet"))
        menu.addItem(CommandMenuBuilder.submenuItem(title: "Sets", symbol: "bookmark", menu: setsMenu))
        menu.addItem(builder.commandItem("cull.toggleLightTable"))

        menu.addItem(.separator())
        menu.addItem(builder.commandItem("file.reveal"))
        menu.addItem(builder.commandItem("file.copyOriginals"))
        menu.addItem(builder.commandItem("file.copyPath"))

        if inGrid {
            if clickedURL == nil || clickedURL == model.folder.currentURL {
                let toggleBurstItem = builder.commandItem("view.burstToggle")
                if toggleBurstItem.isEnabled {
                    menu.addItem(toggleBurstItem)
                }
            }
            let toggleItem = builder.commandItem("view.livePhotoToggleExpand")
            if toggleItem.isEnabled {
                menu.addItem(toggleItem)
            }
        } else if model.commands.mode == .loupe {
            let replayItem = builder.commandItem("video.livePhotoReplay")
            if replayItem.isEnabled {
                menu.addItem(replayItem)
            }
        }
        let splitItem = builder.commandItem("photo.livePhotoSplit")
        if splitItem.isEnabled {
            menu.addItem(splitItem)
        }
        let rejoinItem = builder.commandItem("photo.livePhotoRejoin")
        if rejoinItem.isEnabled {
            menu.addItem(rejoinItem)
        }

        addOptionAlternatePair(
            to: menu,
            primary: "file.airDrop",
            alternate: "file.airDropOriginals",
            fallbackSymbol: "square.and.arrow.up"
        )

        if model.store.localSend.isInstalled {
            addOptionAlternatePair(
                to: menu,
                primary: "file.localSend",
                alternate: "file.localSendOriginals",
                fallbackSymbol: "paperplane"
            )
        }

        let picker = NSSharingServicePicker(items: targets)
        sharePicker = picker
        let shareItem = picker.standardShareMenuItem
        if shareItem.image == nil {
            shareItem.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        }
        menu.addItem(shareItem)

        menu.addItem(.separator())
        menu.addItem(builder.commandItem("file.edit"))
        menu.addItem(builder.editInSubmenu(hasTargets: true))

        if MediaActionPolicy.allowsExport(targets: targets, in: model.folder.photos) {
            menu.addItem(.separator())
            menu.addItem(builder.commandItem("file.extract"))
        }
        menu.addItem(.separator())
        menu.addItem(builder.commandItem("file.moveToTrash"))
        return menu
    }

    private func addOptionAlternatePair(
        to menu: NSMenu,
        primary: CommandID,
        alternate: CommandID,
        fallbackSymbol: String
    ) {
        let primaryItem = builder.commandItem(primary, fallbackSymbol: fallbackSymbol)
        // AppKit defaults NSMenuItem(keyEquivalent: "") to [.command], which prevents Option alternates from activating.
        primaryItem.keyEquivalentModifierMask = []
        menu.addItem(primaryItem)

        let alternateItem = builder.commandItem(alternate, fallbackSymbol: fallbackSymbol)
        alternateItem.isAlternate = true
        alternateItem.keyEquivalentModifierMask = [.option]
        menu.addItem(alternateItem)
    }

    @objc private func toggleNamedSet(_ sender: NSMenuItem) {
        guard let rawName = sender.representedObject as? String,
              let set = SelectionSet(rawName) else { return }
        model.toggleSelectionSet(set, targets: model.fileActionTargets)
    }
}
