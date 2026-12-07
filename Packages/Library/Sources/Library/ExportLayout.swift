import Foundation

/// How exported files are arranged inside the chosen destination directory (B-29).
public enum ExportLayout: String, Sendable, Equatable, CaseIterable {
    /// Put every exported file directly in the chosen folder, adding `-1`, `-2` on filename collisions.
    case singleFolder
    /// Recreate disambiguated relative subfolders under the chosen folder.
    case mirrorSourceFolders
}

/// Computes target directories for exported files and checks for writes back into open photo folders.
public enum ExportDestinationPlanner {
    /// Returns sanitized, unique relative subfolder path components for each source photo's parent folder.
    public static func relativeSubfolderComponents(for sources: [URL], sessionFolders: [URL] = []) -> [URL: [String]] {
        var orderedFolders: [URL] = []
        var seenStandardized = Set<URL>()

        func appendFolder(_ url: URL) {
            let standardized = url.standardizedFileURL
            if seenStandardized.insert(standardized).inserted {
                orderedFolders.append(standardized)
            }
        }

        for folder in sessionFolders {
            appendFolder(folder)
        }
        for source in sources {
            appendFolder(source.deletingLastPathComponent())
        }

        guard !orderedFolders.isEmpty else { return [:] }

        let labels = FolderLabeler.labels(for: orderedFolders)
        var usedPaths = Set<[String]>()
        var componentsByStandardized: [URL: [String]] = [:]

        for folder in orderedFolders {
            let rawLabel = labels[folder] ?? folder.lastPathComponent
            var components = sanitizedComponents(from: rawLabel)
            var candidate = components
            var suffix = 2
            while !usedPaths.insert(candidate.map { $0.lowercased() }).inserted {
                var next = components
                let last = next.last ?? "folder"
                next[next.count - 1] = "\(last)-\(suffix)"
                candidate = next
                suffix += 1
            }
            components = candidate
            componentsByStandardized[folder] = components
        }

        var result: [URL: [String]] = [:]
        result.reserveCapacity(orderedFolders.count * 3)
        for folder in orderedFolders {
            guard let components = componentsByStandardized[folder] else { continue }
            result[folder] = components
            result[URL(fileURLWithPath: folder.path, isDirectory: true)] = components
            result[URL(fileURLWithPath: folder.path, isDirectory: false)] = components
        }
        return result
    }

    /// Returns the destination directory for `source` under `root` for the chosen layout.
    public static func destinationDirectory(
        for source: URL,
        under root: URL,
        layout: ExportLayout,
        relativeComponentsByFolder: [URL: [String]]
    ) -> URL {
        switch layout {
        case .singleFolder:
            return root
        case .mirrorSourceFolders:
            let parent = source.deletingLastPathComponent().standardizedFileURL
            let components = relativeComponentsByFolder[parent] ?? sanitizedComponents(from: parent.lastPathComponent)
            return components.reduce(root) { dir, segment in
                dir.appendingPathComponent(segment, isDirectory: true)
            }
        }
    }

    /// Maps each source photo URL to its target export directory under `root`.
    public static func destinations(
        for sources: [URL],
        under root: URL,
        layout: ExportLayout,
        sessionFolders: [URL] = []
    ) -> [URL: URL] {
        guard !sources.isEmpty else { return [:] }
        let componentsByFolder: [URL: [String]] = switch layout {
        case .singleFolder: [:]
        case .mirrorSourceFolders: relativeSubfolderComponents(for: sources, sessionFolders: sessionFolders)
        }
        var result: [URL: URL] = [:]
        result.reserveCapacity(sources.count)
        for source in sources {
            result[source] = destinationDirectory(
                for: source,
                under: root,
                layout: layout,
                relativeComponentsByFolder: componentsByFolder
            )
        }
        return result
    }

    /// Returns true when exporting under `chosenRoot` would write into any source or session folder.
    public static func conflictsWithSourceFolder(
        chosenRoot: URL,
        sources: [URL],
        layout: ExportLayout,
        sessionFolders: [URL] = []
    ) -> Bool {
        let canonicalRoot = canonicalDirectory(chosenRoot)
        var protected = Set<URL>()
        for source in sources {
            protected.insert(canonicalDirectory(source.deletingLastPathComponent()))
        }
        for folder in sessionFolders {
            protected.insert(canonicalDirectory(folder))
        }
        if protected.contains(canonicalRoot) {
            return true
        }
        guard layout == .mirrorSourceFolders else { return false }
        let planned = destinations(for: sources, under: chosenRoot, layout: layout, sessionFolders: sessionFolders)
        return planned.values.contains { protected.contains(canonicalDirectory($0)) }
    }

    private static func sanitizedComponents(from label: String) -> [String] {
        let parts = label
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).replacingOccurrences(of: ":", with: "-") }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.isEmpty ? ["folder"] : parts
    }

    private static func canonicalDirectory(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }
}
