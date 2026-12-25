import Foundation
import Library

/// UserDefaults persistence for the active target selection set and recent selection set names.
@MainActor
enum SelectionSetSettings {
    static let activeKey = "activeSelectionSet"
    static let recentKey = "recentSelectionSets"
    private static let maxRecent = 20

    static var activeTarget: SelectionSet {
        guard let raw = UserDefaults.standard.string(forKey: activeKey),
              let valid = SelectionSet(raw) else { return .quick }
        return valid
    }

    static var recentSets: [SelectionSet] {
        let raw = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
        var result: [SelectionSet] = []
        var seen = Set<String>()
        for item in raw {
            guard let set = SelectionSet(item) else { continue }
            if seen.insert(set.name.lowercased()).inserted {
                result.append(set)
            }
        }
        if result.isEmpty { result.append(.quick) }
        return result
    }

    static func select(_ set: SelectionSet) {
        UserDefaults.standard.set(set.name, forKey: activeKey)
        var recent = recentSets
        recent.removeAll { $0.name.lowercased() == set.name.lowercased() }
        recent.insert(set, at: 0)
        if recent.count > maxRecent { recent.removeLast(recent.count - maxRecent) }
        UserDefaults.standard.set(recent.map(\.name), forKey: recentKey)
    }

    static func add(_ set: SelectionSet) {
        select(set)
    }

    static func removeRecent(_ set: SelectionSet) {
        var recent = recentSets
        recent.removeAll { $0.name.lowercased() == set.name.lowercased() }
        if recent.isEmpty { recent.append(.quick) }
        UserDefaults.standard.set(recent.map(\.name), forKey: recentKey)
    }
}
