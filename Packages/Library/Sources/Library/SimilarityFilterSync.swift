import Foundation

/// Tracks whether filter edits during an active Similarity session require a debounced rebuild (`BUG-05`).
public struct SimilarityFilterSync: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case cancelPendingRebuild
        case scheduleRebuild
    }

    private enum State: Equatable, Sendable {
        case inactive
        case tracking(snapshotCriteria: PhotoFilter.NarrowingCriteria?)
        case pendingRebuild(
            snapshotCriteria: PhotoFilter.NarrowingCriteria?,
            pendingCriteria: PhotoFilter.NarrowingCriteria?
        )
    }

    private var state: State = .inactive

    public init() {}

    public var isPendingRebuild: Bool {
        switch state {
        case .inactive, .tracking: false
        case .pendingRebuild: true
        }
    }

    public mutating func beginSession(filter: PhotoFilter) {
        state = .tracking(snapshotCriteria: filter.effectiveNarrowing)
    }

    public mutating func endSession() {
        state = .inactive
    }

    public mutating func filterChanged(to filter: PhotoFilter) -> Action {
        let next = filter.effectiveNarrowing
        switch state {
        case .inactive:
            return .none
        case .tracking(let snapshotCriteria):
            guard next != snapshotCriteria else { return .none }
            state = .pendingRebuild(snapshotCriteria: snapshotCriteria, pendingCriteria: next)
            return .scheduleRebuild
        case .pendingRebuild(let snapshotCriteria, let pendingCriteria):
            if next == snapshotCriteria {
                state = .tracking(snapshotCriteria: snapshotCriteria)
                return .cancelPendingRebuild
            }
            if next == pendingCriteria {
                return .none
            }
            state = .pendingRebuild(snapshotCriteria: snapshotCriteria, pendingCriteria: next)
            return .scheduleRebuild
        }
    }

    public mutating func debounceFired(currentFilter: PhotoFilter) -> Bool {
        switch state {
        case .inactive, .tracking:
            return false
        case .pendingRebuild(let snapshotCriteria, _):
            state = .tracking(snapshotCriteria: snapshotCriteria)
            return currentFilter.effectiveNarrowing != snapshotCriteria
        }
    }
}

/// Formats VoiceOver and HUD announcements for filter changes without leaking stale similarity counts (`BUG-05`).
public enum FilterAnnouncement {
    public static func format(
        lead: String?,
        filter: PhotoFilter,
        shownCount: Int,
        totalCount: Int,
        similarityState: SimilaritySessionState,
        willRebuildSimilarity: Bool
    ) -> String {
        let state: String
        switch similarityState {
        case .inactive:
            state = filter.isNarrowing
                ? "\(shownCount.formatted()) of \(totalCount.formatted()) shown, \(filter.summary)"
                : "\(totalCount.formatted()) shown"
        case .indexing:
            state = filter.isNarrowing
                ? "Updating similar photos, \(filter.summary)"
                : "Updating similar photos…"
        case .ready:
            if willRebuildSimilarity {
                state = filter.isNarrowing
                    ? "Updating similar photos, \(filter.summary)"
                    : "Updating similar photos…"
            } else if filter.isNarrowing {
                state = "\(shownCount.formatted()) of \(totalCount.formatted()) shown, \(filter.summary)"
            } else {
                state = "\(shownCount.formatted()) of \(totalCount.formatted()) shown"
            }
        case .failed:
            if willRebuildSimilarity {
                state = filter.isNarrowing
                    ? "Updating similar photos, \(filter.summary)"
                    : "Updating similar photos…"
            } else {
                state = filter.isNarrowing
                    ? "\(shownCount.formatted()) of \(totalCount.formatted()) shown, \(filter.summary)"
                    : "\(totalCount.formatted()) shown"
            }
        }
        return [lead, state].compactMap { $0 }.joined(separator: ". ")
    }
}
