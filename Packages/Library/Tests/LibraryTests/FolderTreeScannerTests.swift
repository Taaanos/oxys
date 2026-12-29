import Foundation
import Testing
@testable import Library

private struct TreeSeededRNG {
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

    mutating func bool() -> Bool {
        (next() & 1) == 1
    }
}

@Suite struct FolderTreeScannerTests {
    @Test func scansNestedStructurePrunesEmptyAndCountsRawVsNonRaw() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add("02026/a7c/photos/raw/DSC00001.ARW")
        try root.add("02026/a7c/photos/raw/DSC00002.ARW")
        try root.add("02026/a7c/photos/non-raw/DSC00003.JPG")
        try root.add("02026/zv1/photos/raw/DSC00004.ARW")
        try root.add("02026/zv1/photos/raw/DSC00005.JPEG")
        try root.add("02026/video/clip.mp4")
        try root.add("02026/docs/notes.txt")
        try FileManager.default.createDirectory(
            at: root.url.appendingPathComponent("02026/empty"),
            withIntermediateDirectories: true
        )

        let flatScan = try FolderScanner.scan(root.url)
        #expect(flatScan.photos.isEmpty)
        #expect(flatScan.subfolderHasPhotos)

        let result = try await FolderTreeScanner.scan(root: root.url)
        #expect(result.totalRawCount == 3)
        #expect(result.totalNonRawCount == 2)
        #expect(result.totalVideoCount == 1)
        #expect(result.totalPhotoCount == 5)
        #expect(result.totalMediaCount == 6)
        #expect(result.children.map(\.name) == ["02026"])

        let year = try #require(result.children.first)
        #expect(year.children?.map(\.name) == ["a7c", "video", "zv1"])
        #expect(year.totalRawCount == 3)
        #expect(year.totalNonRawCount == 2)
        #expect(year.totalVideoCount == 1)

        let videoFolder = try #require(year.children?[1])
        #expect(videoFolder.directVideoCount == 1)
        #expect(videoFolder.directPhotoCount == 0)

        let a7cPhotos = try #require(year.children?[0].children?.first)
        #expect(a7cPhotos.children?.map(\.name) == ["non-raw", "raw"])
        let a7cNonRaw = try #require(a7cPhotos.children?[0])
        #expect(a7cNonRaw.directRawCount == 0)
        #expect(a7cNonRaw.directNonRawCount == 1)
        let a7cRaw = try #require(a7cPhotos.children?[1])
        #expect(a7cRaw.directRawCount == 2)
        #expect(a7cRaw.directNonRawCount == 0)
        #expect(a7cRaw.children == nil)

        let zv1Root = try #require(year.children?[2])
        #expect(zv1Root.totalRawCount == 1)
        #expect(zv1Root.totalNonRawCount == 1)
    }

    @Test func skipsSymlinkLoopsAndSymlinkedFiles() async throws {
        let root = try TempFolder(); defer { root.remove() }
        let realRaw = try root.add("camera/raw/IMG_0001.ARW")
        let linkDir = root.url.appendingPathComponent("camera/loop")
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: root.url)
        let linkFile = root.url.appendingPathComponent("camera/linked.ARW")
        try FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: realRaw)

        let result = try await FolderTreeScanner.scan(root: root.url)
        #expect(result.totalRawCount == 1)
        #expect(result.totalNonRawCount == 0)
        let camera = try #require(result.children.first)
        #expect(camera.name == "camera")
        #expect(camera.directPhotoCount == 0)
        #expect(camera.children?.map(\.name) == ["raw"])
    }

    @Test func skipsHiddenFoldersAndAppleDoubleFiles() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add(".hidden/IMG_0001.ARW")
        try root.add("visible/._IMG_0001.ARW")
        try root.add("visible/.DS_Store")
        try root.add("visible/IMG_0002.RAF")

        let result = try await FolderTreeScanner.scan(root: root.url)
        #expect(result.children.map(\.name) == ["visible"])
        #expect(result.totalRawCount == 1)
        #expect(result.totalNonRawCount == 0)
    }

    @Test func respectsMaxDepthAndCancellation() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add("a/b/c/deep.ARW")
        try root.add("a/shallow.ARW")

        let shallow = try await FolderTreeScanner.scan(root: root.url, maxDepth: 1)
        #expect(shallow.totalRawCount == 1)
        #expect(shallow.children.first?.children == nil)
        #expect(!FolderTreeScanner.hasPhotoBearingSubfolder(in: root.url, maxDepth: 0))
        #expect(FolderTreeScanner.hasPhotoBearingSubfolder(in: root.url, maxDepth: 1))

        let cancelledTask = Task { () throws -> FolderTreeScanResult in
            try await FolderTreeScanner.scan(root: root.url)
        }
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTask.value
        }
    }

    @Test func scansMultipleRootsWithDirectAndNestedMedia() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add("DCIM/100MSDCF/DSC01327.ARW")
        try root.add("PRIVATE/M4ROOT/CLIP/C0091.MP4")
        try root.add("PRIVATE/M4ROOT/THMBNL/C0091T01.JPG")
        try root.add("AVF_INFO/AVIN0001.BNP")

        let dcim = root.url.appendingPathComponent("DCIM")
        let priv = root.url.appendingPathComponent("PRIVATE")
        let avf = root.url.appendingPathComponent("AVF_INFO")
        let result = try await FolderTreeScanner.scan(roots: [dcim, priv, avf])

        #expect(result.children.map(\.name) == ["DCIM", "PRIVATE"])
        #expect(result.totalRawCount == 1)
        #expect(result.totalNonRawCount == 1)
        #expect(result.totalVideoCount == 1)

        let state = FolderTreeSelectorState()
        let selected = state.selectedFolders(in: result.children)
        #expect(selected.map(\.lastPathComponent) == ["100MSDCF", "CLIP", "THMBNL"])
    }
}

