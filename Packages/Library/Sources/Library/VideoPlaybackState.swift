import Foundation

/// Validated non-negative playback timestamp in seconds.
public struct PlaybackTime: Sendable, Hashable, Comparable {
    public let seconds: Double

    public init?(seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        self.seconds = seconds
    }

    public init(clamping seconds: Double) {
        if seconds.isFinite, seconds > 0 {
            self.seconds = seconds
        } else {
            self.seconds = 0
        }
    }

    public static let zero = PlaybackTime(clamping: 0)

    public var formatted: String {
        let total = Int(floor(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours):\(Self.twoDigits(minutes)):\(Self.twoDigits(secs))"
        }
        return "\(minutes):\(Self.twoDigits(secs))"
    }

    public static func < (lhs: PlaybackTime, rhs: PlaybackTime) -> Bool {
        lhs.seconds < rhs.seconds
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

/// Validated playback position bounded by a video's duration.
public struct PlaybackTimeline: Sendable, Equatable {
    public let position: PlaybackTime
    public let duration: VideoDuration

    public init(position: PlaybackTime, duration: VideoDuration) {
        let clamped = min(position.seconds, duration.seconds)
        self.position = PlaybackTime(clamping: clamped)
        self.duration = duration
    }

    public var progress: Double {
        guard duration.seconds > 0 else { return 0 }
        return min(max(position.seconds / duration.seconds, 0), 1)
    }

    public func clampedTime(seconds: Double) -> PlaybackTime {
        guard seconds.isFinite else { return .zero }
        return PlaybackTime(clamping: min(max(seconds, 0), duration.seconds))
    }

    public func time(forFraction fraction: Double) -> PlaybackTime {
        guard fraction.isFinite else { return .zero }
        let clampedFraction = min(max(fraction, 0), 1)
        return PlaybackTime(clamping: clampedFraction * duration.seconds)
    }
}

/// Side effects emitted by `VideoPlaybackState.handle(_:)` for the shell player to execute.
public enum VideoPlaybackEffect: Sendable, Equatable {
    case stopPlayer
    case loadPoster(url: URL)
    case prepareAndPlay(url: URL, startAt: Double)
    case prepareAndSeek(url: URL, to: Double)
    case play
    case pause
    case seek(to: Double)
}

/// Events driving Loupe video playback and scrub state transitions.
public enum VideoPlaybackEvent: Sendable, Equatable {
    case selectVideo(url: URL, knownDuration: VideoDuration?)
    case clear
    case posterLoaded(url: URL, duration: VideoDuration?)
    case posterFailed(url: URL, reason: String)
    case togglePlayPause
    case seekRelative(seconds: Double)
    case beginScrub(fraction: Double)
    case updateScrub(fraction: Double)
    case endScrub(fraction: Double)
    case playerReady(url: URL, duration: VideoDuration)
    case playerProgress(url: URL, seconds: Double)
    case playerReachedEnd(url: URL)
    case playerFailed(url: URL, reason: String)
}

/// Pure state machine for poster-first video playback and scrubbing in Loupe (ADR-017).
public enum VideoPlaybackState: Sendable, Equatable {
    public static let seekStepSeconds: Double = 5.0

    case idle
    case posterLoading(url: URL, knownDuration: VideoDuration?)
    case posterReady(url: URL, duration: VideoDuration?)
    case preparingPlayback(url: URL, duration: VideoDuration?, targetSeconds: Double, autoPlay: Bool)
    case playing(url: URL, timeline: PlaybackTimeline)
    case paused(url: URL, timeline: PlaybackTimeline)
    case scrubbing(url: URL, timeline: PlaybackTimeline, resumeAfterScrub: Bool)
    case unsupported(url: URL, reason: String)

    public var url: URL? {
        switch self {
        case .idle:
            nil
        case .posterLoading(let url, _),
             .posterReady(let url, _),
             .preparingPlayback(let url, _, _, _),
             .playing(let url, _),
             .paused(let url, _),
             .scrubbing(let url, _, _),
             .unsupported(let url, _):
            url
        }
    }

    public var isPlaying: Bool {
        switch self {
        case .playing:
            true
        case .idle, .posterLoading, .posterReady, .preparingPlayback, .paused, .scrubbing, .unsupported:
            false
        }
    }

    public var isUnsupported: Bool {
        switch self {
        case .unsupported:
            true
        case .idle, .posterLoading, .posterReady, .preparingPlayback, .playing, .paused, .scrubbing:
            false
        }
    }

    public var unsupportedReason: String? {
        switch self {
        case .unsupported(_, let reason):
            reason
        case .idle, .posterLoading, .posterReady, .preparingPlayback, .playing, .paused, .scrubbing:
            nil
        }
    }

    public var duration: VideoDuration? {
        switch self {
        case .idle, .unsupported:
            nil
        case .posterLoading(_, let duration), .posterReady(_, let duration), .preparingPlayback(_, let duration, _, _):
            duration
        case .playing(_, let timeline), .paused(_, let timeline), .scrubbing(_, let timeline, _):
            timeline.duration
        }
    }

    public var timeline: PlaybackTimeline? {
        switch self {
        case .playing(_, let timeline), .paused(_, let timeline), .scrubbing(_, let timeline, _):
            timeline
        case .idle, .posterLoading, .posterReady, .preparingPlayback, .unsupported:
            nil
        }
    }

    public var canControlPlayback: Bool {
        switch self {
        case .idle, .unsupported:
            false
        case .posterLoading, .posterReady, .preparingPlayback, .playing, .paused, .scrubbing:
            true
        }
    }

    public mutating func handle(_ event: VideoPlaybackEvent) -> [VideoPlaybackEffect] {
        switch event {
        case .selectVideo(let url, let knownDuration):
            if self.url == url, self != .idle {
                return []
            }
            let wasActive = self != .idle
            self = .posterLoading(url: url, knownDuration: knownDuration)
            return wasActive ? [.stopPlayer, .loadPoster(url: url)] : [.loadPoster(url: url)]

        case .clear:
            guard self != .idle else { return [] }
            self = .idle
            return [.stopPlayer]

        case .posterLoaded(let eventURL, let duration):
            guard eventURL == self.url else { return [] }
            switch self {
            case .posterLoading(let url, let known):
                self = .posterReady(url: url, duration: duration ?? known)
            case .preparingPlayback(let url, let known, let target, let autoPlay):
                self = .preparingPlayback(url: url, duration: duration ?? known, targetSeconds: target, autoPlay: autoPlay)
            case .idle, .posterReady, .playing, .paused, .scrubbing, .unsupported:
                break
            }
            return []

        case .posterFailed(let eventURL, let reason):
            guard eventURL == self.url else { return [] }
            switch self {
            case .posterLoading(let url, _):
                self = .unsupported(url: url, reason: reason)
                return [.stopPlayer]
            case .idle, .posterReady, .preparingPlayback, .playing, .paused, .scrubbing, .unsupported:
                return []
            }

        case .togglePlayPause:
            switch self {
            case .posterLoading(let url, let duration), .posterReady(let url, let duration):
                self = .preparingPlayback(url: url, duration: duration, targetSeconds: 0, autoPlay: true)
                return [.prepareAndPlay(url: url, startAt: 0)]

            case .preparingPlayback(let url, let duration, let target, let autoPlay):
                self = .preparingPlayback(url: url, duration: duration, targetSeconds: target, autoPlay: !autoPlay)
                return []

            case .playing(let url, let timeline):
                self = .paused(url: url, timeline: timeline)
                return [.pause]

            case .paused(let url, let timeline):
                if timeline.duration.seconds > 0, timeline.position.seconds >= timeline.duration.seconds - 0.05 {
                    let restarted = PlaybackTimeline(position: .zero, duration: timeline.duration)
                    self = .playing(url: url, timeline: restarted)
                    return [.seek(to: 0), .play]
                }
                self = .playing(url: url, timeline: timeline)
                return [.play]

            case .scrubbing(let url, let timeline, let resume):
                self = .scrubbing(url: url, timeline: timeline, resumeAfterScrub: !resume)
                return []

            case .idle, .unsupported:
                return []
            }

        case .seekRelative(let delta):
            let safeDelta = delta.isFinite ? delta : 0
            switch self {
            case .posterLoading(let url, let duration), .posterReady(let url, let duration):
                let target = clampTarget(safeDelta, duration: duration)
                self = .preparingPlayback(url: url, duration: duration, targetSeconds: target, autoPlay: false)
                return [.prepareAndSeek(url: url, to: target)]

            case .preparingPlayback(let url, let duration, let target, let autoPlay):
                let nextTarget = clampTarget(target + safeDelta, duration: duration)
                self = .preparingPlayback(url: url, duration: duration, targetSeconds: nextTarget, autoPlay: autoPlay)
                return []

            case .playing(let url, let timeline):
                let nextPos = timeline.clampedTime(seconds: timeline.position.seconds + safeDelta)
                let updated = PlaybackTimeline(position: nextPos, duration: timeline.duration)
                self = .playing(url: url, timeline: updated)
                return [.seek(to: nextPos.seconds)]

            case .paused(let url, let timeline):
                let nextPos = timeline.clampedTime(seconds: timeline.position.seconds + safeDelta)
                let updated = PlaybackTimeline(position: nextPos, duration: timeline.duration)
                self = .paused(url: url, timeline: updated)
                return [.seek(to: nextPos.seconds)]

            case .scrubbing(let url, let timeline, let resume):
                let nextPos = timeline.clampedTime(seconds: timeline.position.seconds + safeDelta)
                let updated = PlaybackTimeline(position: nextPos, duration: timeline.duration)
                self = .scrubbing(url: url, timeline: updated, resumeAfterScrub: resume)
                return [.seek(to: nextPos.seconds)]

            case .idle, .unsupported:
                return []
            }

        case .beginScrub(let fraction):
            switch self {
            case .posterLoading(let url, let duration?), .posterReady(let url, let duration?):
                let pos = PlaybackTimeline(position: .zero, duration: duration).time(forFraction: fraction)
                let timeline = PlaybackTimeline(position: pos, duration: duration)
                self = .scrubbing(url: url, timeline: timeline, resumeAfterScrub: false)
                return [.prepareAndSeek(url: url, to: pos.seconds)]

            case .playing(let url, let timeline):
                let pos = timeline.time(forFraction: fraction)
                let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
                self = .scrubbing(url: url, timeline: updated, resumeAfterScrub: true)
                return [.pause, .seek(to: pos.seconds)]

            case .paused(let url, let timeline):
                let pos = timeline.time(forFraction: fraction)
                let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
                self = .scrubbing(url: url, timeline: updated, resumeAfterScrub: false)
                return [.seek(to: pos.seconds)]

            case .scrubbing(let url, let timeline, let resume):
                let pos = timeline.time(forFraction: fraction)
                let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
                self = .scrubbing(url: url, timeline: updated, resumeAfterScrub: resume)
                return [.seek(to: pos.seconds)]

            case .idle, .posterLoading(_, nil), .posterReady(_, nil), .preparingPlayback, .unsupported:
                return []
            }

        case .updateScrub(let fraction):
            guard case .scrubbing(let url, let timeline, let resume) = self else { return [] }
            let pos = timeline.time(forFraction: fraction)
            let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
            self = .scrubbing(url: url, timeline: updated, resumeAfterScrub: resume)
            return [.seek(to: pos.seconds)]

        case .endScrub(let fraction):
            guard case .scrubbing(let url, let timeline, let resume) = self else { return [] }
            let pos = timeline.time(forFraction: fraction)
            let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
            if resume {
                self = .playing(url: url, timeline: updated)
                return [.seek(to: pos.seconds), .play]
            } else {
                self = .paused(url: url, timeline: updated)
                return [.seek(to: pos.seconds)]
            }

        case .playerReady(let eventURL, let duration):
            guard eventURL == self.url else { return [] }
            switch self {
            case .preparingPlayback(let url, _, let target, let autoPlay):
                let clamped = PlaybackTimeline(position: .zero, duration: duration).clampedTime(seconds: target)
                let timeline = PlaybackTimeline(position: clamped, duration: duration)
                if autoPlay {
                    self = .playing(url: url, timeline: timeline)
                    return clamped.seconds > 0 ? [.seek(to: clamped.seconds), .play] : [.play]
                } else {
                    self = .paused(url: url, timeline: timeline)
                    return [.seek(to: clamped.seconds)]
                }

            case .scrubbing(let url, let oldTimeline, let resume):
                let timeline = PlaybackTimeline(position: oldTimeline.position, duration: duration)
                self = .scrubbing(url: url, timeline: timeline, resumeAfterScrub: resume)
                return [.seek(to: timeline.position.seconds)]

            case .idle, .posterLoading, .posterReady, .playing, .paused, .unsupported:
                return []
            }

        case .playerProgress(let eventURL, let seconds):
            guard eventURL == self.url else { return [] }
            switch self {
            case .playing(let url, let timeline):
                let pos = timeline.clampedTime(seconds: seconds)
                self = .playing(url: url, timeline: PlaybackTimeline(position: pos, duration: timeline.duration))
            case .paused(let url, let timeline):
                let pos = timeline.clampedTime(seconds: seconds)
                self = .paused(url: url, timeline: PlaybackTimeline(position: pos, duration: timeline.duration))
            case .idle, .posterLoading, .posterReady, .preparingPlayback, .scrubbing, .unsupported:
                break
            }
            return []

        case .playerReachedEnd(let eventURL):
            guard eventURL == self.url else { return [] }
            switch self {
            case .playing(let url, let timeline):
                let end = PlaybackTimeline(position: PlaybackTime(clamping: timeline.duration.seconds), duration: timeline.duration)
                self = .paused(url: url, timeline: end)
                return [.pause]
            case .idle, .posterLoading, .posterReady, .preparingPlayback, .paused, .scrubbing, .unsupported:
                return []
            }

        case .playerFailed(let eventURL, let reason):
            guard eventURL == self.url else { return [] }
            self = .unsupported(url: eventURL, reason: reason)
            return [.stopPlayer]
        }
    }

    private func clampTarget(_ seconds: Double, duration: VideoDuration?) -> Double {
        let nonNegative = max(seconds, 0)
        if let duration {
            return min(nonNegative, duration.seconds)
        }
        return nonNegative
    }
}
