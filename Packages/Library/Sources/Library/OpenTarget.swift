import Foundation

/// Resolves a list of dropped or Finder-opened URLs into folder targets and optional photo filenames to focus/select.
public struct OpenTarget: Sendable, Equatable {
    public let folders: [URL]
    public let focusedNames: [String]

    public var folder: URL { folders[0] }
    public var isPhotoLaunch: Bool { !focusedNames.isEmpty }

    public enum EntryKind: Sendable, Equatable {
        case folder
        case regularFile
        case other
    }

    public init(folder: URL, focusedNames: [String] = []) {
        self.folders = [folder]
        self.focusedNames = focusedNames
    }

    public init?(folders: [URL], focusedNames: [String] = []) {
        guard !folders.isEmpty else { return nil }
        self.folders = folders
        self.focusedNames = focusedNames
    }

    /// Classifies a URL on disk after resolving symlinks, treating non-package directories as `.folder`.
    public static func defaultClassify(_ url: URL) -> EntryKind {
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isRegularFileKey])
        if values?.isDirectory == true && values?.isPackage != true {
            return .folder
        }
        if values?.isRegularFile == true {
            return .regularFile
        }
        return .other
    }

    /// Resolves incoming URLs to folder targets (when any folder is present) or a parent-folder open focused on supported non-hidden photos.
    public static func resolve(_ urls: [URL], classify: (URL) -> EntryKind = defaultClassify) -> OpenTarget? {
        var folderURLs: [URL] = []
        var seenFolders = Set<URL>()
        for url in urls where url.isFileURL {
            if classify(url) == .folder {
                let standardized = url.standardizedFileURL
                let canonical = FolderSourceRegistry.canonicalURL(for: standardized)
                if seenFolders.insert(canonical).inserted {
                    folderURLs.append(standardized)
                }
            }
        }
        if !folderURLs.isEmpty {
            return OpenTarget(folders: folderURLs, focusedNames: [])
        }

        for (index, url) in urls.enumerated() where url.isFileURL {
            guard classify(url) == .regularFile else { continue }
            let name = url.lastPathComponent
            guard !name.hasPrefix("."),
                  PhotoFormat(pathExtension: url.pathExtension) != nil else { continue }
            let parent = url.deletingLastPathComponent().standardizedFileURL
            let canonicalParent = url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
            var names: [String] = []
            var seen = Set<String>()
            for candidate in urls[index...] where candidate.isFileURL {
                guard classify(candidate) == .regularFile else { continue }
                let candidateName = candidate.lastPathComponent
                guard !candidateName.hasPrefix("."),
                      PhotoFormat(pathExtension: candidate.pathExtension) != nil,
                      candidate.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == canonicalParent else {
                    continue
                }
                let lowered = candidateName.lowercased()
                if seen.insert(lowered).inserted {
                    names.append(candidateName)
                }
            }
            return OpenTarget(folder: parent, focusedNames: names)
        }
        return nil
    }

    /// Matches requested filenames against scanned photos (including RAW+JPEG companions), preserving order and deduplicating.
    public static func matchPhotos(_ names: [String], in photos: [Photo]) -> [URL] {
        var matched: [URL] = []
        var seen = Set<URL>()
        for name in names {
            let exact = photos.first { photo in
                photo.name == name
                    || photo.companion?.url.lastPathComponent == name
                    || photo.livePhotoVideo?.url.lastPathComponent == name
            }
            let found: Photo?
            if let exact {
                found = exact
            } else {
                let lowered = name.lowercased()
                found = photos.first { photo in
                    photo.name.lowercased() == lowered
                        || photo.companion?.url.lastPathComponent.lowercased() == lowered
                        || photo.livePhotoVideo?.url.lastPathComponent.lowercased() == lowered
                }
            }
            if let found, seen.insert(found.url).inserted {
                matched.append(found.url)
            }
        }
        return matched
    }
}

/// Explicit state machine coordinating cold-launch Finder/Service opens with session resume so Finder opens win.
public struct LaunchOpenRouter: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case unattached(queued: OpenTarget?)
        case awaitingFinishLaunch
        case openedExternally
        case resumedSession
        case idle
    }

    public enum Action: Sendable, Equatable {
        case open(OpenTarget)
        case resumeLastFolder
        case none
    }

    public private(set) var state: State = .unattached(queued: nil)

    public init() {}

    public mutating func receiveExternalOpen(_ target: OpenTarget) -> Action {
        switch state {
        case .unattached:
            state = .unattached(queued: target)
            return .none
        case .awaitingFinishLaunch, .openedExternally, .resumedSession, .idle:
            state = .openedExternally
            return .open(target)
        }
    }

    public mutating func attach() -> Action {
        switch state {
        case .unattached(queued: .some(let target)):
            state = .openedExternally
            return .open(target)
        case .unattached(queued: .none):
            state = .awaitingFinishLaunch
            return .none
        case .awaitingFinishLaunch, .openedExternally, .resumedSession, .idle:
            return .none
        }
    }

    public mutating func finishLaunch(shouldResumeSession: Bool) -> Action {
        guard state == .awaitingFinishLaunch else { return .none }
        if shouldResumeSession {
            state = .resumedSession
            return .resumeLastFolder
        }
        state = .idle
        return .none
    }
}

/// Explicit state machine tracking the single main `NSWindow` so `openWindow(id:)` is only called when closed.
public struct MainWindowLifecycle: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case unattached
        case open(fullScreen: Bool)
        case miniaturized
        case closed
    }

    public enum PresentAction: Sendable, Equatable {
        case awaitInitialWindow
        case focusExisting
        case deminiaturizeAndFocus
        case openNewWindow
    }

    public enum DockReopenAction: Sendable, Equatable {
        case useSystemDefault
        case focusExisting
        case openNewWindow
    }

    public private(set) var state: State = .unattached

    public init() {}

    public var isWindowOpen: Bool { state != .closed }

    public mutating func attach(isFullScreen: Bool, isMiniaturized: Bool) {
        state = isMiniaturized ? .miniaturized : .open(fullScreen: isFullScreen)
    }

    public mutating func didEnterFullScreen() {
        switch state {
        case .open, .miniaturized:
            state = .open(fullScreen: true)
        case .unattached, .closed:
            break
        }
    }

    public mutating func didExitFullScreen() {
        if case .open = state {
            state = .open(fullScreen: false)
        }
    }

    public mutating func didMiniaturize() {
        if case .open = state {
            state = .miniaturized
        }
    }

    public mutating func didDeminiaturize(isFullScreen: Bool) {
        if case .miniaturized = state {
            state = .open(fullScreen: isFullScreen)
        }
    }

    public mutating func willClose() {
        state = .closed
    }

    public func actionForPresent() -> PresentAction {
        switch state {
        case .unattached: .awaitInitialWindow
        case .open: .focusExisting
        case .miniaturized: .deminiaturizeAndFocus
        case .closed: .openNewWindow
        }
    }

    public func actionForDockReopen(hasVisibleWindows: Bool) -> DockReopenAction {
        switch state {
        case .unattached: .useSystemDefault
        case .open: hasVisibleWindows ? .useSystemDefault : .focusExisting
        case .miniaturized: .useSystemDefault
        case .closed: hasVisibleWindows ? .useSystemDefault : .openNewWindow
        }
    }
}
