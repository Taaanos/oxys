import Foundation
import Testing
@testable import Library

private struct B27SeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: Range<Int>) -> Int {
        Int(next() % UInt64(range.count)) + range.lowerBound
    }
}

@Suite @MainActor struct B27FolderModelTests {
    private func waitUntil(_ timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while !condition(), clock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func displayTitleMatchesFolderCountsAndDiffLabels() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let dirA = root.url.appendingPathComponent("2026/a7c/raw")
        let dirB = root.url.appendingPathComponent("2026/zv1/raw")
        let dirC = root.url.appendingPathComponent("2026/gr3/raw")
        for dir in [dirA, dirB, dirC] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("img".utf8).write(to: dir.appendingPathComponent("IMG_0001.ARW"))
        }

        let model = FolderModel(registry: FolderSourceRegistry())
        #expect(model.displayTitle == "Oxys")

        model.open(dirA)
        #expect(model.displayTitle == "raw")

        model.open([dirA, dirB])
        #expect(model.displayTitle == "a7c + zv1")

        model.open([dirA, dirB, dirC])
        #expect(model.displayTitle == "a7c, zv1 +1")
        model.stopWatcher()
    }

    @Test func removeFolderDropsPhotosAndUpdatesFilterWithoutReloadingSurvivor() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let dirA = root.url.appendingPathComponent("2026/a7c/raw")
        let dirB = root.url.appendingPathComponent("2026/zv1/raw")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("a1".utf8).write(to: dirA.appendingPathComponent("A1.ARW"))
        try Data("a2".utf8).write(to: dirA.appendingPathComponent("A2.ARW"))
        try Data("b1".utf8).write(to: dirB.appendingPathComponent("B1.ARW"))

        let model = FolderModel(registry: FolderSourceRegistry())
        model.open([dirA, dirB])
        #expect(await waitUntil {
            model.content == .photos && !model.isReadingSidecars && !model.isReadingCaptureTimes && model.photos.count == 3
        })
        model.stopWatcher()

        let survivingSource = model.sources[0]
        model.updateFilter {
            $0.folders = [dirA, dirB]
            $0.sortKey = .folderThenCaptureTime
        }

        #expect(model.removeFolder(dirB))
        #expect(model.folders.count == 1)
        #expect(model.sources[0] === survivingSource)
        #expect(model.photos.count == 2)
        #expect(model.photos.allSatisfy { $0.folderURL.standardizedFileURL == dirA.standardizedFileURL })
        #expect(!model.filter.folders.contains { $0.standardizedFileURL == dirB.standardizedFileURL })
        #expect(model.filter.sortKey == .captureTime)

        // Cannot remove the last remaining folder.
        #expect(!model.removeFolder(dirA))
        #expect(model.folders.count == 1)
    }
}

@Suite struct TabMergePlannerTests {
    @Test func planMergeDeduplicatesAndClosesOtherSessions() {
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let emptyID = UUID()
        let dirA = URL(fileURLWithPath: "/shoot/a7c")
        let dirB = URL(fileURLWithPath: "/shoot/zv1")
        let dirC = URL(fileURLWithPath: "/shoot/gr3")

        let snapshots = [
            TabMergePlanner.SessionSnapshot(id: emptyID, folders: []),
            TabMergePlanner.SessionSnapshot(id: id1, folders: [dirA]),
            TabMergePlanner.SessionSnapshot(id: id2, folders: [dirB, dirA]),
            TabMergePlanner.SessionSnapshot(id: id3, folders: [dirC]),
        ]
        let plan = TabMergePlanner.planMerge(sessions: snapshots, activeID: id2)
        #expect(plan == TabMergePlanner.MergePlan(mergedFolders: [dirA, dirB, dirC], closeSessionIDs: [id1, id3]))

        // Fewer than two photo-bearing tabs returns nil.
        #expect(TabMergePlanner.planMerge(sessions: [snapshots[0], snapshots[1]], activeID: id1) == nil)
    }

