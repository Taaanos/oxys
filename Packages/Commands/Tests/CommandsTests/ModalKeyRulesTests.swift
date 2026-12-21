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

    #expect(focus.activate(at: nil, rowIDs: []) == nil)
    #expect(focus == .inactive(lastID: nil))

    #expect(focus.activate(at: "lens", rowIDs: rows) == "lens")
    #expect(focus == .active(rowID: "lens"))
    focus.deactivate()
    #expect(focus == .inactive(lastID: "lens"))
    #expect(focus.activate(at: nil, rowIDs: rows) == "lens")
    focus.deactivate()
    #expect(focus.activate(at: nil, rowIDs: ["camera", "iso"]) == "camera")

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

@Test func seededSimulationPreservesChoiceListAndInspectorInvariants() {
    let seeds: [UInt64] = [0xA11CE_001, 0xB0B_002, 0xC0FFEE_003]
    let keys: [PhysicalKey] = [.escape, .upArrow, .downArrow, .return, .digit1, .digit2, .digit3, .digit4, .digit9, .a]
    let rowPool = ["a", "b", "c", "d"]

    for seed in seeds {
        var rng = SeededGenerator(state: seed)
        var focus = InspectorFocus.inactive()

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
                #expect(!focus.isActive, "seed=\(seed) step=\(step) still active after deactivate")
                #expect(focus.lastID == previousLastID, "seed=\(seed) step=\(step) lastID lost on deactivate")
            case .consumedEmpty:
                #expect(isVisible && mode != .compare && !shift, "seed=\(seed) step=\(step) invalid consumedEmpty state")
                #expect(rows.isEmpty, "seed=\(seed) step=\(step) consumedEmpty with non-empty rows")
            case .ignored:
                break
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
