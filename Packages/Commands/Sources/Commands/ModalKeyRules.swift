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
        if input.modifiers.isEmpty {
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
                break
            }
        }
        if input.modifiers.contains(.command) { return .passThrough }
        return isEditingText ? .passThrough : .consume
    }

    /// Returns `preferredIndex` when it points to an enabled row, else the first enabled row, else `0`.
    public static func initialChoiceIndex(preferredIndex: Int?, enabledFlags: [Bool]) -> Int {
        if let preferredIndex, enabledFlags.indices.contains(preferredIndex), enabledFlags[preferredIndex] {
            return preferredIndex
        }
        return enabledFlags.firstIndex(of: true) ?? 0
    }

    public static func choiceListAction(
        for input: KeyInput,
        currentIndex: Int,
        enabledFlags: [Bool]
    ) -> ChoiceListKeyAction {
        if input.modifiers.contains(.command) { return .passThrough }
        guard input.modifiers.isEmpty else { return .consume }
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
            if let index = choiceDigitIndex(for: input.keyCode) {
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
        if input.modifiers.contains(.command) {
            return .passThrough
        }
        if input.modifiers.contains(.control) {
            return .consume
        }
        let code = input.keyCode
        if input.modifiers.isEmpty,
           code == PhysicalKey.escape.rawValue || code == PhysicalKey.return.rawValue || code == keypadEnterKeyCode {
            return .close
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
        case .digit0, .keypad0: return input.modifiers.isEmpty ? .toggleUnrated : .consume
        case .x: return input.modifiers.isEmpty ? .toggleRejected : .consume
        case .digit6, .keypad6: return input.modifiers.isEmpty ? .toggleLabel(.red) : .consume
        case .digit7, .keypad7: return input.modifiers.isEmpty ? .toggleLabel(.yellow) : .consume
        case .digit8, .keypad8: return input.modifiers.isEmpty ? .toggleLabel(.green) : .consume
        case .digit9, .keypad9: return input.modifiers.isEmpty ? .toggleLabel(.blue) : .consume
        case .minus: return input.modifiers.isEmpty ? .toggleUnlabeled : .consume
        default:
            return (input.modifiers.isEmpty && code == keypadMinusKeyCode) ? .toggleUnlabeled : .consume
        }
    }

    private static func choiceDigitIndex(for keyCode: UInt16) -> Int? {
        switch PhysicalKey(rawValue: keyCode) {
        case .digit1, .keypad1: 0
        case .digit2, .keypad2: 1
        case .digit3, .keypad3: 2
        case .digit4, .keypad4: 3
        case .digit5, .keypad5: 4
        case .digit6, .keypad6: 5
        case .digit7, .keypad7: 6
        case .digit8, .keypad8: 7
        case .digit9, .keypad9: 8
        default: nil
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
