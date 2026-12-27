import Foundation
import Sidecar
import Testing
@testable import Library

private func makeB50Item(
    _ name: String,
    folder: URL,
    format: PhotoFormat = .jpeg,
    rating: Int = 0,
    label: ColorLabel? = nil,
    availability: LightTableItemAvailability = .available
) -> LightTableItem {
    LightTableItem(
        primaryURL: folder.appendingPathComponent(name),
        format: format,
        modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
        decision: Decision(rating: rating, label: label),
        availability: availability
    )
}

@Suite("LightTable B-50")
struct LightTableB50Tests {
    @Test func layoutGeometrySupportsAllColumnModesResizeNavigationAndDropIndex() {
        let one = LightTableLayoutGeometry(columnsMode: .one, step: 4, width: 1000)
        #expect(one.columns == 1)
        #expect(one.frame(of: 0).minX >= one.inset)
        #expect(one.frame(of: 1).minY > one.frame(of: 0).maxY)

        let oneSmall = LightTableLayoutGeometry(columnsMode: .one, step: 0, width: 1000)
        #expect(oneSmall.itemSize < one.itemSize)
        #expect(oneSmall.frame(of: 0).midX.rounded() == one.frame(of: 0).midX.rounded())

        let two = LightTableLayoutGeometry(columnsMode: .two, step: 4, width: 900)
        #expect(two.columns == 2)
        #expect(two.frame(of: 0).minY == two.frame(of: 1).minY)
        #expect(two.frame(of: 2).minY > two.frame(of: 0).maxY)
        #expect(two.moved(from: 0, .right, count: 5) == 1)
        #expect(two.moved(from: 0, .down, count: 5) == 2)
        #expect(two.moved(from: 3, .down, count: 5) == 4)
        #expect(two.moved(from: 4, .up, count: 5) == 2)

        let three = LightTableLayoutGeometry(columnsMode: .three, step: 3, width: 1000)
        #expect(three.columns == 3)
        let f0 = three.frame(of: 0)
        let f1 = three.frame(of: 1)
        #expect(three.dropIndex(at: CGPoint(x: f0.minX + 2, y: f0.midY), count: 5) == 0)
        #expect(three.dropIndex(at: CGPoint(x: f0.maxX - 2, y: f0.midY), count: 5) == 1)
        #expect(three.dropIndex(at: CGPoint(x: f1.maxX - 2, y: f1.midY), count: 5) == 2)
        #expect(three.dropIndex(at: CGPoint(x: 500, y: 10_000), count: 5) == 5)

        let auto = LightTableLayoutGeometry(columnsMode: .auto, step: 2, width: 1000)
        #expect(auto.columns >= 3)
        let autoLarge = LightTableLayoutGeometry(columnsMode: .auto, step: 4, width: 1000)
        #expect(autoLarge.itemSize > auto.itemSize)
        #expect(autoLarge.columns <= auto.columns)
    }

