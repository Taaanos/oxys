import Foundation

/// Sibling cull actions available inside a visual similarity group (`ADR-020`).
public enum SimilarityAction: String, CaseIterable, Hashable, Sendable {
    case reject
    case clearStars
    case demoteOneStar
}

/// One planned decision mutation on a sibling member of a similarity group.
public struct SimilaritySiblingChange: Equatable, Sendable {
    public let url: URL
    public let from: Decision
    public let to: Decision

    public init(url: URL, from: Decision, to: Decision) {
        self.url = url
        self.from = from
        self.to = to
    }
}

/// Result of planning a sibling action on one or more similarity groups.
public struct SimilarityActionResult: Equatable, Sendable {
    public let action: SimilarityAction
    public let changes: [SimilaritySiblingChange]
    public let keptStarredCount: Int
    public let alreadyRejectedCount: Int
    public let unaffectedCount: Int

    public static let confirmationThreshold = RejectRestResult.confirmationThreshold

    public init(
        action: SimilarityAction,
        changes: [SimilaritySiblingChange],
        keptStarredCount: Int,
        alreadyRejectedCount: Int,
        unaffectedCount: Int
    ) {
        self.action = action
        self.changes = changes
        self.keptStarredCount = keptStarredCount
        self.alreadyRejectedCount = alreadyRejectedCount
        self.unaffectedCount = unaffectedCount
    }

    public static func empty(for action: SimilarityAction) -> SimilarityActionResult {
        SimilarityActionResult(
            action: action,
            changes: [],
            keptStarredCount: 0,
            alreadyRejectedCount: 0,
            unaffectedCount: 0
        )
    }

    public var targets: [URL] { changes.map(\.url) }
    public var requiresConfirmation: Bool { changes.count >= Self.confirmationThreshold }

    /// Human-readable confirmation phrase for HUD and VoiceOver.
    public var summary: String {
        switch action {
        case .reject:
            if changes.isEmpty {
                if keptStarredCount > 0 {
                    return "No unstarred frames left in group (\(keptStarredCount) starred kept)"
                }
                return "All other frames in group already rejected"
            }
            let base = changes.count == 1
                ? "Rejected 1 frame in group"
                : "Rejected \(changes.count) frames in group"
            return keptStarredCount > 0 ? "\(base) (\(keptStarredCount) starred kept)" : base

        case .clearStars:
            if changes.isEmpty {
                return "No starred frames left in group"
            }
            return changes.count == 1
                ? "Cleared stars on 1 frame in group"
                : "Cleared stars on \(changes.count) frames in group"

        case .demoteOneStar:
            if changes.isEmpty {
                return "No starred frames left in group"
            }
            return changes.count == 1
                ? "Demoted 1 frame in group by 1 star"
                : "Demoted \(changes.count) frames in group by 1 star"
        }
    }
}

/// Pure rules for resolved-group detection and sibling culling actions (`ADR-020`).
public enum SimilarityActions: Sendable {
    /// Minimum star rating among members that were not rejected when the snapshot started.
    /// Returns `0` when all members were missing or already rejected.
    public static func initialMinStars(
        for group: SimilarityGroup,
        initialDecisions: [URL: Decision]
    ) -> Int {
        var minimum: Int?
        for url in group.memberURLs {
            let decision = initialDecisions[url] ?? .none
            guard !decision.isReject else { continue }
            let stars = decision.stars
            if let current = minimum {
                minimum = min(current, stars)
            } else {
                minimum = stars
            }
        }
        return minimum ?? 0
    }

    /// True when at most 1 unrejected member stays at or above `initialMinStars`.
    public static func isResolved(
        group: SimilarityGroup,
        initialMinStars: Int,
        currentDecisions: [URL: Decision]
    ) -> Bool {
        let floor = max(initialMinStars, 0)
        var remaining = 0
        for url in group.memberURLs {
            let decision = currentDecisions[url] ?? .none
            if !decision.isReject && decision.stars >= floor {
                remaining += 1
                if remaining > 1 { return false }
            }
        }
        return true
    }

    /// Convenience overload computing `initialMinStars` from `initialDecisions`.
    public static func isResolved(
        group: SimilarityGroup,
        initialDecisions: [URL: Decision],
        currentDecisions: [URL: Decision]
    ) -> Bool {
        let floor = initialMinStars(for: group, initialDecisions: initialDecisions)
        return isResolved(group: group, initialMinStars: floor, currentDecisions: currentDecisions)
    }

    /// Plans a sibling action keeping one keeper photo URL.
    public static func siblingTargets(
        for action: SimilarityAction,
        keeping keeperURL: URL,
        in groups: [SimilarityGroup],
        decisions: [URL: Decision]
    ) -> SimilarityActionResult {
        siblingTargets(for: action, keeping: [keeperURL], in: groups, decisions: decisions)
    }

    /// Plans a sibling action keeping all URLs in `keepers`, mirroring `BurstGrouping.rejectRest`.
    public static func siblingTargets(
        for action: SimilarityAction,
        keeping keepers: Set<URL>,
        in groups: [SimilarityGroup],
        decisions: [URL: Decision]
    ) -> SimilarityActionResult {
        guard !keepers.isEmpty else { return .empty(for: action) }

        let matchedGroups = groups.filter { group in
            group.memberURLs.contains { keepers.contains($0) }
        }
        guard !matchedGroups.isEmpty else { return .empty(for: action) }

        var changes: [SimilaritySiblingChange] = []
        var visited: Set<URL> = []
        var keptStarred = 0
        var alreadyRejected = 0
        var unaffected = 0

        for group in matchedGroups {
            for url in group.memberURLs where !keepers.contains(url) {
                guard visited.insert(url).inserted else { continue }
                let current = decisions[url] ?? .none

                switch action {
                case .reject:
                    if current.isReject {
                        alreadyRejected += 1
                    } else if current.stars > 0 {
                        keptStarred += 1
                    } else {
                        let next = Decision(rating: .rejected, label: current.label)
                        changes.append(SimilaritySiblingChange(url: url, from: current, to: next))
                    }

                case .clearStars:
                    if current.isReject {
                        alreadyRejected += 1
                    } else if current.stars > 0 {
                        let next = CullAction.setRating(0).applied(to: current)
                        changes.append(SimilaritySiblingChange(url: url, from: current, to: next))
                    } else {
                        unaffected += 1
                    }

                case .demoteOneStar:
                    if current.isReject {
                        alreadyRejected += 1
                    } else if current.stars > 0 {
                        let next = CullAction.stepRating(-1).applied(to: current)
                        changes.append(SimilaritySiblingChange(url: url, from: current, to: next))
                    } else {
                        unaffected += 1
                    }
                }
            }
        }

        return SimilarityActionResult(
            action: action,
            changes: changes,
            keptStarredCount: keptStarred,
            alreadyRejectedCount: alreadyRejected,
            unaffectedCount: unaffected
        )
    }

    /// Convenience overload deriving current decisions from a `Photo` array.
    public static func siblingTargets(
        for action: SimilarityAction,
        keeping keepers: Set<URL>,
        in groups: [SimilarityGroup],
        photos: [Photo]
    ) -> SimilarityActionResult {
        var decisions: [URL: Decision] = [:]
        decisions.reserveCapacity(photos.count)
        for photo in photos {
            decisions[photo.url] = photo.decision
        }
        return siblingTargets(for: action, keeping: keepers, in: groups, decisions: decisions)
    }
}
