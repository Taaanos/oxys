import Foundation
import Testing
@testable import Library

// MARK: - Deterministic PRNG (SplitMix64)

private struct LightTableRNG {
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

private func hexSeed(_ seed: UInt64) -> String {
    "0x" + String(seed, radix: 16, uppercase: true)
}

private func makeItem(
    _ name: String,
    folder: String = "/tmp/oxys-lt-test",
    format: PhotoFormat = .arw,
    captureTime: Date? = nil,
    modificationDate: Date = Date(timeIntervalSince1970: 1_700_000_000),
    companion: String? = nil,
    liveVideo: String? = nil,
    rating: Int = 0,
    label: ColorLabel? = nil,
    videoDuration: Double? = nil
) -> LightTableItem {
    let dir = URL(fileURLWithPath: folder, isDirectory: true)
    return LightTableItem(
        primaryURL: dir.appendingPathComponent(name),
        companionURL: companion.map { dir.appendingPathComponent($0) },
        livePhotoVideoURL: liveVideo.map { dir.appendingPathComponent($0) },
        format: format,
        captureTime: captureTime,
        modificationDate: modificationDate,
        videoDuration: videoDuration.flatMap(VideoDuration.init(seconds:)),
        decision: Decision(rating: rating, label: label)
    )
}

@Suite("LightTable")
struct LightTableTests {
    @Test func toggleSemanticsAddMissingAndRemoveWhenAllPresent() {
        let a = makeItem("IMG_0001.ARW")
        let b = makeItem("IMG_0002.ARW")
        let c = makeItem("IMG_0003.ARW")

        let empty = LightTableState()
        let emptyToggle = empty.applying(.toggle([]))
        #expect(emptyToggle.undoStep == nil)
        #expect(emptyToggle.state.isEmpty)

        let added = empty.applying(.toggle([a, b]))
        #expect(added.undoStep?.name == "Add to Light Table")
        #expect(added.state.displayedItems.map(\.fileName) == ["IMG_0001.ARW", "IMG_0002.ARW"])

        let mixed = added.state.applying(.toggle([b, c]))
        #expect(mixed.undoStep?.name == "Add to Light Table")
        #expect(mixed.state.displayedItems.map(\.fileName) == ["IMG_0001.ARW", "IMG_0002.ARW", "IMG_0003.ARW"])

        let removedAll = mixed.state.applying(.toggle([a, c]))
        #expect(removedAll.undoStep?.name == "Remove from Light Table")
        #expect(removedAll.state.displayedItems.map(\.fileName) == ["IMG_0002.ARW"])

        let removedLast = removedAll.state.applying(.toggle([b]))
        #expect(removedLast.state.isEmpty)
    }

    @Test func canonicalIdentityDeduplicatesRawJpegAndLivePhotoPairs() {
        let rawPair = makeItem("DSC_0100.ARW", format: .arw, companion: "DSC_0100.JPG")
        let companionOnly = makeItem("DSC_0100.JPG", format: .jpeg)

        let liveStill = makeItem("IMG_0200.HEIC", format: .heic, liveVideo: "IMG_0200.MOV")
        let liveMovieOnly = makeItem("IMG_0200.MOV", format: .mov)

        let initial = LightTableState(items: [rawPair, rawPair, companionOnly, liveStill, liveMovieOnly])
        #expect(initial.count == 2)
        #expect(initial.contains(url: rawPair.primaryURL))
        #expect(initial.contains(url: companionOnly.primaryURL))
        #expect(initial.contains(url: liveStill.primaryURL))
        #expect(initial.contains(url: liveMovieOnly.primaryURL))

        let insertDuplicate = initial.applying(.insert([companionOnly, liveMovieOnly], at: 0))
        #expect(insertDuplicate.undoStep == nil)
        #expect(insertDuplicate.state.count == 2)

        let toggleCompanion = initial.applying(.toggle([companionOnly]))
        #expect(toggleCompanion.undoStep?.name == "Remove from Light Table")
        #expect(toggleCompanion.state.count == 1)
        #expect(!toggleCompanion.state.contains(url: rawPair.primaryURL))

        let toggleLiveMovie = toggleCompanion.state.applying(.toggle([liveMovieOnly]))
        #expect(toggleLiveMovie.state.isEmpty)
    }

