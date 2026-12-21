import Testing
@testable import Commands

private func key(_ physical: PhysicalKey, _ modifiers: KeyModifiers = []) -> KeyInput {
    KeyInput(keyCode: physical.rawValue, modifiers: modifiers, timestamp: 0)
}

private func keyCode(_ code: UInt16, _ modifiers: KeyModifiers = []) -> KeyInput {
    KeyInput(keyCode: code, modifiers: modifiers, timestamp: 0)
}

@Test func cheatSheetKeyTransitions() {
    #expect(ModalKeyRules.cheatSheetAction(
        for: key(.k, .command),
        mappedCommand: "help.cheatsheet",
        isSearchEmpty: false,
        isEditingText: true
    ) == .close)

    #expect(ModalKeyRules.cheatSheetAction(
        for: key(.slash, .shift),
        mappedCommand: "help.cheatsheet",
        isSearchEmpty: true,
        isEditingText: true
    ) == .close)

    #expect(ModalKeyRules.cheatSheetAction(
        for: key(.slash, .shift),
        mappedCommand: "help.cheatsheet",
        isSearchEmpty: true,
        isEditingText: false
    ) == .close)

    #expect(ModalKeyRules.cheatSheetAction(
        for: key(.slash, .shift),
        mappedCommand: "help.cheatsheet",
        isSearchEmpty: false,
        isEditingText: true
    ) == .passThrough)

    #expect(ModalKeyRules.cheatSheetAction(
        for: key(.slash, .shift),
        mappedCommand: "help.cheatsheet",
        isSearchEmpty: false,
        isEditingText: false
    ) == .consume)

    #expect(ModalKeyRules.cheatSheetAction(for: key(.escape), mappedCommand: nil, isSearchEmpty: false, isEditingText: true) == .close)
    #expect(ModalKeyRules.cheatSheetAction(for: key(.downArrow), mappedCommand: nil, isSearchEmpty: false, isEditingText: true) == .stepSelection(1))
    #expect(ModalKeyRules.cheatSheetAction(for: key(.upArrow), mappedCommand: nil, isSearchEmpty: false, isEditingText: true) == .stepSelection(-1))
    #expect(ModalKeyRules.cheatSheetAction(for: key(.return), mappedCommand: nil, isSearchEmpty: false, isEditingText: true) == .runSelected)
    #expect(ModalKeyRules.cheatSheetAction(for: keyCode(ModalKeyRules.keypadEnterKeyCode), mappedCommand: nil, isSearchEmpty: false, isEditingText: true) == .runSelected)
    #expect(ModalKeyRules.cheatSheetAction(for: key(.a, .command), mappedCommand: nil, isSearchEmpty: false, isEditingText: false) == .passThrough)
    #expect(ModalKeyRules.cheatSheetAction(for: key(.a), mappedCommand: nil, isSearchEmpty: false, isEditingText: true) == .passThrough)
    #expect(ModalKeyRules.cheatSheetAction(for: key(.a), mappedCommand: nil, isSearchEmpty: false, isEditingText: false) == .consume)
}

@Test func choiceListKeyTransitionsSkipDisabledAndWrap() {
    let flags = [false, true, false, true]

    #expect(ModalKeyRules.choiceListAction(for: key(.downArrow), currentIndex: 1, enabledFlags: flags) == .select(3))
    #expect(ModalKeyRules.choiceListAction(for: key(.downArrow), currentIndex: 3, enabledFlags: flags) == .select(1))
    #expect(ModalKeyRules.choiceListAction(for: key(.upArrow), currentIndex: 1, enabledFlags: flags) == .select(3))
    #expect(ModalKeyRules.choiceListAction(for: key(.return), currentIndex: 1, enabledFlags: flags) == .confirm(1))
    #expect(ModalKeyRules.choiceListAction(for: keyCode(ModalKeyRules.keypadEnterKeyCode), currentIndex: 3, enabledFlags: flags) == .confirm(3))
    #expect(ModalKeyRules.choiceListAction(for: key(.return), currentIndex: 0, enabledFlags: flags) == .consume)
    #expect(ModalKeyRules.choiceListAction(for: key(.digit2), currentIndex: 3, enabledFlags: flags) == .confirm(1))
    #expect(ModalKeyRules.choiceListAction(for: key(.digit1), currentIndex: 1, enabledFlags: flags) == .consume)
    #expect(ModalKeyRules.choiceListAction(for: key(.digit9), currentIndex: 1, enabledFlags: flags) == .consume)
    #expect(ModalKeyRules.choiceListAction(for: key(.escape), currentIndex: 1, enabledFlags: flags) == .close)
    #expect(ModalKeyRules.choiceListAction(for: key(.w, .command), currentIndex: 1, enabledFlags: flags) == .passThrough)
    #expect(ModalKeyRules.choiceListAction(for: key(.downArrow), currentIndex: 0, enabledFlags: []) == .consume)
    #expect(ModalKeyRules.choiceListAction(for: key(.downArrow), currentIndex: 0, enabledFlags: [false, false]) == .consume)
}

