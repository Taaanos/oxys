import Foundation

/// Canonical identity for an item on the Light Table.
/// Normalizes symlinks and path forms so duplicates and pairs resolve to one entry.
public struct LightTableItemID: Hashable, Sendable, Codable, Comparable {
    public let canonicalPath: String

    public init?(canonicalPath: String) {
        guard !canonicalPath.isEmpty else { return nil }
        self.canonicalPath = canonicalPath
    }

    public init(url: URL) {
        self.canonicalPath = CanonicalURL.resolve(url).path
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.canonicalPath < rhs.canonicalPath
    }
}

/// Availability of an item's primary file on disk.
/// Missing or disconnected files stay in place as placeholders to preserve sequence order.
public enum LightTableItemAvailability: String, Sendable, Equatable, Hashable, Codable {
    case available
    case missing
}

/// Immutable snapshot of one photo, video, RAW+JPEG pair, or Live Photo pair on the Light Table.
public struct LightTableItem: Sendable, Equatable, Hashable, Identifiable, Codable {
    public let id: LightTableItemID
    public let primaryURL: URL
    public var companionURL: URL?
    public var livePhotoVideoURL: URL?
    public let format: PhotoFormat
    public var captureTime: Date?
    public var modificationDate: Date
    public var videoDuration: VideoDuration?
    public var decision: Decision
    public var availability: LightTableItemAvailability

    public var fileName: String { primaryURL.lastPathComponent }
    public var isVideo: Bool { format.isVideo }
    public var isPair: Bool { companionURL != nil }
    public var isLivePhoto: Bool { livePhotoVideoURL != nil }
    public var shownURL: URL { companionURL ?? primaryURL }
    public var showsRaw: Bool { format.isRaw && companionURL == nil }
    public var sortDate: Date { captureTime ?? modificationDate }

    /// Canonical identities for the primary file and any paired companion or Live Photo movie.
    public var memberIDs: Set<LightTableItemID> {
        var result: Set<LightTableItemID> = [id]
        if let companionURL { result.insert(LightTableItemID(url: companionURL)) }
        if let livePhotoVideoURL { result.insert(LightTableItemID(url: livePhotoVideoURL)) }
        return result
    }

    public init(
        primaryURL: URL,
        companionURL: URL? = nil,
        livePhotoVideoURL: URL? = nil,
        format: PhotoFormat,
        captureTime: Date? = nil,
        modificationDate: Date = Date(),
        videoDuration: VideoDuration? = nil,
        decision: Decision = .none,
        availability: LightTableItemAvailability = .available
    ) {
        self.id = LightTableItemID(url: primaryURL)
        self.primaryURL = primaryURL
        self.companionURL = companionURL
        self.livePhotoVideoURL = livePhotoVideoURL
        self.format = format
        self.captureTime = captureTime
        self.modificationDate = modificationDate
        self.videoDuration = videoDuration
        self.decision = decision
        self.availability = availability
    }

    public init(photo: Photo, availability: LightTableItemAvailability = .available) {
        self.init(
            primaryURL: photo.url,
            companionURL: photo.companion?.url,
            livePhotoVideoURL: photo.livePhotoVideo?.url,
            format: photo.format,
            captureTime: photo.captureTime,
            modificationDate: photo.modificationDate,
            videoDuration: photo.videoDuration,
            decision: photo.decision,
            availability: availability
        )
    }

