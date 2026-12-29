import Foundation

/// Default-mode plus override-set state machine shared by bursts and Live Photos.
struct ExpansionState<ID: Hashable & Sendable>: Sendable, Equatable {
    private(set) var defaultExpanded: Bool
    private(set) var overrides: Set<ID>

    init(defaultExpanded: Bool, overrides: Set<ID> = []) {
        self.defaultExpanded = defaultExpanded
        self.overrides = overrides
    }

    func isExpanded(_ id: ID) -> Bool {
        defaultExpanded ? !overrides.contains(id) : overrides.contains(id)
    }

    func isCollapsed(_ id: ID) -> Bool {
        !isExpanded(id)
    }

    func areAllExpanded(in ids: Set<ID>) -> Bool {
        guard !ids.isEmpty else { return defaultExpanded }
        return ids.allSatisfy { isExpanded($0) }
    }

    func areAllCollapsed(in ids: Set<ID>) -> Bool {
        guard !ids.isEmpty else { return !defaultExpanded }
        return ids.allSatisfy { isCollapsed($0) }
    }

    mutating func toggle(_ id: ID) {
        if overrides.contains(id) {
            overrides.remove(id)
        } else {
            overrides.insert(id)
        }
    }

    mutating func setExpanded(_ id: ID) {
        if defaultExpanded {
            overrides.remove(id)
        } else {
            overrides.insert(id)
        }
    }

    mutating func setCollapsed(_ id: ID) {
        if defaultExpanded {
            overrides.insert(id)
        } else {
            overrides.remove(id)
        }
    }

    mutating func setAll(expanded: Bool) {
        defaultExpanded = expanded
        overrides.removeAll()
    }

    mutating func resetOverrides() {
        overrides.removeAll()
    }

    mutating func removeOverride(_ id: ID) {
        overrides.remove(id)
    }
}
