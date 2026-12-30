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

/// File metadata version used to detect in-place edits of an active video.
public struct VideoFileVersion: Sendable, Equatable {
    public let fileSize: Int
    public let modificationDate: Date

    public init(fileSize: Int, modificationDate: Date) {
        self.fileSize = fileSize
        self.modificationDate = modificationDate
    }
}

/// Identifies a video URL and optional file version inside `VideoPlaybackState`.
public struct VideoTarget: Sendable, Equatable {
    public let url: URL
    public let version: VideoFileVersion?

    public init(url: URL, version: VideoFileVersion? = nil) {
        self.url = url
        self.version = version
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
    case selectVideo(url: URL, version: VideoFileVersion? = nil, knownDuration: VideoDuration?)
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
    case posterLoading(target: VideoTarget, knownDuration: VideoDuration?)
    case posterReady(target: VideoTarget, duration: VideoDuration?)
    case preparingPlayback(target: VideoTarget, duration: VideoDuration?, targetSeconds: Double, autoPlay: Bool)
    case playing(target: VideoTarget, timeline: PlaybackTimeline)
    case paused(target: VideoTarget, timeline: PlaybackTimeline)
    case scrubbing(target: VideoTarget, timeline: PlaybackTimeline, resumeAfterScrub: Bool)
    case unsupported(target: VideoTarget, reason: String)

    public var target: VideoTarget? {
        switch self {
        case .idle:
            nil
        case .posterLoading(let target, _),
             .posterReady(let target, _),
             .preparingPlayback(let target, _, _, _),
             .playing(let target, _),
             .paused(let target, _),
             .scrubbing(let target, _, _),
             .unsupported(let target, _):
            target
        }
    }

    public var url: URL? { target?.url }
    public var fileVersion: VideoFileVersion? { target?.version }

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
        case .selectVideo(let url, let version, let knownDuration):
            let nextTarget = VideoTarget(url: url, version: version)
            if self.target == nextTarget, self != .idle {
                return []
            }
            let wasActive = self != .idle
            self = .posterLoading(target: nextTarget, knownDuration: knownDuration)
            return wasActive ? [.stopPlayer, .loadPoster(url: url)] : [.loadPoster(url: url)]

        case .clear:
            guard self != .idle else { return [] }
            self = .idle
            return [.stopPlayer]

        case .posterLoaded(let eventURL, let duration):
            guard eventURL == self.url else { return [] }
            switch self {
            case .posterLoading(let target, let known):
                self = .posterReady(target: target, duration: duration ?? known)
            case .preparingPlayback(let target, let known, let targetSeconds, let autoPlay):
                self = .preparingPlayback(target: target, duration: duration ?? known, targetSeconds: targetSeconds, autoPlay: autoPlay)
            case .idle, .posterReady, .playing, .paused, .scrubbing, .unsupported:
                break
            }
            return []

        case .posterFailed(let eventURL, let reason):
            guard eventURL == self.url else { return [] }
            switch self {
            case .posterLoading(let target, _):
                self = .unsupported(target: target, reason: reason)
                return [.stopPlayer]
            case .idle, .posterReady, .preparingPlayback, .playing, .paused, .scrubbing, .unsupported:
                return []
            }

        case .togglePlayPause:
            switch self {
            case .posterLoading(let target, let duration), .posterReady(let target, let duration):
                self = .preparingPlayback(target: target, duration: duration, targetSeconds: 0, autoPlay: true)
                return [.prepareAndPlay(url: target.url, startAt: 0)]

            case .preparingPlayback(let target, let duration, let targetSeconds, let autoPlay):
                self = .preparingPlayback(target: target, duration: duration, targetSeconds: targetSeconds, autoPlay: !autoPlay)
                return []

            case .playing(let target, let timeline):
                self = .paused(target: target, timeline: timeline)
                return [.pause]

            case .paused(let target, let timeline):
                if timeline.duration.seconds > 0, timeline.position.seconds >= timeline.duration.seconds - 0.05 {
                    let restarted = PlaybackTimeline(position: .zero, duration: timeline.duration)
                    self = .playing(target: target, timeline: restarted)
                    return [.seek(to: 0), .play]
                }
                self = .playing(target: target, timeline: timeline)
                return [.play]

            case .scrubbing(let target, let timeline, let resume):
                self = .scrubbing(target: target, timeline: timeline, resumeAfterScrub: !resume)
                return []

            case .idle, .unsupported:
                return []
            }

        case .seekRelative(let delta):
            let safeDelta = delta.isFinite ? delta : 0
            switch self {
            case .posterLoading(let target, let duration), .posterReady(let target, let duration):
                let seconds = clampTarget(safeDelta, duration: duration)
                self = .preparingPlayback(target: target, duration: duration, targetSeconds: seconds, autoPlay: false)
                return [.prepareAndSeek(url: target.url, to: seconds)]

            case .preparingPlayback(let target, let duration, let targetSeconds, let autoPlay):
                let nextTarget = clampTarget(targetSeconds + safeDelta, duration: duration)
                self = .preparingPlayback(target: target, duration: duration, targetSeconds: nextTarget, autoPlay: autoPlay)
                return []

            case .playing(let target, let timeline):
                let nextPos = timeline.clampedTime(seconds: timeline.position.seconds + safeDelta)
                let updated = PlaybackTimeline(position: nextPos, duration: timeline.duration)
                self = .playing(target: target, timeline: updated)
                return [.seek(to: nextPos.seconds)]

            case .paused(let target, let timeline):
                let nextPos = timeline.clampedTime(seconds: timeline.position.seconds + safeDelta)
                let updated = PlaybackTimeline(position: nextPos, duration: timeline.duration)
                self = .paused(target: target, timeline: updated)
                return [.seek(to: nextPos.seconds)]

            case .scrubbing(let target, let timeline, let resume):
                let nextPos = timeline.clampedTime(seconds: timeline.position.seconds + safeDelta)
                let updated = PlaybackTimeline(position: nextPos, duration: timeline.duration)
                self = .scrubbing(target: target, timeline: updated, resumeAfterScrub: resume)
                return [.seek(to: nextPos.seconds)]

            case .idle, .unsupported:
                return []
            }

        case .beginScrub(let fraction):
            switch self {
            case .posterLoading(let target, let duration?), .posterReady(let target, let duration?):
                let pos = PlaybackTimeline(position: .zero, duration: duration).time(forFraction: fraction)
                let timeline = PlaybackTimeline(position: pos, duration: duration)
                self = .scrubbing(target: target, timeline: timeline, resumeAfterScrub: false)
                return [.prepareAndSeek(url: target.url, to: pos.seconds)]

            case .playing(let target, let timeline):
                let pos = timeline.time(forFraction: fraction)
                let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
                self = .scrubbing(target: target, timeline: updated, resumeAfterScrub: true)
                return [.pause, .seek(to: pos.seconds)]

            case .paused(let target, let timeline):
                let pos = timeline.time(forFraction: fraction)
                let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
                self = .scrubbing(target: target, timeline: updated, resumeAfterScrub: false)
                return [.seek(to: pos.seconds)]

            case .scrubbing(let target, let timeline, let resume):
                let pos = timeline.time(forFraction: fraction)
                let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
                self = .scrubbing(target: target, timeline: updated, resumeAfterScrub: resume)
                return [.seek(to: pos.seconds)]

            case .idle, .posterLoading(_, nil), .posterReady(_, nil), .preparingPlayback, .unsupported:
                return []
            }

        case .updateScrub(let fraction):
            guard case .scrubbing(let target, let timeline, let resume) = self else { return [] }
            let pos = timeline.time(forFraction: fraction)
            let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
            self = .scrubbing(target: target, timeline: updated, resumeAfterScrub: resume)
            return [.seek(to: pos.seconds)]

        case .endScrub(let fraction):
            guard case .scrubbing(let target, let timeline, let resume) = self else { return [] }
            let pos = timeline.time(forFraction: fraction)
            let updated = PlaybackTimeline(position: pos, duration: timeline.duration)
            if resume {
                self = .playing(target: target, timeline: updated)
                return [.seek(to: pos.seconds), .play]
            } else {
                self = .paused(target: target, timeline: updated)
                return [.seek(to: pos.seconds)]
            }

        case .playerReady(let eventURL, let duration):
            guard eventURL == self.url else { return [] }
            switch self {
            case .preparingPlayback(let target, _, let targetSeconds, let autoPlay):
                let clamped = PlaybackTimeline(position: .zero, duration: duration).clampedTime(seconds: targetSeconds)
                let timeline = PlaybackTimeline(position: clamped, duration: duration)
                if autoPlay {
                    self = .playing(target: target, timeline: timeline)
                    return clamped.seconds > 0 ? [.seek(to: clamped.seconds), .play] : [.play]
                } else {
                    self = .paused(target: target, timeline: timeline)
                    return [.seek(to: clamped.seconds)]
                }

            case .scrubbing(let target, let oldTimeline, let resume):
                let timeline = PlaybackTimeline(position: oldTimeline.position, duration: duration)
                self = .scrubbing(target: target, timeline: timeline, resumeAfterScrub: resume)
                return [.seek(to: timeline.position.seconds)]

            case .idle, .posterLoading, .posterReady, .playing, .paused, .unsupported:
                return []
            }

        case .playerProgress(let eventURL, let seconds):
            guard eventURL == self.url else { return [] }
            switch self {
            case .playing(let target, let timeline):
                let pos = timeline.clampedTime(seconds: seconds)
                self = .playing(target: target, timeline: PlaybackTimeline(position: pos, duration: timeline.duration))
            case .paused(let target, let timeline):
                let pos = timeline.clampedTime(seconds: seconds)
                self = .paused(target: target, timeline: PlaybackTimeline(position: pos, duration: timeline.duration))
            case .idle, .posterLoading, .posterReady, .preparingPlayback, .scrubbing, .unsupported:
                break
            }
            return []

        case .playerReachedEnd(let eventURL):
            guard eventURL == self.url else { return [] }
            switch self {
            case .playing(let target, let timeline):
                let end = PlaybackTimeline(position: PlaybackTime(clamping: timeline.duration.seconds), duration: timeline.duration)
                self = .paused(target: target, timeline: end)
                return [.pause]
            case .idle, .posterLoading, .posterReady, .preparingPlayback, .paused, .scrubbing, .unsupported:
                return []
            }

        case .playerFailed(let eventURL, let reason):
            guard eventURL == self.url, let currentTarget = self.target else { return [] }
            self = .unsupported(target: currentTarget, reason: reason)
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
