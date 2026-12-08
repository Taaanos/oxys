import AVFoundation
import CoreGraphics
import Foundation
import Imaging
import Library
import Observation

/// Manages poster-first video loading, lazy `AVPlayer` creation, playback, and scrubbing in Loupe (ADR-017).
@MainActor @Observable
final class LoupeVideoController {
    // SAFETY: `CGImage` is immutable and safe to send across tasks once created.
    private nonisolated struct PosterResult: @unchecked Sendable {
        let image: CGImage?
        let duration: VideoDuration?
        let unsupportedReason: String?
    }

    // SAFETY: `AVAssetImageGenerator.cancelAllCGImageGeneration()` is thread-safe for cancelling an in-flight `image(at:)`.
    private nonisolated struct GeneratorBox: @unchecked Sendable {
        let generator: AVAssetImageGenerator
    }

    private(set) var state: VideoPlaybackState = .idle
    private(set) var posterImage: CGImage?
    private(set) var player: AVPlayer?

    @ObservationIgnored private var posterTask: Task<Void, Never>?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeObserverPlayer: AVPlayer?
    @ObservationIgnored private var endObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var onPosterReady: (() -> Void)?

    func select(_ photo: Photo, screenEdge: Int, onPosterReady: (() -> Void)? = nil) {
        self.onPosterReady = onPosterReady
        let effects = state.handle(.selectVideo(url: photo.url, knownDuration: nil))
        run(effects, screenEdge: screenEdge)
    }

    func clear() {
        onPosterReady = nil
        let effects = state.handle(.clear)
        run(effects, screenEdge: 1600)
        posterImage = nil
    }

    func togglePlayPause() {
        let effects = state.handle(.togglePlayPause)
        run(effects, screenEdge: 1600)
    }

    func seek(by seconds: Double) {
        let effects = state.handle(.seekRelative(seconds: seconds))
        run(effects, screenEdge: 1600)
    }

    func beginScrub(fraction: Double) {
        let effects = state.handle(.beginScrub(fraction: fraction))
        run(effects, screenEdge: 1600)
    }

    func updateScrub(fraction: Double) {
        let effects = state.handle(.updateScrub(fraction: fraction))
        run(effects, screenEdge: 1600)
    }

    func endScrub(fraction: Double) {
        let effects = state.handle(.endScrub(fraction: fraction))
        run(effects, screenEdge: 1600)
    }

    private func run(_ effects: [VideoPlaybackEffect], screenEdge: Int) {
        for effect in effects {
            switch effect {
            case .stopPlayer:
                stopPlayerOnly()
            case .loadPoster(let url):
                loadPoster(for: url, screenEdge: screenEdge)
            case .prepareAndPlay(let url, _):
                preparePlayer(for: url)
            case .prepareAndSeek(let url, _):
                preparePlayer(for: url)
            case .play:
                player?.play()
            case .pause:
                player?.pause()
            case .seek(let seconds):
                let cmTime = CMTime(seconds: max(seconds, 0), preferredTimescale: 600)
                player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    private func stopPlayerOnly() {
        posterTask?.cancel()
        posterTask = nil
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

    private func loadPoster(for url: URL, screenEdge: Int) {
        posterTask?.cancel()
        posterImage = nil

        // Show any cached grid poster thumbnail immediately while a screen-size poster decodes.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           let modified = attrs[.modificationDate] as? Date,
           let cached = VideoThumbnailLoader.sharedDiskCache.thumbnail(
               path: url.path,
               size: size,
               modified: modified,
               longEdge: FrameLoader.thumbnailEdge
           ) {
            posterImage = cached.image.upright(cached.orientation) ?? cached.image
            onPosterReady?()
            onPosterReady = nil
        }

        let targetEdge = max(screenEdge, 1600)
        posterTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                await Self.decodePoster(url: url, maxEdge: targetEdge)
            }.value
            guard let self, !Task.isCancelled, self.state.url == url else { return }
            if let reason = result.unsupportedReason {
                self.posterImage = nil
                self.onPosterReady?()
                self.onPosterReady = nil
                let effects = self.state.handle(.posterFailed(url: url, reason: reason))
                self.run(effects, screenEdge: targetEdge)
                return
            }
            if let image = result.image {
                self.posterImage = image
            }
            self.onPosterReady?()
            self.onPosterReady = nil
            let effects = self.state.handle(.posterLoaded(url: url, duration: result.duration))
            self.run(effects, screenEdge: targetEdge)
        }
    }

    private func preparePlayer(for url: URL) {
        prepareTask?.cancel()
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
        player = nil

        prepareTask = Task { [weak self] in
            let asset = AVURLAsset(url: url)
            let isPlayable = (try? await asset.load(.isPlayable)) ?? false
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let cmDuration = try? await asset.load(.duration)
            let duration = cmDuration.flatMap { VideoDuration(seconds: CMTimeGetSeconds($0)) }

            guard let self, !Task.isCancelled, self.state.url == url else { return }

            guard isPlayable, !videoTracks.isEmpty, let duration else {
                let effects = self.state.handle(.playerFailed(url: url, reason: "This video codec isn’t supported by macOS."))
                self.run(effects, screenEdge: 1600)
                return
            }

            let item = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.actionAtItemEnd = .pause

            self.endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state.url == url else { return }
                    let effects = self.state.handle(.playerReachedEnd(url: url))
                    self.run(effects, screenEdge: 1600)
                }
            }

            let interval = CMTime(seconds: 1.0 / 15.0, preferredTimescale: 600)
            self.timeObserverPlayer = avPlayer
            self.timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, self.state.url == url else { return }
                    let seconds = CMTimeGetSeconds(time)
                    let effects = self.state.handle(.playerProgress(url: url, seconds: seconds))
                    self.run(effects, screenEdge: 1600)
                }
            }

            self.player = avPlayer

            self.statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.state.url == url, self.player === avPlayer else { return }
                    switch observedItem.status {
                    case .readyToPlay:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        let effects = self.state.handle(.playerReady(url: url, duration: duration))
                        self.run(effects, screenEdge: 1600)
                    case .failed:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        let message = observedItem.error?.localizedDescription ?? "This video codec isn’t supported by macOS."
                        let effects = self.state.handle(.playerFailed(url: url, reason: message))
                        self.run(effects, screenEdge: 1600)
                    case .unknown:
                        break
                    @unknown default:
                        break
                    }
                }
            }
        }
    }

    private nonisolated static func decodePoster(url: URL, maxEdge: Int) async -> PosterResult {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let isPlayable = (try? await asset.load(.isPlayable)) ?? false
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let cmDuration = try? await asset.load(.duration)
        let duration = cmDuration.flatMap { VideoDuration(seconds: CMTimeGetSeconds($0)) }

        guard !Task.isCancelled else {
            return PosterResult(image: nil, duration: duration, unsupportedReason: nil)
        }
        guard isPlayable, !videoTracks.isEmpty else {
            return PosterResult(image: nil, duration: duration, unsupportedReason: "This video codec isn’t supported by macOS.")
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        let box = GeneratorBox(generator: generator)
        do {
            let image = try await withTaskCancellationHandler {
                try await box.generator.image(at: .zero).image
            } onCancel: {
                box.generator.cancelAllCGImageGeneration()
            }
            return PosterResult(image: image, duration: duration, unsupportedReason: nil)
        } catch is CancellationError {
            return PosterResult(image: nil, duration: duration, unsupportedReason: nil)
        } catch {
            return PosterResult(image: nil, duration: duration, unsupportedReason: "This video codec isn’t supported by macOS.")
        }
    }
}
