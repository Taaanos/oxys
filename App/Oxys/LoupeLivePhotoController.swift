import AVFoundation
import Foundation
import Library
import Observation

/// Manages silent Live Photo MOV autoplay and press-and-hold replay in Loupe (ADR-018, B-35).
@MainActor @Observable
final class LoupeLivePhotoController {
    static let autoplayDwell: Duration = .milliseconds(120)

    private(set) var state: LivePhotoPlaybackState = .idle
    private(set) var player: AVPlayer?

    var isOverlayVisible: Bool {
        state.isOverlayVisible && player != nil
    }

    @ObservationIgnored private var dwellTask: Task<Void, Never>?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: Any?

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
        prepareTask?.cancel()
        prepareTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func pauseAndSeekToStart() {
        player?.pause()
        player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func replaySilentFromStart() {
        guard let player else { return }
        player.isMuted = true
        player.volume = 0
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
            MainActor.assumeIsolated {
                guard finished, let self, let player, self.player === player, self.state.isPlaying else { return }
                player.isMuted = true
                player.volume = 0
                player.play()
            }
        }
    }

    private func prepareSilentPlayer(for videoURL: URL) {
        stopPlayerOnly()
        prepareTask = Task { @MainActor [weak self] in
            let asset = AVURLAsset(url: videoURL)
            let isPlayable = (try? await asset.load(.isPlayable)) ?? false
            let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []

            guard let self, !Task.isCancelled, self.state.videoURL == videoURL else { return }
            guard isPlayable, !tracks.isEmpty else {
                let effects = self.state.handle(.playerFailed(videoURL: videoURL))
                self.run(effects)
                return
            }

            let item = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.isMuted = true
            avPlayer.volume = 0
            avPlayer.actionAtItemEnd = .pause

            self.endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state.videoURL == videoURL else { return }
                    let effects = self.state.handle(.playerReachedEnd(videoURL: videoURL))
                    self.run(effects)
                }
            }

            self.player = avPlayer

            self.statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.state.videoURL == videoURL, self.player === avPlayer else { return }
                    switch observed.status {
                    case .readyToPlay:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        let effects = self.state.handle(.playerReady(videoURL: videoURL))
                        self.run(effects)
                    case .failed:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        let effects = self.state.handle(.playerFailed(videoURL: videoURL))
                        self.run(effects)
                    case .unknown:
                        break
                    @unknown default:
                        break
                    }
                }
            }
        }
    }
}
