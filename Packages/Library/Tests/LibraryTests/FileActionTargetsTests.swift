import Foundation
import Testing
@testable import Library

@Suite @MainActor struct FileActionTargetsTests {
    private func open(_ folder: TempFolder) async -> FolderModel {
        let model = FolderModel()
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return model
    }

    private func seededFolder(_ folder: TempFolder, names: [String] = ["a", "b", "c", "d", "e"]) async throws -> FolderModel {
        for name in names { try folder.add("\(name).ARW") }
        let model = await open(folder)
        for (i, photo) in model.photos.enumerated() {
            model.setCurrent(photo.url)
            model.apply(.setRating(min(i + 1, 5)))
        }
        model.setCurrent(model.photos[0].url)
        model.selectNone()
        return model
    }

    @Test func gridLoupeAndCompareScopesAreIsolated() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let model = try await seededFolder(folder)
        let urls = model.photos.map(\.url)

        // Select two photos in Grid and make a third photo current.
        model.click(urls[1], mode: .replace)
        model.click(urls[3], mode: .toggle)
        model.setCurrent(urls[2])

        #expect(model.fileActionTargets(in: .grid) == [urls[1], urls[3]])
        #expect(model.fileActionTargets(in: .loupe(filmStripVisible: false)) == [urls[2]])
        #expect(model.fileActionTargets(in: .loupe(filmStripVisible: true)) == [urls[2]])
        #expect(model.fileActionTargets(in: .compare(activeURL: urls[4])) == [urls[4]])
        #expect(model.fileActionTargets(in: .compare(activeURL: nil)) == [urls[2]])

