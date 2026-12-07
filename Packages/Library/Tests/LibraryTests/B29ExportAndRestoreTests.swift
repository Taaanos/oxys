import Containers
import Foundation
import Synchronization
import Testing
@testable import Library

private func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
private func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]) }

private func syntheticJPEG(width: Int, height: Int, markerByte: UInt8) -> Data {
    var d = Data([0xFF, 0xD8])
    d += Data([0xFF, 0xC0, 0, 11, 8, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF), 1, 1, 0x11, 0])
    d += Data([0xFF, 0xDA, 0, 8, 1, 1, 0, 0, 63, 0, markerByte, 0x34, 0xFF, 0xD9])
    return d
}

private func syntheticRAW(orientation: UInt16 = 1, preview: Data) -> Data {
    var d = Data("II".utf8) + Data([42, 0, 8, 0, 0, 0])
    let ifd1Offset: UInt32 = 26
    d += le16(1) + le16(0x0112) + le16(3) + le32(1) + le16(orientation) + Data([0, 0]) + le32(ifd1Offset)
    let previewOffset = ifd1Offset + 30
    d += le16(2) + le16(0x0201) + le16(4) + le32(1) + le32(previewOffset) + le16(0x0202) + le16(4) + le32(1) + le32(UInt32(preview.count)) + le32(0)
    d += preview
    return d
}

@Suite struct B29ExportLayoutTests {
    private func scratchRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("b29-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func mirroredDestinationsDisambiguateIdenticalLeafFolders() {
        let a7cDir = URL(fileURLWithPath: "/shoot/2026/02026/a7c/photos/raw", isDirectory: true)
        let zv1Dir = URL(fileURLWithPath: "/shoot/2026/02026/zv1/photos/raw", isDirectory: true)
        let srcA = a7cDir.appendingPathComponent("IMG_0001.ARW")
        let srcB = zv1Dir.appendingPathComponent("IMG_0001.ARW")
        let exportRoot = URL(fileURLWithPath: "/exports/event", isDirectory: true)

        let mirrored = ExportDestinationPlanner.destinations(
            for: [srcA, srcB],
            under: exportRoot,
            layout: .mirrorSourceFolders,
            sessionFolders: [a7cDir, zv1Dir]
        )
        #expect(mirrored[srcA]?.standardizedFileURL == exportRoot.appendingPathComponent("a7c", isDirectory: true).standardizedFileURL)
        #expect(mirrored[srcB]?.standardizedFileURL == exportRoot.appendingPathComponent("zv1", isDirectory: true).standardizedFileURL)

        let flat = ExportDestinationPlanner.destinations(
            for: [srcA, srcB],
            under: exportRoot,
            layout: .singleFolder,
            sessionFolders: [a7cDir, zv1Dir]
        )
        #expect(flat[srcA]?.standardizedFileURL == exportRoot.standardizedFileURL)
        #expect(flat[srcB]?.standardizedFileURL == exportRoot.standardizedFileURL)
    }

    @Test func partialSelectionUsesSessionFoldersForDisambiguationAndMultiSegmentPaths() {
        let dir1 = URL(fileURLWithPath: "/shoot/2025/a7c/raw", isDirectory: true)
        let dir2 = URL(fileURLWithPath: "/shoot/2026/zv1/raw", isDirectory: true)
        let onlyFromDir1 = dir1.appendingPathComponent("A.ARW")
        let exportRoot = URL(fileURLWithPath: "/exports", isDirectory: true)

        let map = ExportDestinationPlanner.destinations(
            for: [onlyFromDir1],
            under: exportRoot,
            layout: .mirrorSourceFolders,
            sessionFolders: [dir1, dir2]
        )
        let expected = exportRoot
            .appendingPathComponent("2025", isDirectory: true)
            .appendingPathComponent("a7c", isDirectory: true)
        #expect(map[onlyFromDir1]?.standardizedFileURL == expected.standardizedFileURL)
    }

    @Test func caseInsensitiveFolderNameCollisionsGetDistinctSuffixes() {
        let upper = URL(fileURLWithPath: "/shoot/Cam/raw", isDirectory: true)
        let lower = URL(fileURLWithPath: "/shoot/cam/raw", isDirectory: true)
        let s1 = upper.appendingPathComponent("1.ARW")
        let s2 = lower.appendingPathComponent("2.ARW")

        let components = ExportDestinationPlanner.relativeSubfolderComponents(for: [s1, s2], sessionFolders: [upper, lower])
        let first = components[upper]
        let second = components[lower]
        #expect(first == ["Cam"])
        #expect(second == ["cam-2"])
    }

