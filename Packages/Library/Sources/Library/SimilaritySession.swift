import Foundation
import Imaging

/// Progress reported while building a similarity session snapshot.
public struct IndexingProgress: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case scanningCache
        case extracting
        case matching
    }

    public let completed: Int
    public let total: Int
    public let cacheHits: Int
    public let skippedVideoCount: Int
    public let phase: Phase

    public init(
        completed: Int,
        total: Int,
        cacheHits: Int = 0,
        skippedVideoCount: Int = 0,
        phase: Phase = .extracting
    ) {
        let safeTotal = max(total, 0)
        self.total = safeTotal
        self.completed = min(max(completed, 0), safeTotal)
        self.cacheHits = max(cacheHits, 0)
        self.skippedVideoCount = max(skippedVideoCount, 0)
        self.phase = phase
    }

    public var fraction: Double {
        total > 0 ? Double(completed) / Double(total) : 0
    }

    public var remaining: Int {
        max(total - completed, 0)
    }
}

/// Frozen similarity analysis snapshot whose group membership stays stable while culling decisions change.
public struct SimilaritySnapshot: Equatable, Sendable {
    public let items: [SimilarityItem]
    public let edges: [SimilarityEdge]
    public let initialDecisions: [URL: Decision]
    public let skippedVideoCount: Int
    public let threshold: SimilarityThreshold
    public let matchMode: SimilarityMatchMode
    public let hideResolved: Bool
    public let groups: [SimilarityGroup]

    public init(
        items: [SimilarityItem],
        edges: [SimilarityEdge],
        initialDecisions: [URL: Decision],
        skippedVideoCount: Int = 0,
        threshold: SimilarityThreshold = .default,
        matchMode: SimilarityMatchMode = .anywhere,
        hideResolved: Bool = false
    ) {
        self.items = items
        self.edges = edges
        self.initialDecisions = initialDecisions
        self.skippedVideoCount = max(skippedVideoCount, 0)
        self.threshold = threshold
        self.matchMode = matchMode
        self.hideResolved = hideResolved
        self.groups = SimilarityClustering.cluster(
            items: items,
            edges: edges,
            threshold: threshold,
            matchMode: matchMode
        )
    }

    /// Re-clusters from cached sparse edges when the threshold changes.
    public func withThreshold(_ newThreshold: SimilarityThreshold) -> SimilaritySnapshot {
        guard newThreshold != threshold else { return self }
        return SimilaritySnapshot(
            items: items,
            edges: edges,
            initialDecisions: initialDecisions,
            skippedVideoCount: skippedVideoCount,
            threshold: newThreshold,
            matchMode: matchMode,
            hideResolved: hideResolved
        )
    }

    /// Re-clusters from cached sparse edges when the match mode changes.
    public func withMatchMode(_ newMode: SimilarityMatchMode) -> SimilaritySnapshot {
        guard newMode != matchMode else { return self }
        return SimilaritySnapshot(
            items: items,
            edges: edges,
            initialDecisions: initialDecisions,
            skippedVideoCount: skippedVideoCount,
            threshold: threshold,
            matchMode: newMode,
            hideResolved: hideResolved
        )
    }

    /// Toggles resolved-group filtering without re-clustering.
    public func withHideResolved(_ hide: Bool) -> SimilaritySnapshot {
        guard hide != hideResolved else { return self }
        return SimilaritySnapshot(
            items: items,
            edges: edges,
            initialDecisions: initialDecisions,
            skippedVideoCount: skippedVideoCount,
            threshold: threshold,
            matchMode: matchMode,
            hideResolved: hide,
            groups: groups
        )
    }

    public var groupedPhotoCount: Int {
        groups.reduce(0) { $0 + $1.memberURLs.count }
    }

    public func isResolved(group: SimilarityGroup, currentDecisions: [URL: Decision]) -> Bool {
        SimilarityActions.isResolved(
            group: group,
            initialDecisions: initialDecisions,
            currentDecisions: currentDecisions
        )
    }

    public func visibleGroups(
        currentDecisions: [URL: Decision],
        keepingGroupID: Int? = nil
    ) -> [SimilarityGroup] {
        guard hideResolved else { return groups }
        return groups.filter { group in
            group.id == keepingGroupID || !isResolved(group: group, currentDecisions: currentDecisions)
        }
    }