    @Test func planSeparateSplitsMergedFolders() {
        let dirA = URL(fileURLWithPath: "/shoot/a7c")
        let dirB = URL(fileURLWithPath: "/shoot/zv1")
        let dirC = URL(fileURLWithPath: "/shoot/gr3")

        let sep = TabMergePlanner.planSeparate(folders: [dirA, dirB, dirA, dirC])
        #expect(sep?.keep == dirA)
        #expect(sep?.openInNewTabs == [dirB, dirC])
        #expect(TabMergePlanner.planSeparate(folders: [dirA]) == nil)
    }
}

@Suite struct FolderOpenChoiceTests {
    @Test func promptAndEnablementRules() {
        let dirA = URL(fileURLWithPath: "/shoot/a7c")
        let dirB = URL(fileURLWithPath: "/shoot/zv1")
        let targetAFolder = OpenTarget(folder: dirA)
        let targetAPhoto = OpenTarget(folder: dirA, focusedNames: ["IMG_0001.ARW"])
        let targetBFolder = OpenTarget(folder: dirB)

        #expect(!FolderOpenChoice.shouldPrompt(target: targetAFolder, currentFolders: [], hasOpenContent: false))
        #expect(!FolderOpenChoice.shouldPrompt(target: targetAPhoto, currentFolders: [dirA], hasOpenContent: true))
        #expect(FolderOpenChoice.shouldPrompt(target: targetAPhoto, currentFolders: [dirA, dirB], hasOpenContent: true))
        #expect(FolderOpenChoice.shouldPrompt(target: targetBFolder, currentFolders: [dirA], hasOpenContent: true))
        #expect(FolderOpenChoice.shouldPrompt(target: targetAFolder, currentFolders: [dirA], hasOpenContent: true))

        #expect(!FolderOpenChoice.addToCurrentView.isEnabled(for: targetAFolder, currentFolders: [dirA, dirB]))
        #expect(FolderOpenChoice.addToCurrentView.isEnabled(for: targetBFolder, currentFolders: [dirA]))
        #expect(FolderOpenChoice.openInNewTab.isEnabled(for: targetAFolder, currentFolders: [dirA]))
        #expect(FolderOpenChoice.openInNewWindow.isEnabled(for: targetAFolder, currentFolders: [dirA]))
        #expect(FolderOpenChoice.replaceCurrentTab.isEnabled(for: targetAFolder, currentFolders: [dirA]))

        let targetAB = OpenTarget(folders: [dirA, dirB])!
        #expect(FolderOpenChoice.addToCurrentView.isEnabled(for: targetAB, currentFolders: [dirA]))
        #expect(!FolderOpenChoice.addToCurrentView.isEnabled(for: targetAB, currentFolders: [dirA, dirB]))
    }
}