    @Test func conflictDetectionProtectsBothRootAndMirroredDestinations() throws {
        let root = try scratchRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let a7c = root.appendingPathComponent("a7c", isDirectory: true)
        let zv1 = root.appendingPathComponent("zv1", isDirectory: true)
        try FileManager.default.createDirectory(at: a7c, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zv1, withIntermediateDirectories: true)
        let s1 = a7c.appendingPathComponent("A.ARW")
        let s2 = zv1.appendingPathComponent("B.ARW")

        #expect(ExportDestinationPlanner.conflictsWithSourceFolder(chosenRoot: a7c, sources: [s1, s2], layout: .singleFolder, sessionFolders: [a7c, zv1]))
        #expect(!ExportDestinationPlanner.conflictsWithSourceFolder(chosenRoot: root, sources: [s1, s2], layout: .singleFolder, sessionFolders: [a7c, zv1]))
        #expect(ExportDestinationPlanner.conflictsWithSourceFolder(chosenRoot: root, sources: [s1, s2], layout: .mirrorSourceFolders, sessionFolders: [a7c, zv1]))
    }

    @Test func embeddedExtractorMirrorsSubfoldersWithoutFilenameCollision() throws {
        let root = try scratchRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let a7cRaw = root.appendingPathComponent("2026/a7c/photos/raw", isDirectory: true)
        let zv1Raw = root.appendingPathComponent("2026/zv1/photos/raw", isDirectory: true)
        let outMirrored = root.appendingPathComponent("out-mirrored", isDirectory: true)
        let outFlat = root.appendingPathComponent("out-flat", isDirectory: true)
        try FileManager.default.createDirectory(at: a7cRaw, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zv1Raw, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outMirrored, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outFlat, withIntermediateDirectories: true)

        let srcA = a7cRaw.appendingPathComponent("IMG_0001.ARW")
        let srcB = zv1Raw.appendingPathComponent("IMG_0001.ARW")
        let jpegA = syntheticJPEG(width: 160, height: 120, markerByte: 0x11)
        let jpegB = syntheticJPEG(width: 160, height: 120, markerByte: 0x22)
        try syntheticRAW(preview: jpegA).write(to: srcA)
        try syntheticRAW(preview: jpegB).write(to: srcB)

        let mirroredSummary = EmbeddedJPEGExtractor.run(
            [srcA, srcB],
            into: outMirrored,
            exactBytes: true,
            layout: .mirrorSourceFolders,
            sessionFolders: [a7cRaw, zv1Raw]
        )
        #expect(mirroredSummary.written == 2)
        #expect(mirroredSummary.renamed.isEmpty)
        let writtenA = outMirrored.appendingPathComponent("a7c/IMG_0001.jpg")
        let writtenB = outMirrored.appendingPathComponent("zv1/IMG_0001.jpg")
        #expect(try Data(contentsOf: writtenA) == jpegA)
        #expect(try Data(contentsOf: writtenB) == jpegB)

        let flatSummary = EmbeddedJPEGExtractor.run(
            [srcA, srcB],
            into: outFlat,
            exactBytes: true,
            layout: .singleFolder,
            sessionFolders: [a7cRaw, zv1Raw]
        )
        #expect(flatSummary.written == 2)
        #expect(flatSummary.renamed.count == 1)
        #expect(FileManager.default.fileExists(atPath: outFlat.appendingPathComponent("IMG_0001.jpg").path))
        #expect(FileManager.default.fileExists(atPath: outFlat.appendingPathComponent("IMG_0001-1.jpg").path))
    }
}

@Suite struct B29LaunchRestoreTests {
    private func scratchStore(now: @escaping @Sendable () -> Date = { Date() }) -> (SessionStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b29-sessions-\(UUID().uuidString)")
        return (SessionStore(directory: dir, now: now), dir)
    }

    @Test func classifierResumesSingleFolderAutomaticallyAndPromptsForMultiFolderSessions() {
        let f1 = FolderIdentity(path: "/photos/a7c")
        let f2 = FolderIdentity(path: "/photos/zv1")
        let f3 = FolderIdentity(path: "/photos/extra")
        let existing: Set<String> = [f1.path, f2.path, f3.path]

        #expect(LaunchRestoreClassifier.classify(nil, exists: { existing.contains($0) }) == .none)

        let single = WorkspaceSession(windows: [SavedWindow(tabs: [SavedTab(folders: [f1], isSelected: true)])])
        #expect(LaunchRestoreClassifier.classify(single, exists: { existing.contains($0) })
            == .automaticSingleFolder(URL(fileURLWithPath: f1.path, isDirectory: true)))

