import Foundation
import Testing
@testable import Library

@Suite("FolderFilterControl")
struct FolderFilterControlTests {
    @Test func displayModeBoundaries() {
        #expect(FolderFilterDisplayMode.resolve(folderCount: 0) == .hidden)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 1) == .hidden)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 2) == .inlinePills)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 12) == .inlinePills)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 13) == .compactPopover)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 470) == .compactPopover)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 5, inlinePillLimit: 4) == .compactPopover)
        #expect(FolderFilterDisplayMode.resolve(folderCount: 4, inlinePillLimit: 4) == .inlinePills)
    }

    @Test func canonicalPrecomputationAvoidsFallbackAndHandlesSymlinks() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("oxys-b54-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let realDir = tempRoot.appendingPathComponent("real-day-1", isDirectory: true)
        let otherDir = tempRoot.appendingPathComponent("real-day-2", isDirectory: true)
        let aliasDir = tempRoot.appendingPathComponent("alias-day-1", isDirectory: true)
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: otherDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: aliasDir, withDestinationURL: realDir)

        let canonical1 = FolderSourceRegistry.canonicalURL(for: realDir)
        let canonical2 = FolderSourceRegistry.canonicalURL(for: otherDir)
        let sources = [
            FolderFilterSource(url: realDir, canonicalURL: canonical1),
            FolderFilterSource(url: otherDir, canonicalURL: canonical2),
        ]
        let labels = [
            realDir: "Day 1",
            otherDir: "Day 2",
        ]

        var fallbackCalls = 0
        let knownItems = FolderFilterControl.items(
            sources: sources,
            labels: labels,
            selectedFolders: [realDir]
        ) { url in
            fallbackCalls += 1
            return FolderSourceRegistry.canonicalURL(for: url)
        }
        #expect(fallbackCalls == 0)
        #expect(knownItems.map(\.isSelected) == [true, false])

        let aliasItems = FolderFilterControl.items(
            sources: sources,
            labels: labels,
            selectedFolders: [aliasDir]
        )
        #expect(aliasItems.map(\.isSelected) == [true, false])

        var selected: Set<URL> = [realDir, aliasDir]
        FolderFilterControl.toggle(url: realDir, canonicalURL: canonical1, in: &selected)
        #expect(selected.isEmpty)