    private enum CodingKeys: String, CodingKey {
        case primaryPath
        case companionPath
        case livePhotoVideoPath
        case format
        case captureTime
        case modificationDate
        case videoDurationSeconds
        case rating
        case label
        case sets
        case availability
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let primaryPath = try c.decode(String.self, forKey: .primaryPath)
        guard !primaryPath.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .primaryPath,
                in: c,
                debugDescription: "LightTableItem primaryPath must not be empty."
            )
        }
        let primaryURL = URL(fileURLWithPath: primaryPath)
        let companionURL = try c.decodeIfPresent(String.self, forKey: .companionPath)
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let livePhotoVideoURL = try c.decodeIfPresent(String.self, forKey: .livePhotoVideoPath)
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let format = try c.decode(PhotoFormat.self, forKey: .format)
        let captureTime = try c.decodeIfPresent(Date.self, forKey: .captureTime)
        let modificationDate = try c.decode(Date.self, forKey: .modificationDate)
        let videoDuration = try c.decodeIfPresent(Double.self, forKey: .videoDurationSeconds)
            .flatMap { VideoDuration(seconds: $0) }
        let rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        let label = try c.decodeIfPresent(ColorLabel.self, forKey: .label)
        let sets = try c.decodeIfPresent([SelectionSet].self, forKey: .sets) ?? []
        let availability = try c.decodeIfPresent(LightTableItemAvailability.self, forKey: .availability) ?? .available

        self.init(
            primaryURL: primaryURL,
            companionURL: companionURL,
            livePhotoVideoURL: livePhotoVideoURL,
            format: format,
            captureTime: captureTime,
            modificationDate: modificationDate,
            videoDuration: videoDuration,
            decision: Decision(rating: rating, label: label, sets: Set(sets)),
            availability: availability
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(primaryURL.path, forKey: .primaryPath)
        try c.encodeIfPresent(companionURL?.path, forKey: .companionPath)
        try c.encodeIfPresent(livePhotoVideoURL?.path, forKey: .livePhotoVideoPath)
        try c.encode(format, forKey: .format)
        try c.encodeIfPresent(captureTime, forKey: .captureTime)
        try c.encode(modificationDate, forKey: .modificationDate)
        try c.encodeIfPresent(videoDuration?.seconds, forKey: .videoDurationSeconds)
        try c.encode(decision.rating, forKey: .rating)
        try c.encodeIfPresent(decision.label, forKey: .label)
        let sortedSets = decision.sets.sorted()
        if !sortedSets.isEmpty {
            try c.encode(sortedSets, forKey: .sets)
        }
        try c.encode(availability, forKey: .availability)
    }
}

/// Column layout modes for the Light Table window.
public enum LightTableColumns: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case one, two, three, auto
}

/// Sort key for displaying items on the Light Table.
public enum LightTableSortField: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case custom, captureTime, filename, rating, colorLabel
}

/// Sort direction for automatic Light Table sorts.
public enum SortDirection: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case ascending, descending
}

/// Active sort mode for the Light Table.
/// Automatic sorts change display order only; `customOrder` stays intact until an explicit reorder.
public struct LightTableSort: Sendable, Equatable, Hashable, Codable {
    public let field: LightTableSortField
    public let direction: SortDirection

    public init(field: LightTableSortField, direction: SortDirection = .ascending) {
        self.field = field
        self.direction = field == .custom ? .ascending : direction
    }

    public static let custom = LightTableSort(field: .custom, direction: .ascending)
    public var isCustom: Bool { field == .custom }

    public var displayTitle: String {
        let base: String = switch field {
        case .custom: "Custom Order"
        case .captureTime: "Capture Time"
        case .filename: "Filename"
        case .rating: "Rating"
        case .colorLabel: "Color Label"
        }
        guard !isCustom else { return base }
        return "\(base) (\(direction == .ascending ? "↑" : "↓"))"
    }
}

/// Keyboard nudge direction for moving items in the Light Table sequence.
public enum LightTableNudgeDirection: Sendable, Equatable {
    case backward, forward
}

/// Reversible state captured before or after a Light Table table-mutation step.
public struct LightTableUndoSnapshot: Sendable, Equatable {
    public let customOrder: [LightTableItemID]
    public let itemsByID: [LightTableItemID: LightTableItem]
    public let sort: LightTableSort

    public init(
        customOrder: [LightTableItemID],
        itemsByID: [LightTableItemID: LightTableItem],
        sort: LightTableSort
    ) {
        self.customOrder = customOrder
        self.itemsByID = itemsByID
        self.sort = sort
    }
}

/// One undoable Light Table mutation.
public struct LightTableUndoStep: Sendable, Equatable {
    public let name: String
    public let before: LightTableUndoSnapshot
    public let after: LightTableUndoSnapshot

    public init(name: String, before: LightTableUndoSnapshot, after: LightTableUndoSnapshot) {
        self.name = name
        self.before = before
        self.after = after
    }
}

/// Dedicated undo/redo stack for Light Table table edits (ADR-024).
public struct LightTableUndoStack: Sendable, Equatable {
    public static let limit = 1_000

    private var history = HistoryStack<LightTableUndoStep>(limit: limit)

    public init() {}

    public var undoSteps: [LightTableUndoStep] { history.undoSteps }
    public var redoSteps: [LightTableUndoStep] { history.redoSteps }
    public var undoName: String? { history.undoSteps.last?.name }
    public var redoName: String? { history.redoSteps.last?.name }
    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }

    public mutating func record(_ step: LightTableUndoStep) {
        guard step.before != step.after else { return }
        history.record(step)
    }

    public mutating func popUndo() -> LightTableUndoStep? {
        history.popUndo()
    }

    public mutating func popRedo() -> LightTableUndoStep? {
        history.popRedo()
    }

    public mutating func removeAll() {
        history.removeAll()
    }
}