    @Test func undoTimelineInterleavesTableAndCullEditsInExactOrder() {
        let dir = URL(fileURLWithPath: "/tmp/oxys-lt-timeline", isDirectory: true)
        let a = makeB50Item("A.JPG", folder: dir)
        let b = makeB50Item("B.JPG", folder: dir)

        var timeline = LightTableUndoTimeline()
        let s0 = LightTableState()
        let t1 = s0.applying(.toggle([a, b]))
        timeline.recordTable(t1.undoStep!)
        #expect(timeline.undoName == "Add to Light Table")

        let cullChange = DecisionChange(
            url: a.primaryURL,
            before: .none,
            after: Decision(rating: 4),
            labelPreservationBefore: .managed,
            labelPreservationAfter: .managed
        )
        timeline.recordCull(UndoStep(name: "Set 4 Stars", changes: [cullChange]))
        #expect(timeline.undoName == "Set 4 Stars")

        let t2 = t1.state.applying(.nudge(ids: [b.id], direction: .backward))
        timeline.recordTable(t2.undoStep!)
        #expect(timeline.undoName == "Nudge in Light Table")

        guard case .table(let u1) = timeline.popUndo() else {
            Issue.record("Expected table undo first")
            return
        }
        #expect(u1.name == "Nudge in Light Table")
        guard case .cull(let u2) = timeline.popUndo() else {
            Issue.record("Expected cull undo second")
            return
        }
        #expect(u2.name == "Set 4 Stars")
        guard case .table(let u3) = timeline.popUndo() else {
            Issue.record("Expected table undo third")
            return
        }
        #expect(u3.name == "Add to Light Table")
        #expect(!timeline.canUndo)
        #expect(timeline.redoName == "Add to Light Table")

        guard case .table = timeline.popRedo(),
              case .cull = timeline.popRedo(),
              case .table = timeline.popRedo() else {
            Issue.record("Expected redo sequence table, cull, table")
            return
        }
        #expect(!timeline.canRedo)
    }

    @Test func sequencePrefixScalesPaddingAtOneHundredAndOneThousandItems() {
        #expect(SequencePrefix.digitWidth(forTotal: 1) == 2)
        #expect(SequencePrefix.digitWidth(forTotal: 99) == 2)
        #expect(SequencePrefix.digitWidth(forTotal: 100) == 3)
        #expect(SequencePrefix.digitWidth(forTotal: 999) == 3)
        #expect(SequencePrefix.digitWidth(forTotal: 1_000) == 4)

        let url = URL(fileURLWithPath: "/tmp/IMG_42.JPG")
        #expect(SequencePrefix.stem(for: url, oneBasedIndex: 1, total: 12, enabled: true) == "01_IMG_42")
        #expect(SequencePrefix.stem(for: url, oneBasedIndex: 9, total: 100, enabled: true) == "009_IMG_42")
        #expect(SequencePrefix.stem(for: url, oneBasedIndex: 12, total: 1_000, enabled: true) == "0012_IMG_42")
        #expect(SequencePrefix.stem(for: url, oneBasedIndex: 1, total: 12, enabled: false) == "IMG_42")
    }