        // Add Loupe Film Strip selection; hidden Film Strip and Compare must still ignore both selections.
        model.clickInLoupe(urls[0], mode: .toggle)
        model.clickInLoupe(urls[4], mode: .toggle)
        #expect(model.fileActionTargets(in: .loupe(filmStripVisible: true)) == [urls[0], urls[4]])
        #expect(model.fileActionTargets(in: .loupe(filmStripVisible: false)) == [urls[2]])
        #expect(model.fileActionTargets(in: .compare(activeURL: urls[1])) == [urls[1]])
        #expect(model.fileActionTargets(in: .grid) == [urls[1], urls[3]])
    }

    @Test func loupeClickToggleAndRangePreserveCurrentURL() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let model = try await seededFolder(folder)
        let urls = model.photos.map(\.url)

        model.setCurrent(urls[1])
        model.clickInLoupe(urls[3], mode: .toggle)
        #expect(model.currentURL == urls[1])
        #expect(model.loupeSelectionTargets == [urls[3]])

        // Range click extends from anchor (urls[3]) or currentURL without moving currentURL.
        model.clickInLoupe(urls[4], mode: .range)
        #expect(model.currentURL == urls[1])
        #expect(model.loupeSelectionTargets == [urls[3], urls[4]])

        // Plain replace click moves currentURL and resets loupeSelection to that item.
        model.clickInLoupe(urls[0], mode: .replace)
        #expect(model.currentURL == urls[0])
        #expect(model.loupeSelectionTargets == [urls[0]])

        model.clearLoupeSelection()
        #expect(model.loupeSelection.isEmpty)
        #expect(model.fileActionTargets(in: .loupe(filmStripVisible: true)) == [urls[0]])
    }

    @Test func filterDropsHiddenLoupeSelectionAndRevealExpandsPairs() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW")
        try folder.add("a.jpg")
        try folder.add("b.ARW")
        try folder.add("c.ARW")
        let model = await open(folder)
        let aURL = model.photos.first { $0.name == "a.ARW" }!.url
        let bURL = model.photos.first { $0.name == "b.ARW" }!.url
        let cURL = model.photos.first { $0.name == "c.ARW" }!.url

        model.setCurrent(aURL)
        model.apply(.setRating(4))
        model.setCurrent(bURL)
        model.apply(.setRating(1))
        model.setCurrent(cURL)
        model.apply(.setRating(5))

        model.clickInLoupe(aURL, mode: .toggle)
        model.clickInLoupe(bURL, mode: .toggle)
        #expect(model.revealURLs(for: [aURL]).map(\.lastPathComponent).sorted() == ["a.ARW", "a.jpg"])

        model.updateFilter {
            $0.stars = [4, 5]
            $0.isOn = true
        }
        #expect(model.loupeSelectionTargets == [aURL])
    }

    @Test func dragTargetsAndAccessibilityLabels() throws {
        let urls = (0..<3).map { URL(fileURLWithPath: "/tmp/photo-\($0).ARW") }
        let photos = urls.map { Photo(url: $0, format: .arw, fileSize: 100, modificationDate: Date()) }
        var selection = Selection()
        selection.toggle(urls[0])
        selection.toggle(urls[2])

        #expect(FileActionTargets.dragTargets(anchorURL: urls[0], selection: selection, visible: photos) == [urls[0], urls[2]])
        #expect(FileActionTargets.dragTargets(anchorURL: urls[1], selection: selection, visible: photos) == [urls[1]])

        #expect(FileActionTargets.filmStripAccessibilityLabel(base: "a.ARW", isCurrent: true, isSelected: true) == "a.ARW, current photo, selected")
        #expect(FileActionTargets.filmStripAccessibilityLabel(base: "a.ARW", isCurrent: true, isSelected: false) == "a.ARW, current photo")
        #expect(FileActionTargets.filmStripAccessibilityLabel(base: "a.ARW", isCurrent: false, isSelected: true) == "a.ARW, selected")
        #expect(FileActionTargets.filmStripAccessibilityLabel(base: "a.ARW", isCurrent: false, isSelected: false) == "a.ARW")
    }

    @Test func seededSimulationKeepsSelectionsIsolatedAndVisible() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let model = try await seededFolder(folder, names: ["p0", "p1", "p2", "p3", "p4", "p5"])
        let seeds: [UInt64] = [0x1111_2222, 0xDEAD_BEEF, 0xCAFE_BABE]

        for seed in seeds {
            var rng = SeededRandom(seed: seed)
            for step in 0..<40 {
                let shown = model.visible
                let op = rng.nextInt(upperBound: 8)
                switch op {
                case 0:
                    if let target = shown.randomElement(using: &rng) {
                        model.click(target.url, mode: .toggle)
                    }
                case 1:
                    if let target = shown.randomElement(using: &rng) {
                        model.clickInLoupe(target.url, mode: .toggle)
                    }
                case 2:
                    if let target = shown.randomElement(using: &rng) {
                        model.clickInLoupe(target.url, mode: .range)
                    }
                case 3:
                    if let target = shown.randomElement(using: &rng) {
                        model.setCurrent(target.url)
                    }
                case 4:
                    model.clearLoupeSelection()
                case 5:
                    model.selectNone()
                case 6:
                    let minRating = rng.nextInt(upperBound: 4)
                    model.updateFilter {
                        $0.stars = minRating > 0 ? Set(minRating...5) : []
                        $0.isOn = minRating > 0
                    }
                default:
                    model.updateFilter { $0.isOn = false; $0.stars = [] }
                }

                let visibleSet = Set(model.visible.map(\.url))
                let gridTargets = model.fileActionTargets(in: .grid)
                let loupeHiddenTargets = model.fileActionTargets(in: .loupe(filmStripVisible: false))
                let loupeStripTargets = model.fileActionTargets(in: .loupe(filmStripVisible: true))
                let compareTargets = model.fileActionTargets(in: .compare(activeURL: model.currentURL))

                #expect(Set(gridTargets).isSubset(of: visibleSet), "seed=\(seed) step=\(step)")
                #expect(Set(loupeStripTargets).isSubset(of: visibleSet), "seed=\(seed) step=\(step)")
                #expect(loupeHiddenTargets == (model.currentURL.map { [$0] } ?? []), "seed=\(seed) step=\(step)")
                #expect(compareTargets == (model.currentURL.map { [$0] } ?? []), "seed=\(seed) step=\(step)")
                if model.loupeSelection.isEmpty {
                    #expect(loupeStripTargets == (model.currentURL.map { [$0] } ?? []), "seed=\(seed) step=\(step)")
                } else {
                    #expect(loupeStripTargets == model.visible.filter { model.loupeSelection.contains($0.url) }.map(\.url),
                            "seed=\(seed) step=\(step)")
                }
            }
        }
    }
}

private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 1 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextInt(upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }
}