/// Dedicated chronological undo timeline for the Light Table window (ADR-024).
/// Keeps table mutations in `LightTableUndoStack` and XMP cull mutations in `UndoStack`
/// while letting `⌘Z` / `⇧⌘Z` step in exact user order.
public struct LightTableUndoTimeline: Sendable {
    public enum Kind: Sendable, Equatable {
        case table
        case cull
    }

    public enum Action: Sendable, Equatable {
        case table(LightTableUndoStep)
        case cull(UndoStep)
    }

    public private(set) var tableStack = LightTableUndoStack()
    public private(set) var cullStack = UndoStack()
    private var undoKinds: [Kind] = []
    private var redoKinds: [Kind] = []

    public init() {}

    public var undoName: String? {
        switch undoKinds.last {
        case .table: tableStack.undoName
        case .cull: cullStack.undoName
        case nil: nil
        }
    }

    public var redoName: String? {
        switch redoKinds.last {
        case .table: tableStack.redoName
        case .cull: cullStack.redoName
        case nil: nil
        }
    }

    public var canUndo: Bool { !undoKinds.isEmpty }
    public var canRedo: Bool { !redoKinds.isEmpty }

    public mutating func recordTable(_ step: LightTableUndoStep) {
        guard step.before != step.after else { return }
        tableStack.record(step)
        undoKinds.append(.table)
        redoKinds.removeAll()
        trimToLimit()
    }

    public mutating func recordCull(_ step: UndoStep) {
        guard !step.changes.isEmpty else { return }
        cullStack.record(step)
        undoKinds.append(.cull)
        redoKinds.removeAll()
        trimToLimit()
    }

    public mutating func popUndo() -> Action? {
        guard let kind = undoKinds.popLast() else { return nil }
        switch kind {
        case .table:
            guard let step = tableStack.popUndo() else { return nil }
            redoKinds.append(.table)
            return .table(step)
        case .cull:
            guard let step = cullStack.popUndo() else { return nil }
            redoKinds.append(.cull)
            return .cull(step)
        }
    }

    public mutating func popRedo() -> Action? {
        guard let kind = redoKinds.popLast() else { return nil }
        switch kind {
        case .table:
            guard let step = tableStack.popRedo() else { return nil }
            undoKinds.append(.table)
            return .table(step)
        case .cull:
            guard let step = cullStack.popRedo() else { return nil }
            undoKinds.append(.cull)
            return .cull(step)
        }
    }

    public mutating func removeAll() {
        tableStack.removeAll()
        cullStack.removeAll()
        undoKinds.removeAll()
        redoKinds.removeAll()
    }

    private mutating func trimToLimit() {
        if undoKinds.count > LightTableUndoStack.limit {
            undoKinds.removeFirst(undoKinds.count - LightTableUndoStack.limit)
        }
    }
}

/// Result of applying a `LightTableAction` to a `LightTableState`.
public struct LightTableTransition: Sendable, Equatable {
    public let state: LightTableState
    public let undoStep: LightTableUndoStep?

    public init(state: LightTableState, undoStep: LightTableUndoStep?) {
        self.state = state
        self.undoStep = undoStep
    }
}

/// Pure mutations supported on `LightTableState`.
public enum LightTableAction: Sendable, Equatable {
    case toggle([LightTableItem])
    case insert([LightTableItem], at: Int?)
    case move(ids: [LightTableItemID], to: Int)
    case nudge(ids: Set<LightTableItemID>, direction: LightTableNudgeDirection)
    case remove(Set<LightTableItemID>)
    case clear
    case setSort(LightTableSort)
    case setColumns(LightTableColumns)
}

/// Pure value state for the single app-wide Light Table.
public struct LightTableState: Sendable, Equatable {
    public private(set) var customOrder: [LightTableItemID]
    public private(set) var itemsByID: [LightTableItemID: LightTableItem]
    public private(set) var sort: LightTableSort
    public private(set) var columns: LightTableColumns
    public private(set) var selectedIDs: Set<LightTableItemID>
    public private(set) var activeID: LightTableItemID?
    public private(set) var selectionAnchorID: LightTableItemID?

    /// Maps every primary, companion, and Live Photo MOV identity to its owning item's canonical ID.
    private var memberIndex: [LightTableItemID: LightTableItemID]

    public var count: Int { customOrder.count }
    public var isEmpty: Bool { customOrder.isEmpty }

    public var undoSnapshot: LightTableUndoSnapshot {
        LightTableUndoSnapshot(customOrder: customOrder, itemsByID: itemsByID, sort: sort)
    }