    @Test func automaticSortPreservesCustomOrderAcrossRoundTrip() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let i1 = makeItem("C.ARW", captureTime: base.addingTimeInterval(20), rating: 3, label: .green)
        let i2 = makeItem("A.ARW", captureTime: base.addingTimeInterval(30), rating: 5, label: nil)
        let i3 = makeItem("D.ARW", captureTime: base.addingTimeInterval(10), rating: -1, label: .red)
        let i4 = makeItem("B.ARW", captureTime: base.addingTimeInterval(40), rating: 1, label: .blue)

        var state = LightTableState(items: [i1, i2, i3, i4])
        let originalCustom = state.customOrder

        state = state.applying(.setSort(LightTableSort(field: .captureTime, direction: .ascending))).state
        #expect(state.displayedItems.map(\.fileName) == ["D.ARW", "C.ARW", "A.ARW", "B.ARW"])

        state = state.applying(.setSort(LightTableSort(field: .captureTime, direction: .descending))).state
        #expect(state.displayedItems.map(\.fileName) == ["B.ARW", "A.ARW", "C.ARW", "D.ARW"])

        state = state.applying(.setSort(LightTableSort(field: .filename, direction: .ascending))).state
        #expect(state.displayedItems.map(\.fileName) == ["A.ARW", "B.ARW", "C.ARW", "D.ARW"])

        state = state.applying(.setSort(LightTableSort(field: .rating, direction: .descending))).state
        #expect(state.displayedItems.map(\.fileName) == ["A.ARW", "C.ARW", "B.ARW", "D.ARW"])

        state = state.applying(.setSort(LightTableSort(field: .colorLabel, direction: .ascending))).state
        #expect(state.displayedItems.map(\.fileName) == ["D.ARW", "C.ARW", "B.ARW", "A.ARW"])

        state = state.applying(.setSort(LightTableSort(field: .colorLabel, direction: .descending))).state
        #expect(state.displayedItems.map(\.fileName) == ["B.ARW", "C.ARW", "D.ARW", "A.ARW"])

        state = state.applying(.setSort(.custom)).state
        #expect(state.customOrder == originalCustom)
        #expect(state.displayedIDs == originalCustom)
    }

    @Test func dragAndNudgeDuringAutoSortAdoptDisplayOrderAndUndoRestoresBoth() {
        let a = makeItem("A.ARW")
        let b = makeItem("B.ARW")
        let c = makeItem("C.ARW")
        let state = LightTableState(items: [c, a, b])
        let savedCustomOrder = state.customOrder
        let filenameSort = LightTableSort(field: .filename, direction: .ascending)

        let sorted = state.applying(.setSort(filenameSort)).state
        #expect(sorted.displayedItems.map(\.fileName) == ["A.ARW", "B.ARW", "C.ARW"])

        let noOpMove = sorted.applying(.move(ids: [a.id], to: 0))
        #expect(noOpMove.undoStep == nil)
        #expect(noOpMove.state.sort == filenameSort)
        #expect(noOpMove.state.customOrder == savedCustomOrder)

        let noOpNudge = sorted.applying(.nudge(ids: [a.id], direction: .backward))
        #expect(noOpNudge.undoStep == nil)
        #expect(noOpNudge.state.sort == filenameSort)
        #expect(noOpNudge.state.customOrder == savedCustomOrder)

        let moved = sorted.applying(.move(ids: [c.id], to: 0))
        #expect(moved.state.sort == .custom)
        #expect(moved.state.customOrder == [c.id, a.id, b.id])
        if let step = moved.undoStep {
            let undone = moved.state.restoring(step.before)
            #expect(undone.sort == filenameSort)
            #expect(undone.customOrder == savedCustomOrder)
        } else {
            Issue.record("Expected undo step for move during automatic sort")
        }

        let nudged = sorted.applying(.nudge(ids: [b.id], direction: .backward))
        #expect(nudged.state.sort == .custom)
        #expect(nudged.state.customOrder == [b.id, a.id, c.id])
        if let step = nudged.undoStep {
            let undone = nudged.state.restoring(step.before)
            #expect(undone.sort == filenameSort)
            #expect(undone.customOrder == savedCustomOrder)
        } else {
            Issue.record("Expected undo step for nudge during automatic sort")
        }
    }

