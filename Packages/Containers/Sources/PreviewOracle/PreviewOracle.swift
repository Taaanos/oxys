import Foundation

/// Non-shipped test oracle helper wrapping the external metadata tool named by `PREVIEW_ORACLE`.
public enum PreviewOracle: Sendable {
    /// One group/tag lookup passed to the external oracle tool.
    public struct Query: Equatable, Sendable {
        public let group: String
        public let tag: String

        public var label: String { "\(group):\(tag)" }

        public init(group: String, tag: String) {
            self.group = group
            self.tag = tag
        }
    }

    /// Extra oracle group names tried when a preview location is filed under a different group.
    public static let groupAliases: [String: [String]] = [
        "RAF": ["File"],
        "THMB": ["Canon"],
        "PRVW": ["QuickTime"],
    ]

    /// Oracle preview tags tried for each candidate group.
    public static let previewTags: [String] = [
        "PreviewImage",
        "JpgFromRaw",
        "ThumbnailImage",
        "OtherImage",
    ]

    /// Path to the external oracle executable from `PREVIEW_ORACLE`, or `nil` when unset or empty.
    public static var toolPath: String? {
        guard let value = ProcessInfo.processInfo.environment["PREVIEW_ORACLE"], !value.isEmpty else {
            return nil
        }
        return value
    }

    /// Builds ordered group/tag queries for one located preview container name.
    public static func candidateQueries(for location: String) -> [Query] {
        let groups = [location] + (groupAliases[location] ?? [])
        var queries: [Query] = []
        queries.reserveCapacity(groups.count * previewTags.count)
        for group in groups {
            for tag in previewTags {
                queries.append(Query(group: group, tag: tag))
            }
        }
        return queries
    }

    /// Matches extracted JPEG bytes against oracle output, allowing trailing zero padding (e.g., CR3 `PRVW`).
    public static func bytesMatch(oracle theirs: Data, extracted mine: Data) -> Bool {
        theirs == mine || (theirs.starts(with: mine) && theirs.dropFirst(mine.count).allSatisfy { $0 == 0 })
    }

    /// Executes the oracle tool and returns non-empty stdout bytes, or `nil` on launch failure or empty output.
    public static func run(arguments: [String], toolPath: String? = toolPath) -> Data? {
        guard let toolPath, !toolPath.isEmpty else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: toolPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return output.isEmpty ? nil : output
    }

    /// Extracts raw binary bytes for one `group:tag` pair from `url`.
    public static func extractBytes(
        from url: URL,
        group: String,
        tag: String,
        toolPath: String? = toolPath
    ) -> Data? {
        run(arguments: ["-b", "-\(group):\(tag)", url.path], toolPath: toolPath)
    }

    /// Returns the first `group:tag` label whose oracle bytes match `mine`, or `nil` if none match.
    public static func matchingTag(
        for url: URL,
        location: String,
        extracted mine: Data,
        toolPath: String? = toolPath
    ) -> String? {
        for query in candidateQueries(for: location) {
            if let theirs = extractBytes(from: url, group: query.group, tag: query.tag, toolPath: toolPath),
               bytesMatch(oracle: theirs, extracted: mine) {
                return query.label
            }
        }
        return nil
    }
}