    public init(
        items: [LightTableItem] = [],
        sort: LightTableSort = .custom,
        columns: LightTableColumns = .auto
    ) {
        var order: [LightTableItemID] = []
        var byID: [LightTableItemID: LightTableItem] = [:]
        var index: [LightTableItemID: LightTableItemID] = [:]

        for item in items {
            let members = item.memberIDs
            if members.contains(where: { index[$0] != nil }) { continue }
            order.append(item.id)
            byID[item.id] = item
            for member in members {
                index[member] = item.id
            }
        }

        self.customOrder = order
        self.itemsByID = byID
        self.sort = sort
        self.columns = columns
        self.selectedIDs = []
        self.activeID = nil
        self.selectionAnchorID = nil
        self.memberIndex = index
        self.activeID = self.displayedIDs.first
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.customOrder == rhs.customOrder
            && lhs.itemsByID == rhs.itemsByID
            && lhs.sort == rhs.sort
            && lhs.columns == rhs.columns
            && lhs.selectedIDs == rhs.selectedIDs
            && lhs.activeID == rhs.activeID
            && lhs.selectionAnchorID == rhs.selectionAnchorID
    }

    public func resolveID(for url: URL) -> LightTableItemID? {
        guard !memberIndex.isEmpty else { return nil }
        return memberIndex[LightTableItemID(url: url)]
    }

    public func resolveID(for photo: Photo) -> LightTableItemID? {
        guard !memberIndex.isEmpty else { return nil }
        if let hit = memberIndex[LightTableItemID(url: photo.url)] { return hit }
        if let companion = photo.companion, let hit = memberIndex[LightTableItemID(url: companion.url)] { return hit }
        if let live = photo.livePhotoVideo, let hit = memberIndex[LightTableItemID(url: live.url)] { return hit }
        return nil
    }

    public func contains(url: URL) -> Bool {
        resolveID(for: url) != nil
    }

    public func contains(photo: Photo) -> Bool {
        resolveID(for: photo) != nil
    }

    public var displayedIDs: [LightTableItemID] {
        switch sort.field {
        case .custom:
            return customOrder
        case .captureTime:
            return customOrder.sorted { lhsID, rhsID in
                guard let lhs = itemsByID[lhsID], let rhs = itemsByID[rhsID] else { return lhsID < rhsID }
                return Self.isOrderedBefore(lhs, rhs, by: .captureTime, direction: sort.direction)
            }
        case .filename:
            return customOrder.sorted { lhsID, rhsID in
                guard let lhs = itemsByID[lhsID], let rhs = itemsByID[rhsID] else { return lhsID < rhsID }
                return Self.isOrderedBefore(lhs, rhs, by: .filename, direction: sort.direction)
            }
        case .rating:
            return customOrder.sorted { lhsID, rhsID in
                guard let lhs = itemsByID[lhsID], let rhs = itemsByID[rhsID] else { return lhsID < rhsID }
                return Self.isOrderedBefore(lhs, rhs, by: .rating, direction: sort.direction)
            }
        case .colorLabel:
            return customOrder.sorted { lhsID, rhsID in
                guard let lhs = itemsByID[lhsID], let rhs = itemsByID[rhsID] else { return lhsID < rhsID }
                return Self.isOrderedBefore(lhs, rhs, by: .colorLabel, direction: sort.direction)
            }
        }
    }

    public func position(of id: LightTableItemID) -> PhotoPosition? {
        let ids = displayedIDs
        guard let idx = ids.firstIndex(of: id) else { return nil }
        return PhotoPosition(zeroBasedIndex: idx, total: ids.count)
    }

    public func canNudge(ids: Set<LightTableItemID>, direction: LightTableNudgeDirection) -> Bool {
        applying(.nudge(ids: ids, direction: direction)).undoStep != nil
    }

    public var displayedItems: [LightTableItem] {
        displayedIDs.compactMap { itemsByID[$0] }
    }

    public func applying(_ action: LightTableAction) -> LightTableTransition {
        switch action {
        case .toggle(let incoming):
            return applyToggle(incoming)
        case .insert(let incoming, let destinationIndex):
            return applyInsert(incoming, at: destinationIndex)
        case .move(let ids, let destinationIndex):
            return applyMove(ids: ids, to: destinationIndex)
        case .nudge(let ids, let direction):
            return applyNudge(ids: ids, direction: direction)
        case .remove(let ids):
            return applyRemove(ids)
        case .clear:
            return applyClear()
        case .setSort(let newSort):
            var next = self
            next.sort = newSort
            return LightTableTransition(state: next, undoStep: nil)
        case .setColumns(let newColumns):
            var next = self
            next.columns = newColumns
            return LightTableTransition(state: next, undoStep: nil)
        }
    }

