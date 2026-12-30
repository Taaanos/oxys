import Foundation
import Sidecar
import Synchronization
import Testing
@testable import Library

// MARK: - Deterministic PRNG (SplitMix64)

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool(probability num: Int = 1, outOf den: Int = 2) -> Bool {
        Int(next() % UInt64(den)) < num
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[Int(next() % UInt64(items.count))]
    }
}

private func hex(_ seed: UInt64) -> String { "0x" + String(seed, radix: 16, uppercase: true) }

// MARK: - Uncached Reference Oracle for FolderModel

/// Naive, uncached reference model of `FolderModel`'s observable state (decisions, filter/sort + G-6 keep-current,
/// selection, navigation, undo/redo). Recomputes `visible` from scratch on every access so any `visibleCache`,
/// `visibleVersion`, or state-transition bug in `FolderModel` stands out immediately.
private struct FolderModelOracle {
    struct Entry {
        let url: URL
        let name: String
        var decision: Decision
        var unknownLabel: String?
    }

    struct Change {
        let url: URL
        let before: Decision
        let after: Decision
        let unknownBefore: String?
        let unknownAfter: String?
    }

    var catalog: [Entry]
    var currentURL: URL?
    var filter = PhotoFilter()
    var selected: Set<URL> = []
    var anchor: URL?
    var undoStack: [[Change]] = []
    var redoStack: [[Change]] = []

    init(photos: [Photo], currentURL: URL?) {
        self.catalog = photos.map {
            Entry(url: $0.url, name: $0.name, decision: $0.decision, unknownLabel: $0.sidecar.unknownLabel)
        }
        self.currentURL = currentURL
    }

    private func matches(_ entry: Entry, with f: PhotoFilter) -> Bool {
        guard f.isNarrowing else { return true }
        let d = entry.decision
        if !f.stars.isEmpty, d.isReject || !f.stars.contains(d.stars) { return false }
        if !f.labels.isEmpty || f.noLabel {
            let ok = d.label.map(f.labels.contains) ?? f.noLabel
            if !ok { return false }
        }
        switch f.rejects {
        case .showAll: break
        case .hideRejected: if d.isReject { return false }
        case .onlyRejected: if !d.isReject { return false }
        }
        let q = f.search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty, entry.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
            return false
        }
        return true
    }

    private func ordered(_ list: [Entry], with f: PhotoFilter) -> [Entry] {
        switch (f.sortKey, f.ascending) {
        case (.captureTime, true): return list
        case (.captureTime, false): return list.reversed()
        case (.filename, let up), (.folder, let up):
            return list.sorted {
                let cmp = $0.name.localizedStandardCompare($1.name)
                return up ? cmp == .orderedAscending : cmp == .orderedDescending
            }
        case (.folderThenCaptureTime, true): return list
        case (.folderThenCaptureTime, false): return list.reversed()
        case (.duration, _): return list
        }
    }

    /// Recomputed from scratch (zero caching) with G-6 `keeping: currentURL`.
    var visible: [Entry] {
        guard filter.isNarrowing || !filter.isDefaultSort else { return catalog }
        let kept = filter.isNarrowing ? currentURL : nil
        let filtered = filter.isNarrowing ? catalog.filter { matches($0, with: filter) || $0.url == kept } : catalog
        return ordered(filtered, with: filter)
    }

    var visibleURLs: [URL] { visible.map(\.url) }

    var currentIndex: Int? {
        guard let currentURL else { return nil }
        return visible.firstIndex { $0.url == currentURL }
    }

    var cullTargets: [URL] {
        if selected.isEmpty { return currentURL.map { [$0] } ?? [] }
        return visible.filter { selected.contains($0.url) }.map(\.url)
    }

    mutating func move(_ step: FolderModel.Step) {
        let shown = visible
        guard !shown.isEmpty else { return }
        let from = currentIndex ?? 0
        let to = switch step {
        case .next: min(from + 1, shown.count - 1)
        case .previous: max(from - 1, 0)
        case .first: 0
        case .last: shown.count - 1
        }
        guard to != from || currentURL == nil else { return }
        currentURL = shown[to].url
    }

    mutating func setCurrent(_ url: URL) {
        guard url != currentURL, visible.contains(where: { $0.url == url }) else { return }
        currentURL = url
    }

    mutating func setCurrent(index: Int) {
        let shown = visible
        guard shown.indices.contains(index) else { return }
        setCurrent(shown[index].url)
    }

    mutating func selectAll() { selected = Set(visibleURLs) }
    mutating func selectNone() { selected = []; anchor = nil }
    mutating func invertSelection() { selected = Set(visibleURLs).subtracting(selected) }
    mutating func deselectCurrent() { if let currentURL { selected.remove(currentURL) } }

    mutating func select(matching criteria: SelectionCriteria) {
        selected = Set(visible.filter { criteria.matches($0.decision) }.map(\.url))
    }

    mutating func click(_ url: URL, mode: FolderModel.ClickMode) {
        let shown = visibleURLs
        guard shown.contains(url) else { return }
        switch mode {
        case .replace:
            selected = [url]
            anchor = url
        case .toggle:
            if !selected.insert(url).inserted { selected.remove(url) }
            anchor = url
        case .range:
            extend(to: url, in: shown)
        }
        currentURL = url
    }

    mutating func extendSelection(toIndex index: Int) {
        let shown = visibleURLs
        guard shown.indices.contains(index) else { return }
        extend(to: shown[index], in: shown)
        currentURL = shown[index]
    }

    private mutating func extend(to url: URL, in shown: [URL]) {
        guard let end = shown.firstIndex(of: url) else { return }
        let start = (anchor ?? currentURL).flatMap { shown.firstIndex(of: $0) } ?? end
        if anchor == nil { anchor = shown[start] }
        selected = Set(shown[min(start, end)...max(start, end)])
    }

    mutating func updateFilter(_ change: (inout PhotoFilter) -> Void) {
        var next = filter
        change(&next)
        if next.sortKey == .duration, next.mediaType != .videos {
            next.sortKey = .captureTime
        }
        guard next != filter else { return }
        filter = next
        // Without keep-current: changing the filter moves currentURL if hidden.
        let filtered = next.isNarrowing ? catalog.filter { matches($0, with: next) } : catalog
        let shown = ordered(filtered, with: next)
        let shownSet = Set(shown.map(\.url))
        selected.formIntersection(shownSet)
        if let a = anchor, !shownSet.contains(a) { anchor = nil }
        if let cur = currentURL, !shownSet.contains(cur) {
            if let from = catalog.firstIndex(where: { $0.url == cur }) {
                currentURL = catalog[from...].first(where: { shownSet.contains($0.url) })?.url
                    ?? catalog[..<from].last(where: { shownSet.contains($0.url) })?.url
            } else {
                currentURL = shown.first?.url
            }
        } else if currentURL == nil {
            currentURL = shown.first?.url
        }
    }

    mutating func apply(_ action: CullAction, toAll urls: [URL]) {
        var changes: [Change] = []
        for url in urls {
            guard let i = catalog.firstIndex(where: { $0.url == url }) else { continue }
            let before = catalog[i].decision
            let after = action.applied(to: before)
            guard after != before else { continue }
            let uBefore = catalog[i].unknownLabel
            if after.label != before.label { catalog[i].unknownLabel = nil }
            catalog[i].decision = after
            changes.append(Change(url: url, before: before, after: after,
                                  unknownBefore: uBefore, unknownAfter: catalog[i].unknownLabel))
        }
        if !changes.isEmpty {
            undoStack.append(changes)
            if undoStack.count > UndoStack.limit { undoStack.removeFirst(undoStack.count - UndoStack.limit) }
            redoStack.removeAll()
        }
    }

    mutating func undo() {
        guard let step = undoStack.popLast() else { return }
        redoStack.append(step)
        var first: URL?
        for c in step {
            guard let i = catalog.firstIndex(where: { $0.url == c.url }) else { continue }
            catalog[i].decision = c.before
            catalog[i].unknownLabel = c.unknownBefore
            first = first ?? c.url
        }
        if let first { currentURL = first }
    }

    mutating func redo() {
        guard let step = redoStack.popLast() else { return }
        undoStack.append(step)
        var first: URL?
        for c in step {
            guard let i = catalog.firstIndex(where: { $0.url == c.url }) else { continue }
            catalog[i].decision = c.after
            catalog[i].unknownLabel = c.unknownAfter
            first = first ?? c.url
        }
        if let first { currentURL = first }
    }
}

