import Foundation

/// Explicit state machine for collapsed and expanded Live Photo pairs in Grid (ADR-018, B-35).
public struct LivePhotoExpansionState: Sendable, Equatable {
    public enum DefaultMode: String, Sendable, Equatable, CaseIterable, Codable {
        case collapsed
        case expanded

        public var title: String {
            switch self {
            case .collapsed: "Collapsed (One Cell)"
            case .expanded: "Expanded (Photo and Video)"
            }
        }
    }

    public private(set) var defaultMode: DefaultMode
    /// Still URLs whose Grid expansion state differs from `defaultMode`.
    public private(set) var overrides: Set<URL>

    public init(defaultMode: DefaultMode = .collapsed, overrides: Set<URL> = []) {
        self.defaultMode = defaultMode
        self.overrides = overrides
    }

    public func isExpanded(_ stillURL: URL) -> Bool {
        switch defaultMode {
        case .collapsed: overrides.contains(stillURL)
        case .expanded: !overrides.contains(stillURL)
        }
    }

    public func areAllExpanded(in stillURLs: Set<URL>) -> Bool {
        guard !stillURLs.isEmpty else { return defaultMode == .expanded }
        return stillURLs.allSatisfy { isExpanded($0) }
    }

    public mutating func toggle(_ stillURL: URL) {
        if overrides.contains(stillURL) {
            overrides.remove(stillURL)
        } else {
            overrides.insert(stillURL)
        }
    }

    public mutating func setExpanded(_ stillURL: URL) {
        switch defaultMode {
        case .collapsed: overrides.insert(stillURL)
        case .expanded: overrides.remove(stillURL)
        }
    }

    public mutating func setCollapsed(_ stillURL: URL) {
        switch defaultMode {
        case .collapsed: overrides.remove(stillURL)
        case .expanded: overrides.insert(stillURL)
        }
    }

    public mutating func setAll(_ mode: DefaultMode) {
        defaultMode = mode
        overrides.removeAll()
    }

    @discardableResult
    public mutating func toggleAll(in stillURLs: Set<URL>) -> DefaultMode {
        let next: DefaultMode = areAllExpanded(in: stillURLs) ? .collapsed : .expanded
        setAll(next)
        return next
    }

    public mutating func resetOverrides() {
        overrides.removeAll()
    }

    public mutating func removeOverride(_ stillURL: URL) {
        overrides.remove(stillURL)
    }
}

/// How a Grid or Film Strip cell participates in a Live Photo pair (ADR-018, B-35).
public enum LivePhotoCellState: Sendable, Equatable {
    case collapsed(stillURL: URL)
    case expandedStill(stillURL: URL)
    case expandedVideo(stillURL: URL)

    public var stillURL: URL {
        switch self {
        case .collapsed(let url), .expandedStill(let url), .expandedVideo(let url):
            url
        }
    }

    public var isExpanded: Bool {
        switch self {
        case .collapsed: false
        case .expandedStill, .expandedVideo: true
        }
    }

    public var isExpandedVideo: Bool {
        if case .expandedVideo = self { true } else { false }
    }
}