    public func restoring(_ snapshot: LightTableUndoSnapshot) -> LightTableState {
        var next = self
        next.customOrder = snapshot.customOrder
        next.itemsByID = snapshot.itemsByID
        next.sort = snapshot.sort
        next.rebuildMemberIndex()
        next.pruneSelection()
        return next
    }

    public func updatingMetadata(from photo: Photo) -> LightTableState {
        guard let existingID = resolveID(for: photo), var item = itemsByID[existingID] else { return self }
        var next = self
        let usedByOthers = Set(next.memberIndex.compactMap { member, owner in
            owner == existingID ? nil : member
        })
        if let companion = photo.companion?.url {
            let companionID = LightTableItemID(url: companion)
            if !usedByOthers.contains(companionID) {
                item.companionURL = companion
            }
        } else {
            item.companionURL = nil
        }
        if let live = photo.livePhotoVideo?.url {
            let liveID = LightTableItemID(url: live)
            if !usedByOthers.contains(liveID) {
                item.livePhotoVideoURL = live
            }
        } else {
            item.livePhotoVideoURL = nil
        }
        item.captureTime = photo.captureTime
        item.modificationDate = photo.modificationDate
        item.videoDuration = photo.videoDuration
        item.decision = photo.decision
        item.availability = .available
        next.itemsByID[existingID] = item
        next.rebuildMemberIndex()
        return next
    }

    public func reconcilingAvailability(fileExists: (URL) -> Bool) -> LightTableState {
        var next = self
        for (id, var item) in next.itemsByID {
            let updated: LightTableItemAvailability = fileExists(item.primaryURL) ? .available : .missing
            if item.availability != updated {
                item.availability = updated
                next.itemsByID[id] = item
            }
        }
        return next
    }

    public func selecting(
        _ ids: Set<LightTableItemID>,
        active: LightTableItemID?,
        anchor: LightTableItemID?
    ) -> LightTableState {
        var next = self
        next.selectedIDs = ids.filter { next.itemsByID[$0] != nil }
        next.activeID = active.flatMap { next.itemsByID[$0] != nil ? $0 : nil }
        next.selectionAnchorID = anchor.flatMap { next.itemsByID[$0] != nil ? $0 : nil }
        return next
    }

    public func selectingAll() -> LightTableState {
        var selection = OrderedSelection(ids: selectedIDs, anchor: selectionAnchorID, pruneAnchor: false)
        selection.selectAll(customOrder)
        var next = self
        next.selectedIDs = selection.ids
        if next.activeID == nil {
            next.activeID = next.displayedIDs.first
        }
        if next.selectionAnchorID == nil {
            next.selectionAnchorID = next.activeID
        }
        return next
    }

    public func clearingSelection() -> LightTableState {
        var selection = OrderedSelection(ids: selectedIDs, anchor: selectionAnchorID, pruneAnchor: false)
        selection.removeAll()
        var next = self
        next.selectedIDs = selection.ids
        next.selectionAnchorID = selection.anchor
        return next
    }

    public func invertingSelection() -> LightTableState {
        var selection = OrderedSelection(ids: selectedIDs, anchor: selectionAnchorID, pruneAnchor: false)
        selection.invert(displayedIDs)
        return selecting(selection.ids, active: activeID, anchor: selectionAnchorID)
    }

    public func deselectingActive() -> LightTableState {
        guard let activeID else { return self }
        var selection = OrderedSelection(ids: selectedIDs, anchor: selectionAnchorID, pruneAnchor: false)
        selection.deselect(activeID)
        return selecting(selection.ids, active: activeID, anchor: selectionAnchorID)
    }

    public func steppingGrid(_ move: GridGeometry.Move, geometry: LightTableLayoutGeometry) -> LightTableState {
        let ids = displayedIDs
        guard !ids.isEmpty else { return self }
        let currentIndex = activeID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let targetIndex = geometry.moved(from: currentIndex, move, count: ids.count)
        return activating(ids[targetIndex], clearSelection: false)
    }

    public func extendingGrid(_ move: GridGeometry.Move, geometry: LightTableLayoutGeometry) -> LightTableState {
        let ids = displayedIDs
        guard !ids.isEmpty else { return self }
        let currentIndex = activeID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let targetIndex = geometry.moved(from: currentIndex, move, count: ids.count)
        let anchorID = selectionAnchorID ?? ids[currentIndex]
        var selection = OrderedSelection(ids: selectedIDs, anchor: anchorID, pruneAnchor: false)
        selection.extend(to: ids[targetIndex], from: ids[currentIndex], in: ids)
        return selecting(selection.ids, active: ids[targetIndex], anchor: anchorID)
    }

