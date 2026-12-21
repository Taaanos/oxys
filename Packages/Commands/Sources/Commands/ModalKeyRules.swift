/// Result of handling one key event inside the Command Bar (`⌘K`).
public enum CheatSheetKeyAction: Equatable, Sendable {
    case close
    case stepSelection(Int)
    case runSelected
    case consume
    case passThrough

    public var consumed: Bool { self != .passThrough }
}

/// Result of handling one key event inside a numbered choice list (Editor Chooser or Open Choice).
public enum ChoiceListKeyAction: Equatable, Sendable {
    case close
    case select(Int)
    case confirm(Int)
    case consume
    case passThrough

    public var consumed: Bool { self != .passThrough }
}

/// Result of handling one key event inside the Select By overlay (`⌥⌘A`).
public enum SelectByKeyAction: Equatable, Sendable {
    public enum StarComparison: Equatable, Sendable {
        case exactly
        case atMost
        case atLeast
    }

    public enum LabelColor: Equatable, Sendable {
        case red
        case yellow
        case green
        case blue
    }

    case close
    case toggleStars(Int, comparison: StarComparison)
    case toggleUnrated
    case toggleRejected
    case toggleLabel(LabelColor)
    case toggleUnlabeled
    case consume
    case passThrough

    public var consumed: Bool { self != .passThrough }
}

/// Pure key-event transitions for in-window modal overlays.
public enum ModalKeyRules: Sendable {
    // kVK_ANSI_KeypadEnter (0x4C)
    public static let keypadEnterKeyCode: UInt16 = 76
    // kVK_ANSI_KeypadMinus (0x4E)
    public static let keypadMinusKeyCode: UInt16 = 78

    private static let choiceDigitKeys: [PhysicalKey] = [
        .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9,
    ]

    public static func cheatSheetAction(
        for input: KeyInput,
        mappedCommand: CommandID?,
        isSearchEmpty: Bool,
        isEditingText: Bool
    ) -> CheatSheetKeyAction {
        if mappedCommand == "help.cheatsheet" {
            let hasShortcutModifier = !input.modifiers.isDisjoint(with: [.command, .control, .option])
            if hasShortcutModifier || isSearchEmpty {
                return .close
            }
            return isEditingText ? .passThrough : .consume
        }
        switch input.keyCode {
        case PhysicalKey.escape.rawValue:
            return .close
        case PhysicalKey.downArrow.rawValue:
            return .stepSelection(1)
        case PhysicalKey.upArrow.rawValue:
            return .stepSelection(-1)
        case PhysicalKey.return.rawValue, keypadEnterKeyCode:
            return .runSelected
        default:
            if input.modifiers.contains(.command) { return .passThrough }
            return isEditingText ? .passThrough : .consume
        }
    }

    public static func choiceListAction(
        for input: KeyInput,
        currentIndex: Int,
        enabledFlags: [Bool]
    ) -> ChoiceListKeyAction {
        if input.modifiers.contains(.command) { return .passThrough }
        switch input.keyCode {
        case PhysicalKey.escape.rawValue:
            return .close
        case PhysicalKey.downArrow.rawValue:
            return stepChoice(from: currentIndex, by: 1, enabledFlags: enabledFlags)
        case PhysicalKey.upArrow.rawValue:
            return stepChoice(from: currentIndex, by: -1, enabledFlags: enabledFlags)
        case PhysicalKey.return.rawValue, keypadEnterKeyCode:
            guard enabledFlags.indices.contains(currentIndex), enabledFlags[currentIndex] else {
                return .consume
            }
            return .confirm(currentIndex)
        default:
            if let index = choiceDigitKeys.firstIndex(where: { $0.rawValue == input.keyCode }) {
                guard enabledFlags.indices.contains(index), enabledFlags[index] else {
                    return .consume
                }
                return .confirm(index)
            }
            return .consume
        }
    }

    public static func selectByAction(
        for input: KeyInput,
        mappedCommand: CommandID?
    ) -> SelectByKeyAction {
        if mappedCommand == "select.by" {
            return .close
        }
        let code = input.keyCode
        if code == PhysicalKey.escape.rawValue || code == PhysicalKey.return.rawValue || code == keypadEnterKeyCode {
            return .close
        }
        if input.modifiers.contains(.command) {
            return .passThrough
        }

        let comparison: SelectByKeyAction.StarComparison = input.modifiers.contains(.shift)
            ? .atMost
            : (input.modifiers.contains(.option) ? .atLeast : .exactly)

        switch PhysicalKey(rawValue: code) {
        case .digit1, .keypad1: return .toggleStars(1, comparison: comparison)
        case .digit2, .keypad2: return .toggleStars(2, comparison: comparison)
        case .digit3, .keypad3: return .toggleStars(3, comparison: comparison)
        case .digit4, .keypad4: return .toggleStars(4, comparison: comparison)
        case .digit5, .keypad5: return .toggleStars(5, comparison: comparison)
        case .digit0, .keypad0: return .toggleUnrated
        case .x: return .toggleRejected
        case .digit6, .keypad6: return .toggleLabel(.red)
        case .digit7, .keypad7: return .toggleLabel(.yellow)
        case .digit8, .keypad8: return .toggleLabel(.green)
        case .digit9, .keypad9: return .toggleLabel(.blue)
        case .minus: return .toggleUnlabeled
        default:
            return code == keypadMinusKeyCode ? .toggleUnlabeled : .consume
        }
    }

    private static func stepChoice(from currentIndex: Int, by step: Int, enabledFlags: [Bool]) -> ChoiceListKeyAction {
        let count = enabledFlags.count
        guard count > 0 else { return .consume }
        var index = currentIndex
        for _ in 0..<count {
            index = ((index + step) % count + count) % count
            if enabledFlags[index] {
                return .select(index)
            }
        }
        return .consume
    }
}