        let multiTab = WorkspaceSession(windows: [
            SavedWindow(tabs: [
                SavedTab(folders: [f1], isSelected: true),
                SavedTab(folders: [f2], isSelected: false),
            ])
        ])
        if case .prompt(let filtered, let count) = LaunchRestoreClassifier.classify(multiTab, exists: { existing.contains($0) }) {
            #expect(count == 2)
            #expect(filtered.tabCount == 2)
        } else {
            Issue.record("Expected prompt for multi-tab session")
        }

        let multiWindowShared = WorkspaceSession(windows: [
            SavedWindow(tabs: [SavedTab(folders: [f1, f2], isSelected: true)]),
            SavedWindow(tabs: [SavedTab(folders: [f2, f3], isSelected: true)]),
        ])
        if case .prompt(let filtered, let count) = LaunchRestoreClassifier.classify(multiWindowShared, exists: { existing.contains($0) }) {
            #expect(count == 3)
            #expect(filtered.windows.count == 2)
            #expect(filtered.hasMergedTab)
        } else {
            Issue.record("Expected prompt for multi-window merged session")
        }

        let mergedSingleTab = WorkspaceSession(windows: [
            SavedWindow(tabs: [SavedTab(folders: [f1, f2], isSelected: true)])
        ])
        if case .prompt(_, let count) = LaunchRestoreClassifier.classify(mergedSingleTab, exists: { existing.contains($0) }) {
            #expect(count == 2)
        } else {
            Issue.record("Expected prompt for merged tab session")
        }
    }

    @Test func missingFoldersFilterDownCleanly() {
        let f1 = FolderIdentity(path: "/photos/present")
        let f2 = FolderIdentity(path: "/photos/missing")
        let multi = WorkspaceSession(windows: [
            SavedWindow(tabs: [
                SavedTab(folders: [f2], isSelected: true),
                SavedTab(folders: [f1], isSelected: false),
            ])
        ])

        let degraded = LaunchRestoreClassifier.classify(multi, exists: { $0 == f1.path })
        #expect(degraded == .automaticSingleFolder(URL(fileURLWithPath: f1.path, isDirectory: true)))

        let gone = LaunchRestoreClassifier.classify(multi, exists: { _ in false })
        #expect(gone == .none)
    }

    @Test func sessionStorePersistsClearsAndFallsBackToLegacyLastFolder() throws {
        let clock = Mutex(Date(timeIntervalSince1970: 2_000_000))
        let (store, dir) = scratchStore(now: { clock.withLock { $0 } })
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderA = try TempFolder(); defer { folderA.remove() }
        let folderB = try TempFolder(); defer { folderB.remove() }

        // Legacy fallback when workspace-session.json is absent.
        store.setLastFolder(FolderIdentity(folderA.url))
        #expect(store.launchRestorePlan() == .automaticSingleFolder(URL(fileURLWithPath: folderA.url.standardizedFileURL.path, isDirectory: true)))

        // Multi-folder workspace persists and triggers prompt.
        let workspace = WorkspaceSession(
            windows: [
                SavedWindow(tabs: [
                    SavedTab(folders: [FolderIdentity(folderA.url)], isSelected: false),
                    SavedTab(folders: [FolderIdentity(folderB.url)], isSelected: true),
                ])
            ],
            savedAt: clock.withLock { $0 }
        )
        #expect(store.saveWorkspace(workspace))
        if case .prompt(let loaded, let count) = store.launchRestorePlan() {
            #expect(count == 2)
            #expect(loaded.tabCount == 2)
        } else {
            Issue.record("Expected prompt from saved workspace")
        }

        // Start Fresh clears both workspace and legacy last-folder.
        store.clearWorkspace()
        #expect(store.loadWorkspace() == nil)
        #expect(store.launchRestorePlan() == .none)

        // Expired workspace is ignored.
        #expect(store.saveWorkspace(workspace))
        clock.withLock { $0 += SessionStore.maxAge + 10 }
        #expect(store.loadWorkspace() == nil)
    }
}
