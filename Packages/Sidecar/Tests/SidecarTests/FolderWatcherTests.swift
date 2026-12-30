import CoreServices
import Foundation
import Testing
@testable import Sidecar

@Suite struct FolderWatcherTests {
    @Test func parseBatchFiltersSubfoldersDeduplicatesAndDetectsRescanFlags() {
        let root = "/tmp/oxys-watch"
        let batch = FolderWatcher.parseBatch(
            folderPath: root,
            paths: [
                "\(root)/a.ARW",
                "\(root)/sub/b.ARW",
                "\(root)/a.ARW",
                "\(root)/c.jpg",
            ],
            flags: [
                UInt32(kFSEventStreamEventFlagItemCreated),
                UInt32(kFSEventStreamEventFlagItemCreated),
                UInt32(kFSEventStreamEventFlagItemModified),
                UInt32(kFSEventStreamEventFlagUserDropped),
            ]
        )
        #expect(batch.changedNames == ["a.ARW", "c.jpg"])
        #expect(batch.requiresRescan)

        let clean = FolderWatcher.parseBatch(
            folderPath: root,
            paths: ["\(root)/sub/only-sub.ARW"],
            flags: [UInt32(kFSEventStreamEventFlagKernelDropped)]
        )
        #expect(clean.changedNames.isEmpty)
        #expect(clean.requiresRescan)

        let mustScan = FolderWatcher.parseBatch(
            folderPath: root,
            paths: ["\(root)/d.ARW"],
            flags: [UInt32(kFSEventStreamEventFlagMustScanSubDirs)]
        )
        #expect(mustScan.changedNames == ["d.ARW"])
        #expect(mustScan.requiresRescan)

        let normal = FolderWatcher.parseBatch(
            folderPath: root,
            paths: ["\(root)/e.ARW"],
            flags: [UInt32(kFSEventStreamEventFlagItemCreated)]
        )
        #expect(normal.changedNames == ["e.ARW"])
        #expect(!normal.requiresRescan)
    }

    @Test func liveBatchHandlerReceivesNewFileInFolder() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-watch-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var seen = Set<String>()
            func add(_ names: [String]) { lock.withLock { seen.formUnion(names) } }
            func contains(_ name: String) -> Bool { lock.withLock { seen.contains(name) } }
        }
        // SAFETY: `seen` is guarded by `lock`.
        let collector = Collector()
        let watcher = FolderWatcher(folder: dir, latency: 0.05) { batch in
            collector.add(batch.changedNames)
        }
        defer { watcher.stop() }

        let file = dir.appendingPathComponent("incoming.ARW")
        try Data("bytes".utf8).write(to: file)

        let deadline = ContinuousClock.now + .seconds(5)
        while !collector.contains("incoming.ARW"), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(collector.contains("incoming.ARW"))
    }
}