// MARK: - Suite: Stateful Differential Oracle Tests for FolderModel

@Suite @MainActor struct FolderModelOracleTests {
    private func waitUntilLoaded(_ model: FolderModel) async {
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(30))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func randomAction(rng: inout SeededRNG) -> CullAction {
        switch rng.int(in: 0...4) {
        case 0...1: .setRating(rng.int(in: 0...5))
        case 2: .stepRating(rng.bool() ? 1 : -1)
        case 3: .toggleLabel(rng.pick(ColorLabel.allCases))
        default: .toggleReject
        }
    }

    private func randomCriteria(rng: inout SeededRNG) -> SelectionCriteria {
        let rating: SelectionCriteria.Rating? = switch rng.int(in: 0...5) {
        case 0: nil
        case 1: .exactly(rng.int(in: 1...5))
        case 2: .atLeast(rng.int(in: 1...5))
        case 3: .atMost(rng.int(in: 1...5))
        case 4: .unrated
        default: .rejected
        }
        let label: SelectionCriteria.Label? = switch rng.int(in: 0...2) {
        case 0: nil
        case 1: .unlabeled
        default: .color(rng.pick(ColorLabel.allCases))
        }
        return SelectionCriteria(rating: rating, label: label)
    }

    private func makeFilterMutation(rng: inout SeededRNG) -> (inout PhotoFilter) -> Void {
        switch rng.int(in: 0...9) {
        case 0:
            return { $0.isOn.toggle() }
        case 1:
            let n = rng.int(in: 0...5)
            let extend = rng.bool(probability: 1, outOf: 4)
            let toggle = rng.bool(probability: 1, outOf: 3)
            let orMore = rng.bool(probability: 1, outOf: 4)
            return { $0.clickStar(n, extend: extend, toggle: toggle, orMore: orMore) }
        case 2:
            let n = rng.int(in: 0...5)
            return { $0.setMinimumStars(n) }
        case 3:
            let c = rng.pick(ColorLabel.allCases)
            return { if !$0.labels.insert(c).inserted { $0.labels.remove(c) } }
        case 4:
            return { $0.noLabel.toggle() }
        case 5:
            let r = rng.pick(RejectFilter.allCases)
            return { $0.rejects = r }
        case 6:
            let q = rng.pick(["", "IMG", "00", "A_", "B_", "NO_MATCH", "arw"])
            return { $0.search = q }
        case 7:
            let key = rng.pick(SortKey.allCases)
            return { $0.sortKey = key }
        case 8:
            return { $0.ascending.toggle() }
        default:
            return {
                $0.stars = []
                $0.labels = []
                $0.noLabel = false
                $0.rejects = .showAll
                $0.search = ""
                $0.isOn = true
            }
        }
    }