    public func steppingEdge(first: Bool) -> LightTableState {
        let ids = displayedIDs
        guard let target = first ? ids.first : ids.last else { return self }
        return activating(target, clearSelection: false)
    }

    public func steppingPreview(from current: LightTableItemID?, by delta: Int) -> (state: LightTableState, previewID: LightTableItemID?) {
        let ids = displayedIDs
        guard !ids.isEmpty else { return (self, current) }
        let currentIndex = current.flatMap { ids.firstIndex(of: $0) } ?? 0
        let nextIndex = min(max(currentIndex + delta, 0), ids.count - 1)
        let target = ids[nextIndex]
        guard target != current else { return (self, current) }
        return (activating(target, clearSelection: false), target)
    }

    public func jumpingPreview(first: Bool) -> (state: LightTableState, previewID: LightTableItemID?) {
        let ids = displayedIDs
        guard let target = first ? ids.first : ids.last else { return (self, nil) }
        return (activating(target, clearSelection: false), target)
    }

    /// Items targeted by cull, reveal, external editor, and context-menu commands.
    public func actionItems(previewItemID: LightTableItemID?) -> [LightTableItem] {
        if let previewItemID, let previewItem = itemsByID[previewItemID] {
            return [previewItem]
        }
        if !selectedIDs.isEmpty {
            return displayedItems.filter { selectedIDs.contains($0.id) }
        }
        if let activeID, let active = itemsByID[activeID] {
            return [active]
        }
        return []
    }

    public func subtitle(isPreviewing: Bool) -> String {
        guard !isEmpty else { return "" }
        var parts = [count == 1 ? "1 item" : "\(count.formatted()) items"]
        if !selectedIDs.isEmpty && !isPreviewing {
            parts.append("\(selectedIDs.count.formatted()) selected")
        }
        parts.append(sort.displayTitle)
        return parts.joined(separator: " · ")
    }

    // MARK: - Transitions

    private func applyToggle(_ incoming: [LightTableItem]) -> LightTableTransition {
        guard !incoming.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        var existingMatches = Set<LightTableItemID>()
        var newItems: [LightTableItem] = []
        var seenNewMembers = Set<LightTableItemID>()

        for item in incoming {
            let members = item.memberIDs
            if let existingID = members.compactMap({ memberIndex[$0] }).first {
                existingMatches.insert(existingID)
                continue
            }
            if members.contains(where: { seenNewMembers.contains($0) }) { continue }
            newItems.append(item)
            seenNewMembers.formUnion(members)
        }

        if newItems.isEmpty {
            guard !existingMatches.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }
            return applyRemove(existingMatches)
        }

