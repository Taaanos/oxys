import Diagnostics
import Foundation

/// A directory node discovered by `FolderTreeScanner`, holding direct and subtree media counts.
public struct FolderTreeNode: Sendable, Identifiable, Equatable, Hashable {
    public let id: URL
    public let url: URL
    public let name: String
    public let directRawCount: Int
    public let directNonRawCount: Int
    public let directVideoCount: Int
    public let totalRawCount: Int
    public let totalNonRawCount: Int
    public let totalVideoCount: Int
    /// Media-bearing child folders, or `nil` when leaf-only (required by SwiftUI `OutlineGroup`).
    public let children: [FolderTreeNode]?

    public init(
        url: URL,
        name: String? = nil,
        directRawCount: Int,
        directNonRawCount: Int,
        directVideoCount: Int = 0,
        totalRawCount: Int? = nil,
        totalNonRawCount: Int? = nil,
        totalVideoCount: Int? = nil,
        children: [FolderTreeNode]? = nil
    ) {
        let standardized = url.standardizedFileURL
        self.id = standardized
        self.url = standardized
        self.name = name ?? standardized.lastPathComponent
        self.directRawCount = directRawCount
        self.directNonRawCount = directNonRawCount
        self.directVideoCount = directVideoCount
        let childRaw = children?.reduce(0) { $0 + $1.totalRawCount } ?? 0
        let childNonRaw = children?.reduce(0) { $0 + $1.totalNonRawCount } ?? 0
        let childVideo = children?.reduce(0) { $0 + $1.totalVideoCount } ?? 0
        self.totalRawCount = totalRawCount ?? (directRawCount + childRaw)
        self.totalNonRawCount = totalNonRawCount ?? (directNonRawCount + childNonRaw)
        self.totalVideoCount = totalVideoCount ?? (directVideoCount + childVideo)
        self.children = (children?.isEmpty == false) ? children : nil
    }

    public var directPhotoCount: Int { directRawCount + directNonRawCount }
    public var totalPhotoCount: Int { totalRawCount + totalNonRawCount }
    public var directMediaCount: Int { directRawCount + directNonRawCount + directVideoCount }
    public var totalMediaCount: Int { totalRawCount + totalNonRawCount + totalVideoCount }
    public var hasDirectPhotos: Bool { directMediaCount > 0 }
    public var hasDirectRawPhotos: Bool { directRawCount > 0 }

    public func directCount(rawOnly: Bool) -> Int {
        rawOnly ? directRawCount : directMediaCount
    }

    public func totalCount(rawOnly: Bool) -> Int {
        rawOnly ? totalRawCount : totalMediaCount
    }
}

/// Summary and pruned tree returned by `FolderTreeScanner`.
public struct FolderTreeScanResult: Sendable, Equatable {
    public let rootURL: URL
    public let children: [FolderTreeNode]
    public let totalRawCount: Int
    public let totalNonRawCount: Int
    public let totalVideoCount: Int
    public let scannedDirectoryCount: Int

    public init(
        rootURL: URL,
        children: [FolderTreeNode],
        totalRawCount: Int,
        totalNonRawCount: Int,
        totalVideoCount: Int = 0,
        scannedDirectoryCount: Int
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.children = children
        self.totalRawCount = totalRawCount
        self.totalNonRawCount = totalNonRawCount
        self.totalVideoCount = totalVideoCount
        self.scannedDirectoryCount = scannedDirectoryCount
    }

    public var totalPhotoCount: Int { totalRawCount + totalNonRawCount }
    public var totalMediaCount: Int { totalRawCount + totalNonRawCount + totalVideoCount }
    public var isEmpty: Bool { children.isEmpty }
}

/// Safe, off-main-thread, cancelable directory tree scanner for photo-bearing subfolders (B-28).
/// Skips hidden files, AppleDouble `._*` files, symbolic links, packages, and zero-photo folders.
public enum FolderTreeScanner {
    public static let defaultMaxDepth = 16