    @Test(arguments: [UInt64(0xD001), 0xD002, 0xD003, 0xD004, 0xD005, 0xD006])
    func folderModelMatchesNaiveOracleAcrossRandomizedSessions(seed: UInt64) async throws {
        var rng = SeededRNG(seed: seed)
        let folder = try TempFolder()
        defer { folder.remove() }

        let fileNames = [
            "IMG_001.ARW", "IMG_002.ARW", "IMG_003.ARW", "IMG_003.JPG",
            "IMG_004.ARW", "IMG_005.ARW", "IMG_006.ARW", "IMG_007.ARW", "IMG_007.JPG",
            "A_01.CR3", "B_02.NEF", "C_03.RAF", "D_04.DNG", "E_05.ARW",
        ]
        for name in fileNames { try folder.add(name) }

        // Seed two pre-existing sidecars: one standard, one with a foreign unknown label ("Select").
        let xmp1 = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3" xmp:Label="Red"/></rdf:RDF></x:xmpmeta>"#
        let xmp2 = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="2" xmp:Label="Select"/></rdf:RDF></x:xmpmeta>"#
        try Data(xmp1.utf8).write(to: folder.url.appendingPathComponent("IMG_001.xmp"))
        try Data(xmp2.utf8).write(to: folder.url.appendingPathComponent("IMG_002.xmp"))

        let model = FolderModel()
        model.open(folder.url)
        await waitUntilLoaded(model)
        // Drive outside changes synchronously via handleChanges so background FSEvents
        // from folder setup or orphaned companions cannot race with the simulation loop.
        model.stopWatcher()
        await Task.yield()

        var oracle = FolderModelOracle(photos: model.photos, currentURL: model.currentURL)

        for step in 0..<350 {
            switch rng.int(in: 0...17) {
            case 0...2:
                // Navigate via Step
                let s = rng.pick([FolderModel.Step.next, .previous, .first, .last])
                model.move(s)
                oracle.move(s)

            case 3:
                // Jump directly to a visible index (or intentionally out of bounds)
                let idx = rng.int(in: -1...max(0, oracle.visible.count))
                model.setCurrent(index: idx)
                oracle.setCurrent(index: idx)

            case 4...6:
                // Apply a cull action to current photo
                let action = randomAction(rng: &rng)
                if let url = model.currentURL {
                    model.apply(action)
                    oracle.apply(action, toAll: [url])
                }

            case 7...8:
                // Apply a cull action to all cullTargets (selection or current)
                let action = randomAction(rng: &rng)
                let targets = model.cullTargets
                model.apply(action, toAll: targets)
                oracle.apply(action, toAll: targets)

            case 9:
                // Click in Grid (replace / toggle / range)
                let shown = oracle.visibleURLs
                if !shown.isEmpty {
                    let target = rng.pick(shown)
                    let mode = rng.pick([FolderModel.ClickMode.replace, .toggle, .range])
                    model.click(target, mode: mode)
                    oracle.click(target, mode: mode)
                }

            case 10:
                // Shift-arrow range extend
                let shown = oracle.visibleURLs
                if !shown.isEmpty {
                    let idx = rng.int(in: 0...(shown.count - 1))
                    model.extendSelection(toIndex: idx)
                    oracle.extendSelection(toIndex: idx)
                }

            case 11:
                // Bulk selection operations
                switch rng.int(in: 0...4) {
                case 0: model.selectAll(); oracle.selectAll()
                case 1: model.selectNone(); oracle.selectNone()
                case 2: model.invertSelection(); oracle.invertSelection()
                case 3: model.deselectCurrent(); oracle.deselectCurrent()
                default:
                    let criteria = randomCriteria(rng: &rng)
                    model.select(matching: criteria)
                    oracle.select(matching: criteria)
                }

            case 12...14:
                // Filter / sort mutation
                let mutate = makeFilterMutation(rng: &rng)
                model.updateFilter(mutate)
                oracle.updateFilter(mutate)

            case 15:
                // Undo
                model.undo()
                oracle.undo()

            case 16:
                // Redo
                model.redo()
                oracle.redo()

            default:
                // SessionState JSON round-trip check
                if let state = model.sessionState(mode: "loupe") {
                    let encoded = try JSONEncoder().encode(state)
                    let decoded = try JSONDecoder().decode(SessionState.self, from: encoded)
                    #expect(decoded == state, "seed=\(hex(seed)) step=\(step): SessionState JSON round-trip mismatch")
                }
            }

            // --- Every-step differential assertions against uncached oracle ---
            #expect(model.visible.map(\.url) == oracle.visibleURLs,
                    "seed=\(hex(seed)) step=\(step): visible mismatch (cache/filter/G-6)")
            #expect(model.currentURL == oracle.currentURL,
                    "seed=\(hex(seed)) step=\(step): currentURL mismatch")
            #expect(model.currentIndex == oracle.currentIndex,
                    "seed=\(hex(seed)) step=\(step): currentIndex mismatch")
            #expect(model.photos.map(\.decision) == oracle.catalog.map(\.decision),
                    "seed=\(hex(seed)) step=\(step): catalog decisions mismatch")
            #expect(model.photos.map(\.sidecar.unknownLabel) == oracle.catalog.map(\.unknownLabel),
                    "seed=\(hex(seed)) step=\(step): unknownLabel mismatch")
            #expect(model.selection.urls == oracle.selected,
                    "seed=\(hex(seed)) step=\(step): selection.urls mismatch")
            #expect(model.selection.anchor == oracle.anchor,
                    "seed=\(hex(seed)) step=\(step): selection.anchor mismatch")
            #expect(model.cullTargets == oracle.cullTargets,
                    "seed=\(hex(seed)) step=\(step): cullTargets mismatch")
            #expect((model.undoName != nil) == !oracle.undoStack.isEmpty,
                    "seed=\(hex(seed)) step=\(step): undoStack emptiness mismatch")
            #expect((model.redoName != nil) == !oracle.redoStack.isEmpty,
                    "seed=\(hex(seed)) step=\(step): redoStack emptiness mismatch")
        }

        // Flush sidecar writes and verify disk matches final in-memory state.
        model.flushSidecarWrites()
        let fm = FileManager.default
        let dirContents = try fm.contentsOfDirectory(atPath: folder.url.path)
        let temps = dirContents.filter { $0.contains(SidecarWriter.tempMarker) }
        #expect(temps.isEmpty, "seed=\(hex(seed)): leaked temp files \(temps)")

        for photo in model.photos {
            let sidecarURL = folder.url.appendingPathComponent(SidecarNaming.stem.fileName(for: photo.name))
            let exists = fm.fileExists(atPath: sidecarURL.path)
            if !photo.decision.isUndecided || photo.sidecar.unknownLabel != nil {
                #expect(exists, "seed=\(hex(seed)): expected sidecar on disk for \(photo.name)")
            }
            if exists {
                let props = try XMPReader.parse(Data(contentsOf: sidecarURL))
                #expect(props.rating == photo.decision.rating,
                        "seed=\(hex(seed)): sidecar rating mismatch for \(photo.name)")
                let expectedLabel = photo.decision.label?.name ?? photo.sidecar.unknownLabel
                #expect(props.label == expectedLabel,
                        "seed=\(hex(seed)): sidecar label mismatch for \(photo.name)")
            }
        }
    }
}