@Test func selectByKeyTransitionsPreservePrecedenceAndKeypad() {
    #expect(ModalKeyRules.selectByAction(for: key(.a, [.command, .option]), mappedCommand: "select.by") == .close)
    #expect(ModalKeyRules.selectByAction(for: key(.escape), mappedCommand: nil) == .close)
    #expect(ModalKeyRules.selectByAction(for: key(.return), mappedCommand: nil) == .close)
    #expect(ModalKeyRules.selectByAction(for: keyCode(ModalKeyRules.keypadEnterKeyCode), mappedCommand: nil) == .close)
    #expect(ModalKeyRules.selectByAction(for: key(.c, .command), mappedCommand: nil) == .passThrough)

    #expect(ModalKeyRules.selectByAction(for: key(.digit3), mappedCommand: nil) == .toggleStars(3, comparison: .exactly))
    #expect(ModalKeyRules.selectByAction(for: key(.keypad3, [.shift, .option]), mappedCommand: nil) == .toggleStars(3, comparison: .atMost))
    #expect(ModalKeyRules.selectByAction(for: key(.digit4, .option), mappedCommand: nil) == .toggleStars(4, comparison: .atLeast))
    #expect(ModalKeyRules.selectByAction(for: key(.keypad0), mappedCommand: nil) == .toggleUnrated)
    #expect(ModalKeyRules.selectByAction(for: key(.x), mappedCommand: nil) == .toggleRejected)
    #expect(ModalKeyRules.selectByAction(for: key(.digit6), mappedCommand: nil) == .toggleLabel(.red))
    #expect(ModalKeyRules.selectByAction(for: key(.keypad7), mappedCommand: nil) == .toggleLabel(.yellow))
    #expect(ModalKeyRules.selectByAction(for: key(.digit8), mappedCommand: nil) == .toggleLabel(.green))
    #expect(ModalKeyRules.selectByAction(for: key(.keypad9), mappedCommand: nil) == .toggleLabel(.blue))
    #expect(ModalKeyRules.selectByAction(for: key(.minus), mappedCommand: nil) == .toggleUnlabeled)
    #expect(ModalKeyRules.selectByAction(for: keyCode(ModalKeyRules.keypadMinusKeyCode), mappedCommand: nil) == .toggleUnlabeled)
    #expect(ModalKeyRules.selectByAction(for: key(.z), mappedCommand: nil) == .consume)
}

