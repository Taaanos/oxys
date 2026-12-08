import Foundation
import Synchronization

/// Supplies raw word vectors for semantic command search.
/// Implemented at the app shell boundary so package tests stay deterministic.
public protocol WordEmbeddingProvider: Sendable {
    func vector(for word: String) -> [Double]?
}

/// Maximum cosine distance (`1 - cosSimilarity`, clamped to `0...2`) accepted for semantic matches.
public struct CosineDistanceThreshold: Sendable, Equatable {
    public let value: Double

    /// Calibrated on `CommandTable.standard` so synonyms match without admitting unrelated words.
    public static let standard = CosineDistanceThreshold(0.56)

    public init(_ value: Double) {
        self.value = min(max(value, 0), 2)
    }
}

/// Match quality tier, ordered from strongest lexical match to semantic embedding fallback.
public enum CommandSearchTier: Int, Sendable, Comparable {
    case titlePrefix
    case wordPrefix
    case titleContains
    case groupOrKey
    case alias
    case embedding

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Searchable representation of one command for both Command Bar and Keys settings.
public struct CommandSearchItem: Sendable, Equatable, Identifiable {
    public let id: CommandID
    public let title: String
    public let category: String
    public let shortcutLabels: [String]
    public let modesText: String?
    public let aliases: [String]
    public let isEnabled: Bool

    public init(
        id: CommandID,
        title: String,
        category: String,
        shortcutLabels: [String],
        modesText: String? = nil,
        aliases: [String] = [],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.shortcutLabels = shortcutLabels
        self.modesText = modesText
        self.aliases = aliases
        self.isEnabled = isEnabled
    }
}

/// Ranked search hit produced by `CommandSearchEngine`.
public struct CommandSearchResult: Sendable, Equatable {
    public let id: CommandID
    public let tier: CommandSearchTier
    public let bestEmbeddingDistance: Double?

    public init(id: CommandID, tier: CommandSearchTier, bestEmbeddingDistance: Double? = nil) {
        self.id = id
        self.tier = tier
        self.bestEmbeddingDistance = bestEmbeddingDistance
    }
}

/// Unit-normalized vector for fast cosine distance (`1 - dot`) without repeated norm calculations.
private struct NormalizedVector: Sendable {
    let components: [Double]

    init?(_ raw: [Double]) {
        guard !raw.isEmpty else { return nil }
        var sumSquares = 0.0
        for value in raw {
            sumSquares += value * value
        }
        let norm = sumSquares.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        self.components = raw.map { $0 / norm }
    }

    func cosineDistance(to other: NormalizedVector) -> Double? {
        guard components.count == other.components.count else { return nil }
        var dot = 0.0
        for index in components.indices {
            dot += components[index] * other.components[index]
        }
        return min(max(1.0 - dot, 0), 2)
    }
}

/// Ranks commands using lexical matching, curated aliases, and lazy word-embedding similarity.
public final class CommandSearchEngine: Sendable {
    public let threshold: CosineDistanceThreshold
    private let embedding: (any WordEmbeddingProvider)?
    private let vectorCache = Mutex<[String: NormalizedVector?]>([:])

    private static let stopWords: Set<String> = [
        "a", "an", "and", "by", "for", "in", "into", "of", "or", "the", "then", "to", "with",
    ]

    public init(
        embedding: (any WordEmbeddingProvider)? = nil,
        threshold: CosineDistanceThreshold = .standard
    ) {
        self.embedding = embedding
        self.threshold = threshold
    }

    /// Searches and ranks `items` against whitespace-separated `query` tokens using AND semantics.
    public func search(items: [CommandSearchItem], query: String) -> [CommandSearchResult] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }
        guard !tokens.isEmpty else {
            return items.map { CommandSearchResult(id: $0.id, tier: .titlePrefix, bestEmbeddingDistance: nil) }
        }

        let prepared = items.map(PreparedItem.init)
        var tokenMatches: [[TokenMatch?]] = Array(
            repeating: Array(repeating: nil, count: tokens.count),
            count: prepared.count
        )

        for (tokenIndex, token) in tokens.enumerated() {
            var hasStrongLexicalMatch = false
            for (itemIndex, item) in prepared.enumerated() {
                if let tier = item.lexicalMatch(for: token) {
                    tokenMatches[itemIndex][tokenIndex] = TokenMatch(tier: tier, distance: nil)
                    if tier != .titleContains {
                        hasStrongLexicalMatch = true
                    }
                }
            }

            // Skip embedding lookup when a token already matches a title prefix, word prefix, group/key, or alias.
            guard !hasStrongLexicalMatch,
                  Self.isSemanticToken(token),
                  let queryVector = normalizedVector(for: token) else {
                continue
            }

            for (itemIndex, item) in prepared.enumerated() where tokenMatches[itemIndex][tokenIndex] == nil {
                if let distance = bestEmbeddingDistance(from: queryVector, to: item.semanticTerms) {
                    tokenMatches[itemIndex][tokenIndex] = TokenMatch(tier: .embedding, distance: distance)
                }
            }
        }