        let before = undoSnapshot
        var next = self
        for item in newItems {
            next.customOrder.append(item.id)
            next.itemsByID[item.id] = item
            for member in item.memberIDs {
                next.memberIndex[member] = item.id
            }
        }
        if next.activeID == nil {
            next.activeID = next.displayedIDs.first
        }
        let step = LightTableUndoStep(name: "Add to Light Table", before: before, after: next.undoSnapshot)
        return LightTableTransition(state: next, undoStep: step)
    }

    private func applyInsert(_ incoming: [LightTableItem], at destinationIndex: Int?) -> LightTableTransition {
        guard !incoming.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        var newItems: [LightTableItem] = []
        var seenNewMembers = Set<LightTableItemID>()

        for item in incoming {
            let members = item.memberIDs
            if members.contains(where: { memberIndex[$0] != nil || seenNewMembers.contains($0) }) { continue }
            newItems.append(item)
            seenNewMembers.formUnion(members)
        }

        guard !newItems.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        let before = undoSnapshot
        var next = self
        let newIDs = newItems.map(\.id)

        if let destinationIndex {
            if !next.sort.isCustom {
                next.customOrder = next.displayedIDs
                next.sort = .custom
            }
            let clamped = min(max(0, destinationIndex), next.customOrder.count)
            next.customOrder.insert(contentsOf: newIDs, at: clamped)
        } else {
            next.customOrder.append(contentsOf: newIDs)
        }

        for item in newItems {
            next.itemsByID[item.id] = item
            for member in item.memberIDs {
                next.memberIndex[member] = item.id
            }
        }
        if next.activeID == nil {
            next.activeID = next.displayedIDs.first
        }

        let step = LightTableUndoStep(name: "Add to Light Table", before: before, after: next.undoSnapshot)
        return LightTableTransition(state: next, undoStep: step)
    }

    private func applyMove(ids: [LightTableItemID], to destinationIndex: Int) -> LightTableTransition {
        var requested = Set<LightTableItemID>()
        for id in ids {
            if let canonical = memberIndex[id] {
                requested.insert(canonical)
            }
        }
        guard !requested.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        let baseOrder = sort.isCustom ? customOrder : displayedIDs
        let movingIDs = baseOrder.filter { requested.contains($0) }
        guard !movingIDs.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        let movingSet = Set(movingIDs)
        let clampedDest = min(max(0, destinationIndex), baseOrder.count)
        let beforeDest = baseOrder[..<clampedDest].filter { movingSet.contains($0) }.count
        let remaining = baseOrder.filter { !movingSet.contains($0) }
        let insertAt = min(max(0, clampedDest - beforeDest), remaining.count)

        var newOrder = Array(remaining[..<insertAt])
        newOrder.append(contentsOf: movingIDs)
        newOrder.append(contentsOf: remaining[insertAt...])

        guard newOrder != baseOrder else { return LightTableTransition(state: self, undoStep: nil) }

        let before = undoSnapshot
        var next = self
        next.customOrder = newOrder
        next.sort = .custom
        let step = LightTableUndoStep(name: "Reorder Light Table", before: before, after: next.undoSnapshot)
        return LightTableTransition(state: next, undoStep: step)
    }

    private func applyNudge(ids: Set<LightTableItemID>, direction: LightTableNudgeDirection) -> LightTableTransition {
        var movingSet = Set<LightTableItemID>()
        if ids.isEmpty {
            if let activeID, itemsByID[activeID] != nil {
                movingSet.insert(activeID)
            }
        } else {
            for id in ids {
                if let canonical = memberIndex[id] {
                    movingSet.insert(canonical)
                }
            }
        }
        guard !movingSet.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        let baseOrder = sort.isCustom ? customOrder : displayedIDs
        var order = baseOrder

        switch direction {
        case .backward:
            if order.count > 1 {
                for i in 1..<order.count where movingSet.contains(order[i]) && !movingSet.contains(order[i - 1]) {
                    order.swapAt(i, i - 1)
                }
            }
        case .forward:
            if order.count > 1 {
                for i in stride(from: order.count - 2, through: 0, by: -1) where movingSet.contains(order[i]) && !movingSet.contains(order[i + 1]) {
                    order.swapAt(i, i + 1)
                }
            }
        }

        guard order != baseOrder else { return LightTableTransition(state: self, undoStep: nil) }

        let before = undoSnapshot
        var next = self
        next.customOrder = order
        next.sort = .custom
        let step = LightTableUndoStep(name: "Nudge in Light Table", before: before, after: next.undoSnapshot)
        return LightTableTransition(state: next, undoStep: step)
    }

    private func applyRemove(_ ids: Set<LightTableItemID>) -> LightTableTransition {
        var targets = Set<LightTableItemID>()
        for id in ids {
            if let canonical = memberIndex[id] {
                targets.insert(canonical)
            }
        }
        guard !targets.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        let before = undoSnapshot
        let previousDisplayed = displayedIDs
        let previousActiveIndex = activeID.flatMap { previousDisplayed.firstIndex(of: $0) }

        var next = self
        next.customOrder.removeAll { targets.contains($0) }
        for target in targets {
            next.itemsByID.removeValue(forKey: target)
        }
        next.rebuildMemberIndex()
        next.selectedIDs.subtract(targets)
        if let anchor = next.selectionAnchorID, targets.contains(anchor) {
            next.selectionAnchorID = nil
        }
        if let currentActive = next.activeID, targets.contains(currentActive) {
            let remainingDisplayed = next.displayedIDs
            if let previousActiveIndex, !remainingDisplayed.isEmpty {
                let fallbackIndex = min(previousActiveIndex, remainingDisplayed.count - 1)
                next.activeID = remainingDisplayed[fallbackIndex]
            } else {
                next.activeID = remainingDisplayed.first
            }
        }

        let step = LightTableUndoStep(name: "Remove from Light Table", before: before, after: next.undoSnapshot)
        return LightTableTransition(state: next, undoStep: step)
    }

    private func applyClear() -> LightTableTransition {
        guard !customOrder.isEmpty else { return LightTableTransition(state: self, undoStep: nil) }

        let before = undoSnapshot
        var next = self
        next.customOrder = []
        next.itemsByID = [:]
        next.memberIndex = [:]
        next.selectedIDs = []
        next.activeID = nil
        next.selectionAnchorID = nil
        let step = LightTableUndoStep(name: "Clear Light Table", before: before, after: next.undoSnapshot)
        return LightTableTransition(state: next, undoStep: step)
    }

    /// Updates the cached decision for a single item without changing order or selection.
    public func updatingDecision(_ decision: Decision, for id: LightTableItemID) -> LightTableState {
        guard var item = itemsByID[id], item.decision != decision else { return self }
        var next = self
        item.decision = decision
        next.itemsByID[id] = item
        return next
    }

    /// Updates the cached video duration for a single item when discovered lazily.
    public func updatingVideoDuration(_ duration: VideoDuration, for id: LightTableItemID) -> LightTableState {
        guard var item = itemsByID[id], item.videoDuration != duration else { return self }
        var next = self
        item.videoDuration = duration
        next.itemsByID[id] = item
        return next
    }

    /// Sets the active item without adding it to `selectedIDs`. Optionally clears any existing multi-selection.
    public func activating(_ id: LightTableItemID, clearSelection: Bool = false) -> LightTableState {
        guard itemsByID[id] != nil else { return self }
        var next = self
        next.activeID = id
        if clearSelection {
            next.selectedIDs = []
            next.selectionAnchorID = nil
        }
        return next
    }

    /// Applies a plain, `⌘`, or `⇧` click in the Light Table grid using display order.
    public func clicking(_ id: LightTableItemID, mode: FolderModel.ClickMode) -> LightTableState {
        guard itemsByID[id] != nil else { return self }
        let displayed = displayedIDs
        var selection = OrderedSelection(ids: selectedIDs, anchor: selectionAnchorID, pruneAnchor: false)
        var next = self
        switch mode {
        case .replace:
            return activating(id, clearSelection: true)
        case .toggle:
            selection.toggle(id)
            next.selectedIDs = selection.ids
            next.activeID = id
            next.selectionAnchorID = selection.anchor
        case .range:
            let anchor = next.selectionAnchorID ?? next.activeID ?? id
            if displayed.contains(anchor), displayed.contains(id) {
                selection.extend(to: id, from: anchor, in: displayed)
                next.selectedIDs = selection.ids
            } else {
                next.selectedIDs = [id]
            }
            next.activeID = id
            next.selectionAnchorID = anchor
        }
        return next
    }

    // MARK: - Helpers

    private mutating func rebuildMemberIndex() {
        var index: [LightTableItemID: LightTableItemID] = [:]
        index.reserveCapacity(itemsByID.count)
        for id in customOrder {
            guard let item = itemsByID[id] else { continue }
            for member in item.memberIDs {
                if index[member] == nil {
                    index[member] = id
                }
            }
        }
        memberIndex = index
    }

    private mutating func pruneSelection() {
        selectedIDs = selectedIDs.filter { itemsByID[$0] != nil }
        if activeID.flatMap({ itemsByID[$0] }) == nil {
            activeID = displayedIDs.first
        }
        if let anchor = selectionAnchorID, itemsByID[anchor] == nil {
            selectionAnchorID = nil
        }
    }

    private static func labelRank(_ label: ColorLabel) -> Int {
        switch label {
        case .red: 0
        case .yellow: 1
        case .green: 2
        case .blue: 3
        case .purple: 4
        }
    }

    private static func isOrderedBefore(
        _ lhs: LightTableItem,
        _ rhs: LightTableItem,
        by field: LightTableSortField,
        direction: SortDirection
    ) -> Bool {
        let ascending = direction == .ascending
        switch field {
        case .custom:
            return lhs.id < rhs.id
        case .captureTime:
            if lhs.sortDate != rhs.sortDate {
                return ascending ? lhs.sortDate < rhs.sortDate : lhs.sortDate > rhs.sortDate
            }
            return tieBreak(lhs, rhs)
        case .filename:
            let nameOrder = lhs.fileName.localizedStandardCompare(rhs.fileName)
            if nameOrder != .orderedSame {
                return ascending ? nameOrder == .orderedAscending : nameOrder == .orderedDescending
            }
            return lhs.id < rhs.id
        case .rating:
            let lhsRating = lhs.decision.rating
            let rhsRating = rhs.decision.rating
            if lhsRating != rhsRating {
                return ascending ? lhsRating < rhsRating : lhsRating > rhsRating
            }
            return tieBreak(lhs, rhs)
        case .colorLabel:
            switch (lhs.decision.label, rhs.decision.label) {
            case let (lhsLabel?, rhsLabel?):
                let lhsRank = labelRank(lhsLabel)
                let rhsRank = labelRank(rhsLabel)
                if lhsRank != rhsRank {
                    return ascending ? lhsRank < rhsRank : lhsRank > rhsRank
                }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }
            return tieBreak(lhs, rhs)
        }
    }

    private static func tieBreak(_ lhs: LightTableItem, _ rhs: LightTableItem) -> Bool {
        let nameOrder = lhs.fileName.localizedStandardCompare(rhs.fileName)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return lhs.id < rhs.id
    }
}
