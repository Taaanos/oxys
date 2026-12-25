import Foundation
import Sidecar

/// Validated Value Object for a named selection set (ADR-021).
/// Persisted in XMP sidecars as `Selection|<name>` under `lr:hierarchicalSubject` and flat words under `dc:subject`.
public struct SelectionSet: Sendable, Hashable, Comparable, Codable {
    public let name: String

    public static let xmpRoot = "Selection"
    public static let maxLength = 80
    public static let quick = SelectionSet(unchecked: "Quick Set")

    private static let forbiddenCharacters = CharacterSet(charactersIn: "|/")
        .union(.controlCharacters)
        .union(.newlines)

    private init(unchecked name: String) {
        self.name = name
    }

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxLength else { return nil }
        guard trimmed.rangeOfCharacter(from: Self.forbiddenCharacters) == nil else { return nil }
        self.name = trimmed
    }

    public var hierarchicalKeyword: String { "\(Self.xmpRoot)|\(name)" }

    public static func from(hierarchicalKeyword: String) -> SelectionSet? {
        let prefix = "\(xmpRoot)|"
        guard hierarchicalKeyword.hasPrefix(prefix) else { return nil }
        let suffix = String(hierarchicalKeyword.dropFirst(prefix.count))
        return SelectionSet(suffix)
    }

    /// Reads `Selection|<name>` from `lr:hierarchicalSubject`, falling back to `Selection/<name>` from `dc:subject`
    /// only when `lr:hierarchicalSubject` is empty.
    public static func extract(from props: XMPProperties) -> Set<SelectionSet> {
        if !props.hierarchicalSubjects.isEmpty {
            return Set(props.hierarchicalSubjects.compactMap(Self.from(hierarchicalKeyword:)))
        }
        let prefix = "\(xmpRoot)/"
        return Set(props.subjects.compactMap { word in
            guard word.hasPrefix(prefix) else { return nil }
            return SelectionSet(String(word.dropFirst(prefix.count)))
        })
    }

    public static func < (lhs: SelectionSet, rhs: SelectionSet) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.name < rhs.name
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let valid = SelectionSet(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid selection set name: \(raw)"
            )
        }
        self = valid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

/// Pure rules for aggregating, resolving, and toggling named selection sets.
public enum SelectionSetRules: Sendable {
    /// Sorted unique union deduplicated case-insensitively, preserving first-seen casing
    /// in order: photo sets, then `activeTarget`, then `knownSets`.
    public static func availableSets(in photos: [Photo], activeTarget: SelectionSet, knownSets: [SelectionSet]) -> [SelectionSet] {
        var seen = Set<String>()
        var result: [SelectionSet] = []

        func append(_ set: SelectionSet) {
            let key = set.name.lowercased()
            if seen.insert(key).inserted {
                result.append(set)
            }
        }

        for photo in photos {
            for set in photo.decision.sets.sorted() {
                append(set)
            }
        }
        append(activeTarget)
        for set in knownSets {
            append(set)
        }
        return result.sorted()
    }

    /// Counts how many photos belong to each set.
    public static func counts(in photos: [Photo]) -> [SelectionSet: Int] {
        var counts: [SelectionSet: Int] = [:]
        for photo in photos {
            for set in photo.decision.sets {
                counts[set, default: 0] += 1
            }
        }
        return counts
    }

    /// Validates `raw`; if an existing set matches case-insensitively, returns that existing `SelectionSet`.
    public static func resolveName(_ raw: String, existing: [SelectionSet]) -> SelectionSet? {
        guard let candidate = SelectionSet(raw) else { return nil }
        let lowered = candidate.name.lowercased()
        return existing.first(where: { $0.name.lowercased() == lowered }) ?? candidate
    }

    /// Returns `.removeFromSet(target)` when every decision already belongs to `target`, else `.addToSet(target)`.
    public static func toggleAction(for decisions: [Decision], target: SelectionSet) -> CullAction {
        if !decisions.isEmpty, decisions.allSatisfy({ $0.sets.contains(target) }) {
            return .removeFromSet(target)
        }
        return .addToSet(target)
    }
}
