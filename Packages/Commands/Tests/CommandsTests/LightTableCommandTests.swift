import Testing
@testable import Commands

private func k(_ key: PhysicalKey, _ mods: KeyModifiers = []) -> Shortcut { Shortcut(.position(key), mods) }

@Test func lightTableCommandsBindWithoutConflictsInDefaultAndPhotoMechanicPresets() {
    let defaults = Keymap.resolve(table: .standard, file: nil, presets: KeymapPreset.bundled).keymap
    #expect(defaults.shortcuts(for: "cull.toggleLightTable") == [k(.t)])
    #expect(defaults.shortcuts(for: "window.lightTable") == [k(.l, [.command, .shift])])
    #expect(CommandTable.standard["cull.toggleLightTable"]?.shiftAdvances == false)

    var defaultRouter = KeyRouter(keymap: defaults)
    for (index, mode) in ViewMode.allCases.enumerated() {
        let t = Double(index * 10)
        #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, timestamp: t), mode: mode, focus: .canvas).actions == [.perform("cull.toggleLightTable")])
        #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, isRepeat: true, timestamp: t + 0.1), mode: mode, focus: .canvas).actions.isEmpty)
        _ = defaultRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, isDown: false, timestamp: t + 0.2), mode: mode, focus: .canvas)
        #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, modifiers: [.shift], timestamp: t + 1), mode: mode, focus: .canvas).actions.isEmpty)
        _ = defaultRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, modifiers: [.shift], isDown: false, timestamp: t + 1.2), mode: mode, focus: .canvas)
        #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, modifiers: [.command, .shift], timestamp: t + 2), mode: mode, focus: .canvas).actions == [.perform("window.lightTable")])
        _ = defaultRouter.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, modifiers: [.command, .shift], isDown: false, timestamp: t + 2.2), mode: mode, focus: .canvas)
    }

    let pm = Keymap.resolve(table: .standard, file: KeymapFile(preset: "photomechanic"), presets: KeymapPreset.bundled).keymap
    #expect(pm.shortcuts(for: "cull.toggleLightTable") == [k(.y)])
    #expect(pm.shortcuts(for: "cull.toggleSet") == [k(.t)])

    var pmRouter = KeyRouter(keymap: pm)
    #expect(pmRouter.handle(KeyInput(keyCode: PhysicalKey.y.rawValue, timestamp: 0), mode: .grid, focus: .canvas).actions == [.perform("cull.toggleLightTable")])
    #expect(pmRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, timestamp: 1), mode: .grid, focus: .canvas).actions == [.perform("cull.toggleSet")])
    #expect(pmRouter.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, modifiers: [.command, .shift], timestamp: 2), mode: .loupe, focus: .canvas).actions == [.perform("window.lightTable")])
}

@Test func lightTableWindowCommandWorksWithoutOpenFolderWindow() {
    let command = CommandTable.standard["window.lightTable"]
    #expect(command?.requiresWindow == false)
    #expect(command?.isEnabled(in: CommandContext(mode: .grid, hasPhotos: false, hasWindow: false)) == true)
    #expect(command?.isEnabled(in: CommandContext(mode: .loupe, hasPhotos: false, hasWindow: true)) == true)
    #expect(command?.isEnabled(in: CommandContext(mode: .grid, hasPhotos: true, hasWindow: true, hasModal: true)) == false)
}

@Test func lightTableTitleReflectsMembership() {
    #expect(SessionCommandRules.toggleLightTableTitle(allOnLightTable: false) == "Add to Light Table")
    #expect(SessionCommandRules.toggleLightTableTitle(allOnLightTable: true) == "Remove from Light Table")
}

@Test func undoAndRedoStayEnabledWhenLightTableIsEmpty() {
    let emptyWindow = CommandContext(mode: .grid, hasPhotos: false, hasWindow: true)
    let closedWindow = CommandContext(mode: .grid, hasPhotos: false, hasWindow: false)
    let modalOpen = CommandContext(mode: .grid, hasPhotos: false, hasWindow: true, hasModal: true)

    for id: CommandID in ["edit.undo", "edit.redo"] {
        let cmd = CommandTable.standard[id]
        #expect(cmd?.isEnabled(in: emptyWindow) == true)
        #expect(cmd?.isEnabled(in: closedWindow) == false)
        #expect(cmd?.isEnabled(in: modalOpen) == false)
    }
}
