import CoreGraphics
import Foundation
import Sidecar
import Testing
@testable import Library

private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    mutating func int(in range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
    mutating func bool() -> Bool { (next() & 1) == 0 }
}

@Suite @MainActor struct OriginalTransferTests {
    private func open(_ folder: TempFolder, naming: SidecarNaming = .stem) async -> FolderModel {
        let model = FolderModel()
        model.sidecarNaming = naming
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

    @Test func singlePhotoWithAndWithoutSidecars() throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let a = try folder.add("A.ARW")
        let b = try folder.add("B.ARW")
        let bXMP = try folder.add("B.xmp")
        let c = try folder.add("C.CR3")
        let cXMP = try folder.add("C.CR3.xmp")

        let photos = [
            Photo(url: a, format: .arw, fileSize: 1, modificationDate: Date()),
            Photo(url: b, format: .arw, fileSize: 1, modificationDate: Date()),
            Photo(url: c, format: .cr3, fileSize: 1, modificationDate: Date()),
        ]
        let index = SidecarIndex(folder: folder.url)

        #expect(OriginalTransfer.urls(for: [a], photos: photos, sidecarIndex: index, sidecarNaming: .stem)
            .map { $0.resolvingSymlinksInPath() } == [a.resolvingSymlinksInPath()])
        #expect(OriginalTransfer.urls(for: [b], photos: photos, sidecarIndex: index, sidecarNaming: .stem)
            .map { $0.resolvingSymlinksInPath() } == [b.resolvingSymlinksInPath(), bXMP.resolvingSymlinksInPath()])
        #expect(OriginalTransfer.urls(for: [c], photos: photos, sidecarIndex: index, sidecarNaming: .fullName)
            .map { $0.resolvingSymlinksInPath() } == [c.resolvingSymlinksInPath(), cXMP.resolvingSymlinksInPath()])
    }

    @Test func rawJpegPairIncludesCompanionAndDeduplicatesSidecars() throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let raw = try folder.add("IMG_0001.ARW")
        let jpg = try folder.add("IMG_0001.JPG")
        let stemXMP = try folder.add("IMG_0001.xmp")
        let rawFullXMP = try folder.add("IMG_0001.ARW.xmp")
        let jpgFullXMP = try folder.add("IMG_0001.JPG.xmp")

        var photo = Photo(url: raw, format: .arw, fileSize: 1, modificationDate: Date())
        photo.companion = Photo.Companion(url: jpg, format: .jpeg, fileSize: 1, modificationDate: Date())
        let index = SidecarIndex(folder: folder.url)

        let expected = Set([raw, jpg, stemXMP, rawFullXMP, jpgFullXMP].map { $0.resolvingSymlinksInPath() })
        let stemResult = OriginalTransfer.urls(for: [raw], photos: [photo], sidecarIndex: index, sidecarNaming: .stem)
        #expect(Set(stemResult.map { $0.resolvingSymlinksInPath() }) == expected)
        #expect(stemResult.count == 5)

        let fullResult = OriginalTransfer.urls(for: [raw], photos: [photo], sidecarIndex: index, sidecarNaming: .fullName)
        #expect(Set(fullResult.map { $0.resolvingSymlinksInPath() }) == expected)
        #expect(fullResult.count == 5)
    }

    @Test func rawJpegPairWithStemSidecarOnlyEmitsNoDuplicate() throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let raw = try folder.add("IMG_0002.NEF")
        let jpg = try folder.add("IMG_0002.JPG")
        let stemXMP = try folder.add("IMG_0002.xmp")

        var photo = Photo(url: raw, format: .nef, fileSize: 1, modificationDate: Date())
        photo.companion = Photo.Companion(url: jpg, format: .jpeg, fileSize: 1, modificationDate: Date())
        let index = SidecarIndex(folder: folder.url)

        let result = OriginalTransfer.urls(for: [raw], photos: [photo], sidecarIndex: index, sidecarNaming: .stem)
        #expect(result.map { $0.resolvingSymlinksInPath() }
            == [raw, jpg, stemXMP].map { $0.resolvingSymlinksInPath() })
    }

    @Test func folderModelTransferFlushesPendingSidecarWrites() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try folder.add("IMG_0010.ARW")
        let model = await open(folder, naming: .stem)
        let scannedURL = try #require(model.photos.first?.url)
        model.setCurrent(scannedURL)
        model.apply(.setRating(4))

        let urls = model.transferURLs(for: [scannedURL])
        let expectedXMP = folder.url.appendingPathComponent("IMG_0010.xmp")
        #expect(FileManager.default.fileExists(atPath: expectedXMP.path))
        #expect(urls.map(\.lastPathComponent) == ["IMG_0010.ARW", "IMG_0010.xmp"])
    }

    @Test func folderModelTransferBatchesPairsAndDeduplicatesTargets() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try folder.add("IMG_0001.ARW")
        _ = try folder.add("IMG_0001.JPG")
        _ = try folder.add("IMG_0001.xmp")
        _ = try folder.add("IMG_0002.ARW")
        let model = await open(folder, naming: .stem)
        let first = try #require(model.photos.first { $0.name == "IMG_0001.ARW" }?.url)
        let second = try #require(model.photos.first { $0.name == "IMG_0002.ARW" }?.url)

        let urls = model.transferURLs(for: [first, second, first])
        #expect(urls.map(\.lastPathComponent) == ["IMG_0001.ARW", "IMG_0001.JPG", "IMG_0001.xmp", "IMG_0002.ARW"])
    }

    @Test func gridPointerTrackerClickAndDragTransitions() {
        let urlA = URL(fileURLWithPath: "/tmp/A.ARW")
        let urlB = URL(fileURLWithPath: "/tmp/B.ARW")
        var tracker = GridPointerTracker(dragThreshold: 4)

        // Plain click on unselected cell activates immediately, then drag begins once threshold is crossed.
        #expect(tracker.mouseDown(url: urlA, clickCount: 1, modifiers: [], isSelected: false, at: CGPoint(x: 10, y: 10))
                == [.activatePlain(urlA)])
        #expect(tracker.mouseDragged(to: CGPoint(x: 12, y: 11)).isEmpty)
        #expect(tracker.mouseDragged(to: CGPoint(x: 15, y: 10)) == [.beginDrag(anchorURL: urlA)])
        #expect(tracker.mouseDragged(to: CGPoint(x: 30, y: 30)).isEmpty)
        #expect(tracker.mouseUp().isEmpty)
        #expect(tracker.state == .idle)

        // Plain click on an already-selected cell preserves selection on mouseDown, collapses on mouseUp if no drag.
        #expect(tracker.mouseDown(url: urlB, clickCount: 1, modifiers: [], isSelected: true, at: CGPoint(x: 20, y: 20)).isEmpty)
        #expect(tracker.mouseDragged(to: CGPoint(x: 21, y: 21)).isEmpty)
        #expect(tracker.mouseUp() == [.activatePlain(urlB)])
        #expect(tracker.state == .idle)

        // Dragging an already-selected cell starts drag without collapsing selection on mouseUp.
        #expect(tracker.mouseDown(url: urlB, clickCount: 1, modifiers: [], isSelected: true, at: CGPoint(x: 20, y: 20)).isEmpty)
        #expect(tracker.mouseDragged(to: CGPoint(x: 25, y: 20)) == [.beginDrag(anchorURL: urlB)])
        #expect(tracker.mouseUp().isEmpty)

        // Double-click, Shift-click, Command-click, and cancel.
        #expect(tracker.mouseDown(url: urlA, clickCount: 2, modifiers: [], isSelected: false, at: .zero) == [.open(urlA)])
        #expect(tracker.state == .idle)
        #expect(tracker.mouseDown(url: urlA, clickCount: 1, modifiers: [.shift], isSelected: false, at: .zero) == [.click(urlA, .range)])
        #expect(tracker.mouseDown(url: urlA, clickCount: 1, modifiers: [.command], isSelected: true, at: .zero) == [.click(urlA, .toggle)])

        _ = tracker.mouseDown(url: urlA, clickCount: 1, modifiers: [], isSelected: true, at: .zero)
        tracker.cancel()
        #expect(tracker.state == .idle)
        #expect(tracker.mouseUp().isEmpty)
    }

    @Test func originalTransferSeededPropertyTest() throws {
        let seed: UInt64 = 0x51A7_2026_1202
        var rng = SeededRNG(seed: seed)

        for trial in 0..<25 {
            let folder = try TempFolder(); defer { folder.remove() }
            var photos: [Photo] = []
            var expectedPerPhoto: [URL: Set<String>] = [:]
            let count = rng.int(in: 3..<12)
            for i in 0..<count {
                let stem = "DSC_\(1000 + i)"
                let rawURL = try folder.add("\(stem).ARW")
                var photo = Photo(url: rawURL, format: .arw, fileSize: 10, modificationDate: Date())
                var expected: Set<String> = [rawURL.standardizedFileURL.path.lowercased()]
                if rng.bool() {
                    let jpgURL = try folder.add("\(stem).JPG")
                    photo.companion = Photo.Companion(url: jpgURL, format: .jpeg, fileSize: 10, modificationDate: Date())
                    expected.insert(jpgURL.standardizedFileURL.path.lowercased())
                    if rng.bool() {
                        let jpgXMP = try folder.add("\(stem).JPG.xmp")
                        expected.insert(jpgXMP.standardizedFileURL.path.lowercased())
                    }
                }
                if rng.bool() {
                    let stemXMP = try folder.add("\(stem).xmp")
                    expected.insert(stemXMP.standardizedFileURL.path.lowercased())
                }
                if rng.bool() {
                    let fullXMP = try folder.add("\(stem).ARW.xmp")
                    expected.insert(fullXMP.standardizedFileURL.path.lowercased())
                }
                photos.append(photo)
                expectedPerPhoto[rawURL] = expected
            }

            let naming: SidecarNaming = rng.bool() ? .stem : .fullName
            let index = SidecarIndex(folder: folder.url)
            let targetCount = rng.int(in: 0..<(count + 1))
            var targets: [URL] = []
            for _ in 0..<targetCount {
                targets.append(photos[rng.int(in: 0..<count)].url)
            }

            let result = OriginalTransfer.urls(for: targets, photos: photos, sidecarIndex: index, sidecarNaming: naming)
            let resultPaths = result.map { $0.standardizedFileURL.path.lowercased() }
            let uniquePaths = Set(resultPaths)
            #expect(uniquePaths.count == resultPaths.count, "seed=\(seed) trial=\(trial) duplicate URLs")

            var expectedUnion: Set<String> = []
            for target in targets {
                expectedUnion.formUnion(expectedPerPhoto[target] ?? [])
            }
            #expect(uniquePaths == expectedUnion, "seed=\(seed) trial=\(trial) mismatch")

            // Target originals appear in first-seen target order.
            var seenTargets: [URL] = []
            for t in targets where !seenTargets.contains(t) { seenTargets.append(t) }
            let targetResultOrder = result.filter { seenTargets.contains($0) }
            #expect(targetResultOrder == seenTargets, "seed=\(seed) trial=\(trial) order mismatch")
        }
    }

    @Test func gridPointerTrackerSeededSimulationTest() {
        let seed: UInt64 = 0x91D_701A_C4E2
        var rng = SeededRNG(seed: seed)
        let urls = (0..<5).map { URL(fileURLWithPath: "/tmp/IMG_\($0).ARW") }
        var tracker = GridPointerTracker(dragThreshold: 4)

        var selected = Set<URL>()
        var dragFiredInGesture = false
        var trackingSelected = false

        for step in 0..<500 {
            let url = urls[rng.int(in: 0..<urls.count)]
            switch rng.int(in: 0..<4) {
            case 0: // mouseDown
                let clickCount = rng.int(in: 0..<6) == 0 ? 2 : 1
                var mods: GridPointerTracker.Modifiers = []
                if rng.int(in: 0..<5) == 0 { mods.insert(.shift) }
                if rng.int(in: 0..<5) == 0 { mods.insert(.command) }
                let point = CGPoint(x: rng.int(in: 0..<200), y: rng.int(in: 0..<200))
                let isSelected = selected.contains(url)
                let actions = tracker.mouseDown(url: url, clickCount: clickCount, modifiers: mods, isSelected: isSelected, at: point)
                dragFiredInGesture = false
                trackingSelected = (clickCount == 1 && mods.isEmpty && isSelected)
                if trackingSelected {
                    #expect(actions.isEmpty, "seed=\(seed) step=\(step) plain mouseDown on selected cell must not emit actions")
                }
                for action in actions {
                    switch action {
                    case .open: break
                    case .click(let u, .range): selected.insert(u)
                    case .click(let u, .toggle): if !selected.insert(u).inserted { selected.remove(u) }
                    case .click(let u, .replace), .activatePlain(let u): selected = [u]
                    case .beginDrag: Issue.record("seed=\(seed) step=\(step) unexpected beginDrag on mouseDown")
                    }
                }
            case 1: // mouseDragged
                let point = CGPoint(x: rng.int(in: 0..<200), y: rng.int(in: 0..<200))
                let actions = tracker.mouseDragged(to: point)
                for action in actions {
                    if case .beginDrag = action {
                        #expect(!dragFiredInGesture, "seed=\(seed) step=\(step) beginDrag fired twice in one gesture")
                        dragFiredInGesture = true
                    } else {
                        Issue.record("seed=\(seed) step=\(step) unexpected action on drag: \(action)")
                    }
                }
            case 2: // mouseUp
                let actions = tracker.mouseUp()
                #expect(tracker.state == .idle, "seed=\(seed) step=\(step)")
                if dragFiredInGesture {
                    #expect(actions.isEmpty, "seed=\(seed) step=\(step) mouseUp after drag must not collapse selection")
                }
                for action in actions {
                    if case .activatePlain(let u) = action {
                        selected = [u]
                    }
                }
                dragFiredInGesture = false
                trackingSelected = false
            default: // cancel
                tracker.cancel()
                #expect(tracker.state == .idle, "seed=\(seed) step=\(step)")
                dragFiredInGesture = false
                trackingSelected = false
            }
        }
    }
}