// MARK: - Suite 2: ComparePair Stateful Simulation

@Suite struct ComparePairSimulationTests {
    @Test(arguments: [UInt64(0xC201), 0xC202, 0xC203, 0xC204, 0xC205, 0xC206])
    func comparePairNeverCollapsesOrPointsOutsideVisibleList(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let pool = (0..<20).map { URL(fileURLWithPath: "/sim/IMG_\($0).ARW") }
        var urls = pool

        var pair = try #require(ComparePair.start(selected: [], current: urls[0], in: urls))

        for step in 0..<300 {
            switch rng.int(in: 0...8) {
            case 0...1:
                let s = rng.pick([FolderModel.Step.next, .previous, .first, .last])
                let expectedDest = pair.destination(s, in: urls)
                let moved = pair.step(s, in: urls)
                #expect(moved == (expectedDest != nil),
                        "seed=\(hex(seed)) step=\(step): step(\(s)) disagreed with destination()")
                if let expectedDest {
                    #expect(pair.activeURL == expectedDest,
                            "seed=\(hex(seed)) step=\(step): activeURL did not match destination()")
                }

            case 2:
                let oldSide = pair.active
                if pair.advance(in: urls) {
                    #expect(pair.active == .candidate,
                            "seed=\(hex(seed)) step=\(step): advance did not activate candidate")
                } else {
                    #expect(pair.active == oldSide,
                            "seed=\(hex(seed)) step=\(step): failed advance changed active side")
                }

            case 3:
                let oldSelect = pair.select, oldCand = pair.candidate, oldSide = pair.active
                pair.swap()
                #expect(pair.select == oldCand && pair.candidate == oldSelect && pair.active == oldSide,
                        "seed=\(hex(seed)) step=\(step): swap invariant violated")

            case 4:
                let oldSide = pair.active
                pair.switchSide()
                #expect(pair.active == oldSide.other)

            case 5:
                let side: ComparePair.Side = rng.bool() ? .select : .candidate
                pair.activate(side)
                #expect(pair.active == side)

            case 6:
                let target = rng.pick(pool)
                let wasOther = target == pair.url(of: pair.active.other)
                let inList = urls.contains(target)
                let changed = pair.show(target, in: urls)
                if wasOther || !inList {
                    #expect(!changed, "seed=\(hex(seed)) step=\(step): show() accepted invalid/other-side URL")
                }

            case 7:
                // Remove 1..3 photos from the visible list (simulating filter/reject hiding or file deletion) and reconcile.
                if urls.count > 2 {
                    let dropCount = min(urls.count - 2, rng.int(in: 1...3))
                    for _ in 0..<dropCount {
                        let idx = rng.int(in: 0...(urls.count - 1))
                        urls.remove(at: idx)
                    }
                    pair = try #require(pair.reconciled(in: urls),
                                        "seed=\(hex(seed)) step=\(step): reconciled returned nil with \(urls.count) urls")
                } else {
                    // Restore full pool and restart ComparePair with random selection.
                    urls = pool
                    var sel: [URL] = []
                    for _ in 0..<rng.int(in: 0...3) { sel.append(rng.pick(urls)) }
                    pair = try #require(ComparePair.start(selected: sel, current: rng.pick(urls), in: urls))
                }

            default:
                // Re-sort / reverse the visible list and reconcile.
                urls.reverse()
                pair = try #require(pair.reconciled(in: urls))
            }

            // Core ComparePair invariants after every single step:
            #expect(pair.select != pair.candidate,
                    "seed=\(hex(seed)) step=\(step): select and candidate collapsed onto same URL!")
            #expect(urls.contains(pair.select) && urls.contains(pair.candidate),
                    "seed=\(hex(seed)) step=\(step): pair references URL outside visible list!")
            #expect(pair.activeURL == pair.url(of: pair.active))
        }

        // Degenerate lists (< 2 photos) always return nil from start & reconciled.
        #expect(ComparePair.start(selected: [], current: nil, in: []) == nil)
        #expect(ComparePair.start(selected: [], current: pool[0], in: [pool[0]]) == nil)
        #expect(pair.reconciled(in: [pool[0]]) == nil)
    }
}

// MARK: - Suite 3: RawJpegPairing Property Tests

@Suite struct RawJpegPairingPropertyTests {
    @Test(arguments: [UInt64(0xAA01), 0xAA02, 0xAA03, 0xAA04, 0xAA05, 0xAA06])
    func pairingConservesAllFilesAndFollowsPrecedenceRules(seed: UInt64) {
        var rng = SeededRNG(seed: seed)
        let rawExts: [(String, PhotoFormat)] = [("ARW", .arw), ("arw", .arw), ("CR3", .cr3), ("NEF", .nef), ("RAF", .raf), ("DNG", .dng)]
        let otherExts: [(String, PhotoFormat)] = [("JPG", .jpeg), ("jpg", .jpeg), ("HEIC", .heic), ("heic", .heic), ("TIF", .tiff)]
        let stems = ["IMG_001", "img_001", "IMG_002", "IMG_003", "DSC_100", "dsc_100", "A01", "B02"]

        for iter in 0..<100 {
            var seenNames: Set<String> = []
            var input: [Photo] = []
            let count = rng.int(in: 1...16)
            for idx in 0..<count {
                let stem = rng.pick(stems)
                let (ext, fmt) = rng.bool() ? rng.pick(rawExts) : rng.pick(otherExts)
                let name = "\(stem).\(ext)"
                guard seenNames.insert(name.lowercased()).inserted else { continue }
                input.append(Photo(url: URL(fileURLWithPath: "/pair/\(name)"), format: fmt, fileSize: 1000 + idx,
                                   modificationDate: Date(timeIntervalSince1970: 1_800_000_000)))
            }

            let paired = RawJpegPairing.pair(input)

            // 1. Exact file conservation: every input URL appears in exactly one output photo's `files`.
            let inputURLs = Set(input.map(\.url))
            let outputURLs = paired.flatMap(\.files)
            #expect(outputURLs.count == input.count,
                    "seed=\(hex(seed)) iter=\(iter): file count not conserved (\(outputURLs.count) != \(input.count))")
            #expect(Set(outputURLs) == inputURLs,
                    "seed=\(hex(seed)) iter=\(iter): URL set mismatch after pairing")

