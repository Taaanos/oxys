import AppKit
import Foundation
import Testing
@testable import Commands

private func resolve(_ json: String?, table: CommandTable = .standard) -> ResolvedKeymap {
    Keymap.resolve(table: table, userFile: json.map { Data($0.utf8) })
}

private func keys(_ r: ResolvedKeymap, _ id: CommandID) -> [Shortcut] { r.keymap.shortcuts(for: id) }

@Test func standardTableHasUniqueIDsAndNoDefaultKeyConflicts() {
    let table = CommandTable.standard
    #expect(Set(table.commands.map(\.id)).count == table.commands.count)
    let bindings = table.defaultBindings
    for (i, a) in bindings.enumerated() {
        for b in bindings[(i + 1)...] where a.key == b.key && a.modifiers == b.modifiers {
            #expect(!(a.modes.isEmpty || b.modes.isEmpty || !a.modes.isDisjoint(with: b.modes)),
                    "\(a.command.rawValue) and \(b.command.rawValue) share a key")
        }
    }
}

@Test func addingACommandGivesAMenuItemAndAKey() {
    let table = CommandTable(CommandTable.standard.commands + [
        Command("test.extra", "Reject", menu: .init(.photo, group: 9), modes: [.loupe], keys: [Shortcut(.position(.q))]),
    ])
    #expect(table.groups(in: .photo).last?.map(\.id) == ["test.extra"])
    let r = resolve(nil, table: table)
    #expect(keys(r, "test.extra") == [Shortcut(.position(.q))])
    var router = KeyRouter(keymap: r.keymap)
    let result = router.handle(KeyInput(keyCode: PhysicalKey.q.rawValue, timestamp: 0), mode: .loupe, focus: .canvas)
    #expect(result.actions == [.perform("test.extra")])
    // Its modes carry over to the key.
    let grid = router.handle(KeyInput(keyCode: PhysicalKey.q.rawValue, timestamp: 1), mode: .grid, focus: .canvas)
    #expect(!grid.consumed)
}

@Test func menuGroupsKeepTableOrderAndSeparateGroups() {
    let table = CommandTable([
        Command("a", "A", menu: .init(.view, group: 1)),
        Command("b", "B", menu: .init(.view, group: 0)),
        Command("c", "C", menu: .init(.view, group: 1)),
        Command("d", "D", menu: .init(.file)),
    ])
    #expect(table.groups(in: .view).map { $0.map(\.id.rawValue) } == [["b"], ["a", "c"]])
    #expect(table.groups(in: .filter).isEmpty)
}

@Test func standardMenuOrder() {
    #expect(AppMenu.allCases.map { "\($0)" } == ["app", "file", "edit", "view", "photo", "filter", "window", "help"])
}

@Test func enablement() {
    let nav = CommandTable.standard["nav.next"]!
    #expect(!nav.isEnabled(in: .init(mode: .loupe, hasPhotos: false)))
    #expect(nav.isEnabled(in: .init(mode: .loupe, hasPhotos: true)))
    #expect(CommandTable.standard["file.open"]!.isEnabled(in: .init(mode: .loupe, hasPhotos: false)))
    let loupeOnly = Command("x", "X", menu: nil, modes: [.loupe])
    #expect(!loupeOnly.isEnabled(in: .init(mode: .grid, hasPhotos: true)))
}

@Test func navigationKeysRepeatAndOthersDoNot() {
    let r = resolve(nil)
    var router = KeyRouter(keymap: r.keymap)
    let right = PhysicalKey.rightArrow.rawValue
    _ = router.handle(KeyInput(keyCode: right, timestamp: 0), mode: .loupe, focus: .canvas)
    let again = router.handle(KeyInput(keyCode: right, isRepeat: true, timestamp: 0.5), mode: .loupe, focus: .canvas)
    #expect(again.actions == [.perform("nav.next")])
    let home = PhysicalKey.home.rawValue
    _ = router.handle(KeyInput(keyCode: home, timestamp: 1), mode: .loupe, focus: .canvas)
    #expect(router.handle(KeyInput(keyCode: home, isRepeat: true, timestamp: 1.5), mode: .loupe, focus: .canvas).actions.isEmpty)
}

@Test func noUserFileMeansDefaults() {
    let r = resolve(nil)
    #expect(r.problems.isEmpty)
    #expect(keys(r, "nav.next") == [Shortcut(.position(.rightArrow))])
    #expect(keys(r, "file.open") == [Shortcut(.position(.o), [.command])])
}