    @Test func persistenceRetainsMissingPlaceholdersAndWritesNothingToPhotoFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oxys-lt-persist-\(UUID().uuidString)", isDirectory: true)
        let photoFolder = root.appendingPathComponent("shoot", isDirectory: true)
        let supportFolder = root.appendingPathComponent("support", isDirectory: true)
        try fm.createDirectory(at: photoFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: supportFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let file1 = photoFolder.appendingPathComponent("001.ARW")
        let file2 = photoFolder.appendingPathComponent("002.JPG")
        let file3 = photoFolder.appendingPathComponent("003.MOV")
        try Data("raw".utf8).write(to: file1)
        try Data("jpg".utf8).write(to: file2)
        try Data("mov".utf8).write(to: file3)

        let item1 = LightTableItem(primaryURL: file1, format: .arw, decision: Decision(rating: 4, label: .green))
        let item2 = LightTableItem(primaryURL: file2, format: .jpeg, decision: Decision(rating: 2))
        let item3 = LightTableItem(primaryURL: file3, format: .mov, videoDuration: VideoDuration(seconds: 12.5))

        let savedState = LightTableState(
            items: [item3, item1, item2],
            sort: LightTableSort(field: .rating, direction: .descending),
            columns: .two
        )
        let store = LightTableStore(
            fileURL: supportFolder.appendingPathComponent("light-table.json"),
            now: { Date(timeIntervalSince1970: 1_700_000_500) }
        )
        #expect(store.save(savedState))

        // Delete middle item from disk to simulate an offline or moved file.
        try fm.removeItem(at: file1)

        let reloaded = store.load()
        #expect(reloaded.customOrder == [item3.id, item1.id, item2.id])
        #expect(reloaded.columns == .two)
        #expect(reloaded.sort == LightTableSort(field: .rating, direction: .descending))
        #expect(reloaded.itemsByID[item3.id]?.availability == .available)
        #expect(reloaded.itemsByID[item1.id]?.availability == .missing)
        #expect(reloaded.itemsByID[item2.id]?.availability == .available)
        #expect(reloaded.itemsByID[item1.id]?.decision == Decision(rating: 4, label: .green))
        #expect(reloaded.itemsByID[item3.id]?.videoDuration == VideoDuration(seconds: 12.5))

        let folderEntries = try fm.contentsOfDirectory(atPath: photoFolder.path).sorted()
        #expect(folderEntries == ["002.JPG", "003.MOV"])
    }

    @Test func seededPropertySimulationPreservesInvariants() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let pool: [LightTableItem] = (0..<14).map { idx in
            let isPair = idx % 5 == 0
            let isLive = idx % 5 == 1
            let isVideo = idx % 5 == 2
            let format: PhotoFormat = isVideo ? .mov : (isLive ? .heic : (isPair ? .arw : .jpeg))
            let ext = format.rawValue.uppercased()
            let rating = [-1, 0, 1, 2, 3, 4, 5][idx % 7]
            let label: ColorLabel? = idx % 3 == 0 ? nil : ColorLabel.allCases[idx % ColorLabel.allCases.count]
            return makeItem(
                String(format: "FRAME_%02d.%@", idx, ext),
                folder: "/tmp/oxys-lt-sim-\(idx % 3)",
                format: format,
                captureTime: baseDate.addingTimeInterval(Double((idx * 17) % 100)),
                companion: isPair ? String(format: "FRAME_%02d.JPG", idx) : nil,
                liveVideo: isLive ? String(format: "FRAME_%02d.MOV", idx) : nil,
                rating: rating,
                label: label,
                videoDuration: isVideo ? Double(idx + 1) : nil
            )
        }

        let seeds: [UInt64] = (1...20).map { UInt64($0) &* 0x9E37_79B9_7F4A_7C15 }
        let sortFields = LightTableSortField.allCases
        let directions = SortDirection.allCases
        let columns = LightTableColumns.allCases