@Test func inspectorFocusActivationNavigationAndBoundaries() {
    let rows = ["camera", "lens", "iso"]
    var focus = InspectorFocus.inactive()

    #expect(focus.activate(at: nil, isVisible: true, mode: .loupe, rowIDs: []) == nil)
    #expect(focus == .inactive(lastID: nil))

    #expect(focus.activate(at: "lens", isVisible: true, mode: .loupe, rowIDs: rows) == "lens")
    #expect(focus == .active(rowID: "lens"))
    focus.deactivate()
    #expect(focus == .inactive(lastID: "lens"))
    #expect(focus.activate(at: nil, isVisible: true, mode: .loupe, rowIDs: rows) == "lens")
    focus.deactivate()
    #expect(focus.activate(at: nil, isVisible: true, mode: .loupe, rowIDs: ["camera", "iso"]) == "camera")

    focus = .inactive()
    #expect(focus.handleKey(
        code: PhysicalKey.downArrow.rawValue,
        shift: false,
        option: true,
        isVisible: true,
        mode: .compare,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.downArrow.rawValue,
        shift: false,
        option: true,
        isVisible: true,
        mode: .loupe,
        rowIDs: rows
    ) == .focused(rowID: "camera"))
    #expect(focus.handleKey(
        code: PhysicalKey.escape.rawValue,
        shift: false,
        option: false,
        isVisible: true,
        mode: .compare,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.upArrow.rawValue,
        shift: false,
        option: false,
        isVisible: true,
        mode: .compare,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.downArrow.rawValue,
        shift: false,
        option: false,
        isVisible: true,
        mode: .compare,
        rowIDs: rows
    ) == .ignored)
    #expect(focus == .active(rowID: "camera"))
    #expect(focus.handleKey(
        code: PhysicalKey.escape.rawValue,
        shift: false,
        option: false,
        isVisible: false,
        mode: .loupe,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.upArrow.rawValue,
        shift: false,
        option: false,
        isVisible: false,
        mode: .loupe,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.downArrow.rawValue,
        shift: false,
        option: false,
        isVisible: false,
        mode: .loupe,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.upArrow.rawValue,
        shift: true,
        option: false,
        isVisible: true,
        mode: .grid,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.downArrow.rawValue,
        shift: true,
        option: false,
        isVisible: true,
        mode: .grid,
        rowIDs: rows
    ) == .ignored)
    #expect(focus.handleKey(
        code: PhysicalKey.escape.rawValue,
        shift: true,
        option: false,
        isVisible: true,
        mode: .loupe,
        rowIDs: rows
    ) == .ignored)
    #expect(focus == .active(rowID: "camera"))
    #expect(focus.handleKey(
        code: PhysicalKey.upArrow.rawValue,
        shift: false,
        option: false,
        isVisible: true,
        mode: .loupe,
        rowIDs: rows
    ) == .focused(rowID: "camera"))
    #expect(focus.move(by: -1, wraps: true, rowIDs: rows) == "iso")
    #expect(focus.handleKey(
        code: PhysicalKey.escape.rawValue,
        shift: false,
        option: false,
        isVisible: true,
        mode: .loupe,
        rowIDs: rows
    ) == .deactivated)
    #expect(focus == .inactive(lastID: "iso"))
}

@Test func inspectorFocusGuardsCompareAndHiddenVisibility() {
    let rows = ["camera", "lens", "iso"]

    #expect(InspectorFocus.allowsFocus(isVisible: true, mode: .grid))
    #expect(InspectorFocus.allowsFocus(isVisible: true, mode: .loupe))
    #expect(!InspectorFocus.allowsFocus(isVisible: true, mode: .compare))
    #expect(!InspectorFocus.allowsFocus(isVisible: false, mode: .grid))
    #expect(!InspectorFocus.allowsFocus(isVisible: false, mode: .loupe))
    #expect(!InspectorFocus.allowsFocus(isVisible: false, mode: .compare))

    var focus = InspectorFocus.inactive(lastID: "iso")
    #expect(focus.activate(at: "lens", isVisible: true, mode: .compare, rowIDs: rows) == nil)
    #expect(focus == .inactive(lastID: "iso"))
    #expect(focus.activate(at: "lens", isVisible: false, mode: .loupe, rowIDs: rows) == nil)
    #expect(focus == .inactive(lastID: "iso"))

    focus = .active(rowID: "camera")
    #expect(focus.activeRowID(isVisible: true, mode: .grid) == "camera")
    #expect(focus.activeRowID(isVisible: true, mode: .loupe) == "camera")
    #expect(focus.activeRowID(isVisible: true, mode: .compare) == nil)
    #expect(focus.activeRowID(isVisible: false, mode: .loupe) == nil)
    #expect(focus.activate(at: "lens", isVisible: true, mode: .compare, rowIDs: rows) == nil)
    #expect(focus == .inactive(lastID: "camera"))

    focus = .active(rowID: "lens")
    focus.handleModeChange(from: .grid, to: .loupe)
    #expect(focus == .active(rowID: "lens"))
    focus.handleModeChange(from: .loupe, to: .grid)
    #expect(focus == .active(rowID: "lens"))

    for (from, to) in [(ViewMode.grid, ViewMode.compare), (.loupe, .compare), (.compare, .grid), (.compare, .loupe)] {
        focus = .active(rowID: "lens")
        focus.handleModeChange(from: from, to: to)
        #expect(focus == .inactive(lastID: "lens"))
    }
}