            // 2. Every companion is a JPEG or HEIC paired onto a RAW with matching lowercased stem.
            for photo in paired {
                if let comp = photo.companion {
                    #expect(photo.format.isRaw, "seed=\(hex(seed)) iter=\(iter): non-RAW received a companion")
                    #expect(comp.format == .jpeg || comp.format == .heic,
                            "seed=\(hex(seed)) iter=\(iter): companion is not JPEG/HEIC")
                    let rawStem = (photo.name as NSString).deletingPathExtension.lowercased()
                    let compStem = (comp.url.lastPathComponent as NSString).deletingPathExtension.lowercased()
                    #expect(rawStem == compStem, "seed=\(hex(seed)) iter=\(iter): stem mismatch in pair")
                }
            }

            // 3. Groups with >= 2 RAWs never pair; groups with 1 RAW + JPEG + HEIC always pick JPEG as companion.
            let byStem = Dictionary(grouping: input) { ($0.name as NSString).deletingPathExtension.lowercased() }
            for (stem, group) in byStem {
                let raws = group.filter { $0.format.isRaw }
                let jpegs = group.filter { $0.format == .jpeg }
                let heics = group.filter { $0.format == .heic }
                if raws.count >= 2 {
                    for r in raws {
                        let out = paired.first { $0.url == r.url }
                        #expect(out?.companion == nil, "seed=\(hex(seed)) iter=\(iter): ambiguous multi-RAW stem \(stem) paired!")
                    }
                } else if raws.count == 1, !jpegs.isEmpty {
                    let out = paired.first { $0.url == raws[0].url }
                    #expect(out?.companion?.format == .jpeg,
                            "seed=\(hex(seed)) iter=\(iter): JPEG did not win over HEIC for stem \(stem)")
                    if !heics.isEmpty {
                        #expect(paired.contains { $0.url == heics[0].url },
                                "seed=\(hex(seed)) iter=\(iter): extra HEIC disappeared for stem \(stem)")
                    }
                }
            }

            // 4. Relative order of surviving primary photos is preserved.
            let inputOrder = Dictionary(uniqueKeysWithValues: input.enumerated().map { ($1.url, $0) })
            let outputPositions = paired.compactMap { inputOrder[$0.url] }
            #expect(outputPositions == outputPositions.sorted(),
                    "seed=\(hex(seed)) iter=\(iter): pairing reordered primary photos")
        }
    }
}

// MARK: - Suite 4: FolderModel Outside-Change Simulation (M-10)

@Suite @MainActor struct FolderModelOutsideChangesSimulationTests {
    private func waitUntilLoaded(_ model: FolderModel) async {
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(30))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test(arguments: [UInt64(0xE401), 0xE402, 0xE403, 0xE404])
    func outsideDeletesArrivalsAndEditsMaintainConsistency(seed: UInt64) async throws {
        var rng = SeededRNG(seed: seed)
        let folder = try TempFolder()
        defer { folder.remove() }

        let initial = (0..<10).map { "IMG_\($0).ARW" }
        for name in initial { try folder.add(name) }
        try folder.add("IMG_2.JPG") // Companion pair

        let registry = FolderSourceRegistry(incomingSettleInterval: .zero)
        let model = FolderModel(registry: registry)
        model.open(folder.url)
        await waitUntilLoaded(model)
        try #require(model.content == .photos && model.photos.count == 10)
        // Drive outside changes synchronously via handleChanges so background FSEvents
        // from folder setup or orphaned companions cannot race with the simulation loop.
        model.stopWatcher()
        await Task.yield()

        var expectedAddedNames = Set<String>()
        var nextNewID = 100

        for round in 0..<25 {
            guard model.content == .photos, !model.photos.isEmpty else { break }

            switch rng.int(in: 0...4) {
            case 0:
                // User makes a decision and flushes.
                let target = rng.pick(model.photos).url
                model.setCurrent(target)
                model.apply(.setRating(rng.int(in: 1...5)))
                model.flushSidecarWrites()

            case 1:
                // Outside program atomically rewrites a sidecar; simulate FSEvents notification.
                let photo = rng.pick(model.photos)
                let xmpName = SidecarNaming.stem.fileName(for: photo.name)
                let xmpURL = folder.url.appendingPathComponent(xmpName)
                var rating = rng.int(in: -1...5)
                if rating == photo.decision.rating { rating = rating == 5 ? 4 : rating + 1 }
                let xml = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="\#(rating)"/></rdf:RDF></x:xmpmeta>"#
                let tmp = folder.url.appendingPathComponent(".ext-\(round)-\(UUID().uuidString.prefix(6))")
                try Data(xml.utf8).write(to: tmp)
                #expect(rename(tmp.path, xmpURL.path) == 0)
                model.handleChanges([xmpName])
                for _ in 0..<100 where model.decision(for: photo.url)?.rating != rating {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                #expect(model.decision(for: photo.url)?.rating == rating,
                        "seed=\(hex(seed)) round=\(round): external XMP rating \(rating) not loaded")

            case 2:
                // Outside program adds a brand-new photo file -> auto-ingests after settling (B-08).
                let newName = "NEW_\(nextNewID).ARW"; nextNewID += 1
                try folder.add(newName)
                expectedAddedNames.insert(newName)
                model.handleChanges([newName])
                for _ in 0..<100 where !model.photos.contains(where: { $0.name == newName }) {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                #expect(model.photos.contains { $0.name == newName },
                        "seed=\(hex(seed)) round=\(round): new photo was not ingested into list")

            case 3:
                // Outside program deletes one existing photo (while keeping at least 1 photo, or deleting all).
                let victim = rng.pick(model.photos)
                try? FileManager.default.removeItem(at: victim.url)
                model.handleChanges([victim.name])
                #expect(!model.photos.contains { $0.url == victim.url },
                        "seed=\(hex(seed)) round=\(round): deleted photo remained in model.photos")

            default:
                // Toggle a filter or selection before next outside change.
                if rng.bool() { model.selectAll() }
                model.updateFilter { $0.setMinimumStars(rng.int(in: 0...4)) }
            }

            // Invariants after every outside-change round:
            _ = expectedAddedNames
            let shownSet = Set(model.visible.map(\.url))
            #expect(model.selection.urls.isSubset(of: shownSet),
                    "seed=\(hex(seed)) round=\(round): selection contains photo outside visible!")
            if let cur = model.currentURL {
                #expect(model.photos.contains { $0.url == cur },
                        "seed=\(hex(seed)) round=\(round): currentURL points to deleted photo!")
            }
        }
    }
}