/// Pure projection expanding paired Live Photos into adjacent still and MOV cells when enabled (B-35).
public enum LivePhotoGridProjection {
    public static func expand(
        entries: [BurstGridEntry],
        pairs: [URL: LivePhotoPair],
        expansion: LivePhotoExpansionState,
        allowExpandedVideo: Bool = true,
        trustPhotoLivePhotoFlag: Bool = false
    ) -> [BurstGridEntry] {
        guard !entries.isEmpty, !pairs.isEmpty else { return entries }
        let mayExpand = allowExpandedVideo && (expansion.defaultMode == .expanded || !expansion.overrides.isEmpty)

        func pairedValue(for photo: Photo) -> LivePhotoPair? {
            if trustPhotoLivePhotoFlag {
                guard photo.livePhotoVideo != nil else { return nil }
                return pairs[photo.url]
            }
            guard LivePhotoPairing.isEligibleStill(photo) else { return nil }
            return pairs[photo.url]
        }

        if !mayExpand {
            var result: [BurstGridEntry]?
            for index in entries.indices {
                let entry = entries[index]
                let desiredState: LivePhotoCellState? = pairedValue(for: entry.photo).map { _ in
                    .collapsed(stillURL: entry.photo.url)
                }
                if entry.livePhoto != desiredState {
                    if result == nil {
                        result = entries
                    }
                    result?[index] = BurstGridEntry(photo: entry.photo, burst: entry.burst, livePhoto: desiredState)
                }
            }
            return result ?? entries
        }

        var result: [BurstGridEntry]?
        for index in entries.indices {
            let entry = entries[index]
            if entry.burst?.isCollapsed == true {
                let state: LivePhotoCellState? = pairedValue(for: entry.photo).map { _ in
                    .collapsed(stillURL: entry.photo.url)
                }
                if entry.livePhoto != state {
                    if result == nil {
                        var copy: [BurstGridEntry] = []
                        copy.reserveCapacity(entries.count + pairs.count)
                        copy.append(contentsOf: entries[..<index])
                        result = copy
                    }
                }
                result?.append(BurstGridEntry(photo: entry.photo, burst: entry.burst, livePhoto: state))
                continue
            }

            guard let pair = pairedValue(for: entry.photo) else {
                if entry.livePhoto != nil, result == nil {
                    var copy: [BurstGridEntry] = []
                    copy.reserveCapacity(entries.count + pairs.count)
                    copy.append(contentsOf: entries[..<index])
                    result = copy
                }
                result?.append(BurstGridEntry(photo: entry.photo, burst: entry.burst, livePhoto: nil))
                continue
            }

            if expansion.isExpanded(pair.still.url) {
                if result == nil {
                    var copy: [BurstGridEntry] = []
                    copy.reserveCapacity(entries.count + pairs.count)
                    copy.append(contentsOf: entries[..<index])
                    result = copy
                }
                let stillBurst: BurstCellState?
                let videoBurst: BurstCellState?
                switch entry.burst {
                case .expanded(let id, let count, let isFirst, let isLast):
                    stillBurst = .expanded(burstID: id, count: count, isFirst: isFirst, isLast: false)
                    videoBurst = .expanded(burstID: id, count: count, isFirst: false, isLast: isLast)
                case .collapsed, nil:
                    stillBurst = entry.burst
                    videoBurst = nil
                }
                result?.append(BurstGridEntry(
                    photo: entry.photo,
                    burst: stillBurst,
                    livePhoto: .expandedStill(stillURL: pair.still.url)
                ))
                var syncedVideo = pair.video
                syncedVideo.decision = entry.photo.decision
                syncedVideo.sidecar = entry.photo.sidecar
                result?.append(BurstGridEntry(
                    photo: syncedVideo,
                    burst: videoBurst,
                    livePhoto: .expandedVideo(stillURL: pair.still.url)
                ))
            } else {
                let state = LivePhotoCellState.collapsed(stillURL: pair.still.url)
                if entry.livePhoto != state, result == nil {
                    var copy: [BurstGridEntry] = []
                    copy.reserveCapacity(entries.count + pairs.count)
                    copy.append(contentsOf: entries[..<index])
                    result = copy
                }
                result?.append(BurstGridEntry(
                    photo: entry.photo,
                    burst: entry.burst,
                    livePhoto: state
                ))
            }
        }

        return result ?? entries
    }
}

/// What started a Live Photo motion playback in Loupe (B-35).
public enum LivePhotoPlaybackTrigger: Sendable, Equatable {
    case autoplay
    case hold
    case command
}

/// Side effects emitted by `LivePhotoPlaybackState.handle(_:)` for the shell player to execute.
public enum LivePhotoPlaybackEffect: Sendable, Equatable {
    case stopPlayer
    case scheduleAutoplayDwell(stillURL: URL)
    case cancelAutoplayDwell
    case prepareSilentPlayer(videoURL: URL)
    case replaySilentFromStart
    case pauseAndHideOverlay
}

/// Events driving silent Live Photo autoplay and press-and-hold replay in Loupe (ADR-018, B-35).
public enum LivePhotoPlaybackEvent: Sendable, Equatable {
    case select(stillURL: URL, videoURL: URL, autoplay: Bool, isFit: Bool)
    case clear
    case autoplayDwellElapsed(stillURL: URL)
    case zoomChanged(isFit: Bool)
    case cancelPlayback
    case beginHoldReplay
    case endHoldReplay
    case triggerCommandReplay
    case playerReady(videoURL: URL)
    case playerReachedEnd(videoURL: URL)
    case playerFailed(videoURL: URL)
}

/// Pure state machine for silent Live Photo playback in Loupe (ADR-018, B-35).
public enum LivePhotoPlaybackState: Sendable, Equatable {
    case idle
    case pendingAutoplay(stillURL: URL, videoURL: URL)
    case ready(stillURL: URL, videoURL: URL)
    case pausedStandby(stillURL: URL, videoURL: URL)
    case preparing(stillURL: URL, videoURL: URL, trigger: LivePhotoPlaybackTrigger)
    case playing(stillURL: URL, videoURL: URL, trigger: LivePhotoPlaybackTrigger)
    case failed(stillURL: URL, videoURL: URL)

    public var stillURL: URL? {
        switch self {
        case .idle:
            nil
        case .pendingAutoplay(let s, _),
             .ready(let s, _),
             .pausedStandby(let s, _),
             .preparing(let s, _, _),
             .playing(let s, _, _),
             .failed(let s, _):
            s
        }
    }

    public var videoURL: URL? {
        switch self {
        case .idle:
            nil
        case .pendingAutoplay(_, let v),
             .ready(_, let v),
             .pausedStandby(_, let v),
             .preparing(_, let v, _),
             .playing(_, let v, _),
             .failed(_, let v):
            v
        }
    }

    public var isPlaying: Bool {
        if case .playing = self { true } else { false }
    }

    public var isOverlayVisible: Bool {
        if case .playing = self { true } else { false }
    }

