import AVFoundation
import Foundation
import Library
import Observation

/// Manages silent Live Photo MOV autoplay and press-and-hold replay in Loupe (ADR-018, B-35).
@MainActor @Observable
final class LoupeLivePhotoController {
    static let autoplayDwell: Duration = .milliseconds(120)

    private(set) var state: LivePhotoPlaybackState = .idle
    private let managedPlayer = ManagedAVPlayer()
    var player: AVPlayer? { managedPlayer.player }

    var isOverlayVisible: Bool {
        state.isOverlayVisible && player != nil
    }

    @ObservationIgnored private var dwellTask: Task<Void, Never>?

    func select(photo: Photo, autoplay: Bool, isFit: Bool) {
        guard let video = photo.livePhotoVideo else {
            clear()
            return
        }
        let effects = state.handle(.select(stillURL: photo.url, videoURL: video.url, autoplay: autoplay, isFit: isFit))
        run(effects)
    }

    func clear() {
        let effects = state.handle(.clear)
        run(effects)
    }

    func zoomChanged(isFit: Bool) {
        let effects = state.handle(.zoomChanged(isFit: isFit))
        run(effects)
    }

    func cancelPlayback() {
        let effects = state.handle(.cancelPlayback)
        run(effects)
    }

    func beginHoldReplay() {
        let effects = state.handle(.beginHoldReplay)
        run(effects)
    }

    func endHoldReplay() {
        let effects = state.handle(.endHoldReplay)
        run(effects)
    }

    func triggerCommandReplay() {
        let effects = state.handle(.triggerCommandReplay)
        run(effects)
    }

    private func run(_ effects: [LivePhotoPlaybackEffect]) {
        for effect in effects {
            switch effect {
            case .stopPlayer:
                stopPlayerOnly()
            case .scheduleAutoplayDwell(let stillURL):
                scheduleDwell(for: stillURL)
            case .cancelAutoplayDwell:
                dwellTask?.cancel()
                dwellTask = nil
            case .prepareSilentPlayer(let videoURL):
                prepareSilentPlayer(for: videoURL)
            case .replaySilentFromStart:
                replaySilentFromStart()
            case .pauseAndHideOverlay:
                pauseAndSeekToStart()
            }
        }
    }

    private func scheduleDwell(for stillURL: URL) {
        dwellTask?.cancel()
        dwellTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.autoplayDwell)
            guard !Task.isCancelled, let self else { return }
            let effects = self.state.handle(.autoplayDwellElapsed(stillURL: stillURL))
            self.run(effects)
        }
    }

    private func stopPlayerOnly() {
        managedPlayer.tearDown()
    }

    private func pauseAndSeekToStart() {
        managedPlayer.pauseAndSeekToStart()
    }

    private func replaySilentFromStart() {
        managedPlayer.replayMutedFromStart { [weak self] in
            self?.state.isPlaying == true
        }
    }

    private func prepareSilentPlayer(for videoURL: URL) {
        managedPlayer.prepare(
            url: videoURL,
            configuration: .init(muted: true, requiresDuration: false, progressIntervalSeconds: nil),
            callbacks: .init(
                onReady: { [weak self] _ in
                    guard let self, self.state.videoURL == videoURL else { return }
                    let effects = self.state.handle(.playerReady(videoURL: videoURL))
                    self.run(effects)
                },
                onFailed: { [weak self] _ in
                    guard let self, self.state.videoURL == videoURL else { return }
                    let effects = self.state.handle(.playerFailed(videoURL: videoURL))
                    self.run(effects)
                },
                onReachedEnd: { [weak self] in
                    guard let self, self.state.videoURL == videoURL else { return }
                    let effects = self.state.handle(.playerReachedEnd(videoURL: videoURL))
                    self.run(effects)
                },
                onProgress: nil
            )
        )
    }
}