        for seed in seeds {
            var rng = LightTableRNG(seed: seed)
            var state = LightTableState()
            var undoStack = LightTableUndoStack()

            for step in 0..<250 {
                let op = rng.int(in: 0...10)
                switch op {
                case 0, 1:
                    let count = rng.int(in: 0...4)
                    var batch: [LightTableItem] = []
                    for _ in 0..<count {
                        let base = rng.pick(pool)
                        if let companion = base.companionURL, rng.bool(probability: 1, outOf: 4) {
                            batch.append(LightTableItem(primaryURL: companion, format: .jpeg))
                        } else if let live = base.livePhotoVideoURL, rng.bool(probability: 1, outOf: 4) {
                            batch.append(LightTableItem(primaryURL: live, format: .mov))
                        } else {
                            batch.append(base)
                        }
                    }
                    let tx = state.applying(.toggle(batch))
                    state = tx.state
                    if let undo = tx.undoStep { undoStack.record(undo) }
                case 2:
                    let count = rng.int(in: 1...3)
                    let batch = (0..<count).map { _ in rng.pick(pool) }
                    let at: Int? = rng.bool() ? rng.int(in: -1...(state.count + 2)) : nil
                    let tx = state.applying(.insert(batch, at: at))
                    state = tx.state
                    if let undo = tx.undoStep { undoStack.record(undo) }
                case 3, 4:
                    if !state.isEmpty {
                        let moveCount = rng.int(in: 1...min(3, state.count))
                        let ids = (0..<moveCount).map { _ in rng.pick(state.displayedIDs) }
                        let dest = rng.int(in: -1...(state.count + 1))
                        let tx = state.applying(.move(ids: ids, to: dest))
                        state = tx.state
                        if let undo = tx.undoStep { undoStack.record(undo) }
                    }
                case 5:
                    if !state.isEmpty {
                        let count = rng.int(in: 0...min(3, state.count))
                        let ids = Set((0..<count).map { _ in rng.pick(state.displayedIDs) })
                        let direction: LightTableNudgeDirection = rng.bool() ? .backward : .forward
                        let tx = state.applying(.nudge(ids: ids, direction: direction))
                        state = tx.state
                        if let undo = tx.undoStep { undoStack.record(undo) }
                    }
                case 6:
                    if !state.isEmpty {
                        let count = rng.int(in: 1...min(3, state.count))
                        let ids = Set((0..<count).map { _ in rng.pick(state.displayedIDs) })
                        let tx = state.applying(.remove(ids))
                        state = tx.state
                        if let undo = tx.undoStep { undoStack.record(undo) }
                    }
                case 7:
                    if rng.bool(probability: 1, outOf: 4) {
                        let tx = state.applying(.clear)
                        state = tx.state
                        if let undo = tx.undoStep { undoStack.record(undo) }
                    } else if !state.isEmpty {
                        let picked = Set((0..<rng.int(in: 1...min(3, state.count))).map { _ in rng.pick(state.displayedIDs) })
                        let active = rng.bool() ? rng.pick(Array(picked)) : state.displayedIDs.first
                        state = state.selecting(picked, active: active, anchor: active)
                    }
                case 8:
                    let sort = LightTableSort(field: rng.pick(sortFields), direction: rng.pick(directions))
                    state = state.applying(.setSort(sort)).state
                    state = state.applying(.setColumns(rng.pick(columns))).state
                case 9:
                    if let stepToUndo = undoStack.popUndo() {
                        state = state.restoring(stepToUndo.before)
                        #expect(
                            state.customOrder == stepToUndo.before.customOrder
                                && state.itemsByID == stepToUndo.before.itemsByID
                                && state.sort == stepToUndo.before.sort,
                            "Undo mismatch at seed=\(hexSeed(seed)) step=\(step)"
                        )
                        if rng.bool(), let stepToRedo = undoStack.popRedo() {
                            state = state.restoring(stepToRedo.after)
                            #expect(
                                state.customOrder == stepToRedo.after.customOrder
                                    && state.itemsByID == stepToRedo.after.itemsByID
                                    && state.sort == stepToRedo.after.sort,
                                "Undo+Redo mismatch at seed=\(hexSeed(seed)) step=\(step)"
                            )
                        }
                    }
                default:
                    state = state.reconcilingAvailability { url in
                        url.lastPathComponent.hashValue & 1 == 0
                    }
                }

                // Invariant checks on every step.
                let context = "seed=\(hexSeed(seed)) step=\(step)"
                #expect(state.customOrder.count == Set(state.customOrder).count, "Duplicate IDs in customOrder (\(context))")
                #expect(Set(state.customOrder) == Set(state.itemsByID.keys), "customOrder/itemsByID mismatch (\(context))")

                var seenMembers = Set<LightTableItemID>()
                for item in state.itemsByID.values {
                    for member in item.memberIDs {
                        #expect(seenMembers.insert(member).inserted, "Shared member ID \(member.canonicalPath) (\(context))")
                    }
                }

