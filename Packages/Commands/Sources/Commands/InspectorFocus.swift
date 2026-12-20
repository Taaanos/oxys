/// Keyboard focus state inside the inspector sidebar.
public enum InspectorFocus: Equatable, Sendable {
    case inactive(lastID: String? = nil)
    case active(rowID: String)

    /// Result of handling one key event against the inspector focus state.
    public enum KeyOutcome: Equatable, Sendable {
        case ignored
        case deactivated
        case focused(rowID: String)
        case consumedEmpty

        public var consumed: Bool { self != .ignored }
    }

    public var isActive: Bool {
        switch self {
        case .active: true
        case .inactive: false
        }
    }

    public var activeRowID: String? {
        switch self {
        case .active(let id): id
        case .inactive: nil
        }
    }

    public var lastID: String? {
        switch self {
        case .inactive(let id): id
        case .active(let id): id
        }
    }

    /// Moves focus to `id`, the remembered `lastID` if still present, or the first row.
    @discardableResult
    public mutating func activate(at id: String? = nil, rowIDs: [String]) -> String? {
        let remembered = lastID.flatMap { last in rowIDs.contains(last) ? last : nil }
        guard let target = id ?? remembered ?? rowIDs.first else {
            self = .inactive(lastID: lastID)
            return nil
        }
        self = .active(rowID: target)
        return target
    }

    /// Clears active keyboard focus while preserving `lastID` for the next activation.
    public mutating func deactivate() {
        switch self {
        case .active(let id):
            self = .inactive(lastID: id)
        case .inactive:
            break
        }
    }

    /// Handles `⌥↑`/`⌥↓` entry and active-state `↑`, `↓`, and `Esc` keys.
    public mutating func handleKey(
        code: UInt16,
        shift: Bool,
        option: Bool,
        isVisible: Bool,
        mode: ViewMode,
        rowIDs: [String]
    ) -> KeyOutcome {
        guard isVisible, mode != .compare else { return .ignored }
        if option, !shift,
           code == PhysicalKey.upArrow.rawValue || code == PhysicalKey.downArrow.rawValue {
            let step = code == PhysicalKey.downArrow.rawValue ? 1 : -1
            if let rowID = move(by: step, wraps: false, startingFresh: !isActive, rowIDs: rowIDs) {
                return .focused(rowID: rowID)
            }
            return .consumedEmpty
        }
        guard isActive, !option, !shift else { return .ignored }
        switch code {
        case PhysicalKey.escape.rawValue:
            deactivate()
            return .deactivated
        case PhysicalKey.downArrow.rawValue:
            if let rowID = move(by: 1, wraps: false, rowIDs: rowIDs) {
                return .focused(rowID: rowID)
            }
            return .consumedEmpty
        case PhysicalKey.upArrow.rawValue:
            if let rowID = move(by: -1, wraps: false, rowIDs: rowIDs) {
                return .focused(rowID: rowID)
            }
            return .consumedEmpty
        default:
            return .ignored
        }
    }

    /// Moves active focus by `step`, either clamping at edges or wrapping around.
    @discardableResult
    public mutating func move(
        by step: Int,
        wraps: Bool,
        startingFresh: Bool = false,
        rowIDs: [String]
    ) -> String? {
        guard !rowIDs.isEmpty else { return nil }
        let current = startingFresh ? nil : activeRowID.flatMap { id in rowIDs.firstIndex(of: id) }
        var next = current.map { $0 + step } ?? (step > 0 ? 0 : rowIDs.count - 1)
        next = wraps
            ? ((next % rowIDs.count) + rowIDs.count) % rowIDs.count
            : min(max(next, 0), rowIDs.count - 1)
        let rowID = rowIDs[next]
        self = .active(rowID: rowID)
        return rowID
    }
}
