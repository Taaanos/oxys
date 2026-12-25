import Testing
@testable import Commands

private func k(_ key: PhysicalKey, _ mods: KeyModifiers = []) -> Shortcut { Shortcut(.position(key), mods) }

@Test func selectionSetCommandsBindWithoutConflictsInDefaultAndPhotoMechanicPresets() {
    let defaults = Keymap.resolve(table: .standard, file: nil, presets: KeymapPreset.bundled).keymap
    #expect(defaults.shortcuts(for: "cull.toggleSet") == [k(.b)])
    #expect(defaults.shortcuts(for: "cull.chooseSet") == [k(.b, [.command])])
    #expect(defaults.shortcuts(for: "filter.set.active") == [k(.b, [.command, .shift])])

    var defaultRouter = KeyRouter(keymap: defaults)
    #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.b.rawValue, timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("cull.toggleSet")])
    #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.b.rawValue, modifiers: [.shift], timestamp: 1), mode: .grid, focus: .canvas).actions == [.performAdvancing("cull.toggleSet")])
    #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.b.rawValue, modifiers: [.command], timestamp: 2), mode: .grid, focus: .canvas).actions == [.perform("cull.chooseSet")])
    #expect(defaultRouter.handle(KeyInput(keyCode: PhysicalKey.b.rawValue, modifiers: [.command, .shift], timestamp: 3), mode: .loupe, focus: .canvas).actions == [.perform("filter.set.active")])

    let pm = Keymap.resolve(table: .standard, file: KeymapFile(preset: "photomechanic"), presets: KeymapPreset.bundled).keymap
    #expect(pm.shortcuts(for: "cull.toggleSet") == [k(.t)])
    var pmRouter = KeyRouter(keymap: pm)
    #expect(pmRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("cull.toggleSet")])
    #expect(pmRouter.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, modifiers: [.shift], timestamp: 1), mode: .grid, focus: .canvas).actions == [.performAdvancing("cull.toggleSet")])
    #expect(pmRouter.handle(KeyInput(keyCode: PhysicalKey.b.rawValue, timestamp: 2), mode: .loupe, focus: .canvas).actions == [.perform("overlay.highlights")])
}

@Test func selectionSetTitlesReflectMembership() {
    #expect(SessionCommandRules.toggleTargetSetTitle(targetName: "Partner", allInSet: false) == "Add to “Partner”")
    #expect(SessionCommandRules.toggleTargetSetTitle(targetName: "Partner", allInSet: true) == "Remove from “Partner”")
    #expect(SessionCommandRules.filterByTargetSetTitle(targetName: "Partner") == "In “Partner”")
}