    public func resolvedGroupCount(currentDecisions: [URL: Decision]) -> Int {
        groups.reduce(0) { count, group in
            count + (isResolved(group: group, currentDecisions: currentDecisions) ? 1 : 0)
        }
    }

    public func group(containing url: URL) -> SimilarityGroup? {
        groups.first { $0.memberURLs.contains(url) }
    }

    public func group(id: Int) -> SimilarityGroup? {
        groups.first { $0.id == id }
    }

    private init(
        items: [SimilarityItem],
        edges: [SimilarityEdge],
        initialDecisions: [URL: Decision],
        skippedVideoCount: Int,
        threshold: SimilarityThreshold,
        matchMode: SimilarityMatchMode,
        hideResolved: Bool,
        groups: [SimilarityGroup]
    ) {
        self.items = items
        self.edges = edges
        self.initialDecisions = initialDecisions
        self.skippedVideoCount = skippedVideoCount
        self.threshold = threshold
        self.matchMode = matchMode
        self.hideResolved = hideResolved
        self.groups = groups
    }
}

/// Pure events driving `SimilaritySessionState` transitions.
public enum SimilaritySessionEvent: Equatable, Sendable {
    case startIndexing(total: Int, skippedVideoCount: Int = 0)
    case updateProgress(IndexingProgress)
    case finishIndexing(SimilaritySnapshot)
    case fail(String)
    case cancel
    case exit
    case shedBuffers
    case setThreshold(SimilarityThreshold)
    case setMatchMode(SimilarityMatchMode)
    case setHideResolved(Bool)
}

/// Explicit lifecycle state machine for a Similar Photos session (`ADR-020`).
public enum SimilaritySessionState: Equatable, Sendable {
    case inactive
    case indexing(IndexingProgress)
    case ready(SimilaritySnapshot)
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .inactive: false
        case .indexing, .ready, .failed: true
        }
    }

    public var progress: IndexingProgress? {
        switch self {
        case .indexing(let progress): progress
        case .inactive, .ready, .failed: nil
        }
    }

    public var snapshot: SimilaritySnapshot? {
        switch self {
        case .ready(let snapshot): snapshot
        case .inactive, .indexing, .failed: nil
        }
    }

    public var failureMessage: String? {
        switch self {
        case .failed(let message): message
        case .inactive, .indexing, .ready: nil
        }
    }

    public func transitioning(on event: SimilaritySessionEvent) -> SimilaritySessionState {
        switch event {
        case .startIndexing(let total, let skippedVideoCount):
            return .indexing(IndexingProgress(
                completed: 0,
                total: total,
                cacheHits: 0,
                skippedVideoCount: skippedVideoCount,
                phase: .scanningCache
            ))

        case .updateProgress(let progress):
            switch self {
            case .indexing:
                return .indexing(progress)
            case .inactive, .ready, .failed:
                return self
            }

        case .finishIndexing(let snapshot):
            switch self {
            case .indexing:
                return .ready(snapshot)
            case .inactive, .ready, .failed:
                return self
            }

        case .fail(let message):
            switch self {
            case .indexing:
                return .failed(message)
            case .inactive, .ready, .failed:
                return self
            }

        case .cancel:
            switch self {
            case .indexing:
                return .inactive
            case .inactive, .ready, .failed:
                return self
            }

        case .exit, .shedBuffers:
            return .inactive

        case .setThreshold(let threshold):
            switch self {
            case .ready(let snapshot):
                return .ready(snapshot.withThreshold(threshold))
            case .inactive, .indexing, .failed:
                return self
            }

        case .setMatchMode(let mode):
            switch self {
            case .ready(let snapshot):
                return .ready(snapshot.withMatchMode(mode))
            case .inactive, .indexing, .failed:
                return self
            }

        case .setHideResolved(let hide):
            switch self {
            case .ready(let snapshot):
                return .ready(snapshot.withHideResolved(hide))
            case .inactive, .indexing, .failed:
                return self
            }
        }
    }

    public mutating func apply(_ event: SimilaritySessionEvent) {
        self = transitioning(on: event)
    }
}