@Suite @MainActor struct LightTableTransferAndSidecarPrimitiveTests {
    @Test func lightTableTransferURLsUsesSidecarIndexForAlsoPresentAndCaseInsensitiveMatch() throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let raw = try folder.add("IMG_0010.ARW")
        let upperXMP = try folder.add("IMG_0010.XMP")
        let fullXMP = try folder.add("IMG_0010.ARW.xmp")

        let bridge = LightTableSidecarBridge(registry: FolderSourceRegistry())
        let item = LightTableItem(primaryURL: raw, format: .arw)
        let transferred = bridge.transferURLs(for: [item], naming: .stem)

        let expected = Set([raw, upperXMP, fullXMP].map(CanonicalURL.resolve))
        #expect(Set(transferred.map(CanonicalURL.resolve)) == expected)
        #expect(transferred.count == 3)
    }

    @Test func sidecarEditAndDecisionChangePreserveExternalLabelsAndSelectionSets() {
        let url = URL(fileURLWithPath: "/tmp/shot.ARW")
        let before = Decision(rating: 0, label: nil, sets: [SelectionSet("Keep")!])
        let afterSameLabel = Decision(rating: 3, label: nil, sets: [SelectionSet("Keep")!])
        let afterNewLabel = Decision(rating: 3, label: .red, sets: [SelectionSet("Keep")!])

        let preserved = DecisionChange.make(
            url: url,
            before: before,
            after: afterSameLabel,
            labelPreservationBefore: .unknown("Select")
        )
        #expect(preserved?.labelPreservationAfter == .unknown("Select"))

        let managed = DecisionChange.make(
            url: url,
            before: before,
            after: afterNewLabel,
            labelPreservationBefore: .unknown("Select")
        )
        #expect(managed?.labelPreservationAfter == .managed)
        #expect(DecisionChange.make(url: url, before: before, after: before, labelPreservationBefore: .managed) == nil)

        let editKeep = SidecarEdit.make(decision: afterSameLabel, labelPreservation: .unknown("Select"), hasSelectionSets: false)
        #expect(editKeep.label == .keep)
        #expect(editKeep.selectionSets == .replace(["Keep"]))
        #expect(SidecarEdit.shouldRemoveIfCreatedByUs(restoring: true, decision: .none, labelPreservation: .managed))
        #expect(!SidecarEdit.shouldRemoveIfCreatedByUs(restoring: true, decision: .none, labelPreservation: .unknown("Select")))
    }

    @Test func folderLabelLookupHandlesNonDirectoryKeyFallback() {
        let dir = URL(fileURLWithPath: "/Volumes/Shoot/Day1", isDirectory: true)
        let nonDir = URL(fileURLWithPath: "/Volumes/Shoot/Day1", isDirectory: false)
        #expect(FolderLabeler.label(for: dir, in: [nonDir: "Day 1"]) == "Day 1")
        #expect(FolderLabeler.label(for: dir, in: [:]) == "Day1")
    }
}