        var ranked: [RankedEntry] = []
        for (itemIndex, item) in prepared.enumerated() {
            guard let aggregate = aggregate(matches: tokenMatches[itemIndex]) else { continue }
            ranked.append(
                RankedEntry(
                    id: item.id,
                    tier: aggregate.tier,
                    bestEmbeddingDistance: aggregate.meanEmbeddingDistance,
                    isEnabled: item.isEnabled,
                    originalIndex: itemIndex
                )
            )
        }

        return ranked.sorted(by: Self.compareRanked).map {
            CommandSearchResult(id: $0.id, tier: $0.tier, bestEmbeddingDistance: $0.bestEmbeddingDistance)
        }
    }

    private func bestEmbeddingDistance(from queryVector: NormalizedVector, to terms: [String]) -> Double? {
        var best: Double?
        for term in terms {
            guard let termVector = normalizedVector(for: term),
                  let distance = queryVector.cosineDistance(to: termVector),
                  distance <= threshold.value else {
                continue
            }
            if let current = best {
                if distance < current { best = distance }
            } else {
                best = distance
            }
        }
        return best
    }

    private func normalizedVector(for term: String) -> NormalizedVector? {
        if let cached = vectorCache.withLock({ $0[term] }) {
            return cached
        }
        guard let provider = embedding else { return nil }
        let normalized = provider.vector(for: term).flatMap(NormalizedVector.init)
        vectorCache.withLock { $0[term] = normalized }
        return normalized
    }

    private func aggregate(matches: [TokenMatch?]) -> (tier: CommandSearchTier, meanEmbeddingDistance: Double?)? {
        var worstTier: CommandSearchTier = .titlePrefix
        var distanceSum = 0.0
        var distanceCount = 0

        for match in matches {
            guard let match else { return nil }
            if match.tier > worstTier { worstTier = match.tier }
            if let distance = match.distance {
                distanceSum += distance
                distanceCount += 1
            }
        }

        let meanDistance = distanceCount > 0 ? distanceSum / Double(distanceCount) : nil
        return (worstTier, meanDistance)
    }

    private static func compareRanked(_ lhs: RankedEntry, _ rhs: RankedEntry) -> Bool {
        if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
        if lhs.isEnabled != rhs.isEnabled { return lhs.isEnabled && !rhs.isEnabled }
        if let ld = lhs.bestEmbeddingDistance, let rd = rhs.bestEmbeddingDistance, ld != rd {
            return ld < rd
        }
        return lhs.originalIndex < rhs.originalIndex
    }

    private static func isSemanticToken(_ token: String) -> Bool {
        token.count >= 3 && token.allSatisfy(\.isLetter)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private struct TokenMatch {
        let tier: CommandSearchTier
        let distance: Double?
    }

    private struct RankedEntry {
        let id: CommandID
        let tier: CommandSearchTier
        let bestEmbeddingDistance: Double?
        let isEnabled: Bool
        let originalIndex: Int
    }

    private struct PreparedItem {
        let id: CommandID
        let isEnabled: Bool
        let foldedTitle: String
        let titleWords: [String]
        let foldedCategory: String
        let foldedShortcuts: [String]
        let foldedModes: String?
        let foldedAliases: [String]
        let aliasWords: [String]
        let semanticTerms: [String]

        init(_ item: CommandSearchItem) {
            self.id = item.id
            self.isEnabled = item.isEnabled
            let title = CommandSearchEngine.fold(item.title)
            self.foldedTitle = title
            self.titleWords = Self.alphanumericWords(in: title)
            let category = CommandSearchEngine.fold(item.category)
            self.foldedCategory = category
            self.foldedShortcuts = item.shortcutLabels.map { CommandSearchEngine.fold($0) }
            self.foldedModes = item.modesText.map { CommandSearchEngine.fold($0) }
            let aliases = item.aliases.map { CommandSearchEngine.fold($0) }
            self.foldedAliases = aliases
            self.aliasWords = aliases.flatMap(Self.alphanumericWords(in:))

            var seen = Set<String>()
            var terms: [String] = []
            for source in [title, category] + aliases {
                for word in Self.alphabeticWords(in: source) {
                    guard word.count >= 3,
                          !CommandSearchEngine.stopWords.contains(word),
                          seen.insert(word).inserted else {
                        continue
                    }
                    terms.append(word)
                }
            }
            self.semanticTerms = terms
        }

        func lexicalMatch(for token: String) -> CommandSearchTier? {
            if foldedTitle.hasPrefix(token) { return .titlePrefix }
            if titleWords.contains(where: { $0.hasPrefix(token) }) { return .wordPrefix }
            if foldedTitle.contains(token) { return .titleContains }
            if foldedCategory.contains(token)
                || foldedShortcuts.contains(where: { $0.contains(token) })
                || (foldedModes?.contains(token) == true) {
                return .groupOrKey
            }
            if foldedAliases.contains(where: { $0.hasPrefix(token) })
                || aliasWords.contains(where: { $0.hasPrefix(token) }) {
                return .alias
            }
            return nil
        }

        private static func alphanumericWords(in text: String) -> [String] {
            text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }

        private static func alphabeticWords(in text: String) -> [String] {
            text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        }
    }
}