@Test func userFileReplacesACommandsKeys() {
    let r = resolve(#"{"version":1,"bindings":{"nav.next":[{"position":"d"},{"position":"rightArrow","modifiers":["shift"]}]}}"#)
    #expect(r.problems.isEmpty)
    #expect(keys(r, "nav.next") == [Shortcut(.position(.d)), Shortcut(.position(.rightArrow), [.shift])])
    // Replacing keeps the command's own behavior.
    #expect(r.keymap.bindings.filter { $0.command == "nav.next" }.allSatisfy { $0.behavior == .repeating })
    #expect(keys(r, "nav.previous") == [Shortcut(.position(.leftArrow))])
}

@Test func emptyListUnbinds() {
    let r = resolve(#"{"version":1,"bindings":{"nav.last":[]}}"#)
    #expect(keys(r, "nav.last").isEmpty)
}

@Test func aClaimedKeyIsTakenFromTheDefaultOwner() {
    let r = resolve(#"{"version":1,"bindings":{"nav.last":[{"position":"leftArrow"}]}}"#)
    #expect(keys(r, "nav.last") == [Shortcut(.position(.leftArrow))])
    #expect(keys(r, "nav.previous").isEmpty)
}

@Test func characterBindingsParse() {
    let r = resolve(#"{"version":1,"bindings":{"nav.first":[{"character":"[","modifiers":["command"]}]}}"#)
    #expect(keys(r, "nav.first") == [Shortcut(.character("["), [.command])])
}

@Test func badEntriesAreSkippedAndReportedWhileTheRestApplies() {
    let r = resolve(#"""
    {"version":1,"bindings":{
      "cull.reject":[{"position":"q"}],
      "nope":[{"position":"x"}],
      "nav.next":[{"position":"notAKey"}],
      "nav.previous":[{"position":"a","character":"b"}],
      "nav.first":[{"character":"ab"}],
      "nav.last":[{"character":"[","modifiers":["shift"]}],
      "file.open":[{"position":"p","modifiers":["hyper"]}]}}
    """#)
    #expect(r.problems.count == 6)
    #expect(keys(r, "cull.reject") == [Shortcut(.position(.q))])
    // Commands named in the file lose their defaults even when every entry was bad: the file said so.
    #expect(keys(r, "nav.next").isEmpty)
}

@Test func twoUserBindingsOnOneKeyKeepTheFirstByName() {
    let r = resolve(#"{"version":1,"bindings":{"nav.first":[{"position":"g"}],"nav.last":[{"position":"g"}]}}"#)
    #expect(keys(r, "nav.first") == [Shortcut(.position(.g))])
    #expect(keys(r, "nav.last").isEmpty)
    #expect(r.problems.count == 1)
}

@Test func unreadableOrNewerFilesLeaveDefaults() {
    for json in ["not json", #"{"version":2,"bindings":{"nav.next":[]}}"#] {
        let r = resolve(json)
        #expect(r.problems.count == 1)
        #expect(keys(r, "nav.next") == [Shortcut(.position(.rightArrow))])
    }
}

@Test func cullKeysHaveShiftTwinsThatAdvance() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    func press(_ key: PhysicalKey, _ mods: KeyModifiers = [], at t: Double, character: Character? = nil) -> [RoutedAction] {
        let down = router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, timestamp: t, character: character), mode: .loupe, focus: .canvas).actions
        _ = router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, isDown: false, timestamp: t + 0.05), mode: .loupe, focus: .canvas)
        return down
    }
    #expect(press(.digit3, at: 0) == [.perform("cull.rate.3")])
    #expect(press(.digit3, [.shift], at: 1) == [.performAdvancing("cull.rate.3")])
    #expect(press(.keypad3, [.shift], at: 2) == [.performAdvancing("cull.rate.3")])
    #expect(press(.x, [.shift], at: 3) == [.performAdvancing("cull.reject")])
    #expect(press(.leftBracket, at: 4, character: "[") == [.perform("cull.rate.down")])
    #expect(press(.rightBracket, [.shift], at: 5, character: "}") == [.performAdvancing("cull.rate.up")])
    // Purple is menu-only.
    #expect(!resolve(nil).keymap.bindings.contains { $0.command == "cull.label.purple" })
}

@Test func cullKeysIgnoreAutoRepeat() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    let key = PhysicalKey.digit4.rawValue
    #expect(router.handle(KeyInput(keyCode: key, timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("cull.rate.4")])
    let repeated = router.handle(KeyInput(keyCode: key, isRepeat: true, timestamp: 0.5), mode: .loupe, focus: .canvas)
    #expect(repeated.consumed && repeated.actions.isEmpty)
    // Grid joins the cull modes in M-12.
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.digit5.rawValue, timestamp: 1), mode: .grid, focus: .canvas).actions == [.perform("cull.rate.5")])
}

@Test func gridKeysBelongToGridAndGComesBack() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    func press(_ key: PhysicalKey, _ mode: ViewMode, at t: Double, character: Character? = nil) -> [RoutedAction] {
        router.handle(KeyInput(keyCode: key.rawValue, timestamp: t, character: character), mode: mode, focus: .canvas).actions
    }
    #expect(press(.downArrow, .grid, at: 0) == [.perform("nav.down")])
    #expect(press(.downArrow, .loupe, at: 1) == [.perform("info.fieldNext")])   // M-16: Loupe's ↓ walks the EXIF values
    #expect(press(.return, .grid, at: 2) == [.perform("view.loupe")])
    #expect(press(.space, .grid, at: 3) == [.perform("view.loupe")])
    #expect(press(.return, .loupe, at: 4).isEmpty)
    #expect(press(.space, .loupe, at: 4.5) == [.perform("video.playPause")])  // B-33: Space toggles play/pause in Loupe
    #expect(press(.g, .loupe, at: 5) == [.perform("view.grid")])
    #expect(press(.g, .grid, at: 6).isEmpty)
    #expect(press(.minus, .grid, at: 7, character: "-") == [.perform("grid.smaller")])
    #expect(press(.equal, .grid, at: 8, character: "=") == [.perform("grid.larger")])
    #expect(press(.minus, .loupe, at: 9, character: "-") == [.perform("zoom.out")])  // M-15 gives it Loupe's meaning
}

@Test func menuShowsTheBareKeyNotTheShiftTwin() {
    let keys = resolve(nil).keymap.shortcuts(for: "cull.rate.3")
    #expect(keys.first == Shortcut(.position(.digit3)))
    #expect(keys.count == 2)
}

/// Every transition of the PRD's mode diagram that exists before Compare (V-08), by key.
@Test func modeDiagramTransitionsWorkByKey() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    var t = 0.0
    func press(_ key: PhysicalKey, _ mode: ViewMode) -> [RoutedAction] {
        t += 1
        return router.handle(KeyInput(keyCode: key.rawValue, timestamp: t), mode: mode, focus: .canvas).actions
    }
    #expect(press(.e, .grid) == [.perform("view.loupe")])
    #expect(press(.return, .grid) == [.perform("view.loupe")])
    #expect(press(.g, .loupe) == [.perform("view.grid")])
    #expect(press(.escape, .loupe) == [.perform("view.grid")])
    // Compare's two exits, and the two ways in.
    #expect(press(.c, .grid) == [.perform("compare.enter")])
    #expect(press(.c, .loupe) == [.perform("compare.enter")])
    #expect(press(.c, .compare).isEmpty)
    #expect(press(.e, .compare) == [.perform("view.loupe")])
    #expect(press(.g, .compare) == [.perform("view.grid")])
    #expect(press(.escape, .compare) == [.perform("compare.exit")])
    // Esc in Grid cancels the selection (the command is unavailable when nothing is selected); G does nothing in Grid.
    #expect(press(.escape, .grid) == [.perform("select.cancel")])
    #expect(press(.g, .grid).isEmpty)
    // E does nothing in Loupe.
    #expect(press(.e, .loupe).isEmpty)
}

@Test func tabTogglesFocusModeInEveryModeEvenWithoutPhotos() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    for (i, mode) in ViewMode.allCases.enumerated() {
        let r = router.handle(KeyInput(keyCode: PhysicalKey.tab.rawValue, timestamp: Double(i)), mode: mode, focus: .canvas)
        #expect(r.actions == [.perform("view.focus")])
    }
    for mode in ViewMode.allCases {
        #expect(CommandTable.standard["view.focus"]!.isEnabled(in: .init(mode: mode, hasPhotos: false)))
    }
    // Option-Tab switches Compare's active side and does nothing in Grid and Loupe; Option-Command-T hides the toolbar alone.
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.tab.rawValue, modifiers: [.option], timestamp: 20), mode: .compare, focus: .canvas).actions
            == [.perform("compare.switchSide")])
    for (i, mode) in [ViewMode.grid, .loupe].enumerated() {
        #expect(router.handle(KeyInput(keyCode: PhysicalKey.tab.rawValue, modifiers: [.option], timestamp: Double(30 + i)), mode: mode, focus: .canvas).actions.isEmpty)
    }
    for (i, mode) in ViewMode.allCases.enumerated() {
        let r = router.handle(KeyInput(keyCode: PhysicalKey.t.rawValue, modifiers: [.option, .command], timestamp: Double(10 + i)),
                              mode: mode, focus: .canvas)
        #expect(r.actions == [.perform("view.chrome")])
    }
}

@Test func zKeyTogglesAndHoldReleases() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    let z = PhysicalKey.z.rawValue
    // Tap: down toggles, a quick up does nothing more.
    #expect(router.handle(KeyInput(keyCode: z, timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("zoom.toggle")])
    #expect(router.handle(KeyInput(keyCode: z, isDown: false, timestamp: 0.05), mode: .loupe, focus: .canvas).actions.isEmpty)
    // Hold: down toggles, up after the threshold toggles back.
    #expect(router.handle(KeyInput(keyCode: z, timestamp: 1), mode: .loupe, focus: .canvas).actions == [.perform("zoom.toggle")])
    #expect(router.handle(KeyInput(keyCode: z, isDown: false, timestamp: 2), mode: .loupe, focus: .canvas).actions == [.releaseHold("zoom.toggle")])
    // Not in Grid.
    #expect(router.handle(KeyInput(keyCode: z, timestamp: 3), mode: .grid, focus: .canvas).actions.isEmpty)
}

@Test func commandDigitsZoomWhilePlainDigitsRate() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    let one = PhysicalKey.digit1.rawValue, zero = PhysicalKey.digit0.rawValue
    #expect(router.handle(KeyInput(keyCode: one, modifiers: [.command], timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("zoom.actual")])
    #expect(router.handle(KeyInput(keyCode: zero, modifiers: [.command], timestamp: 1), mode: .loupe, focus: .canvas).actions == [.perform("zoom.fit")])
    #expect(router.handle(KeyInput(keyCode: one, timestamp: 2), mode: .loupe, focus: .canvas).actions == [.perform("cull.rate.1")])
}

@Test func zoomStepsPanAndStickyKeys() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    func actions(_ key: PhysicalKey, _ mods: KeyModifiers, mode: ViewMode = .loupe, t: Double) -> [RoutedAction] {
        let input = KeyInput(keyCode: key.rawValue, modifiers: mods, timestamp: t, character: key == .equal ? "=" : key == .minus ? "-" : nil)
        defer { _ = router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, isDown: false, timestamp: t + 0.01), mode: mode, focus: .canvas) }
        return router.handle(input, mode: mode, focus: .canvas).actions
    }
    #expect(actions(.equal, [], t: 0) == [.perform("zoom.in")])
    #expect(actions(.minus, [], t: 1) == [.perform("zoom.out")])
    #expect(actions(.equal, [.command], t: 2) == [.perform("zoom.in")])
    #expect(actions(.equal, [.command, .shift], t: 3) == [.perform("zoom.in")])
    #expect(actions(.minus, [.command], t: 4) == [.perform("zoom.out")])
    // Grid keeps the same keys for its thumbnails.
    #expect(actions(.equal, [], mode: .grid, t: 5) == [.perform("grid.larger")])
    #expect(actions(.equal, [.command], mode: .grid, t: 6) == [.perform("grid.larger")])
    // ⌥-arrows pan, bare arrows still navigate.
    #expect(actions(.leftArrow, [.option], t: 7) == [.perform("pan.left")])
    #expect(actions(.downArrow, [.option, .shift], t: 8) == [.perform("pan.pageDown")])
    #expect(actions(.rightArrow, [], t: 9) == [.perform("nav.next")])
    #expect(actions(.leftArrow, [.option], mode: .grid, t: 10).isEmpty)
    // ⌥Z is sticky zoom, not Z's toggle.
    #expect(actions(.z, [.option], t: 11) == [.perform("zoom.sticky")])
    #expect(actions(.z, [], t: 12) == [.perform("zoom.toggle")])
    // ⌥L toggles lens correction in Loupe and Compare, not Grid.
    #expect(actions(.l, [.option], t: 13) == [.perform("zoom.lensCorrection")])
    #expect(actions(.l, [.option], mode: .compare, t: 14) == [.perform("zoom.lensCorrection")])
    #expect(actions(.l, [.option], mode: .grid, t: 15).isEmpty)
    // ⌥⌘C copies path in every mode.
    #expect(actions(.c, [.command, .option], t: 16) == [.perform("file.copyPath")])
    #expect(actions(.c, [.command, .option], mode: .grid, t: 17) == [.perform("file.copyPath")])
}

@Test func fKeyTogglesPeakingAndHoldReleases() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    let f = PhysicalKey.f.rawValue
    func handle(_ input: KeyInput, _ mode: ViewMode = .loupe) -> [RoutedAction] { router.handle(input, mode: mode, focus: .canvas).actions }
    // Tap: down toggles, a quick up does nothing more.
    #expect(handle(KeyInput(keyCode: f, timestamp: 0)) == [.perform("overlay.peaking")])
    #expect(handle(KeyInput(keyCode: f, isDown: false, timestamp: 0.05)).isEmpty)
    // Hold: it shows while held and goes back on release.
    #expect(handle(KeyInput(keyCode: f, timestamp: 1)) == [.perform("overlay.peaking")])
    #expect(handle(KeyInput(keyCode: f, isDown: false, timestamp: 2)) == [.releaseHold("overlay.peaking")])
    // ⇧F switches the mode, ⌘F is still the filename search, and neither peaking key works in Grid.
    #expect(handle(KeyInput(keyCode: f, modifiers: [.shift], timestamp: 3)) == [.perform("overlay.peakingMode")])
    _ = handle(KeyInput(keyCode: f, modifiers: [.shift], isDown: false, timestamp: 3.05))
    #expect(handle(KeyInput(keyCode: f, modifiers: [.command], timestamp: 4)) == [.perform("filter.find")])
    _ = handle(KeyInput(keyCode: f, modifiers: [.command], isDown: false, timestamp: 4.05))
    #expect(handle(KeyInput(keyCode: f, timestamp: 5), .grid).isEmpty)
    #expect(handle(KeyInput(keyCode: f, modifiers: [.shift], timestamp: 6), .grid).isEmpty)
}

@Test func hAndSToggleClippingAndHoldRelease() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    func handle(_ key: PhysicalKey, _ mods: KeyModifiers = [], down: Bool = true, at t: Double, _ mode: ViewMode = .loupe) -> [RoutedAction] {
        router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, isDown: down, timestamp: t), mode: mode, focus: .canvas).actions
    }
    // Tap: down toggles, a quick up does nothing more. Hold: released on key-up.
    #expect(handle(.h, at: 0) == [.perform("overlay.highlights")])
    #expect(handle(.h, down: false, at: 0.05).isEmpty)
    #expect(handle(.h, at: 1) == [.perform("overlay.highlights")])
    #expect(handle(.h, down: false, at: 2) == [.releaseHold("overlay.highlights")])
    #expect(handle(.s, at: 3) == [.perform("overlay.shadows")])
    #expect(handle(.s, down: false, at: 4) == [.releaseHold("overlay.shadows")])
    // ⌥H opens the thresholds, and neither key works in Grid.
    #expect(handle(.h, [.option], at: 5) == [.perform("overlay.clippingThresholds")])
    _ = handle(.h, [.option], down: false, at: 5.05)
    #expect(handle(.h, at: 6, .grid).isEmpty)
    #expect(handle(.s, at: 7, .grid).isEmpty)
}

@Test func pKeyTogglesFocusPointsAndHoldReleases() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    func handle(_ key: PhysicalKey, _ mods: KeyModifiers = [], down: Bool = true, at t: Double, _ mode: ViewMode = .loupe) -> [RoutedAction] {
        router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, isDown: down, timestamp: t), mode: mode, focus: .canvas).actions
    }
    // Tap: down toggles, quick up does nothing.
    #expect(handle(.p, at: 0) == [.perform("overlay.focusPoints")])
    #expect(handle(.p, down: false, at: 0.05).isEmpty)
    // Hold: down toggles, release after threshold toggles back.
    #expect(handle(.p, at: 1, .compare) == [.perform("overlay.focusPoints")])
    #expect(handle(.p, down: false, at: 2, .compare) == [.releaseHold("overlay.focusPoints")])
    // Disabled in Grid; ⌥P remains the RAW badge toggle.
    #expect(handle(.p, at: 3, .grid).isEmpty)
    #expect(handle(.p, [.option], at: 4, .loupe) == [.perform("info.truthBadge")])
}

@Test func exifKeysLiveInLoupeOnly() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    func press(_ key: PhysicalKey, _ mode: ViewMode, _ mods: KeyModifiers = [], at t: Double) -> [RoutedAction] {
        router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, timestamp: t), mode: mode, focus: .canvas).actions
    }
    #expect(press(.i, .loupe, at: 0) == [.perform("info.cycle")])
    #expect(press(.i, .loupe, [.shift], at: 0) == [.perform("info.histogram")])   // M-17
    #expect(press(.i, .loupe, [.option], at: 0) == [.perform("info.decision")])   // the decision, in the strip or the corner
    #expect(press(.i, .compare, [.option], at: 0) == [.perform("info.decision")])
    #expect(press(.i, .grid, [.option], at: 0).isEmpty)
    #expect(press(.i, .grid, at: 1).isEmpty)
    #expect(press(.p, .loupe, [.option], at: 0) == [.perform("info.truthBadge")])   // V-24
    #expect(press(.p, .compare, [.option], at: 0) == [.perform("info.truthBadge")])
    #expect(press(.p, .grid, [.option], at: 0).isEmpty)
    // The inspector opens from every mode (M-18). It has no key to move focus in: a click does that (V-24).
    for mode in [ViewMode.grid, .loupe] {
        #expect(press(.i, mode, [.command, .option], at: 1) == [.perform("info.inspector")])
        #expect(press(.i, mode, [.command, .control], at: 1).isEmpty)
    }
    #expect(press(.f, .loupe, [.command, .option], at: 1) == [.perform("view.filmstrip")])   // V-20
    #expect(press(.f, .grid, [.command, .option], at: 1) == [])
    #expect(press(.upArrow, .loupe, at: 2) == [.perform("info.fieldPrevious")])
    #expect(press(.c, .loupe, [.command], at: 3) == [.perform("file.copyOriginals")])
    #expect(press(.c, .grid, [.command], at: 4) == [.perform("file.copyOriginals")])
    #expect(press(.c, .compare, [.command], at: 5) == [.perform("file.copyOriginals")])
}

@Test func copyOriginalsCommandAndShortcuts() {
    let table = CommandTable.standard
    let copy = table["file.copyOriginals"]
    #expect(copy?.title == "Copy Originals")
    #expect(copy?.menu == .init(.photo, group: 4))
    #expect(copy?.symbol == "doc.on.doc")
    #expect(copy?.requires == .photos)
    #expect(copy?.modes.isEmpty == true)
    #expect(copy?.defaultKeys == [Shortcut(.position(.c), [.command])])

    var router = KeyRouter(keymap: resolve(nil).keymap)
    for (index, mode) in ViewMode.allCases.enumerated() {
        let t = Double(index)
        let down = router.handle(KeyInput(keyCode: PhysicalKey.c.rawValue, modifiers: [.command], timestamp: t), mode: mode, focus: .canvas)
        _ = router.handle(KeyInput(keyCode: PhysicalKey.c.rawValue, modifiers: [.command], isDown: false, timestamp: t + 0.01), mode: mode, focus: .canvas)
        #expect(down.actions == [.perform("file.copyOriginals")])
    }
    let path = router.handle(KeyInput(keyCode: PhysicalKey.c.rawValue, modifiers: [.command, .option], timestamp: 10), mode: .loupe, focus: .canvas)
    #expect(path.actions == [.perform("file.copyPath")])
}

@Test func selectionCommandsHaveTheirKeysAndWorkInEveryMode() {
    let table = CommandTable.standard
    let expected: [(String, Shortcut)] = [
        ("select.all", Shortcut(.position(.a), [.command])),
        ("select.none", Shortcut(.position(.a), [.command, .shift])),
        ("select.invert", Shortcut(.position(.i), [.command, .shift])),
        ("select.deselectActive", Shortcut(.position(.slash))),
        ("select.by", Shortcut(.position(.a), [.command, .option])),
    ]
    for (id, shortcut) in expected {
        let command = table[CommandID(rawValue: id)]
        #expect(command?.defaultKeys == [shortcut], "\(id)")
        #expect(command?.menu != nil, "\(id)")
        #expect(command?.modes.isEmpty == true, "\(id) works in Grid and Loupe")
    }
    #expect(table["select.extendNext"]?.modes == [.grid])
}

@Test func everyCommandHasAMenuPlacementAndACheatSheetGroup() {
    for command in CommandTable.standard.commands {
        #expect(command.menu != nil, "\(command.id.rawValue) is not in a menu")
        #expect(command.cheatGroup != nil, "\(command.id.rawValue) has no cheat-sheet group")
    }
}

@Test func cheatSheetListsOnlyTheModesCommandsWithTheirKeys() {
    let keymap = resolve(nil).keymap
    func ids(_ mode: ViewMode) -> Set<CommandID> {
        Set(CheatSheet.sections(table: .standard, keymap: keymap, mode: mode).flatMap { $0.entries.map(\.id) })
    }
    #expect(ids(.loupe).contains("zoom.toggle") && !ids(.grid).contains("zoom.toggle"))
    #expect(ids(.grid).contains("select.extendNext") && !ids(.loupe).contains("select.extendNext"))
    #expect(ids(.grid).contains("help.cheatsheet") && ids(.loupe).contains("cull.reject"))
    let sections = CheatSheet.sections(table: .standard, keymap: keymap, mode: .loupe)
    #expect(sections.map(\.group) == sections.map(\.group).sorted())
    #expect(sections.first { $0.group == .cull }?.entries.first { $0.id == "cull.reject" }?.shortcuts == [Shortcut(.position(.x))])
}

@Test func theCommandBarKeyIsCommandKAndQuestionMark() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    let k = PhysicalKey.k.rawValue
    let result = router.handle(KeyInput(keyCode: k, modifiers: [.command], timestamp: 0), mode: .grid, focus: .canvas)
    #expect(result.actions == [.perform("help.cheatsheet")])
    let slash = PhysicalKey.slash.rawValue
    let question = router.handle(KeyInput(keyCode: slash, modifiers: [.shift], timestamp: 1, character: "?"), mode: .grid, focus: .canvas)
    #expect(question.actions == [.perform("help.cheatsheet")])
    #expect(CommandTable.standard["help.cheatsheet"]?.title == "Command Bar…")
}

@MainActor @Test func commandBarSearchRanksMatchesAndEnabledFirst() throws {
    let keymap = resolve(nil).keymap
    let sections = CheatSheet.sections(
        table: .standard,
        keymap: keymap,
        mode: .loupe,
        isEnabled: { $0.id != "cull.reject" }
    )
    let rejectResults = CheatSheet.search(sections: sections, query: "reject")
    let burstIndex = try #require(rejectResults.firstIndex { $0.id == "cull.rejectBurstRest" })
    let rejectIndex = try #require(rejectResults.firstIndex { $0.id == "cull.reject" })
    #expect(rejectResults[burstIndex].isEnabled)
    #expect(!rejectResults[rejectIndex].isEnabled)
    #expect(burstIndex < rejectIndex)

    // "Edges" (.overlays, later in section order) is a titlePrefix match for "ed", outranking "Red Label" (.cull, titleContains).
    let edResults = CheatSheet.search(sections: sections, query: "ed")
    let edgesIndex = try #require(edResults.firstIndex { $0.id == "overlay.peakingEdges" })
    let redIndex = try #require(edResults.firstIndex { $0.id == "cull.label.red" })
    #expect(edgesIndex == 0)
    #expect(edgesIndex < redIndex)

    // "Focus Peaking" (.overlays) is a titlePrefix match for "focus", outranking "Enter Focus Mode" (.navigation, wordPrefix).
    let focusResults = CheatSheet.search(sections: sections, query: "focus")
    let peakingIndex = try #require(focusResults.firstIndex { $0.id == "overlay.peaking" })
    let focusModeIndex = try #require(focusResults.firstIndex { $0.id == "view.focus" })
    #expect(peakingIndex == 0)
    #expect(peakingIndex < focusModeIndex)

    let zoomResults = CheatSheet.search(sections: sections, query: "zoom")
    #expect(zoomResults.first?.title.lowercased().hasPrefix("zoom") == true)

    let shortcutResults = CheatSheet.search(sections: sections, query: "⌘K")
    #expect(shortcutResults.contains { $0.id == "help.cheatsheet" })
}

@Test func commandBarStepSelectionSkipsDisabledEntries() {
    let entries: [CheatSection.Entry] = [
        .init(id: "file.open", group: .file, title: "Open", symbol: nil, shortcuts: [], advances: false, isEnabled: true, isOn: false),
        .init(id: "cull.reject", group: .cull, title: "Reject", symbol: nil, shortcuts: [], advances: false, isEnabled: false, isOn: false),
        .init(id: "help.cheatsheet", group: .help, title: "Command Bar", symbol: nil, shortcuts: [], advances: false, isEnabled: true, isOn: false),
    ]
    #expect(CheatSheet.stepSelection(in: entries, from: "file.open", by: 1) == "help.cheatsheet")
    #expect(CheatSheet.stepSelection(in: entries, from: "help.cheatsheet", by: 1) == "file.open")
    #expect(CheatSheet.stepSelection(in: entries, from: "file.open", by: -1) == "help.cheatsheet")
    #expect(CheatSheet.stepSelection(in: entries.map { var e = $0; e.isEnabled = false; return e }, from: nil, by: 1) == nil)
}

/// V-09: Compare takes the zoom, pan, RAW and overlay keys of Loupe, and `⇧Z` links the panes. `⇧Z` is Compare's alone.
@Test func compareTakesLoupesZoomPanAndOverlayKeys() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    var t = 0.0
    func press(_ key: PhysicalKey, _ mode: ViewMode, _ modifiers: KeyModifiers = []) -> [RoutedAction] {
        t += 1
        return router.handle(KeyInput(keyCode: key.rawValue, modifiers: modifiers, timestamp: t), mode: mode, focus: .canvas).actions
    }
    #expect(press(.z, .compare, .shift) == [.perform("zoom.link")])
    #expect(press(.z, .loupe, .shift).isEmpty)
    #expect(press(.z, .grid, .shift).isEmpty)
    for mode in [ViewMode.loupe, .compare] {
        #expect(press(.z, mode) == [.perform("zoom.toggle")])
        #expect(press(.leftArrow, mode, .option) == [.perform("pan.left")])
        #expect(press(.r, mode) == [.perform("zoom.raw")])
        #expect(press(.f, mode, .shift) == [.perform("overlay.peakingMode")])
        #expect(press(.h, mode, .option) == [.perform("overlay.clippingThresholds")])
        #expect(press(.p, mode) == [.perform("overlay.focusPoints")])
        #expect(press(.i, mode) == [.perform("info.cycle")])
    }
    // Shift-R (always develop) stays in Loupe: in Compare, `R` develops both panes.
    #expect(press(.r, .compare, .shift).isEmpty)
}

@Test func compareKeysWorkByKeyInCompareOnly() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    var t = 0.0
    func press(_ key: PhysicalKey, _ mode: ViewMode, _ modifiers: KeyModifiers = []) -> [RoutedAction] {
        t += 1
        return router.handle(KeyInput(keyCode: key.rawValue, modifiers: modifiers, timestamp: t), mode: mode, focus: .canvas).actions
    }
    #expect(press(.leftArrow, .compare) == [.perform("nav.previous")])
    #expect(press(.rightArrow, .compare) == [.perform("nav.next")])
    #expect(press(.tab, .compare, [.option]) == [.perform("compare.switchSide")])
    #expect(press(.tab, .compare) == [.perform("view.focus")])
    #expect(press(.downArrow, .compare) == [.perform("compare.swap")])
    #expect(press(.upArrow, .compare) == [.perform("compare.advance")])
    #expect(press(.x, .compare, .shift) == [.performAdvancing("cull.reject")])
    #expect(press(.x, .compare) == [.perform("cull.reject")])
    #expect(press(.digit3, .compare, .shift) == [.performAdvancing("cull.rate.3")])
    // The same keys keep their old meaning elsewhere.
    #expect(press(.tab, .loupe) == [.perform("view.focus")])
    #expect(press(.downArrow, .loupe) == [.perform("info.fieldNext")])
    #expect(press(.upArrow, .grid) == [.perform("nav.up")])
    #expect(press(.downArrow, .grid) == [.perform("nav.down")])
}

@Test func autoAdvanceKeyToggles() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    for mode in [ViewMode.grid, .loupe, .compare] {
        let down = router.handle(KeyInput(keyCode: PhysicalKey.a.rawValue, timestamp: 0), mode: mode, focus: .canvas)
        #expect(down.actions == [.perform("cull.autoAdvance")])
        _ = router.handle(KeyInput(keyCode: PhysicalKey.a.rawValue, isDown: false, timestamp: 0.01), mode: mode, focus: .canvas)
    }
    // ⇧A is not a twin of anything: the toggle does not advance.
    #expect(CommandTable.standard["cull.autoAdvance"]?.shiftAdvances == false)
}

@Test func editCommandsHaveTheirKeys() {
    let r = resolve(nil)
    #expect(keys(r, "file.edit") == [Shortcut(.position(.e), [.command])])
    #expect(keys(r, "file.editIn") == [Shortcut(.position(.e), [.command, .option])])
    #expect(CommandTable.standard["file.edit"]?.menu?.menu == .photo)
}

@Test func extractCommandsHaveTheirKeys() {
    let r = resolve(nil)
    #expect(keys(r, "file.extract") == [Shortcut(.position(.e), [.command, .shift])])
    #expect(keys(r, "file.extractCancel") == [Shortcut(.position(.period), [.command])])
    #expect(CommandTable.standard["file.extract"]?.menu?.menu == .photo)
    #expect(CommandTable.standard["file.extract"]?.title == "Export…")
}

@Test func everyMenuSymbolIsARealSFSymbol() {
    let withSymbol = CommandTable.standard.commands.filter { $0.symbol != nil }
    #expect(!withSymbol.isEmpty)
    for command in withSymbol {
        #expect(NSImage(systemSymbolName: command.symbol!, accessibilityDescription: nil) != nil,
                "\(command.id.rawValue) has an unknown symbol \(command.symbol!)")
    }
}

@Test func ratingItemsCarryNoSymbol() {
    let ratingCommands = CommandTable.standard.commands.filter { $0.id.rawValue.hasPrefix("cull.rate.") }
    #expect(!ratingCommands.isEmpty)
    for command in ratingCommands {
        #expect(command.symbol == nil, "\(command.id.rawValue)")
    }
}

@Test func menuNodesGroupsConsecutiveSubmenuItemsAndSplitsToggleChoicesFromActions() {
    let viewGroups = CommandTable.standard.menuNodes(in: .view)
    let nodes = viewGroups.flatMap { $0 }
    let peakingSubmenu = nodes.compactMap { node -> [[Command]]? in
        if case .submenu(let title, let groups) = node, title == "Peaking Mode" { return groups }
        return nil
    }.first
    #expect(peakingSubmenu?.map { $0.map(\.id.rawValue) } == [
        ["overlay.peakingEdges", "overlay.peakingDetail"],
        ["overlay.peakingMode"],
    ])
    let infoSubmenu = nodes.compactMap { node -> [[Command]]? in
        if case .submenu(let title, let groups) = node, title == "Info Overlay" { return groups }
        return nil
    }.first
    #expect(infoSubmenu?.map { $0.map(\.id.rawValue) } == [
        ["info.level.off", "info.level.name", "info.level.exif"],
        ["info.cycle"],
    ])
}

@Test func panelVisibilityCommandsAreStatelessActionsWithoutToggleKind() {
    let stateless: [CommandID] = [
        "filter.bar", "info.decision", "info.truthBadge", "info.histogram", "info.inspector", "view.filmstrip",
    ]
    for id in stateless {
        #expect(CommandTable.standard[id]?.kind == .action, "\(id.rawValue) should be a stateless action")
    }
    let choices: [CommandID] = [
        "overlay.peakingEdges", "overlay.peakingDetail", "info.level.off", "info.level.name", "info.level.exif",
    ]
    for id in choices {
        #expect(CommandTable.standard[id]?.kind == .toggle, "\(id.rawValue) should be a toggle choice")
    }
}

@Test func menuTitlesContainNoConversationalParentheticals() {
    for command in CommandTable.standard.commands {
        #expect(!command.title.contains("(off:"), "\(command.id.rawValue)")
        #expect(!command.title.contains("(now "), "\(command.id.rawValue)")
        #expect(!command.title.contains("(switch to"), "\(command.id.rawValue)")
    }
}

@Test func burstCommandsHaveConflictFreeShortcutsAcrossModes() {
    var router = KeyRouter(keymap: resolve(nil).keymap)
    var t = 0.0
    func press(_ key: PhysicalKey, _ mode: ViewMode, _ mods: KeyModifiers) -> [RoutedAction] {
        t += 1
        let actions = router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, timestamp: t), mode: mode, focus: .canvas).actions
        _ = router.handle(KeyInput(keyCode: key.rawValue, modifiers: mods, isDown: false, timestamp: t + 0.01), mode: mode, focus: .canvas)
        return actions
    }
    for mode in [ViewMode.grid, .loupe, .compare] {
        #expect(press(.rightArrow, mode, [.command, .option]) == [.perform("nav.burstNext")])
        #expect(press(.leftArrow, mode, [.command, .option]) == [.perform("nav.burstPrevious")])
        #expect(press(.x, mode, [.option]) == [.perform("cull.rejectBurstRest")])
        #expect(press(.x, mode, [.option, .shift]) == [.performAdvancing("cull.rejectBurstRest")])
        #expect(press(.b, mode, [.command, .option]) == [.perform("view.burstGrouping")])
        #expect(press(.b, mode, [.option]) == [.perform("view.stackingOptions")])
    }
    #expect(CommandTable.standard["view.burstGrouping"]?.kind == .toggle)
    #expect(CommandTable.standard["cull.rejectBurstRest"]?.shiftAdvances == true)
}

@Test func windowClosedDisablesWindowScopedCommands() {
    let table = CommandTable.standard
    let expectedWithoutWindow: Set<CommandID> = ["file.open", "file.openInNewTab", "file.openInNewWindow", "file.saveDecisions", "file.extractCancel", "window.lightTable"]

    for mode in ViewMode.allCases {
        let withPhotos = CommandContext(mode: mode, hasPhotos: true, hasWindow: false)
        let enabledWithPhotos = Set(table.commands.filter { $0.isEnabled(in: withPhotos) }.map(\.id))
        #expect(enabledWithPhotos == expectedWithoutWindow, "mode=\(mode)")

        let withoutPhotos = CommandContext(mode: mode, hasPhotos: false, hasWindow: false)
        let enabledWithoutPhotos = Set(table.commands.filter { $0.isEnabled(in: withoutPhotos) }.map(\.id))
        #expect(enabledWithoutPhotos == ["file.open", "file.openInNewTab", "file.openInNewWindow", "file.extractCancel", "window.lightTable"], "mode=\(mode)")
    }

    // With the window open, window-scoped commands follow mode and photo requirements as usual.
    let openLoupe = CommandContext(mode: .loupe, hasPhotos: true, hasWindow: true)
    #expect(table["nav.next"]!.isEnabled(in: openLoupe))
    #expect(table["cull.reject"]!.isEnabled(in: openLoupe))
    #expect(table["edit.undo"]!.isEnabled(in: openLoupe))
    #expect(table["filter.bar"]!.isEnabled(in: openLoupe))
    #expect(table["view.fullscreen"]!.isEnabled(in: openLoupe))
    #expect(table["help.cheatsheet"]!.isEnabled(in: openLoupe))
    #expect(table["file.reload"]!.isEnabled(in: openLoupe))
    #expect(table["file.addFolder"]!.isEnabled(in: openLoupe))
    #expect(!table["file.reload"]!.isEnabled(in: CommandContext(mode: .loupe, hasPhotos: false, hasWindow: true)))
    #expect(!table["file.addFolder"]!.isEnabled(in: CommandContext(mode: .loupe, hasPhotos: false, hasWindow: true)))
    #expect(table["file.open"]?.title == "Open…")
    #expect(table["file.openInNewTab"]?.defaultKeys == [Shortcut(.position(.o), [.command, .shift])])
    #expect(table["file.openInNewWindow"]?.defaultKeys == [Shortcut(.position(.o), [.command, .option])])
    #expect(table["file.addFolder"]?.defaultKeys.isEmpty == true)
}

@Test func activeModalDisablesAllTableCommands() {
    let table = CommandTable.standard
    for mode in ViewMode.allCases {
        let context = CommandContext(mode: mode, hasPhotos: true, hasWindow: true, hasModal: true)
        let enabled = table.commands.filter { $0.isEnabled(in: context) }.map(\.id)
        #expect(enabled.isEmpty, "mode=\(mode) enabled=\(enabled)")
    }
}

@Test func mediaTypeFilterCommandsLiveInFilterSubmenuAndCheatGroup() {
    let table = CommandTable.standard
    let mediaIDs: [CommandID] = ["filter.media.all", "filter.media.photos", "filter.media.videos"]

    for id in mediaIDs {
        let command = table[id]
        #expect(command != nil, "\(id.rawValue)")
        #expect(command?.kind == .toggle, "\(id.rawValue)")
        #expect(command?.menu?.menu == .filter, "\(id.rawValue)")
        #expect(command?.menu?.submenu == "Media Type", "\(id.rawValue)")
        #expect(command?.cheatGroup == .filter, "\(id.rawValue)")
        #expect(command?.isEnabled(in: CommandContext(mode: .grid, hasPhotos: false, hasWindow: true)) == false)
        #expect(command?.isEnabled(in: CommandContext(mode: .grid, hasPhotos: true, hasWindow: false)) == false)
        #expect(command?.isEnabled(in: CommandContext(mode: .grid, hasPhotos: true, hasWindow: true)) == true)
    }

    let filterNodes = table.menuNodes(in: .filter).flatMap { $0 }
    let mediaSubmenu = filterNodes.compactMap { node -> [[Command]]? in
        if case .submenu(let title, let groups) = node, title == "Media Type" { return groups }
        return nil
    }.first
    #expect(mediaSubmenu?.map { $0.map(\.id) } == [mediaIDs])
}

@Test func videoPlaybackCommandsRouteInLoupeOnlyAndKeepArrowsForNavigation() {
    let table = CommandTable.standard
    let videoIDs: [CommandID] = ["video.playPause", "video.seekBackward", "video.seekForward"]

    for id in videoIDs {
        let command = table[id]
        #expect(command != nil, "\(id.rawValue)")
        #expect(command?.modes == [.loupe], "\(id.rawValue)")
        #expect(command?.menu?.menu == .view, "\(id.rawValue)")
        #expect(command?.menu?.group == 7, "\(id.rawValue)")
        #expect(command?.cheatGroup == .playback, "\(id.rawValue)")
        #expect(command?.isEnabled(in: CommandContext(mode: .grid, hasPhotos: true, hasWindow: true)) == false)
        #expect(command?.isEnabled(in: CommandContext(mode: .compare, hasPhotos: true, hasWindow: true)) == false)
        #expect(command?.isEnabled(in: CommandContext(mode: .loupe, hasPhotos: false, hasWindow: true)) == false)
        #expect(command?.isEnabled(in: CommandContext(mode: .loupe, hasPhotos: true, hasWindow: true)) == true)
    }

    var router = KeyRouter(keymap: resolve(nil).keymap)
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.space.rawValue, timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("video.playPause")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.space.rawValue, isRepeat: true, timestamp: 0.2), mode: .loupe, focus: .canvas).actions.isEmpty)
    _ = router.handle(KeyInput(keyCode: PhysicalKey.space.rawValue, isDown: false, timestamp: 0.3), mode: .loupe, focus: .canvas)

    #expect(router.handle(KeyInput(keyCode: PhysicalKey.j.rawValue, timestamp: 1), mode: .loupe, focus: .canvas).actions == [.perform("video.seekBackward")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.j.rawValue, isRepeat: true, timestamp: 1.2), mode: .loupe, focus: .canvas).actions == [.perform("video.seekBackward")])
    _ = router.handle(KeyInput(keyCode: PhysicalKey.j.rawValue, isDown: false, timestamp: 1.3), mode: .loupe, focus: .canvas)

    #expect(router.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, timestamp: 2), mode: .loupe, focus: .canvas).actions == [.perform("video.seekForward")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, isRepeat: true, timestamp: 2.2), mode: .loupe, focus: .canvas).actions == [.perform("video.seekForward")])
    _ = router.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, isDown: false, timestamp: 2.3), mode: .loupe, focus: .canvas)

    // Inactive in Grid and Compare (Space opens Loupe in Grid/Compare; J/L are unbound).
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.space.rawValue, timestamp: 3), mode: .grid, focus: .canvas).actions == [.perform("view.loupe")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.space.rawValue, timestamp: 4), mode: .compare, focus: .canvas).actions == [.perform("view.loupe")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.j.rawValue, timestamp: 5), mode: .grid, focus: .canvas).actions.isEmpty)
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, timestamp: 6), mode: .compare, focus: .canvas).actions.isEmpty)

    // Left/Right arrows remain item navigation in Loupe.
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.leftArrow.rawValue, timestamp: 7), mode: .loupe, focus: .canvas).actions == [.perform("nav.previous")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.rightArrow.rawValue, timestamp: 8), mode: .loupe, focus: .canvas).actions == [.perform("nav.next")])
}

@Test func livePhotoCommandsLiveInViewSubmenuWithConflictFreeShortcuts() {
    let table = CommandTable.standard
    let ids: [CommandID] = [
        "video.livePhotoAutoplay",
        "video.livePhotoReplay",
        "view.livePhotoToggleExpand",
        "view.livePhotoExpandAll",
        "photo.livePhotoSplit",
        "photo.livePhotoRejoin",
    ]
    for id in ids {
        let cmd = table[id]
        #expect(cmd != nil, "\(id.rawValue)")
        #expect(cmd?.menu?.menu == .view, "\(id.rawValue)")
        #expect(cmd?.menu?.submenu == "Live Photos", "\(id.rawValue)")
        #expect(cmd?.menu?.group == 7, "\(id.rawValue)")
    }

    let viewNodes = table.menuNodes(in: .view).flatMap { $0 }
    let liveSubmenu = viewNodes.compactMap { node -> [[Command]]? in
        if case .submenu(let title, let groups) = node, title == "Live Photos" { return groups }
        return nil
    }.first
    #expect(liveSubmenu?.map { $0.map(\.id) } == [
        ["video.livePhotoAutoplay"],
        ["video.livePhotoReplay", "view.livePhotoToggleExpand", "view.livePhotoExpandAll", "photo.livePhotoSplit", "photo.livePhotoRejoin"],
    ])

    let trash = table["file.moveToTrash"]
    #expect(trash?.menu?.menu == .photo)
    #expect(trash?.menu?.group == 4)

    var router = KeyRouter(keymap: resolve(nil).keymap)
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.space.rawValue, modifiers: [.option], timestamp: 0), mode: .loupe, focus: .canvas).actions == [.perform("video.livePhotoReplay")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, modifiers: [.command, .option], timestamp: 1), mode: .grid, focus: .canvas).actions == [.perform("view.livePhotoToggleExpand")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.l.rawValue, modifiers: [.command, .option, .shift], timestamp: 2), mode: .grid, focus: .canvas).actions == [.perform("view.livePhotoExpandAll")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.delete.rawValue, modifiers: [.command], timestamp: 3), mode: .grid, focus: .canvas).actions == [.perform("file.moveToTrash")])
}

@Test func compareExitCommandAndCheatSheetModeScoping() throws {
    let table = CommandTable.standard
    let exit = try #require(table["compare.exit"])
    #expect(exit.title == "Exit Compare")
    #expect(exit.menu == .init(.view, group: 6))
    #expect(exit.modes == [.compare])
    #expect(exit.defaultKeys == [Shortcut(.position(.escape))])

    let keymap = resolve(nil).keymap
    let compareEntries = CheatSheet.sections(table: table, keymap: keymap, mode: .compare).flatMap(\.entries)
    let compareGridEntry = try #require(compareEntries.first { $0.id == "view.grid" })
    let compareExitEntry = try #require(compareEntries.first { $0.id == "compare.exit" })
    #expect(compareGridEntry.shortcuts == [Shortcut(.position(.g))])
    #expect(compareExitEntry.shortcuts == [Shortcut(.position(.escape))])

    let loupeEntries = CheatSheet.sections(table: table, keymap: keymap, mode: .loupe).flatMap(\.entries)
    let loupeGridEntry = try #require(loupeEntries.first { $0.id == "view.grid" })
    #expect(loupeGridEntry.shortcuts == [Shortcut(.position(.g)), Shortcut(.position(.escape))])
    #expect(!loupeEntries.contains { $0.id == "compare.exit" })
}

@Test func editingViewGridDoesNotStealEscapeFromCompareExit() throws {
    var editor = KeymapEditor()
    #expect(editor.assign(Shortcut(.position(.q)), to: "view.grid") == .ok)
    #expect(editor.resolved.problems.isEmpty)
    #expect(editor.resolved.keymap.shortcuts(for: "compare.exit") == [Shortcut(.position(.escape))])

    editor.remove(Shortcut(.position(.g)), from: "view.grid")
    #expect(editor.resolved.problems.isEmpty)
    #expect(editor.resolved.keymap.shortcuts(for: "compare.exit") == [Shortcut(.position(.escape))])

    let data = try editor.file.encoded()
    let reloaded = Keymap.resolve(table: .standard, userFile: data)
    #expect(reloaded.problems.isEmpty)
    #expect(reloaded.keymap.shortcuts(for: "compare.exit") == [Shortcut(.position(.escape))])
}

@Test func similarityCommandsHaveNoConflictsAndKeepEscapeLayering() throws {
    let table = CommandTable.standard
    let findSimilar = try #require(table["view.findSimilar"])
    let exitSimilar = try #require(table["view.exitSimilar"])

    #expect(findSimilar.menu == .init(.view, group: 2))
    #expect(findSimilar.symbol == "photo.stack")
    #expect(findSimilar.defaultKeys == [Shortcut(.position(.s), [.command, .option])])
    #expect(exitSimilar.menu == .init(.view, group: 2))
    #expect(exitSimilar.symbol == "xmark.circle")
    #expect(exitSimilar.defaultKeys.isEmpty)

    for mode in ViewMode.allCases {
        #expect(findSimilar.isEnabled(in: .init(mode: mode, hasPhotos: true)))
        #expect(!findSimilar.isEnabled(in: .init(mode: mode, hasPhotos: false)))
    }

    var router = KeyRouter(keymap: resolve(nil).keymap)
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.s.rawValue, modifiers: [.command, .option], timestamp: 1),
                          mode: .grid, focus: .canvas).actions == [.perform("view.findSimilar")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.escape.rawValue, timestamp: 2),
                          mode: .grid, focus: .canvas).actions == [.perform("select.cancel")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.escape.rawValue, timestamp: 3),
                          mode: .loupe, focus: .canvas).actions == [.perform("view.grid")])
    #expect(router.handle(KeyInput(keyCode: PhysicalKey.escape.rawValue, timestamp: 4),
                          mode: .compare, focus: .canvas).actions == [.perform("compare.exit")])
}

@MainActor
@Test func similaritySiblingCommandsAreDiscoverableAndHaveNoDefaultKeys() throws {
    let table = CommandTable.standard
    let rejectRest = try #require(table["cull.rejectBurstRest"])
    let clearStars = try #require(table["cull.clearGroupStars"])
    let demoteStars = try #require(table["cull.demoteGroupStars"])

    #expect(rejectRest.searchAliases.contains("group"))
    #expect(rejectRest.searchAliases.contains("similar"))

    for cmd in [clearStars, demoteStars] {
        #expect(cmd.menu == .init(.photo, group: 2))
        #expect(cmd.modes == [.grid, .loupe, .compare])
        #expect(cmd.requires == .photos)
        #expect(cmd.defaultKeys.isEmpty)
        #expect(!cmd.shiftAdvances)
        #expect(cmd.cheatGroup == .cull)
    }

    let keymap = resolve(nil).keymap
    for mode in ViewMode.allCases {
        let sections = CheatSheet.sections(table: table, keymap: keymap, mode: mode)
        let ids = Set(sections.flatMap(\.entries).map(\.id))
        #expect(ids.contains("cull.clearGroupStars"))
        #expect(ids.contains("cull.demoteGroupStars"))
    }

    let gridSections = CheatSheet.sections(table: table, keymap: keymap, mode: .grid)
    let clearHits = CheatSheet.search(sections: gridSections, query: "clear stars").map(\.id)
    let demoteHits = CheatSheet.search(sections: gridSections, query: "demote").map(\.id)
    let groupHits = CheatSheet.search(sections: gridSections, query: "similar group").map(\.id)
    #expect(clearHits.contains("cull.clearGroupStars"))
    #expect(demoteHits.contains("cull.demoteGroupStars"))
    #expect(groupHits.contains("cull.clearGroupStars"))
    #expect(groupHits.contains("cull.demoteGroupStars"))
}

@MainActor
@Test func burstToggleCommandIsGridOnlyAndBoundToOptionReturn() throws {
    let table = CommandTable.standard
    let toggle = try #require(table["view.burstToggle"])

    #expect(toggle.menu == .init(.view, group: 2))
    #expect(toggle.modes == [.grid])
    #expect(toggle.requires == .photos)
    #expect(toggle.defaultKeys == [Shortcut(.position(.return), [.option])])
    #expect(toggle.cheatGroup == .navigation)

    let keymap = resolve(nil).keymap
    var router = KeyRouter(keymap: keymap)
    let optReturn = KeyInput(keyCode: PhysicalKey.return.rawValue, modifiers: [.option], timestamp: 1)
    #expect(router.handle(optReturn, mode: .grid, focus: .canvas).actions == [.perform("view.burstToggle")])
    #expect(router.handle(optReturn, mode: .loupe, focus: .canvas).actions.isEmpty)
    #expect(router.handle(optReturn, mode: .compare, focus: .canvas).actions.isEmpty)

    let gridIDs = Set(CheatSheet.sections(table: table, keymap: keymap, mode: .grid).flatMap(\.entries).map(\.id))
    let loupeIDs = Set(CheatSheet.sections(table: table, keymap: keymap, mode: .loupe).flatMap(\.entries).map(\.id))
    #expect(gridIDs.contains("view.burstToggle"))
    #expect(!loupeIDs.contains("view.burstToggle"))
}