// MARK: - Suite 5: GridGeometry & FilmStripGeometry Differential Oracles

@Suite struct GridAndFilmStripGeometryTests {
    @Test(arguments: [UInt64(0x6101), 0x6102, 0x6103, 0x6104, 0x6105, 0x6106])
    func gridGeometryMatchesBruteForceCellOverlapOracle(seed: UInt64) {
        var rng = SeededRNG(seed: seed)

        for step in 0..<200 {
            let itemSize = rng.pick(GridGeometry.itemSizes)
            let width = CGFloat(rng.int(in: 120...3200))
            let grid = GridGeometry.grid(itemSize: itemSize, width: width)
            let count = rng.int(in: 0...120)

            #expect(grid.columns >= 1)
            if grid.columns > 1 {
                #expect(grid.columnGap >= grid.spacing - 1e-6,
                        "seed=\(hex(seed)) step=\(step): columnGap \(grid.columnGap) < spacing \(grid.spacing)")
            }

            // Visible range must contain every cell whose vertical frame strictly intersects offset..<(offset + height).
            let maxH = max(grid.contentHeight(count: count), 400)
            let offset = CGFloat(rng.int(in: -50...Int(maxH + 100)))
            let viewH = CGFloat(rng.int(in: 0...1200))
            let visible = grid.visibleRange(offset: offset, height: viewH, count: count)

            #expect(visible.lowerBound >= 0 && visible.upperBound <= count,
                    "seed=\(hex(seed)) step=\(step): visibleRange \(visible) out of 0..<\(count)")

            if viewH > 0, count > 0 {
                for i in 0..<count {
                    let f = grid.frame(of: i)
                    let intersects = f.maxY > offset && f.minY < offset + viewH
                    if intersects {
                        #expect(visible.contains(i),
                                "seed=\(hex(seed)) step=\(step): visible cell \(i) (y=\(f.minY)..<\(f.maxY)) missing from visibleRange \(visible) for span \(offset)..<\(offset + viewH)")
                    }
                    let row = i / grid.columns
                    let rowTop = grid.rowOrigin(of: i)
                    if rowTop + grid.rowPitch <= offset || (row > 0 && rowTop > offset + viewH) {
                        #expect(!visible.contains(i),
                                "seed=\(hex(seed)) step=\(step): off-screen cell \(i) (rowTop=\(rowTop)) unexpectedly in visibleRange \(visible) for span \(offset)..<\(offset + viewH)")
                    }
                }
            } else {
                #expect(visible.isEmpty, "seed=\(hex(seed)) step=\(step): expected empty visibleRange, got \(visible)")
            }

            // Arrow moves stay strictly in bounds and match the exact expected target index.
            if count > 0 {
                let idx = rng.int(in: 0...(count - 1))
                let lastRow = (count - 1) / grid.columns
                for move in [GridGeometry.Move.left, .right, .up, .down] {
                    let next = grid.moved(from: idx, move, count: count)
                    let expected: Int = switch move {
                    case .left: max(idx - 1, 0)
                    case .right: min(idx + 1, count - 1)
                    case .up: idx >= grid.columns ? idx - grid.columns : idx
                    case .down:
                        idx + grid.columns < count
                            ? idx + grid.columns
                            : (idx / grid.columns < lastRow ? count - 1 : idx)
                    }
                    #expect(next == expected,
                            "seed=\(hex(seed)) step=\(step): moved(\(idx), \(move)) -> \(next) != expected \(expected)")
                }
            }

            // GridPrefetch.order: no duplicates, starts with visible, all in 0..<count.
            let dir: GridPrefetch.Direction = rng.bool() ? .down : .up
            let order = GridPrefetch.order(visible: visible, count: count, columns: grid.columns, direction: dir)
            #expect(Set(order).count == order.count, "seed=\(hex(seed)) step=\(step): duplicate indices in GridPrefetch")
            #expect(order.allSatisfy { (0..<count).contains($0) })
            #expect(Array(order.prefix(visible.count)) == Array(visible),
                    "seed=\(hex(seed)) step=\(step): GridPrefetch did not prioritize visible cells first")
        }
    }

    @Test(arguments: [UInt64(0x6201), 0x6202, 0x6203, 0x6204, 0x6205, 0x6206])
    func filmStripGeometryMatchesBruteForceOracleAndCentersTarget(seed: UInt64) {
        var rng = SeededRNG(seed: seed)

        for step in 0..<200 {
            let width = CGFloat(rng.int(in: 100...3200))
            let strip = FilmStripGeometry(width: width)
            let count = rng.int(in: 0...150)

            let docW = strip.documentWidth(count: count)
            #expect(docW >= width - 1e-6, "seed=\(hex(seed)) step=\(step): documentWidth < strip width")

            if count > 0 {
                let target = rng.int(in: 0...(count - 1))
                let centeredOffset = strip.offset(centering: target, count: count)
                let expectedOffset = min(max(strip.origin(of: target, count: count) + strip.cellSize / 2 - width / 2, 0),
                                         max(docW - width, 0))
                #expect(abs(centeredOffset - expectedOffset) < 1e-6,
                        "seed=\(hex(seed)) step=\(step): centered offset \(centeredOffset) != expected \(expectedOffset)")

                let vis = strip.visibleRange(offset: centeredOffset, count: count)
                #expect(vis.contains(target),
                        "seed=\(hex(seed)) step=\(step): centered target \(target) not in visibleRange \(vis)")

                // Brute-force cell overlap oracle: intersecting cells are in vis and strictly non-overlapping cells are excluded.
                for i in 0..<count {
                    let x0 = strip.origin(of: i, count: count)
                    let x1 = x0 + strip.cellSize
                    if x1 > centeredOffset && x0 < centeredOffset + width {
                        #expect(vis.contains(i),
                                "seed=\(hex(seed)) step=\(step): intersecting strip cell \(i) missing from \(vis)")
                    }
                    if x0 + strip.pitch <= centeredOffset || x0 > centeredOffset + width {
                        #expect(!vis.contains(i),
                                "seed=\(hex(seed)) step=\(step): off-screen strip cell \(i) (x0=\(x0)) unexpectedly in \(vis)")
                    }
                }

                // Fetch order: non-empty, starts at target, covers all visible cells, unique, in bounds, sorted by distance.
                let order = strip.order(visible: vis, count: count, center: target)
                #expect(!order.isEmpty, "seed=\(hex(seed)) step=\(step): filmstrip fetch order unexpectedly empty")
                #expect(order.first == target, "seed=\(hex(seed)) step=\(step): filmstrip fetch order did not start with target \(target)")
                #expect(Set(vis).isSubset(of: Set(order)),
                        "seed=\(hex(seed)) step=\(step): filmstrip fetch order missed visible cells \(vis)")
                #expect(Set(order).count == order.count)
                #expect(order.allSatisfy { (0..<count).contains($0) })
                for pair in zip(order, order.dropFirst()) {
                    #expect(abs(pair.0 - target) <= abs(pair.1 - target),
                            "seed=\(hex(seed)) step=\(step): filmstrip fetch order not sorted by distance from center")
                }
            } else {
                #expect(strip.visibleRange(offset: 0, count: 0) == 0..<0)
                #expect(strip.offset(centering: 0, count: 0) == 0)
            }
        }
    }
}