                let displayed = state.displayedIDs
                #expect(displayed.count == state.customOrder.count, "displayedIDs count mismatch (\(context))")
                #expect(Set(displayed) == Set(state.customOrder), "displayedIDs set mismatch (\(context))")
                #expect(state.selectedIDs.isSubset(of: Set(state.itemsByID.keys)), "selectedIDs contains missing item (\(context))")
                #expect(state.activeID == nil || state.itemsByID[state.activeID!] != nil, "activeID missing from itemsByID (\(context))")

                let savedCustom = state.customOrder
                let roundTripped = state
                    .applying(.setSort(LightTableSort(field: .filename, direction: .descending)))
                    .state
                    .applying(.setSort(.custom))
                    .state
                #expect(roundTripped.customOrder == savedCustom, "Sort round-trip altered customOrder (\(context))")
            }
        }
    }

    @Test func pureSelectionNavigationSubtitleAndAccessibilityLabels() {
        let items = (1...4).map { n in
            LightTableItem(
                primaryURL: URL(fileURLWithPath: "/tmp/LT_\(n).ARW"),
                format: .arw,
                decision: n == 1 ? Decision(rating: 4, label: .green) : .none,
                availability: n == 4 ? .missing : .available
            )
        }
        let geometry = LightTableLayoutGeometry(columnsMode: .two, step: GridGeometry.defaultStep, width: 600)
        var state = LightTableState(items: items, sort: LightTableSort(field: .rating, direction: .descending), columns: .two)
        state = state.activating(items[0].id, clearSelection: false)
        state = state.extendingGrid(.right, geometry: geometry)
        #expect(state.selectedIDs == Set([items[0].id, items[1].id]))
        #expect(state.activeID == items[1].id)

        state = state.invertingSelection()
        #expect(state.selectedIDs == Set([items[2].id, items[3].id]))

        state = state.activating(items[2].id, clearSelection: false).deselectingActive()
        #expect(state.selectedIDs == Set([items[3].id]))

        let stepped = state.steppingPreview(from: items[0].id, by: 2)
        #expect(stepped.previewID == items[2].id)
        #expect(stepped.state.activeID == items[2].id)

        let jumped = state.jumpingPreview(first: false)
        #expect(jumped.previewID == items[3].id)

        #expect(state.subtitle(isPreviewing: false) == "4 items · 1 selected · Rating (↓)")
        #expect(state.subtitle(isPreviewing: true) == "4 items · Rating (↓)")
        #expect(LightTableSort.custom.displayTitle == "Custom Order")
        #expect(items[0].cellLabel(sequenceIndex: 0, totalCount: 4) == "Position 1 of 4, LT_1.ARW, 4 stars, green label")
        #expect(items[3].cellLabel(sequenceIndex: 3, totalCount: 4) == "Position 4 of 4, LT_4.ARW, missing file")
    }

    @Test func showsRawMatchesPhotoSemanticsAcrossFormatsAndPairs() {
        let dir = URL(fileURLWithPath: "/tmp/oxys-lt-test", isDirectory: true)
        let standaloneRaw = makeItem("IMG_0001.ARW", format: .arw)
        let pairedRaw = makeItem("IMG_0002.ARW", format: .arw, companion: "IMG_0002.JPG")
        let jpeg = makeItem("IMG_0003.JPG", format: .jpeg)
        let video = makeItem("CLIP_0004.MOV", format: .mov)

        #expect(standaloneRaw.showsRaw)
        #expect(!pairedRaw.showsRaw)
        #expect(!jpeg.showsRaw)
        #expect(!video.showsRaw)

        let rawPhoto = Photo(url: dir.appendingPathComponent("IMG_0005.ARW"), format: .arw, fileSize: 100, modificationDate: .now)
        var pairPhoto = Photo(url: dir.appendingPathComponent("IMG_0006.ARW"), format: .arw, fileSize: 100, modificationDate: .now)
        pairPhoto.companion = Photo.Companion(
            url: dir.appendingPathComponent("IMG_0006.JPG"),
            format: .jpeg,
            fileSize: 50,
            modificationDate: .now
        )
        #expect(LightTableItem(photo: rawPhoto).showsRaw == rawPhoto.showsRaw)
        #expect(LightTableItem(photo: pairPhoto).showsRaw == pairPhoto.showsRaw)
    }
}