    @Test func exporterClonesNonRawAndVideoInDisplayOrderWithSequencePrefix() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oxys-lt-export-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let destPrefixed = root.appendingPathComponent("out-prefixed", isDirectory: true)
        let destPlain = root.appendingPathComponent("out-plain", isDirectory: true)
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: destPrefixed, withIntermediateDirectories: true)
        try fm.createDirectory(at: destPlain, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let jpgURL = sourceDir.appendingPathComponent("DSC_0020.JPG")
        let movURL = sourceDir.appendingPathComponent("CLIP_0010.MOV")
        let jpgBytes = Data("fake-jpeg-payload".utf8)
        let movBytes = Data("fake-movie-payload".utf8)
        try jpgBytes.write(to: jpgURL)
        try movBytes.write(to: movURL)

        let items = [
            LightTableItem(primaryURL: movURL, format: .mov, videoDuration: VideoDuration(seconds: 4)),
            makeB50Item("MISSING.JPG", folder: sourceDir, format: .jpeg, availability: .missing),
            LightTableItem(primaryURL: jpgURL, format: .jpeg),
        ]

        let summary = LightTableExporter.run(
            items,
            into: destPrefixed,
            format: .developedJPEG,
            prefixWithSequenceNumber: true
        )
        #expect(summary.total == 3)
        #expect(summary.written == 2)
        #expect(summary.failed.count == 1)
        #expect(summary.failed[0].name == "MISSING.JPG")

        let exportedNames = try fm.contentsOfDirectory(atPath: destPrefixed.path).sorted()
        #expect(exportedNames == ["01_CLIP_0010.MOV", "03_DSC_0020.JPG"])
        #expect(try Data(contentsOf: destPrefixed.appendingPathComponent("01_CLIP_0010.MOV")) == movBytes)
        #expect(try Data(contentsOf: destPrefixed.appendingPathComponent("03_DSC_0020.JPG")) == jpgBytes)

        let plainSummary = LightTableExporter.run(
            [items[0], items[2]],
            into: destPlain,
            format: .embeddedJPEG,
            prefixWithSequenceNumber: false
        )
        #expect(plainSummary.written == 2)
        #expect(try fm.contentsOfDirectory(atPath: destPlain.path).sorted() == ["CLIP_0010.MOV", "DSC_0020.JPG"])

        // Source folder must remain completely clean.
        #expect(try fm.contentsOfDirectory(atPath: sourceDir.path).sorted() == ["CLIP_0010.MOV", "DSC_0020.JPG"])
    }

    @MainActor @Test func sidecarBridgeUpdatesOpenSourceAndWritesClosedFolderSidecars() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oxys-lt-bridge-\(UUID().uuidString)", isDirectory: true)
        let closedDir = root.appendingPathComponent("closed", isDirectory: true)
        let openDir = root.appendingPathComponent("open", isDirectory: true)
        try fm.createDirectory(at: closedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: openDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let closedFile = closedDir.appendingPathComponent("IMG_1001.ARW")
        try Data("raw".utf8).write(to: closedFile)
        let closedItem = LightTableItem(primaryURL: closedFile, format: .arw)

        let openFile = openDir.appendingPathComponent("IMG_2001.ARW")
        try Data("raw".utf8).write(to: openFile)

        let registry = FolderSourceRegistry()
        var syncedPhotos: [Photo] = []
        registry.onPhotosUpdated = { syncedPhotos.append(contentsOf: $0) }

        let openSource = registry.source(for: openDir)
        openSource.reload()
        let deadline = Date().addingTimeInterval(5)
        while openSource.state != .photos && Date() < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(openSource.state == .photos)
        let openItem = LightTableItem(photo: openSource.photos[0])

        let bridge = LightTableSidecarBridge(registry: registry)
        let (updated, step) = bridge.apply(.setRating(4), to: [openItem, closedItem], naming: .stem)
        bridge.flushSidecarWrites()
        openSource.flushSidecarWrites()

        #expect(updated.count == 2)
        #expect(step != nil)
        #expect(openSource.photo(for: openFile)?.decision.rating == 4)
        #expect(syncedPhotos.contains {
            FolderSourceRegistry.canonicalURL(for: $0.url) == FolderSourceRegistry.canonicalURL(for: openFile)
                && $0.decision.rating == 4
        })

        let closedSidecar = closedDir.appendingPathComponent("IMG_1001.xmp")
        let openSidecar = openDir.appendingPathComponent("IMG_2001.xmp")
        #expect(fm.fileExists(atPath: closedSidecar.path))
        #expect(fm.fileExists(atPath: openSidecar.path))
        let parsedClosed = try XMPReader.parse(Data(contentsOf: closedSidecar))
        #expect(parsedClosed.rating == 4)

        // Undo removes the newly created sidecar on the closed folder and restores open source to 0.
        if let step {
            let map = [openFile: updated[0], closedFile: updated[1]]
            let undone = bridge.restore(step, forward: false, itemsByURL: map, naming: .stem)
            bridge.flushSidecarWrites()
            openSource.flushSidecarWrites()
            #expect(undone.count == 2)
            #expect(openSource.photo(for: openFile)?.decision.rating == 0)
            #expect(!fm.fileExists(atPath: closedSidecar.path))
        }
    }

    @Test func plainActivationSeparatesActiveFromMultiSelectionAndInitializesFirstDisplayed() {
        let dir = URL(fileURLWithPath: "/tmp/oxys-lt-active", isDirectory: true)
        let c = makeB50Item("C.JPG", folder: dir)
        let a = makeB50Item("A.JPG", folder: dir)
        let b = makeB50Item("B.JPG", folder: dir)

        let sorted = LightTableState(items: [c, a, b], sort: LightTableSort(field: .filename, direction: .ascending))
        #expect(sorted.activeID == a.id)
        #expect(sorted.selectedIDs.isEmpty)

        var state = LightTableState()
        #expect(state.activeID == nil)
        state = state.applying(.toggle([c, a, b])).state
        #expect(state.activeID == c.id)
        #expect(state.selectedIDs.isEmpty)

        // Plain click clears multi-selection and moves active without selecting.
        state = state.clicking(a.id, mode: .toggle)
        state = state.clicking(b.id, mode: .toggle)
        #expect(state.selectedIDs == [a.id, b.id])
        #expect(state.activeID == b.id)

        state = state.activating(c.id, clearSelection: false)
        #expect(state.activeID == c.id)
        #expect(state.selectedIDs == [a.id, b.id])

        state = state.clicking(b.id, mode: .replace)
        #expect(state.activeID == b.id)
        #expect(state.selectedIDs.isEmpty)
        #expect(state.selectionAnchorID == nil)
    }

    @Test func oneColumnDropHitTestAndIndicatorAreVertical() {
        let one = LightTableLayoutGeometry(columnsMode: .one, step: 3, width: 900)
        let f0 = one.frame(of: 0)
        let f1 = one.frame(of: 1)

        #expect(one.dropIndex(at: CGPoint(x: f0.midX, y: f0.minY + 4), count: 3) == 0)
        #expect(one.dropIndex(at: CGPoint(x: f0.midX, y: f0.maxY - 4), count: 3) == 1)
        #expect(one.dropIndex(at: CGPoint(x: f1.midX, y: f1.minY + 4), count: 3) == 1)
        #expect(one.dropIndex(at: CGPoint(x: f1.midX, y: f1.maxY - 4), count: 3) == 2)
        #expect(one.dropIndex(at: CGPoint(x: f0.midX, y: 10_000), count: 3) == 3)

        for slot in 0...3 {
            let bar = one.dropIndicatorFrame(for: slot, count: 3)
            #expect(bar.width == one.itemSize)
            #expect(bar.height == 3)
            #expect(bar.minX == f0.minX)
        }
        #expect(one.dropIndicatorFrame(for: 0, count: 3).midY < f0.minY)
        #expect(one.dropIndicatorFrame(for: 1, count: 3).midY > f0.maxY)
        #expect(one.dropIndicatorFrame(for: 1, count: 3).midY < f1.minY)
        #expect(one.dropIndicatorFrame(for: 3, count: 3).midY > one.frame(of: 2).maxY)
    }

    @MainActor @Test func sidecarBridgeTransferURLsCollectPairsAndSidecarsAndSkipMissing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oxys-lt-transfer-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let rawURL = root.appendingPathComponent("DSC_0001.ARW")
        let jpgURL = root.appendingPathComponent("DSC_0001.JPG")
        let xmpURL = root.appendingPathComponent("DSC_0001.xmp")
        try Data("raw".utf8).write(to: rawURL)
        try Data("jpg".utf8).write(to: jpgURL)
        try Data("<x:xmpmeta/>".utf8).write(to: xmpURL)

        let pairItem = LightTableItem(primaryURL: rawURL, companionURL: jpgURL, format: .arw)
        let missingItem = makeB50Item("MISSING.ARW", folder: root, format: .arw, availability: .missing)

        let bridge = LightTableSidecarBridge(registry: FolderSourceRegistry())
        let urls = bridge.transferURLs(for: [pairItem, missingItem], naming: .stem)
        #expect(Set(urls.map(\.lastPathComponent)) == ["DSC_0001.ARW", "DSC_0001.JPG", "DSC_0001.xmp"])
    }

    @Test func positionMatchesDisplayOrderWithOneBasedIndexing() {
        let dir = URL(fileURLWithPath: "/tmp/oxys-lt-pos", isDirectory: true)
        let c = makeB50Item("C.HEIC", folder: dir, format: .heic)
        let a = makeB50Item("A.HEIC", folder: dir, format: .heic)
        let b = makeB50Item("B.HEIC", folder: dir, format: .heic)
        let missing = makeB50Item("MISSING.HEIC", folder: dir, format: .heic)

        let custom = LightTableState(items: [c, a, b])
        #expect(custom.position(of: c.id) == PhotoPosition(index: 1, total: 3))
        #expect(custom.position(of: a.id) == PhotoPosition(index: 2, total: 3))
        #expect(custom.position(of: b.id) == PhotoPosition(index: 3, total: 3))
        #expect(custom.position(of: missing.id) == nil)

        let sorted = custom.applying(.setSort(LightTableSort(field: .filename, direction: .ascending))).state
        #expect(sorted.position(of: a.id) == PhotoPosition(index: 1, total: 3))
        #expect(sorted.position(of: b.id) == PhotoPosition(index: 2, total: 3))
        #expect(sorted.position(of: c.id) == PhotoPosition(index: 3, total: 3))
    }

    @Test func canNudgeRespectsSequenceEdgesAndSelection() {
        let dir = URL(fileURLWithPath: "/tmp/oxys-lt-nudge", isDirectory: true)
        let a = makeB50Item("A.JPG", folder: dir)
        let b = makeB50Item("B.JPG", folder: dir)
        let c = makeB50Item("C.JPG", folder: dir)

        let single = LightTableState(items: [a])
        #expect(!single.canNudge(ids: [a.id], direction: .backward))
        #expect(!single.canNudge(ids: [a.id], direction: .forward))

        let three = LightTableState(items: [a, b, c])
        #expect(!three.canNudge(ids: [a.id], direction: .backward))
        #expect(three.canNudge(ids: [a.id], direction: .forward))
        #expect(three.canNudge(ids: [b.id], direction: .backward))
        #expect(three.canNudge(ids: [b.id], direction: .forward))
        #expect(three.canNudge(ids: [c.id], direction: .backward))
        #expect(!three.canNudge(ids: [c.id], direction: .forward))
        #expect(!three.canNudge(ids: [a.id, b.id], direction: .backward))
        #expect(three.canNudge(ids: [a.id, b.id], direction: .forward))
    }

    @MainActor @Test func sidecarBridgePreservesExistingOnDiskSelectionSetsWhenFolderClosed() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oxys-lt-closed-xmp-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let file = root.appendingPathComponent("IMG_3001.ARW")
        try Data("raw".utf8).write(to: file)
        let sidecar = root.appendingPathComponent("IMG_3001.xmp")
        let initialEdit = SidecarEdit(rating: 2, label: .set("Green"), selectionSets: .replace(["Selects"]))
        guard case .written = SidecarWriter.write(initialEdit, to: SidecarTarget(primary: sidecar)) else {
            Issue.record("Expected initial sidecar write to succeed")
            return
        }

        // Simulate stale cached item decision (.none) while source folder is closed.
        let staleItem = LightTableItem(primaryURL: file, format: .arw, decision: .none)
        let bridge = LightTableSidecarBridge(registry: FolderSourceRegistry())
        let (updated, step) = bridge.apply(.setRating(4), to: [staleItem], naming: .stem)
        bridge.flushSidecarWrites()

        #expect(updated.count == 1)
        #expect(step != nil)
        #expect(updated[0].decision.rating == 4)
        #expect(updated[0].decision.label == .green)
        #expect(updated[0].decision.sets == Set([SelectionSet("Selects")!]))

        let parsed = try XMPReader.parse(Data(contentsOf: sidecar))
        #expect(parsed.rating == 4)
        #expect(parsed.label == "Green")
        #expect(SelectionSet.extract(from: parsed) == Set([SelectionSet("Selects")!]))
    }
}
