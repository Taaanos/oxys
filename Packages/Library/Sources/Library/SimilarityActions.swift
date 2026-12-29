import Foundation

/// Sibling cull actions available inside a visual similarity group (`ADR-020`).
public enum SimilarityAction: String, CaseIterable, Hashable, Sendable {
    case reject
    case clearStars
    case demoteOneStar

    public var undoStepName: String {
        switch self {
        case .reject: "Reject Rest of Group"
        case .clearStars: "Clear Stars on Rest of Group"
        case .demoteOneStar: "Demote Rest by 1 Star"
        }
    }
}

/// Pure confirmation-dialog copy for bulk stack and similarity-group cull actions.
public struct BulkActionConfirmation: Equatable, Sendable {
    public let title: String
    public let message: String
    public let confirmButtonTitle: String

    public init(title: String, message: String, confirmButtonTitle: String) {
        self.title = title
        self.message = message
        self.confirmButtonTitle = confirmButtonTitle
    }

    public static func rejectRestOfStack(count: Int, keptStarred: Int) -> Self {
        BulkActionConfirmation(
            title: "Reject \(count.formatted()) unstarred frames in this stack?",
            message: rejectMessage(keptStarred: keptStarred),
            confirmButtonTitle: "Reject \(count.formatted()) Frames"
        )
    }

    public static func similarity(_ action: SimilarityAction, count: Int, keptStarred: Int) -> Self {
        switch action {
        case .reject:
            BulkActionConfirmation(
                title: "Reject \(count.formatted()) unstarred frames in this group?",
                message: rejectMessage(keptStarred: keptStarred),
                confirmButtonTitle: "Reject \(count.formatted()) Frames"
            )
        case .clearStars:
            BulkActionConfirmation(
                title: "Clear stars on \(count.formatted()) frames in this group?",
                message: "You can undo this with ⌘Z.",
                confirmButtonTitle: "Clear Stars on \(count.formatted()) Frames"
            )
        case .demoteOneStar:
            BulkActionConfirmation(
                title: "Demote \(count.formatted()) frames in this group by 1 star?",
                message: "You can undo this with ⌘Z.",
                confirmButtonTitle: "Demote \(count.formatted()) Frames"
            )
        }
    }

    private static func rejectMessage(keptStarred: Int) -> String {
        guard keptStarred > 0 else { return "You can undo this with ⌘Z." }
        let keptLabel = keptStarred == 1 ? "1 starred frame" : "\(keptStarred.formatted()) starred frames"
        return "\(keptLabel) will be kept. You can undo this with ⌘Z."
    }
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
                        let next = current.withRating(.rejected)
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

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) similarity group, mirroring `BurstGrouping.step`.
    /// Forward lands on the first unblocked member of the next group. Backward jumps to the first unblocked earlier
    /// member of the current group, or else the first unblocked member of the previous group.
    public static func step(
        in groups: [SimilarityGroup],
        currentURL: URL?,
        direction: Int,
        avoiding blockedURL: URL? = nil
    ) -> URL? {
        guard !groups.isEmpty, direction != 0 else { return nil }

        func firstUnblocked(in urls: ArraySlice<URL>) -> URL? {
            urls.first { $0 != blockedURL }
        }

        var found: (groupIndex: Int, memberIndex: Int)?
        if let currentURL {
            outer: for (groupIndex, group) in groups.enumerated() {
                if let memberIndex = group.memberURLs.firstIndex(of: currentURL) {
                    found = (groupIndex, memberIndex)
                    break outer
                }
            }
        }

        guard let location = found else {
            for group in groups {
                if let target = firstUnblocked(in: group.memberURLs[...]) {
                    return target
                }
            }
            return nil
        }

        if direction > 0 {
            for groupIndex in (location.groupIndex + 1)..<groups.count {
                if let target = firstUnblocked(in: groups[groupIndex].memberURLs[...]) {
                    return target
                }
            }
            return nil
        } else {
            if location.memberIndex > 0,
               let target = firstUnblocked(in: groups[location.groupIndex].memberURLs[..<location.memberIndex]) {
                return target
            }
            if location.groupIndex > 0 {
                for groupIndex in stride(from: location.groupIndex - 1, through: 0, by: -1) {
                    if let target = firstUnblocked(in: groups[groupIndex].memberURLs[...]) {
                        return target
                    }
                }
            }
            return nil
        }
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