@Test func inspectorFocusSyncReconcilesEmptyAndMissingRows() {
    let rows = ["camera", "lens", "iso"]

    var focus = InspectorFocus.active(rowID: "lens")
    focus.sync(rowIDs: rows)
    #expect(focus == .active(rowID: "lens"))

    focus.sync(rowIDs: [])
    #expect(focus == .inactive(lastID: "lens"))

    focus = .active(rowID: "lens")
    focus.sync(rowIDs: ["camera", "iso"])
    #expect(focus == .inactive(lastID: "lens"))

    focus = .inactive(lastID: "iso")
    focus.sync(rowIDs: [])
    #expect(focus == .inactive(lastID: "iso"))
    focus.sync(rowIDs: rows)
    #expect(focus == .inactive(lastID: "iso"))

    focus = .active(rowID: "lens")
    #expect(focus.activeRowID(isVisible: true, mode: .grid, rowIDs: rows) == "lens")
    #expect(focus.activeRowID(isVisible: true, mode: .loupe, rowIDs: rows) == "lens")
    #expect(focus.activeRowID(isVisible: true, mode: .grid, rowIDs: []) == nil)
    #expect(focus.activeRowID(isVisible: true, mode: .loupe, rowIDs: ["camera", "iso"]) == nil)
    #expect(focus.activeRowID(isVisible: true, mode: .compare, rowIDs: rows) == nil)
    #expect(focus.activeRowID(isVisible: false, mode: .loupe, rowIDs: rows) == nil)

    focus = .active(rowID: "lens")
    #expect(focus.activate(at: "missing", isVisible: true, mode: .loupe, rowIDs: rows) == nil)
    #expect(focus == .inactive(lastID: "lens"))
    focus = .active(rowID: "lens")
    #expect(focus.activate(at: "lens", isVisible: true, mode: .loupe, rowIDs: []) == nil)
    #expect(focus == .inactive(lastID: "lens"))

    for key in [PhysicalKey.escape, .upArrow, .downArrow] {
        focus = .active(rowID: "lens")
        #expect(focus.handleKey(
            code: key.rawValue,
            shift: false,
            option: false,
            isVisible: true,
            mode: .loupe,
            rowIDs: []
        ) == .ignored)
        #expect(focus == .inactive(lastID: "lens"))

        focus = .active(rowID: "lens")
        #expect(focus.handleKey(
            code: key.rawValue,
            shift: false,
            option: false,
            isVisible: true,
            mode: .grid,
            rowIDs: ["camera", "iso"]
        ) == .ignored)
        #expect(focus == .inactive(lastID: "lens"))
    }

    focus = .inactive(lastID: "lens")
    #expect(focus.handleKey(
        code: PhysicalKey.downArrow.rawValue,
        shift: false,
        option: true,
        isVisible: true,
        mode: .loupe,
        rowIDs: []
    ) == .consumedEmpty)
    #expect(focus == .inactive(lastID: "lens"))
}