// MARK: - Suite 6: ImageIOGate Concurrency Stress & Invariants

@Suite struct ImageIOGateConcurrencyTests {
    @Test(arguments: [1, 2, 4, 8])
    func gateNeverExceedsConcurrencyLimitAndNeverStarvesWaiters(limit: Int) async {
        let gate = ImageIOGate(limit: limit)
        let counters = Mutex<(active: Int, peak: Int, completed: Int)>((0, 0, 0))
        let totalTasks = 60

        await withTaskGroup(of: Int.self) { group in
            for i in 0..<totalTasks {
                let needed = (i % 5) != 0
                group.addTask {
                    await gate.run(if: needed) {
                        if needed {
                            counters.withLock { c in
                                c.active += 1
                                if c.active > c.peak { c.peak = c.active }
                            }
                            // Brief busy-yield to maximize concurrent overlap inside the gate slot.
                            Thread.sleep(forTimeInterval: 0.0005)
                            counters.withLock { c in
                                c.active -= 1
                                c.completed += 1
                            }
                        }
                        return i
                    }
                }
            }
            var results: Set<Int> = []
            for await v in group { results.insert(v) }
            #expect(results.count == totalTasks, "limit=\(limit): lost or duplicated task completions")
        }

        let final = counters.withLock { $0 }
        #expect(final.active == 0, "limit=\(limit): leaked active slot (\(final.active))")
        #expect(final.peak <= limit, "limit=\(limit): concurrency exceeded limit (peak=\(final.peak))")
        #expect(final.completed == totalTasks - (totalTasks + 4) / 5)
    }
}

// MARK: - Suite 7: SessionStore Virtual-Clock & Fault Injection Simulation

@Suite struct SessionStoreSimulationTests {
    @Test(arguments: [UInt64(0x6301), 0x6302, 0x6303, 0x6304])
    func sessionStoreVirtualClockExpiryCorruptionAndPruneOracle(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oxys-sess-dst-\(hex(seed))-\(UUID().uuidString)")
        let storeDir = root.appendingPathComponent("sessions")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        let store = SessionStore(directory: storeDir, now: { clock.withLock { $0 } })

        // Create 8 real folders so FolderIdentity & lastFolder directory checks work realistically.
        var folders: [URL] = []
        for i in 0..<8 {
            let f = root.appendingPathComponent("shoot_\(i)", isDirectory: true)
            try fm.createDirectory(at: f, withIntermediateDirectories: true)
            folders.append(f)
        }

        // Reference oracle: saved SessionState per folder URL (using ISO8601 second-rounded dates).
        var oracle: [URL: SessionState] = [:]

        for step in 0..<40 {
            let now = clock.withLock { $0 }
            let folder = rng.pick(folders)

            switch rng.int(in: 0...5) {
            case 0...1:
                // Save a session at current virtual time (rounded to whole seconds to match ISO8601).
                let roundedNow = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
                var filter = PhotoFilter()
                filter.setMinimumStars(rng.int(in: 0...5))
                filter.ascending = rng.bool()
                let state = SessionState(
                    identity: FolderIdentity(folder),
                    savedAt: roundedNow,
                    mode: rng.pick(["loupe", "grid", "compare"]),
                    currentName: "IMG_\(rng.int(in: 1...50)).ARW",
                    filter: filter,
                    selected: ["IMG_1.ARW", "IMG_2.ARW"],
                    selectionAnchor: "IMG_1.ARW",
                    unsaved: []
                )
                #expect(store.save(state), "seed=\(hex(seed)) step=\(step): save failed")
                oracle[folder] = state
                #expect(store.lastFolder?.standardizedFileURL.path == folder.standardizedFileURL.path,
                        "seed=\(hex(seed)) step=\(step): lastFolder mismatch after save")

            case 2:
                // Advance virtual clock by 5..45 days (pushes older sessions past the 90-day maxAge!).
                let days = Double(rng.int(in: 5...45))
                clock.withLock { $0 = $0.addingTimeInterval(days * 24 * 3600) }

            case 3:
                // Inject corrupt JSON and wrong-version session files on disk, then prune.
                try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
                try Data("{not json".utf8).write(to: storeDir.appendingPathComponent("s-corrupt-\(step).json"))
                try Data(#"{"version":999,"identity":{"path":"/x"},"savedAt":"2026-01-01T00:00:00Z","mode":"loupe","filter":{"isOn":true,"stars":[],"labels":[],"rejects":"showAll","search":"","sortKey":"captureTime","ascending":true},"selected":[],"unsaved":[]}"#.utf8)
                    .write(to: storeDir.appendingPathComponent("s-future-\(step).json"))
                store.prune()
                // Corrupt and wrong-version files must be cleaned up by prune().
                #expect(!fm.fileExists(atPath: storeDir.appendingPathComponent("s-corrupt-\(step).json").path))
                #expect(!fm.fileExists(atPath: storeDir.appendingPathComponent("s-future-\(step).json").path))

            case 4:
                store.clearLastFolder()
                #expect(store.lastFolder == nil)

            default:
                // Verify load(for:) matches oracle freshness for EVERY folder!
                let currentNow = clock.withLock { $0 }
                for f in folders {
                    let got = store.load(for: f)
                    if let expected = oracle[f], currentNow.timeIntervalSince(expected.savedAt) <= SessionStore.maxAge {
                        #expect(got == expected, "seed=\(hex(seed)) step=\(step): fresh session mismatch for \(f.lastPathComponent)")
                    } else {
                        #expect(got == nil, "seed=\(hex(seed)) step=\(step): expired/missing session unexpectedly loaded for \(f.lastPathComponent)")
                    }
                }
            }
        }
    }
}