@Suite struct FolderTreeSelectorStateTests {
    private func sampleTree() -> [FolderTreeNode] {
        let a7cRaw = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/a7c/photos/raw"),
            directRawCount: 120,
            directNonRawCount: 0
        )
        let a7cNonRaw = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/a7c/photos/non-raw"),
            directRawCount: 0,
            directNonRawCount: 25
        )
        let a7cPhotos = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/a7c/photos"),
            directRawCount: 0,
            directNonRawCount: 0,
            children: [a7cNonRaw, a7cRaw]
        )
        let a7c = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/a7c"),
            directRawCount: 0,
            directNonRawCount: 0,
            children: [a7cPhotos]
        )
        let zv1Raw = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/zv1/photos/raw"),
            directRawCount: 80,
            directNonRawCount: 10,
            directVideoCount: 3
        )
        let zv1Photos = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/zv1/photos"),
            directRawCount: 0,
            directNonRawCount: 0,
            children: [zv1Raw]
        )
        let zv1 = FolderTreeNode(
            url: URL(fileURLWithPath: "/shoot/2026/zv1"),
            directRawCount: 0,
            directNonRawCount: 0,
            children: [zv1Photos]
        )
        return [
            FolderTreeNode(
                url: URL(fileURLWithPath: "/shoot/2026"),
                directRawCount: 0,
                directNonRawCount: 0,
                children: [a7c, zv1]
            )
        ]
    }

    @Test func triStateTogglesAndRawOnlyAndSearchQueriesWork() {
        let tree = sampleTree()
        var selector = FolderTreeSelectorState()

        let year = tree[0]
        let a7c = year.children![0]
        let a7cNonRaw = a7c.children![0].children![0]
        let a7cRaw = a7c.children![0].children![1]
        let zv1Raw = year.children![1].children![0].children![0]

        #expect(selector.checkState(for: year) == .checked)
        #expect(selector.selectedFolders(in: tree) == [a7cNonRaw.url, a7cRaw.url, zv1Raw.url])

        selector.toggle(a7cNonRaw)
        #expect(selector.checkState(for: a7cNonRaw) == .unchecked)
        #expect(selector.checkState(for: a7c) == .mixed)
        #expect(selector.checkState(for: year) == .mixed)
        #expect(selector.selectedFolders(in: tree) == [a7cRaw.url, zv1Raw.url])

        selector.toggle(a7c)
        #expect(selector.checkState(for: a7c) == .checked)
        #expect(selector.checkState(for: a7cNonRaw) == .checked)
        #expect(selector.checkState(for: year) == .checked)

        selector.toggle(a7c)
        #expect(selector.checkState(for: a7c) == .unchecked)
        #expect(selector.checkState(for: year) == .mixed)

        selector.selectAll(in: tree)
        selector.rawOnly = true
        let rawFiltered = selector.filteredNodes(from: tree)
        #expect(selector.selectedFolders(in: rawFiltered) == [a7cRaw.url, zv1Raw.url])
        let counts = selector.selectedCounts(in: rawFiltered)
        #expect(counts == (folders: 2, raw: 200, nonRaw: 0, video: 0))

        selector.rawOnly = false
        selector.searchQuery = "a7c -non-raw"
        let queryFiltered = selector.filteredNodes(from: tree)
        #expect(selector.selectedFolders(in: queryFiltered) == [a7cRaw.url])
    }

    @Test func seededPropertySelectorInvariants() {
        let names = ["a7c", "zv1", "raw", "non-raw", "selects", "day1", "day2"]
        for seed in UInt64(1)...UInt64(64) {
            var rng = TreeSeededRNG(seed: seed)
            func buildTree(prefix: String, depth: Int) -> [FolderTreeNode] {
                let count = rng.int(in: 1..<4)
                var nodes: [FolderTreeNode] = []
                for idx in 0..<count {
                    let name = "\(names[rng.int(in: 0..<names.count)])-\(idx)"
                    let path = "\(prefix)/\(name)"
                    let children = depth < 2 ? buildTree(prefix: path, depth: depth + 1) : []
                    let directRaw = (children.isEmpty || rng.bool()) ? rng.int(in: 0..<25) : 0
                    let directNonRaw = (children.isEmpty || rng.bool()) ? rng.int(in: 0..<15) : 0
                    let directVideo = (children.isEmpty || rng.bool()) ? rng.int(in: 0..<10) : 0
                    if directRaw + directNonRaw + directVideo > 0 || !children.isEmpty {
                        nodes.append(
                            FolderTreeNode(
                                url: URL(fileURLWithPath: path),
                                name: name,
                                directRawCount: directRaw,
                                directNonRawCount: directNonRaw,
                                directVideoCount: directVideo,
                                children: children
                            )
                        )
                    }
                }
                return nodes
            }

            let roots = buildTree(prefix: "/shoot", depth: 0)
            var selector = FolderTreeSelectorState()

            for step in 0..<15 {
                if step % 4 == 0 {
                    selector.rawOnly.toggle()
                }
                if step % 5 == 0 {
                    selector.searchQuery = rng.bool() ? "-non-raw" : ""
                }
                let visible = selector.filteredNodes(from: roots)
                var allNodes: [FolderTreeNode] = []
                func collect(_ list: [FolderTreeNode]) {
                    for node in list {
                        allNodes.append(node)
                        if let children = node.children { collect(children) }
                    }
                }
                collect(visible)
                if !allNodes.isEmpty {
                    let target = allNodes[rng.int(in: 0..<allNodes.count)]
                    let before = selector.checkState(for: target)
                    selector.toggle(target)
                    let after = selector.checkState(for: target)
                    if !selector.selectableURLs(in: target).isEmpty {
                        let expectedAfter: FolderCheckState = before == .checked ? .unchecked : .checked
                        if after != expectedAfter {
                            Issue.record("failing seed: \(seed) toggle expected \(expectedAfter), got \(after)")
                            return
                        }
                    }
                }

                let selected = selector.selectedFolders(in: visible)
                let visibleMap = Dictionary(uniqueKeysWithValues: allNodes.map { ($0.url, $0) })
                var sumRaw = 0
                var sumNonRaw = 0
                var sumVideo = 0
                for url in selected {
                    guard let node = visibleMap[url], node.directCount(rawOnly: selector.rawOnly) > 0 else {
                        Issue.record("failing seed: \(seed) selected invalid node \(url.path)")
                        return
                    }
                    sumRaw += node.directRawCount
                    sumNonRaw += selector.rawOnly ? 0 : node.directNonRawCount
                    sumVideo += selector.rawOnly ? 0 : node.directVideoCount
                }
                let counts = selector.selectedCounts(in: visible)
                if counts != (folders: selected.count, raw: sumRaw, nonRaw: sumNonRaw, video: sumVideo) {
                    Issue.record("failing seed: \(seed) count mismatch \(counts) vs \((selected.count, sumRaw, sumNonRaw, sumVideo))")
                    return
                }
            }
        }
    }
}