@Test func seededSimulationPreservesChoiceListAndInspectorInvariants() {
    let seeds: [UInt64] = [0xA11CE_001, 0xB0B_002, 0xC0FFEE_003]
    let keys: [PhysicalKey] = [.escape, .upArrow, .downArrow, .return, .digit1, .digit2, .digit3, .digit4, .digit9, .a]
    let rowPool = ["a", "b", "c", "d"]

    for seed in seeds {
        var rng = SeededGenerator(state: seed)
        var focus = InspectorFocus.inactive()
        var previousMode: ViewMode = .grid

        for step in 0..<500 {
            let count = Int(rng.next() % 6)
            let enabledFlags = (0..<count).map { _ in (rng.next() % 2) == 0 }
            let current = count == 0 ? 0 : Int(rng.next() % UInt64(count))
            let selectedKey = keys[Int(rng.next() % UInt64(keys.count))]
            let modifiers: KeyModifiers = (rng.next() % 8 == 0) ? .command : []
            let action = ModalKeyRules.choiceListAction(
                for: key(selectedKey, modifiers),
                currentIndex: current,
                enabledFlags: enabledFlags
            )
            switch action {
            case .select(let index), .confirm(let index):
                #expect(enabledFlags.indices.contains(index), "seed=\(seed) step=\(step) out-of-bounds index=\(index)")
                #expect(enabledFlags[index], "seed=\(seed) step=\(step) disabled index=\(index)")
            case .close, .consume, .passThrough:
                break
            }

            let rowCount = Int(rng.next() % 5)
            let rows = Array(rowPool.prefix(rowCount))
            let modes = ViewMode.allCases
            let mode = modes[Int(rng.next() % UInt64(modes.count))]
            let isVisible = (rng.next() % 3) != 0
            let option = (rng.next() % 2) == 0
            let shift = (rng.next() % 4) == 0
            let previousLastID = focus.lastID
            let outcome = focus.handleKey(
                code: selectedKey.rawValue,
                shift: shift,
                option: option,
                isVisible: isVisible,
                mode: mode,
                rowIDs: rows
            )

            switch outcome {
            case .focused(let rowID):
                #expect(isVisible && mode != .compare && !shift, "seed=\(seed) step=\(step) invalid focus state")
                #expect(rows.contains(rowID), "seed=\(seed) step=\(step) focused unknown row=\(rowID)")
                #expect(focus == .active(rowID: rowID), "seed=\(seed) step=\(step) focus mismatch")
            case .deactivated:
                #expect(isVisible && mode != .compare && !shift, "seed=\(seed) step=\(step) invalid deactivate state")
                #expect(!rows.isEmpty, "seed=\(seed) step=\(step) deactivated with empty rows")
                if let previousLastID {
                    #expect(rows.contains(previousLastID), "seed=\(seed) step=\(step) deactivated missing row=\(previousLastID)")
                } else {
                    #expect(Bool(false), "seed=\(seed) step=\(step) deactivated without previous active row")
                }
                #expect(!focus.isActive, "seed=\(seed) step=\(step) still active after deactivate")
                #expect(focus.lastID == previousLastID, "seed=\(seed) step=\(step) lastID lost on deactivate")
            case .consumedEmpty:
                #expect(isVisible && mode != .compare && !shift && option, "seed=\(seed) step=\(step) invalid consumedEmpty state")
                #expect(rows.isEmpty, "seed=\(seed) step=\(step) consumedEmpty with non-empty rows")
            case .ignored:
                break
            }

            let canFocus = InspectorFocus.allowsFocus(isVisible: isVisible, mode: mode)
            if !canFocus {
                #expect(focus.activeRowID(isVisible: isVisible, mode: mode) == nil, "seed=\(seed) step=\(step) leaked activeRowID")
            }
            if !canFocus || rows.isEmpty || focus.activeRowID.map({ !rows.contains($0) }) == true {
                #expect(focus.activeRowID(isVisible: isVisible, mode: mode, rowIDs: rows) == nil, "seed=\(seed) step=\(step) leaked activeRowID for rows")
            }

            if (rng.next() % 5) == 0 {
                let targetID = rows.isEmpty ? nil : rows[Int(rng.next() % UInt64(rows.count))]
                let activated = focus.activate(at: targetID, isVisible: isVisible, mode: mode, rowIDs: rows)
                if !canFocus {
                    #expect(activated == nil, "seed=\(seed) step=\(step) activated when disallowed")
                    #expect(!focus.isActive, "seed=\(seed) step=\(step) focus remained active when disallowed")
                }
            }

            if (rng.next() % 4) == 0 {
                let lastBeforeSync = focus.lastID
                focus.sync(rowIDs: rows)
                if rows.isEmpty {
                    #expect(!focus.isActive, "seed=\(seed) step=\(step) focus remained active after empty sync")
                } else if let activeID = focus.activeRowID {
                    #expect(rows.contains(activeID), "seed=\(seed) step=\(step) focus active on missing row after sync")
                }
                #expect(focus.lastID == lastBeforeSync, "seed=\(seed) step=\(step) lastID lost on sync")
            }

            if (rng.next() % 7) == 0 {
                let lastBeforeMode = focus.lastID
                focus.handleModeChange(from: previousMode, to: mode)
                if previousMode == .compare || mode == .compare {
                    #expect(!focus.isActive, "seed=\(seed) step=\(step) focus leaked across compare mode change")
                    #expect(focus.lastID == lastBeforeMode, "seed=\(seed) step=\(step) lastID lost on mode change")
                }
                previousMode = mode
            }
        }
    }
}

private struct SeededGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