// MARK: - Suite 8: ExportRunner & SafeWrite Concurrent Collision & Cancellation Simulation

@Suite struct ExportRunnerSimulationTests {
    @Test(arguments: [UInt64(0x6401), 0x6402, 0x6403, 0x6404])
    func exportRunnerNeverOverwritesOrLeaksPartialsUnderCollisionsAndCancellation(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let fm = FileManager.default
        let srcDir = fm.temporaryDirectory.appendingPathComponent("oxys-expsrc-\(hex(seed))-\(UUID().uuidString)")
        let dstDir = fm.temporaryDirectory.appendingPathComponent("oxys-expdst-\(hex(seed))-\(UUID().uuidString)")
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: srcDir)
            try? fm.removeItem(at: dstDir)
        }

        // Create sources with deliberate stem collisions (IMG_0.ARW + IMG_0.NEF + IMG_0.CR3, etc.).
        let stems = ["IMG_0", "IMG_1", "IMG_2", "IMG_3"]
        let exts = ["ARW", "NEF", "CR3", "DNG"]
        var sources: [URL] = []
        var failMap: [URL: Int] = [:] // 0=ok, 1=notRaw, 2=noEmbeddedJPEG, 3=cannotDevelop
        for s in stems {
            for e in exts where rng.bool(probability: 3, outOf: 4) {
                let url = srcDir.appendingPathComponent("\(s).\(e)")
                try Data("SRC-\(s)-\(e)".utf8).write(to: url)
                sources.append(url)
                failMap[url] = rng.bool(probability: 3, outOf: 4) ? 0 : rng.int(in: 1...3)
            }
        }
        guard !sources.isEmpty else { return }

        // Pre-populate sentinel files in destination that MUST NEVER be overwritten!
        var sentinels: [URL: Data] = [:]
        for s in stems where rng.bool() {
            let existing = dstDir.appendingPathComponent("\(s).jpg")
            let bytes = Data("PREEXISTING-\(s)-\(hex(seed))".utf8)
            try bytes.write(to: existing)
            sentinels[existing] = bytes
        }

        let cancelAfter: Int? = rng.bool() ? rng.int(in: 1...max(1, sources.count - 1)) : nil
        let doneCount = Mutex(0)
        let parallelism = rng.pick([1, 2, 4, 8])
        let immutableFailMap = failMap

        let summary = ExportRunner.run(
            sources,
            into: dstDir,
            parallelism: parallelism,
            progress: { n in doneCount.withLock { $0 = max($0, n) } },
            isCancelled: {
                guard let limit = cancelAfter else { return false }
                return doneCount.withLock { $0 >= limit }
            },
            perFile: { src in
                switch immutableFailMap[src] ?? 0 {
                case 1: throw ExportFailure.notRaw
                case 2: throw ExportFailure.noEmbeddedJPEG
                case 3: throw ExportFailure.cannotDevelop("simulated")
                default:
                    let stem = src.deletingPathExtension().lastPathComponent
                    let payload = Data("OUT-\(src.lastPathComponent)".utf8)
                    let placed = try SafeWrite.place(payload, in: dstDir, stem: stem, ext: "jpg", attributesFrom: src)
                    return ExportedFile(output: placed.output, renamed: placed.renamed, exifAdded: true,
                                        xmpAdded: false, makerNoteSkipped: false, attributeWarnings: placed.warnings)
                }
            }
        )

        // 1. Pre-existing sentinel files must be byte-for-byte untouched!
        for (url, original) in sentinels {
            #expect(try Data(contentsOf: url) == original,
                    "seed=\(hex(seed)): SafeWrite overwrote pre-existing file \(url.lastPathComponent)!")
        }

        // 2. Zero `.oxys-partial` temp files left behind!
        let dstFiles = try fm.contentsOfDirectory(atPath: dstDir.path)
        let partials = dstFiles.filter { $0.contains(".oxys-partial") }
        #expect(partials.isEmpty, "seed=\(hex(seed)): leaked partial files \(partials)")

        // 3. Exact file & summary accounting!
        #expect(summary.total == sources.count)
        let accounted = summary.written + summary.notRaw.count + summary.withoutEmbeddedJPEG.count
            + summary.couldNotDevelop.count + summary.failed.count
        if let limit = cancelAfter {
            #expect(accounted >= limit,
                    "seed=\(hex(seed)): cancelled early with accounted=\(accounted) < cancelAfter=\(limit)")
            if summary.cancelled {
                #expect(accounted < sources.count)
            } else {
                #expect(accounted == sources.count)
            }
        } else {
            #expect(!summary.cancelled, "seed=\(hex(seed)): unexpectedly cancelled without cancelAfter")
            #expect(accounted == sources.count,
                    "seed=\(hex(seed)): accounted=\(accounted) != sources.count=\(sources.count)")
            let expectedWritten = sources.filter { (immutableFailMap[$0] ?? 0) == 0 }.count
            #expect(summary.written == expectedWritten,
                    "seed=\(hex(seed)): written=\(summary.written) != expectedWritten=\(expectedWritten)")
        }
        #expect(dstFiles.count == sentinels.count + summary.written,
                "seed=\(hex(seed)): destination file count \(dstFiles.count) != sentinels(\(sentinels.count)) + written(\(summary.written))")
    }
}
