import Foundation
import Synchronization
import Testing
@testable import Commands

private final class FakeWordEmbeddingProvider: WordEmbeddingProvider {
    private let vectors: [String: [Double]]
    private let callLog = Mutex<[String]>([])

    init(_ vectors: [String: [Double]]) {
        self.vectors = vectors
    }

    func vector(for word: String) -> [Double]? {
        callLog.withLock { $0.append(word) }
        return vectors[word]
    }

    var calls: [String] {
        callLog.withLock { $0 }
    }

    func callCount(for word: String) -> Int {
        callLog.withLock { $0.filter { $0 == word }.count }
    }
}

/// Helper to build a 3D unit-ish vector at a controlled angle `radians` from `[1, 0, 0]`.
private func angledVector(_ radians: Double, z: Double = 0) -> [Double] {
    [cos(radians), sin(radians), z]
}

@Test func ranksAllSixTiersAndEnabledBeforeDisabledAndCloserEmbeddingFirst() {
    let items: [CommandSearchItem] = [
        .init(id: "item.embeddingFar", title: "Alpha", category: "Other", shortcutLabels: [], aliases: [], isEnabled: true),
        .init(id: "item.embeddingNear", title: "Beta", category: "Other", shortcutLabels: [], aliases: [], isEnabled: true),
        .init(id: "item.alias", title: "Gamma", category: "Other", shortcutLabels: [], aliases: ["zorro"], isEnabled: true),
        .init(id: "item.groupOrKey", title: "Delta", category: "Zorro Group", shortcutLabels: [], aliases: [], isEnabled: true),
        .init(id: "item.titleContains", title: "Azorrop", category: "Other", shortcutLabels: [], aliases: [], isEnabled: true),
        .init(id: "item.wordPrefix", title: "Open Zorro", category: "Other", shortcutLabels: [], aliases: [], isEnabled: true),
        .init(id: "item.titlePrefixDisabled", title: "Zorro Disabled", category: "Other", shortcutLabels: [], aliases: [], isEnabled: false),
        .init(id: "item.titlePrefixEnabled", title: "Zorro Enabled", category: "Other", shortcutLabels: [], aliases: [], isEnabled: true),
    ]

    // When "zorro" matches lexically, embedding lookup is skipped for that token.
    // So test the 5 lexical tiers with "zorro", then test embedding ordering separately.
    let engine = CommandSearchEngine(embedding: FakeWordEmbeddingProvider([:]))
    let lexicalResults = engine.search(items: items, query: "zorro")
    #expect(lexicalResults.map(\.id) == [
        "item.titlePrefixEnabled",
        "item.titlePrefixDisabled",
        "item.wordPrefix",
        "item.titleContains",
        "item.groupOrKey",
        "item.alias",
    ])
    #expect(lexicalResults.map(\.tier) == [
        .titlePrefix,
        .titlePrefix,
        .wordPrefix,
        .titleContains,
        .groupOrKey,
        .alias,
    ])

    // Now query a synonym that has no lexical match anywhere, so embedding ranks by distance and enablement.
    let embItems: [CommandSearchItem] = [
        .init(id: "emb.far", title: "Far", category: "Other", shortcutLabels: [], isEnabled: true),
        .init(id: "emb.nearDisabled", title: "NearDisabled", category: "Other", shortcutLabels: [], isEnabled: false),
        .init(id: "emb.nearEnabled", title: "NearEnabled", category: "Other", shortcutLabels: [], isEnabled: true),
    ]
    let provider = FakeWordEmbeddingProvider([
        "synonym": angledVector(0.0),
        "nearenabled": angledVector(0.3),   // 1 - cos(0.3) ≈ 0.044
        "neardisabled": angledVector(0.3),  // 1 - cos(0.3) ≈ 0.044
        "far": angledVector(0.8),           // 1 - cos(0.8) ≈ 0.303
    ])
    let embEngine = CommandSearchEngine(embedding: provider, threshold: CosineDistanceThreshold(0.56))
    let embResults = embEngine.search(items: embItems, query: "synonym")
    #expect(embResults.map(\.id) == ["emb.nearEnabled", "emb.far", "emb.nearDisabled"])
    #expect(embResults.allSatisfy { $0.tier == .embedding })
}

