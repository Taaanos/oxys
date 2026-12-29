import Foundation

/// On-disk JSON payload for the single app-wide Light Table in Application Support.
public struct LightTablePersistenceSnapshot: Sendable, Equatable, Codable {
    public static let currentVersion = 1

    public let version: Int
    public let savedAt: Date
    public let columns: LightTableColumns
    public let sort: LightTableSort
    public let items: [LightTableItem]

    public init(
        version: Int = Self.currentVersion,
        savedAt: Date,
        columns: LightTableColumns,
        sort: LightTableSort,
        items: [LightTableItem]
    ) {
        self.version = version
        self.savedAt = savedAt
        self.columns = columns
        self.sort = sort
        self.items = items
    }
}

/// Persists the single Light Table session file in Application Support.
/// Writes nothing to photo folders and no Light Table metadata into XMP sidecars.
public final class LightTableStore: Sendable {
    public let fileURL: URL
    private let now: @Sendable () -> Date

    public init(fileURL: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.now = now
    }

    /// `~/Library/Application Support/Oxys/light-table.json`.
    public static var standard: LightTableStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let file = support
            .appendingPathComponent("Oxys", isDirectory: true)
            .appendingPathComponent("light-table.json", isDirectory: false)
        return LightTableStore(fileURL: file)
    }

    /// Loads the saved Light Table and marks missing files as placeholders without altering order.
    public func load(
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> LightTableState {
        guard let snapshot = AtomicJSONFile.read(LightTablePersistenceSnapshot.self, from: fileURL),
              snapshot.version == LightTablePersistenceSnapshot.currentVersion
        else { return LightTableState() }

        let state = LightTableState(
            items: snapshot.items,
            sort: snapshot.sort,
            columns: snapshot.columns
        )
        return state.reconcilingAvailability(fileExists: fileExists)
    }

    /// Writes the current Light Table atomically in `customOrder`.
    /// Returns false when disk write fails.
    @discardableResult
    public func save(_ state: LightTableState) -> Bool {
        let orderedItems = state.customOrder.compactMap { state.itemsByID[$0] }
        let snapshot = LightTablePersistenceSnapshot(
            savedAt: now(),
            columns: state.columns,
            sort: state.sort,
            items: orderedItems
        )
        return AtomicJSONFile.write(snapshot, to: fileURL, prettyPrinted: true)
    }
}