    public var canReplay: Bool {
        switch self {
        case .idle, .failed: false
        case .pendingAutoplay, .ready, .pausedStandby, .preparing, .playing: true
        }
    }

    public mutating func handle(_ event: LivePhotoPlaybackEvent) -> [LivePhotoPlaybackEffect] {
        switch event {
        case .select(let stillURL, let videoURL, let autoplay, let isFit):
            if self.stillURL == stillURL, self.videoURL == videoURL, self != .idle {
                return []
            }
            var effects: [LivePhotoPlaybackEffect] = []
            if self != .idle {
                effects.append(.cancelAutoplayDwell)
                effects.append(.stopPlayer)
            }
            if autoplay && isFit {
                self = .pendingAutoplay(stillURL: stillURL, videoURL: videoURL)
                effects.append(.scheduleAutoplayDwell(stillURL: stillURL))
            } else {
                self = .ready(stillURL: stillURL, videoURL: videoURL)
            }
            return effects

        case .clear:
            guard self != .idle else { return [] }
            self = .idle
            return [.cancelAutoplayDwell, .stopPlayer]

        case .autoplayDwellElapsed(let eventStill):
            guard case .pendingAutoplay(let s, let v) = self, s == eventStill else { return [] }
            self = .preparing(stillURL: s, videoURL: v, trigger: .autoplay)
            return [.prepareSilentPlayer(videoURL: v)]

        case .zoomChanged(let isFit):
            guard !isFit else { return [] }
            return cancelActivePlayback()

        case .cancelPlayback:
            return cancelActivePlayback()

        case .beginHoldReplay:
            switch self {
            case .pendingAutoplay(let s, let v):
                self = .preparing(stillURL: s, videoURL: v, trigger: .hold)
                return [.cancelAutoplayDwell, .prepareSilentPlayer(videoURL: v)]
            case .ready(let s, let v):
                self = .preparing(stillURL: s, videoURL: v, trigger: .hold)
                return [.prepareSilentPlayer(videoURL: v)]
            case .pausedStandby(let s, let v):
                self = .playing(stillURL: s, videoURL: v, trigger: .hold)
                return [.replaySilentFromStart]
            case .preparing(let s, let v, _):
                self = .preparing(stillURL: s, videoURL: v, trigger: .hold)
                return []
            case .playing(let s, let v, _):
                self = .playing(stillURL: s, videoURL: v, trigger: .hold)
                return [.replaySilentFromStart]
            case .idle, .failed:
                return []
            }

        case .endHoldReplay:
            switch self {
            case .preparing(let s, let v, .hold):
                self = .ready(stillURL: s, videoURL: v)
                return [.stopPlayer]
            case .playing(let s, let v, .hold):
                self = .pausedStandby(stillURL: s, videoURL: v)
                return [.pauseAndHideOverlay]
            case .idle, .pendingAutoplay, .ready, .pausedStandby, .preparing, .playing, .failed:
                return []
            }

        case .triggerCommandReplay:
            switch self {
            case .pendingAutoplay(let s, let v):
                self = .preparing(stillURL: s, videoURL: v, trigger: .command)
                return [.cancelAutoplayDwell, .prepareSilentPlayer(videoURL: v)]
            case .ready(let s, let v):
                self = .preparing(stillURL: s, videoURL: v, trigger: .command)
                return [.prepareSilentPlayer(videoURL: v)]
            case .pausedStandby(let s, let v):
                self = .playing(stillURL: s, videoURL: v, trigger: .command)
                return [.replaySilentFromStart]
            case .preparing(let s, let v, _):
                self = .preparing(stillURL: s, videoURL: v, trigger: .command)
                return []
            case .playing(let s, let v, _):
                self = .playing(stillURL: s, videoURL: v, trigger: .command)
                return [.replaySilentFromStart]
            case .idle, .failed:
                return []
            }

        case .playerReady(let eventVideo):
            guard case .preparing(let s, let v, let trigger) = self, v == eventVideo else { return [] }
            self = .playing(stillURL: s, videoURL: v, trigger: trigger)
            return [.replaySilentFromStart]

        case .playerReachedEnd(let eventVideo):
            guard case .playing(let s, let v, _) = self, v == eventVideo else { return [] }
            self = .pausedStandby(stillURL: s, videoURL: v)
            return [.pauseAndHideOverlay]

        case .playerFailed(let eventVideo):
            guard self.videoURL == eventVideo, let s = self.stillURL else { return [] }
            self = .failed(stillURL: s, videoURL: eventVideo)
            return [.stopPlayer]
        }
    }

    private mutating func cancelActivePlayback() -> [LivePhotoPlaybackEffect] {
        switch self {
        case .pendingAutoplay(let s, let v):
            self = .ready(stillURL: s, videoURL: v)
            return [.cancelAutoplayDwell]
        case .preparing(let s, let v, _):
            self = .ready(stillURL: s, videoURL: v)
            return [.stopPlayer]
        case .playing(let s, let v, _):
            self = .pausedStandby(stillURL: s, videoURL: v)
            return [.pauseAndHideOverlay]
        case .idle, .ready, .pausedStandby, .failed:
            return []
        }
    }
}