@Test func multiWordAndRequiresEveryWordToMatchAcrossLexicalAndEmbedding() {
    let provider = FakeWordEmbeddingProvider([
        "discard": angledVector(0.0),
        "reject": angledVector(0.5),   // 1 - cos(0.5) ≈ 0.122 <= 0.56
        "rejected": angledVector(0.5), // 1 - cos(0.5) ≈ 0.122 <= 0.56
        "zoom": angledVector(1.8),     // 1 - cos(1.8) ≈ 1.227 > 0.56
    ])
    let engine = CommandSearchEngine(embedding: provider, threshold: .standard)
    let items: [CommandSearchItem] = [
        .init(id: "cull.reject", title: "Reject", category: "Rate, Label, and Reject", shortcutLabels: ["X"], aliases: ["bin", "trash"]),
        .init(id: "filter.rejects.hide", title: "Hide Rejected", category: "Filter and Sort", shortcutLabels: [], aliases: ["bin", "trash"]),
        .init(id: "view.chrome", title: "Hide Toolbar", category: "Move and Switch View", shortcutLabels: ["⌥⌘T"], aliases: ["toolbar"]),
        .init(id: "zoom.in", title: "Zoom In", category: "Zoom and Pan", shortcutLabels: ["="], aliases: []),
    ]

    let hideDiscard = engine.search(items: items, query: "hide discard")
    #expect(hideDiscard.map(\.id) == ["filter.rejects.hide"])
    #expect(hideDiscard.first?.tier == .embedding)

    let hideRejected = engine.search(items: items, query: "hide rejected")
    #expect(hideRejected.map(\.id) == ["filter.rejects.hide"])
    #expect(hideRejected.first?.tier == .wordPrefix)

    let impossible = engine.search(items: items, query: "hide nonmatchingword")
    #expect(impossible.isEmpty)
}

@MainActor @Test func curatedAliasesFindStandardCommandsWithoutListingGeneralSynonyms() {
    let table = CommandTable.standard
    let reject = table["cull.reject"]
    #expect(reject != nil)
    #expect(reject?.searchAliases.contains("discard") == false)
    #expect(reject?.searchAliases.contains("bin") == true)

    let keymap = Keymap.resolve(table: table, userFile: nil).keymap
    let sections = CheatSheet.sections(table: table, keymap: keymap, mode: .loupe)
    let engine = CommandSearchEngine(embedding: nil)

    let stackIDs = CheatSheet.search(sections: sections, query: "stack", using: engine).map(\.id)
    #expect(stackIDs.contains("view.burstGrouping"))
    #expect(stackIDs.contains("nav.burstNext"))

    let burstIDs = CheatSheet.search(sections: sections, query: "burst", using: engine).map(\.id)
    #expect(burstIDs.contains("view.burstGrouping"))
    #expect(burstIDs.contains("view.stackingOptions"))
    #expect(burstIDs.contains("cull.rejectBurstRest"))

    let groupBurstIDs = CheatSheet.search(sections: sections, query: "group burst", using: engine).map(\.id)
    #expect(groupBurstIDs.contains("view.burstGrouping"))
    #expect(groupBurstIDs.contains("view.stackingOptions"))

    let pickIDs = CheatSheet.search(sections: sections, query: "pick", using: engine).map(\.id)
    #expect(pickIDs.contains("cull.rate.1"))

    let binIDs = CheatSheet.search(sections: sections, query: "bin", using: engine).map(\.id)
    #expect(binIDs.contains("cull.reject"))

    let cullIDs = CheatSheet.search(sections: sections, query: "cull", using: engine).map(\.id)
    #expect(cullIDs.contains("cull.reject"))
    #expect(cullIDs.contains("cull.rate.5"))
}

@Test func thresholdFiltersWeakMatchesAndOovQueries() {
    // 1 - cos(0.75) ≈ 0.2683, 1 - cos(0.76) ≈ 0.2753
    let threshold = CosineDistanceThreshold(0.27)
    let provider = FakeWordEmbeddingProvider([
        "query": angledVector(0.0),
        "inside": angledVector(0.75),
        "outside": angledVector(0.76),
    ])
    let engine = CommandSearchEngine(embedding: provider, threshold: threshold)
    let items: [CommandSearchItem] = [
        .init(id: "cmd.inside", title: "Inside", category: "Test", shortcutLabels: []),
        .init(id: "cmd.outside", title: "Outside", category: "Test", shortcutLabels: []),
    ]

    let matched = engine.search(items: items, query: "query")
    #expect(matched.map(\.id) == ["cmd.inside"])

    let oov = engine.search(items: items, query: "xyzzy")
    #expect(oov.isEmpty)
}

