import AVFoundation
import Foundation
import Library
import Observation

/// Shared `AVPlayer` lifecycle helper for async playability probing, observers, and leak-free teardown.
@MainActor @Observable
final class ManagedAVPlayer {
    static let unsupportedCodecMessage = "This video codec isn’t supported by macOS."

    struct Configuration {
        let muted: Bool
        let requiresDuration: Bool
        let progressIntervalSeconds: Double?
    }

    struct Callbacks {
        let onReady: @MainActor (VideoDuration?) -> Void
        let onFailed: @MainActor (String) -> Void
        let onReachedEnd: @MainActor () -> Void
        let onProgress: (@MainActor (Double) -> Void)?
    }

    private(set) var player: AVPlayer?

    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeObserverPlayer: AVPlayer?
    @ObservationIgnored private var endObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    func prepare(url: URL, configuration: Configuration, callbacks: Callbacks) {
        tearDown()
        let activeGeneration = generation

        prepareTask = Task { [weak self] in
            let asset = AVURLAsset(url: url)
            let isPlayable = (try? await asset.load(.isPlayable)) ?? false
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let duration: VideoDuration?
            if configuration.requiresDuration {
                let cmDuration = try? await asset.load(.duration)
                duration = cmDuration.flatMap { VideoDuration(seconds: CMTimeGetSeconds($0)) }
            } else {
                duration = nil
            }

            guard let self, !Task.isCancelled, self.generation == activeGeneration else { return }

            guard isPlayable, !videoTracks.isEmpty, (!configuration.requiresDuration || duration != nil) else {
                callbacks.onFailed(Self.unsupportedCodecMessage)
                return
            }

            let item = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.actionAtItemEnd = .pause
            if configuration.muted {
                avPlayer.isMuted = true
                avPlayer.volume = 0
            }

            self.endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == activeGeneration else { return }
                    callbacks.onReachedEnd()
                }
            }

            if let intervalSeconds = configuration.progressIntervalSeconds, let onProgress = callbacks.onProgress {
                let interval = CMTime(seconds: intervalSeconds, preferredTimescale: 600)
                self.timeObserverPlayer = avPlayer
                self.timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == activeGeneration else { return }
                        onProgress(CMTimeGetSeconds(time))
                    }
                }
            }

            self.player = avPlayer

            self.statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.generation == activeGeneration,
                          self.player === avPlayer,
                          self.statusObservation != nil
                    else { return }
                    switch observedItem.status {
                    case .readyToPlay:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        callbacks.onReady(duration)
                    case .failed:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        let message = observedItem.error?.localizedDescription ?? Self.unsupportedCodecMessage
                        callbacks.onFailed(message)
                    case .unknown:
                        break
                    @unknown default:
                        break
                    }
                }
            }
        }
    }

    func play() {
        player?.play()
    }

    func pause() {
        player?.pause()
    }

    func seek(to seconds: Double) {
        let cmTime = CMTime(seconds: max(seconds, 0), preferredTimescale: 600)
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func pauseAndSeekToStart() {
        player?.pause()
        player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func replayMutedFromStart(shouldPlay: @escaping @MainActor () -> Bool) {
        guard let player else { return }
        let activeGeneration = generation
        player.isMuted = true
        player.volume = 0
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard finished,
                      let self,
                      self.generation == activeGeneration,
                      let player = self.player,
                      shouldPlay()
                else { return }
                player.isMuted = true
                player.volume = 0
                player.play()
            }
        }
    }

    isolated deinit {
        tearDown()
    }

    func tearDown() {
        generation &+= 1
        prepareTask?.cancel()
        prepareTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let timeObserver, let timeObserverPlayer {
            timeObserverPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        timeObserverPlayer = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