    private static let resourceKeys: [URLResourceKey] = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isPackageKey
    ]
    private static let resourceKeySet = Set(resourceKeys)

    /// Scans `root` off the main thread and returns only photo-bearing subtrees.
    public static func scan(root: URL, maxDepth: Int = defaultMaxDepth) async throws -> FolderTreeScanResult {
        try await scan(roots: [root], maxDepth: maxDepth)
    }

    /// Scans one or more `roots` off the main thread and returns only photo-bearing subtrees.
    public static func scan(roots: [URL], maxDepth: Int = defaultMaxDepth) async throws -> FolderTreeScanResult {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try scanSync(roots: roots, maxDepth: maxDepth)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Returns true if `folder` directly contains at least one supported photo file (ignoring symlinks and hidden files).
    public static func hasDirectPhotos(in folder: URL) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return false }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        for url in entries {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."),
                  PhotoFormat(pathExtension: url.pathExtension) != nil,
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true
            else { continue }
            return true
        }
        return false
    }

    /// Returns true if any non-symlink subfolder within `maxDepth` levels contains at least one supported photo.
    public static func hasPhotoBearingSubfolder(in folder: URL, maxDepth: Int = defaultMaxDepth) -> Bool {
        guard maxDepth > 0 else { return false }
        var visited: Set<URL> = [FolderSourceRegistry.canonicalURL(for: folder)]
        return containsSubfolderPhoto(in: folder, depth: 0, maxDepth: maxDepth, visited: &visited)
    }

    // MARK: - Private synchronous implementation

    private static func scanSync(roots: [URL], maxDepth: Int) throws -> FolderTreeScanResult {
        guard let first = roots.first else {
            return FolderTreeScanResult(
                rootURL: URL(fileURLWithPath: "/"),
                children: [],
                totalRawCount: 0,
                totalNonRawCount: 0,
                totalVideoCount: 0,
                scannedDirectoryCount: 0
            )
        }
        if roots.count == 1 {
            return try scanSync(root: first, maxDepth: maxDepth)
        }

        let token = Perf.begin(.folderScan)
        defer { Perf.end(token) }

        var uniqueRoots: [URL] = []
        var visited: Set<URL> = []
        for root in roots {
            let canonical = FolderSourceRegistry.canonicalURL(for: root)
            if visited.insert(canonical).inserted {
                uniqueRoots.append(root)
            }
        }

        var scannedDirectoryCount = 0
        var rootNodes: [FolderTreeNode] = []
        var totalRaw = 0
        var totalNonRaw = 0
        var totalVideo = 0

        for root in uniqueRoots {
            let sub = try scanDirectory(
                root,
                depth: 0,
                maxDepth: maxDepth,
                visited: &visited,
                scannedDirectoryCount: &scannedDirectoryCount
            )
            let nodeRaw = sub.directRaw + sub.children.reduce(0) { $0 + $1.totalRawCount }
            let nodeNonRaw = sub.directNonRaw + sub.children.reduce(0) { $0 + $1.totalNonRawCount }
            let nodeVideo = sub.directVideo + sub.children.reduce(0) { $0 + $1.totalVideoCount }
            guard nodeRaw + nodeNonRaw + nodeVideo > 0 else { continue }

            totalRaw += nodeRaw
            totalNonRaw += nodeNonRaw
            totalVideo += nodeVideo
            rootNodes.append(
                FolderTreeNode(
                    url: root,
                    name: root.lastPathComponent,
                    directRawCount: sub.directRaw,
                    directNonRawCount: sub.directNonRaw,
                    directVideoCount: sub.directVideo,
                    totalRawCount: nodeRaw,
                    totalNonRawCount: nodeNonRaw,
                    totalVideoCount: nodeVideo,
                    children: sub.children
                )
            )
        }

        return FolderTreeScanResult(
            rootURL: uniqueRoots[0],
            children: rootNodes,
            totalRawCount: totalRaw,
            totalNonRawCount: totalNonRaw,
            totalVideoCount: totalVideo,
            scannedDirectoryCount: scannedDirectoryCount
        )
    }

    private static func scanSync(root: URL, maxDepth: Int) throws -> FolderTreeScanResult {
        let token = Perf.begin(.folderScan)
        defer { Perf.end(token) }

        var visited: Set<URL> = [FolderSourceRegistry.canonicalURL(for: root)]
        var scannedDirectoryCount = 0
        let rootCounts = try scanDirectory(
            root,
            depth: 0,
            maxDepth: maxDepth,
            visited: &visited,
            scannedDirectoryCount: &scannedDirectoryCount
        )
        return FolderTreeScanResult(
            rootURL: root,
            children: rootCounts.children,
            totalRawCount: rootCounts.directRaw + rootCounts.children.reduce(0) { $0 + $1.totalRawCount },
            totalNonRawCount: rootCounts.directNonRaw + rootCounts.children.reduce(0) { $0 + $1.totalNonRawCount },
            totalVideoCount: rootCounts.directVideo + rootCounts.children.reduce(0) { $0 + $1.totalVideoCount },
            scannedDirectoryCount: scannedDirectoryCount
        )
    }

    private struct DirectoryScan {
        let directRaw: Int
        let directNonRaw: Int
        let directVideo: Int
        let children: [FolderTreeNode]
    }

    private static func scanDirectory(
        _ directory: URL,
        depth: Int,
        maxDepth: Int,
        visited: inout Set<URL>,
        scannedDirectoryCount: inout Int
    ) throws -> DirectoryScan {
        try Task.checkCancellation()
        scannedDirectoryCount += 1

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: resourceKeys,
                options: [.skipsHiddenFiles]
            )
        } catch {
            if depth == 0 { throw error }
            return DirectoryScan(directRaw: 0, directNonRaw: 0, directVideo: 0, children: [])
        }

        var directRaw = 0
        var directNonRaw = 0
        var directVideo = 0
        var subdirs: [URL] = []

        for url in entries {
            let name = url.lastPathComponent
            // Skip dot-files and AppleDouble `._*` entries explicitly.
            guard !name.hasPrefix("."),
                  let values = try? url.resourceValues(forKeys: resourceKeySet),
                  values.isSymbolicLink != true,
                  values.isPackage != true
            else { continue }

            if values.isRegularFile == true {
                if let format = PhotoFormat(pathExtension: url.pathExtension) {
                    if format.isVideo {
                        directVideo += 1
                    } else if format.isRaw {
                        directRaw += 1
                    } else {
                        directNonRaw += 1
                    }
                }
            } else if values.isDirectory == true, depth < maxDepth {
                subdirs.append(url)
            }
        }

        var childNodes: [FolderTreeNode] = []
        for subdir in subdirs {
            try Task.checkCancellation()
            let canonical = FolderSourceRegistry.canonicalURL(for: subdir)
            guard visited.insert(canonical).inserted else { continue }

            let sub = try scanDirectory(
                subdir,
                depth: depth + 1,
                maxDepth: maxDepth,
                visited: &visited,
                scannedDirectoryCount: &scannedDirectoryCount
            )
            let childTotalRaw = sub.directRaw + sub.children.reduce(0) { $0 + $1.totalRawCount }
            let childTotalNonRaw = sub.directNonRaw + sub.children.reduce(0) { $0 + $1.totalNonRawCount }
            let childTotalVideo = sub.directVideo + sub.children.reduce(0) { $0 + $1.totalVideoCount }
            guard childTotalRaw + childTotalNonRaw + childTotalVideo > 0 else { continue }

            childNodes.append(
                FolderTreeNode(
                    url: subdir,
                    name: subdir.lastPathComponent,
                    directRawCount: sub.directRaw,
                    directNonRawCount: sub.directNonRaw,
                    directVideoCount: sub.directVideo,
                    totalRawCount: childTotalRaw,
                    totalNonRawCount: childTotalNonRaw,
                    totalVideoCount: childTotalVideo,
                    children: sub.children
                )
            )
        }

        childNodes.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return DirectoryScan(directRaw: directRaw, directNonRaw: directNonRaw, directVideo: directVideo, children: childNodes)
    }

    private static func containsSubfolderPhoto(
        in directory: URL,
        depth: Int,
        maxDepth: Int,
        visited: inout Set<URL>
    ) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles]
        ) else { return false }

        var subdirs: [URL] = []
        for url in entries {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."),
                  let values = try? url.resourceValues(forKeys: resourceKeySet),
                  values.isSymbolicLink != true,
                  values.isPackage != true
            else { continue }

            if depth > 0,
               values.isRegularFile == true,
               PhotoFormat(pathExtension: url.pathExtension) != nil {
                return true
            }
            if values.isDirectory == true, depth < maxDepth {
                subdirs.append(url)
            }
        }

        for subdir in subdirs {
            let canonical = FolderSourceRegistry.canonicalURL(for: subdir)
            guard visited.insert(canonical).inserted else { continue }
            if containsSubfolderPhoto(in: subdir, depth: depth + 1, maxDepth: maxDepth, visited: &visited) {
                return true
            }
        }
        return false
    }
}
