import Foundation

/// Pure planner for merging open tabs into one view and separating a merged view back into tabs.
public enum TabMergePlanner {
    /// Snapshot of an open window or tab used for merge planning.
    public struct SessionSnapshot: Sendable, Equatable {
        public let id: UUID
        public let folders: [URL]

        public init(id: UUID, folders: [URL]) {
            self.id = id
            self.folders = folders
        }
    }

    /// Result of merging two or more open sessions into the active tab.
    public struct MergePlan: Sendable, Equatable {
        public let mergedFolders: [URL]
        public let closeSessionIDs: [UUID]

        public init(mergedFolders: [URL], closeSessionIDs: [UUID]) {
            self.mergedFolders = mergedFolders
            self.closeSessionIDs = closeSessionIDs
        }
    }

    /// Plans combining photo-bearing sessions into `activeID` and closing the remaining merged sessions.
    public static func planMerge(sessions: [SessionSnapshot], activeID: UUID) -> MergePlan? {
        let nonEmpty = sessions.filter { !$0.folders.isEmpty }
        guard nonEmpty.count >= 2 else { return nil }

        var seenCanonical = Set<URL>()
        var mergedFolders: [URL] = []
        for session in nonEmpty {
            for url in session.folders {
                let canonical = FolderSourceRegistry.canonicalURL(for: url)
                if seenCanonical.insert(canonical).inserted {
                    mergedFolders.append(url)
                }
            }
        }
        guard mergedFolders.count >= 2 else { return nil }

        let closeSessionIDs = nonEmpty.map(\.id).filter { $0 != activeID }
        return MergePlan(mergedFolders: mergedFolders, closeSessionIDs: closeSessionIDs)
    }

    /// Plans separating a merged folder list into one kept folder and additional folders for new tabs.
    public static func planSeparate(folders: [URL]) -> (keep: URL, openInNewTabs: [URL])? {
        var seenCanonical = Set<URL>()
        var unique: [URL] = []
        for url in folders {
            let canonical = FolderSourceRegistry.canonicalURL(for: url)
            if seenCanonical.insert(canonical).inserted {
                unique.append(url)
            }
        }
        guard unique.count >= 2 else { return nil }
        return (unique[0], Array(unique.dropFirst()))
    }
}
