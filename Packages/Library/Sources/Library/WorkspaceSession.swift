import Foundation

/// One saved tab in a window, holding one folder or a merged set of folders (B-29).
public struct SavedTab: Sendable, Equatable, Codable {
    public var folders: [FolderIdentity]
    public var isSelected: Bool

    public init(folders: [FolderIdentity], isSelected: Bool = false) {
        self.folders = folders
        self.isSelected = isSelected
    }
}

/// One saved window holding an ordered list of tabs (B-29).
public struct SavedWindow: Sendable, Equatable, Codable {
    public var tabs: [SavedTab]

    public init(tabs: [SavedTab]) {
        self.tabs = tabs
    }
}

/// Persisted multi-window, multi-tab workspace snapshot in Application Support (B-29).
public struct WorkspaceSession: Sendable, Equatable, Codable {
    public static let currentVersion = 1

    public var version: Int
    public var savedAt: Date
    public var windows: [SavedWindow]

    public init(
        windows: [SavedWindow],
        savedAt: Date = Date(),
        version: Int = WorkspaceSession.currentVersion
    ) {
        self.version = version
        self.savedAt = savedAt
        self.windows = windows
    }

    public var tabCount: Int {
        windows.reduce(0) { $0 + $1.tabs.count }
    }

    public var hasMergedTab: Bool {
        windows.contains { window in
            window.tabs.contains { $0.folders.count >= 2 }
        }
    }

    public var uniqueFolderCount: Int {
        var seen = Set<String>()
        for window in windows {
            for tab in window.tabs {
                for folder in tab.folders {
                    seen.insert(URL(fileURLWithPath: folder.path, isDirectory: true).standardizedFileURL.path)
                }
            }
        }
        return seen.count
    }

    public static func defaultFolderExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Drops missing folders, empty tabs, and empty windows while preserving one selected tab per window.
    public func filteringExisting(exists: (String) -> Bool = Self.defaultFolderExists) -> WorkspaceSession {
        var keptWindows: [SavedWindow] = []
        for window in windows {
            var keptTabs: [SavedTab] = []
            for tab in window.tabs {
                var seenPaths = Set<String>()
                var keptFolders: [FolderIdentity] = []
                for folder in tab.folders {
                    let normalized = URL(fileURLWithPath: folder.path, isDirectory: true).standardizedFileURL.path
                    guard exists(folder.path), seenPaths.insert(normalized).inserted else { continue }
                    keptFolders.append(folder)
                }
                if !keptFolders.isEmpty {
                    keptTabs.append(SavedTab(folders: keptFolders, isSelected: tab.isSelected))
                }
            }
            guard !keptTabs.isEmpty else { continue }
            var foundSelected = false
            for index in keptTabs.indices {
                if keptTabs[index].isSelected && !foundSelected {
                    foundSelected = true
                } else {
                    keptTabs[index].isSelected = false
                }
            }
            if !foundSelected {
                keptTabs[0].isSelected = true
            }
            keptWindows.append(SavedWindow(tabs: keptTabs))
        }
        return WorkspaceSession(windows: keptWindows, savedAt: savedAt, version: version)
    }

    public func sameContent(as other: WorkspaceSession) -> Bool {
        var copy = other
        copy.savedAt = savedAt
        return copy == self
    }
}

/// How the app should resume a previous session on launch (B-29).
public enum LaunchRestorePlan: Sendable, Equatable {
    case none
    case automaticSingleFolder(URL)
    case prompt(WorkspaceSession, folderCount: Int)
}

/// Classifies a saved workspace into automatic single-folder resume or a user prompt (B-29).
public enum LaunchRestoreClassifier {
    public static func classify(
        _ workspace: WorkspaceSession?,
        exists: (String) -> Bool = WorkspaceSession.defaultFolderExists
    ) -> LaunchRestorePlan {
        guard let workspace else { return .none }
        let filtered = workspace.filteringExisting(exists: exists)
        guard !filtered.windows.isEmpty else { return .none }
        if filtered.windows.count == 1,
           filtered.windows[0].tabs.count == 1,
           filtered.windows[0].tabs[0].folders.count == 1,
           let only = filtered.windows[0].tabs[0].folders.first {
            return .automaticSingleFolder(URL(fileURLWithPath: only.path, isDirectory: true))
        }
        return .prompt(filtered, folderCount: filtered.uniqueFolderCount)
    }
}
