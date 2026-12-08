import Foundation

/// User choice when dropping a folder onto an open window or opening one from Finder.
public enum FolderOpenChoice: String, Sendable, CaseIterable, Equatable {
    case openInNewTab
    case openInNewWindow
    case addToCurrentView
    case replaceCurrentTab

    public var title: String {
        switch self {
        case .openInNewTab: "Open in New Tab"
        case .openInNewWindow: "Open in New Window"
        case .addToCurrentView: "Add to Current View"
        case .replaceCurrentTab: "Replace Current Tab"
        }
    }

    public var symbol: String {
        switch self {
        case .openInNewTab: "plus.rectangle.on.folder"
        case .openInNewWindow: "macwindow.badge.plus"
        case .addToCurrentView: "folder.badge.plus"
        case .replaceCurrentTab: "arrow.triangle.2.circlepath"
        }
    }

    /// Whether this choice can run for `target` given the folders already open in the active view.
    public func isEnabled(for target: OpenTarget, currentFolders: [URL]) -> Bool {
        switch self {
        case .openInNewTab, .openInNewWindow, .replaceCurrentTab:
            return true
        case .addToCurrentView:
            let openCanonicals = Set(currentFolders.map(FolderSourceRegistry.canonicalURL(for:)))
            return target.folders.contains { !openCanonicals.contains(FolderSourceRegistry.canonicalURL(for: $0)) }
        }
    }

    /// Returns true when the active window already has content and needs the 4-action choice popover.
    public static func shouldPrompt(target: OpenTarget, currentFolders: [URL], hasOpenContent: Bool) -> Bool {
        guard hasOpenContent, !currentFolders.isEmpty else { return false }
        if target.isPhotoLaunch,
           target.folders.count == 1,
           currentFolders.count == 1,
           FolderSourceRegistry.canonicalURL(for: currentFolders[0]) == FolderSourceRegistry.canonicalURL(for: target.folder) {
            return false
        }
        return true
    }
}