        FolderFilterControl.toggle(url: realDir, canonicalURL: canonical1, in: &selected)
        #expect(selected == [realDir])
    }

    @Test func summaryLazilySkipsLabelsAndHandlesStaleSelection() {
        let s1 = FolderFilterSource(
            url: URL(fileURLWithPath: "/photos/day1"),
            canonicalURL: URL(fileURLWithPath: "/photos/day1")
        )
        let s2 = FolderFilterSource(
            url: URL(fileURLWithPath: "/photos/day2"),
            canonicalURL: URL(fileURLWithPath: "/photos/day2")
        )
        let sources = [s1, s2]

        var labelEvaluations = 0
        let unfiltered = FolderFilterControl.summary(
            sources: sources,
            selectedFolders: [],
            labels: {
                labelEvaluations += 1
                return [s1.url: "Day 1", s2.url: "Day 2"]
            }
        )
        #expect(labelEvaluations == 0)
        #expect(!unfiltered.hasActiveFilter)
        #expect(unfiltered.buttonTitle == "Folders: All")
        #expect(unfiltered.inlineCaption == "2 open")
        #expect(unfiltered.accessibilityValue == "All 2 folders")

        let single = FolderFilterControl.summary(
            sources: sources,
            selectedFolders: [s1.url],
            labels: {
                labelEvaluations += 1
                return [s1.url: "Day 1", s2.url: "Day 2"]
            }
        )
        #expect(labelEvaluations == 1)
        #expect(single.hasActiveFilter)
        #expect(single.buttonTitle == "Folders: 1 selected")
        #expect(single.inlineCaption == "Day 1")
        #expect(single.accessibilityValue == "1 of 2 folders selected, Day 1")

        let staleURL = URL(fileURLWithPath: "/photos/removed")
        let stale = FolderFilterControl.summary(
            sources: sources,
            selectedFolders: [staleURL],
            labels: {
                labelEvaluations += 1
                return [s1.url: "Day 1", s2.url: "Day 2"]
            }
        )
        #expect(labelEvaluations == 1)
        #expect(stale.hasActiveFilter)
        #expect(stale.selectedCount == 1)
        #expect(stale.buttonTitle == "Folders: 1 selected")
    }

    @Test func filterItemsMatchesMultiTokenCaseAndDiacriticInsensitive() {
        let items = [
            FolderFilterItem(
                url: URL(fileURLWithPath: "/backup/2026/cafe-session"),
                canonicalURL: URL(fileURLWithPath: "/backup/2026/cafe-session"),
                label: "Café Session",
                path: "/backup/2026/cafe-session",
                isSelected: true
            ),
            FolderFilterItem(
                url: URL(fileURLWithPath: "/backup/2026/studio-a7c"),
                canonicalURL: URL(fileURLWithPath: "/backup/2026/studio-a7c"),
                label: "Studio A7C",
                path: "/backup/2026/studio-a7c",
                isSelected: false
            ),
        ]

        let byLabel = FolderFilterControl.filterItems(items, query: "CAFE 2026", scope: .all)
        #expect(byLabel.map(\.label) == ["Café Session"])

        let selectedOnly = FolderFilterControl.filterItems(items, query: "", scope: .selected)
        #expect(selectedOnly.map(\.label) == ["Café Session"])

        let selectedMismatch = FolderFilterControl.filterItems(items, query: "a7c", scope: .selected)
        #expect(selectedMismatch.isEmpty)

        #expect(FolderFilterControl.reconciledHighlight(current: items[1].id, in: items) == items[1].id)
        #expect(FolderFilterControl.reconciledHighlight(current: items[1].id, in: byLabel) == items[0].id)
        #expect(FolderFilterControl.reconciledHighlight(current: items[0].id, in: []) == nil)
    }

    @Test func seededSimulationMatchesReferenceAcrossRandomEdits() {
        struct SplitMix64: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9e3779b97f4a7c15
                var z = state
                z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
                z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
                return z ^ (z >> 31)
            }
        }

        let seed: UInt64 = 0xB54_2026_1219
        var rng = SplitMix64(state: seed)
        let seedHex = String(seed, radix: 16, uppercase: true)

        let totalFolders = 40
        var canonicalMap: [URL: URL] = [:]
        var sources: [FolderFilterSource] = []
        var aliasByCanonical: [URL: URL] = [:]
        var labels: [URL: String] = [:]

        for idx in 0..<totalFolders {
            let real = URL(fileURLWithPath: "/sim/trip-\(idx % 5)/day-\(idx)")
            let alias = URL(fileURLWithPath: "/sim-alias/day-\(idx)")
            canonicalMap[real] = real
            canonicalMap[alias] = real
            sources.append(FolderFilterSource(url: real, canonicalURL: real))
            aliasByCanonical[real] = alias
            labels[real] = "Day \(idx)"
        }

        let canonicalizer: (URL) -> URL = { url in
            canonicalMap[url] ?? url.standardizedFileURL
        }

        var selectedFolders: Set<URL> = []
        var expectedCanonical: Set<URL> = []
        var scope: FolderFilterScope = .all
        var query = ""
        var highlight: URL?
        let queries = ["", "day", "trip-2", "1", "DAY 3", "missing"]

        for step in 0..<250 {
            let action = Int.random(in: 0..<5, using: &rng)
            switch action {
            case 0, 1:
                guard let source = sources.randomElement(using: &rng) else { continue }
                let chosenURL = Bool.random(using: &rng)
                    ? source.url
                    : (aliasByCanonical[source.canonicalURL] ?? source.url)
                FolderFilterControl.toggle(
                    url: chosenURL,
                    canonicalURL: source.canonicalURL,
                    in: &selectedFolders,
                    canonicalizer: canonicalizer
                )
                if expectedCanonical.contains(source.canonicalURL) {
                    expectedCanonical.remove(source.canonicalURL)
                } else {
                    expectedCanonical.insert(source.canonicalURL)
                }
            case 2:
                selectedFolders = []
                expectedCanonical = []
            case 3:
                query = queries.randomElement(using: &rng) ?? ""
            default:
                scope = Bool.random(using: &rng) ? .all : .selected
            }

            let items = FolderFilterControl.items(
                sources: sources,
                labels: labels,
                selectedFolders: selectedFolders,
                canonicalizer: canonicalizer
            )
            let actualCanonical = Set(items.filter(\.isSelected).map(\.canonicalURL))
            #expect(
                actualCanonical == expectedCanonical,
                "seed=\(seedHex) step=\(step): selection mismatch"
            )

            let summary = FolderFilterControl.summary(
                sources: sources,
                selectedFolders: selectedFolders,
                labels: { labels },
                canonicalizer: canonicalizer
            )
            #expect(
                summary.hasActiveFilter == !expectedCanonical.isEmpty,
                "seed=\(seedHex) step=\(step): hasActiveFilter mismatch"
            )
            #expect(
                summary.selectedCount == expectedCanonical.count,
                "seed=\(seedHex) step=\(step): selectedCount mismatch"
            )

            let filtered = FolderFilterControl.filterItems(items, query: query, scope: scope)
            if scope == .selected {
                #expect(
                    filtered.allSatisfy { $0.isSelected },
                    "seed=\(seedHex) step=\(step): selected scope included unselected item"
                )
            }
            highlight = FolderFilterControl.reconciledHighlight(current: highlight, in: filtered)
            if let highlight {
                #expect(
                    filtered.contains(where: { $0.id == highlight }),
                    "seed=\(seedHex) step=\(step): highlight missing from filtered list"
                )
            } else {
                #expect(filtered.isEmpty, "seed=\(seedHex) step=\(step): nil highlight with non-empty list")
            }
        }
    }
}