@Suite @MainActor struct FolderModelSubfolderTriggerTests {
    @Test func notifiesWhenFolderHasZeroDirectPhotosAndPhotoBearingSubfolders() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add("2026/02026/a7c/photos/raw/IMG_1.ARW")

        let model = FolderModel()
        var triggeredURLs: [URL] = []
        model.onEmptyWithSubfolders = { triggeredURLs.append(contentsOf: $0) }

        model.open(root.url)
        for _ in 0..<500 where model.content == .opening(root.url) {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.content == .empty(hasSubfolderPhotos: true))
        #expect(triggeredURLs == [root.url])
    }

    @Test func notifiesWithAllFoldersWhenMultipleEmptyFoldersHaveSubfolders() async throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add("DCIM/100MSDCF/DSC00001.ARW")
        try root.add("PRIVATE/M4ROOT/CLIP/C0001.MP4")

        let dcim = root.url.appendingPathComponent("DCIM")
        let priv = root.url.appendingPathComponent("PRIVATE")
        let model = FolderModel()
        var triggered: [[URL]] = []
        model.onEmptyWithSubfolders = { triggered.append($0) }

        model.open([dcim, priv])
        for _ in 0..<500 where model.content == .opening(dcim) {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.content == .empty(hasSubfolderPhotos: true))
        #expect(triggered == [[dcim, priv]])
    }

    @Test func needsSubfolderSelectorHandlesDirectNestedMixedAndEmptyFolders() throws {
        let root = try TempFolder(); defer { root.remove() }
        try root.add("direct/IMG_1.ARW")
        try root.add("nested/sub/IMG_2.ARW")
        try root.add("empty/notes.txt")

        let direct = root.url.appendingPathComponent("direct")
        let nested = root.url.appendingPathComponent("nested")
        let empty = root.url.appendingPathComponent("empty")

        #expect(!FolderTreeScanner.needsSubfolderSelector(for: [direct]))
        #expect(!FolderTreeScanner.needsSubfolderSelector(for: [empty]))
        #expect(FolderTreeScanner.needsSubfolderSelector(for: [nested]))
        #expect(FolderTreeScanner.needsSubfolderSelector(for: [direct, nested]))
        #expect(!FolderTreeScanner.needsSubfolderSelector(for: [direct, empty]))
    }
}