@Test func lazyLoadingAndVectorCacheAvoidRedundantProviderCalls() {
    let provider = FakeWordEmbeddingProvider([
        "synonym": angledVector(0.0),
        "reject": angledVector(0.2),
    ])
    let engine = CommandSearchEngine(embedding: provider, threshold: .standard)
    let items: [CommandSearchItem] = [
        .init(id: "cull.reject", title: "Reject", category: "Cull", shortcutLabels: ["X"], aliases: ["bin"]),
    ]

    // Exact/lexical queries never touch the embedding provider.
    _ = engine.search(items: items, query: "reject")
    _ = engine.search(items: items, query: "bin")
    _ = engine.search(items: items, query: "X")
    #expect(provider.calls.isEmpty)

    // First semantic query loads vectors for query + item terms once.
    let first = engine.search(items: items, query: "synonym")
    #expect(first.map(\.id) == ["cull.reject"])
    #expect(provider.callCount(for: "synonym") == 1)
    #expect(provider.callCount(for: "reject") == 1)

    // Repeated semantic query reuses cached normalized vectors without calling the provider again.
    let second = engine.search(items: items, query: "synonym")
    #expect(second.map(\.id) == ["cull.reject"])
    #expect(provider.callCount(for: "synonym") == 1)
    #expect(provider.callCount(for: "reject") == 1)
}

@Test func unavailableEmbeddingFallsBackCleanlyToLexicalAndAliases() {
    let provider = FakeWordEmbeddingProvider([:])
    let engine = CommandSearchEngine(embedding: provider, threshold: .standard)
    let items: [CommandSearchItem] = [
        .init(id: "cull.reject", title: "Reject", category: "Cull", shortcutLabels: ["X"], aliases: ["bin"]),
    ]

    #expect(engine.search(items: items, query: "reject").map(\.id) == ["cull.reject"])
    #expect(engine.search(items: items, query: "bin").map(\.id) == ["cull.reject"])
    #expect(engine.search(items: items, query: "discard").isEmpty)
}

private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextInt(_ upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }
}

@Test(arguments: [UInt64(1), 42, 99, 1337])
func searchInvariantsHoldAcrossRandomizedQueries(seed: UInt64) {
    var rng = SplitMix64(state: seed)
    let vocab = ["reject", "stack", "zoom", "focus", "filter", "export", "folder", "copy", "alpha", "beta", "gamma"]
    var vectors: [String: [Double]] = [:]
    for (index, word) in vocab.enumerated() {
        vectors[word] = angledVector(Double(index) * 0.22)
    }
    let provider = FakeWordEmbeddingProvider(vectors)
    let looseEngine = CommandSearchEngine(embedding: provider, threshold: CosineDistanceThreshold(0.8))
    let strictEngine = CommandSearchEngine(embedding: provider, threshold: CosineDistanceThreshold(0.2))

    let items: [CommandSearchItem] = (0..<12).map { idx in
        let w1 = vocab[rng.nextInt(vocab.count)]
        let w2 = vocab[rng.nextInt(vocab.count)]
        let alias = vocab[rng.nextInt(vocab.count)]
        return CommandSearchItem(
            id: CommandID(rawValue: "cmd.\(idx)"),
            title: "\(w1.capitalized) \(w2.capitalized)",
            category: "Group \(idx % 3)",
            shortcutLabels: ["⌘\(idx)"],
            aliases: [alias],
            isEnabled: rng.nextInt(3) != 0
        )
    }

    // Empty query preserves original item order.
    let emptyResults = looseEngine.search(items: items, query: "   ")
    #expect(emptyResults.map(\.id) == items.map(\.id), "seed=\(seed)")

    for _ in 0..<25 {
        let t1 = vocab[rng.nextInt(vocab.count)]
        let t2 = vocab[rng.nextInt(vocab.count)]

        let r1 = looseEngine.search(items: items, query: t1)
        let r12 = looseEngine.search(items: items, query: "\(t1) \(t2)")
        let strict1 = strictEngine.search(items: items, query: t1)

        // Unique IDs.
        #expect(Set(r12.map(\.id)).count == r12.count, "seed=\(seed)")
        // Multi-word AND is a subset of single-word matches.
        #expect(Set(r12.map(\.id)).isSubset(of: Set(r1.map(\.id))), "seed=\(seed)")
        // Stricter threshold is a subset of looser threshold.
        #expect(Set(strict1.map(\.id)).isSubset(of: Set(r1.map(\.id))), "seed=\(seed)")
        // Tiers are non-decreasing.
        let tiers = r12.map(\.tier)
        #expect(tiers == tiers.sorted(), "seed=\(seed)")
    }
}