@Suite struct GridSectionGeometryTests {
    @Test func sectionFramesHeadersAndCrossSectionNavigation() {
        let base = GridGeometry(itemSize: 100, width: 350, spacing: 6, inset: 8, trailingInset: 18)
        // usable = 350 - 8 - 18 + 6 = 330; 330 / 106 = 3 columns
        #expect(base.columns == 3)

        let dirA = URL(fileURLWithPath: "/shoot/a7c")
        let dirB = URL(fileURLWithPath: "/shoot/zv1")
        let inputs = [
            GridSectionGeometry.SectionInput(id: .folder(dirA), title: "a7c", path: dirA.path, itemRange: 0..<4),
            GridSectionGeometry.SectionInput(id: .folder(dirB), title: "zv1", path: dirB.path, itemRange: 4..<7),
        ]
        let layout = GridSectionGeometry(base: base, inputs: inputs)
        #expect(layout.sections.count == 2)
        #expect(layout.sections[0].rowCount == 2)
        #expect(layout.sections[1].rowCount == 1)

        let f0 = layout.frame(of: 0)
        let f3 = layout.frame(of: 3)
        let f4 = layout.frame(of: 4)
        #expect(f0.minY == layout.sections[0].itemsTopY)
        #expect(f3.minY == f0.minY + base.rowPitch)
        #expect(f4.minY == layout.sections[1].itemsTopY)
        #expect(layout.sections[1].headerFrame.minY == layout.sections[0].bottomY + GridSectionGeometry.sectionGap)

        let visibleHeaders = layout.headers(in: CGRect(x: 0, y: 0, width: 350, height: 1000))
        #expect(visibleHeaders.map(\.section.title) == ["a7c", "zv1"])
        let rangeAll = layout.visibleRange(offset: 0, height: 1000, count: 7)
        #expect(rangeAll == 0..<7)

        // Down from row 1 col 2 (index 3 is last in section 0 at col 0; row 0 col 2 is index 2 -> down lands on index 3, then down from index 3 crosses to index 4).
        #expect(layout.moved(from: 2, .down, count: 7) == 3)
        #expect(layout.moved(from: 3, .down, count: 7) == 4)
        #expect(layout.moved(from: 5, .up, count: 7) == 3) // col 1 in section 1 clamps to section 0's short last row (index 3)
        #expect(layout.moved(from: 4, .up, count: 7) == 3)
    }

    @Test func seededPropertyLayoutInvariants() {
        for seed in UInt64(1)...UInt64(64) {
            var rng = B27SeededRNG(seed: seed)
            let itemSize = GridGeometry.itemSizes[rng.int(in: 0..<GridGeometry.itemSizes.count)]
            let width = CGFloat(rng.int(in: 240..<1400))
            let base = GridGeometry.grid(itemSize: itemSize, width: width)

            let sectionCount = rng.int(in: 1..<8)
            var inputs: [GridSectionGeometry.SectionInput] = []
            var cursor = 0
            for s in 0..<sectionCount {
                let len = rng.int(in: 1..<18)
                let url = URL(fileURLWithPath: "/shoot/cam\(s)")
                inputs.append(.init(id: .folder(url), title: "cam\(s)", path: url.path, itemRange: cursor..<(cursor + len)))
                cursor += len
            }
            let total = cursor
            let geo = GridSectionGeometry(base: base, inputs: inputs)

            // 1. Frames never overlap headers or each other, and stay within contentHeight.
            let contentH = geo.contentHeight(count: total)
            var prevFrames: [CGRect] = geo.sections.map(\.headerFrame)
            for i in 0..<total {
                let frame = geo.frame(of: i)
                guard frame.maxY <= contentH + 0.001, frame.minY >= 0 else {
                    Issue.record("seed=\(seed) item \(i) frame \(frame) out of contentHeight \(contentH)")
                    return
                }
                for other in prevFrames where frame.intersects(other) {
                    Issue.record("seed=\(seed) item \(i) frame \(frame) overlaps \(other)")
                    return
                }
                prevFrames.append(frame)
            }

            // 2. visibleRange covers every item intersecting a random viewport slice.
            let sliceY = CGFloat(rng.int(in: 0..<max(Int(contentH), 1)))
            let sliceH = CGFloat(rng.int(in: 80..<700))
            let rect = CGRect(x: 0, y: sliceY, width: width, height: sliceH)
            let range = geo.indices(in: rect, count: total)
            for i in 0..<total {
                if geo.frame(of: i).intersects(rect), !range.contains(i) {
                    Issue.record("seed=\(seed) visibleRange \(range) missed intersecting item \(i) in \(rect)")
                    return
                }
            }

            // 3. All moves stay in bounds.
            let moves: [GridGeometry.Move] = [.left, .right, .up, .down]
            for i in 0..<total {
                for move in moves {
                    let target = geo.moved(from: i, move, count: total)
                    guard (0..<total).contains(target) else {
                        Issue.record("seed=\(seed) move \(move) from \(i) yielded out-of-bounds \(target)")
                        return
                    }
                }
            }
        }
    }
}
