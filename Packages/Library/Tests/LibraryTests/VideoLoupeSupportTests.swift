import Foundation
import Testing
@testable import Library

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func double(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}

private func makePhoto(_ name: String, format: PhotoFormat) -> Photo {
    Photo(
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        format: format,
        fileSize: 1024,
        modificationDate: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

@Suite struct VideoLoupeSupportTests {
    @Test func posterFirstSelectionIsQuietAndClearsPreviousPlayer() throws {
        var state = VideoPlaybackState.idle
        let clipA = URL(fileURLWithPath: "/tmp/clipA.mov")
        let clipB = URL(fileURLWithPath: "/tmp/clipB.mp4")
        let duration = try #require(VideoDuration(seconds: 24))

        let firstEffects = state.handle(.selectVideo(url: clipA, knownDuration: duration))
        #expect(firstEffects == [.loadPoster(url: clipA)])
        #expect(!state.isPlaying)
        #expect(state.url == clipA)

        // Re-selecting the same active video is a no-op.
        #expect(state.handle(.selectVideo(url: clipA, knownDuration: duration)).isEmpty)

        // Switching to another video stops the previous player before loading the new poster.
        let switchEffects = state.handle(.selectVideo(url: clipB, knownDuration: nil))
        #expect(switchEffects == [.stopPlayer, .loadPoster(url: clipB)])
        #expect(!state.isPlaying)
        #expect(state.url == clipB)

        // Clearing returns to idle and stops the player.
        #expect(state.handle(.clear) == [.stopPlayer])
        #expect(state == .idle)
    }

    @Test func selectVideoReloadsActiveClipWhenFileSizeOrMtimeChanges() throws {
        var state = VideoPlaybackState.idle
        let clip = URL(fileURLWithPath: "/tmp/edited.mov")
        let duration = try #require(VideoDuration(seconds: 18))
        let v1 = VideoFileVersion(fileSize: 10_000, modificationDate: Date(timeIntervalSince1970: 1_700_000_000))
        let v2SameSizeNewMtime = VideoFileVersion(fileSize: 10_000, modificationDate: Date(timeIntervalSince1970: 1_700_000_010))
        let v3NewSize = VideoFileVersion(fileSize: 12_500, modificationDate: Date(timeIntervalSince1970: 1_700_000_010))

        #expect(state.handle(.selectVideo(url: clip, version: v1, knownDuration: duration)) == [.loadPoster(url: clip)])
        _ = state.handle(.posterLoaded(url: clip, duration: duration))
        _ = state.handle(.togglePlayPause)
        _ = state.handle(.playerReady(url: clip, duration: duration))
        #expect(state.isPlaying)
        #expect(state.fileVersion == v1)

        // Same URL and same file version stays playing without reloading.
        #expect(state.handle(.selectVideo(url: clip, version: v1, knownDuration: duration)).isEmpty)
        #expect(state.isPlaying)

        // Changed modification date stops active playback and reloads the poster.
        #expect(state.handle(.selectVideo(url: clip, version: v2SameSizeNewMtime, knownDuration: nil)) == [.stopPlayer, .loadPoster(url: clip)])
        #expect(!state.isPlaying)
        #expect(state.fileVersion == v2SameSizeNewMtime)

        // Changed file size also stops and reloads.
        #expect(state.handle(.selectVideo(url: clip, version: v3NewSize, knownDuration: nil)) == [.stopPlayer, .loadPoster(url: clip)])
        #expect(state.fileVersion == v3NewSize)
    }

    @Test func spacePlayPauseAndRestartAtEnd() throws {
        var state = VideoPlaybackState.idle
        let clip = URL(fileURLWithPath: "/tmp/clip.mov")
        let duration = try #require(VideoDuration(seconds: 12))

        _ = state.handle(.selectVideo(url: clip, knownDuration: duration))
        _ = state.handle(.posterLoaded(url: clip, duration: duration))

        #expect(state.handle(.togglePlayPause) == [.prepareAndPlay(url: clip, startAt: 0)])
        #expect(!state.isPlaying)

        #expect(state.handle(.playerReady(url: clip, duration: duration)) == [.play])
        #expect(state.isPlaying)

        #expect(state.handle(.togglePlayPause) == [.pause])
        #expect(!state.isPlaying)

        #expect(state.handle(.togglePlayPause) == [.play])
        #expect(state.isPlaying)

        // Reaching end pauses at duration; next Space restarts from 0.
        #expect(state.handle(.playerReachedEnd(url: clip)) == [.pause])
        #expect(!state.isPlaying)
        #expect(state.timeline?.position.seconds == 12)

        #expect(state.handle(.togglePlayPause) == [.seek(to: 0), .play])
        #expect(state.isPlaying)
        #expect(state.timeline?.position.seconds == 0)
    }

    @Test func relativeSeekAndScrubPreserveResumeStateAndClampBounds() throws {
        var state = VideoPlaybackState.idle
        let clip = URL(fileURLWithPath: "/tmp/clip.mp4")
        let duration = try #require(VideoDuration(seconds: 20))

        _ = state.handle(.selectVideo(url: clip, knownDuration: duration))
        _ = state.handle(.posterLoaded(url: clip, duration: duration))

        // Seek forward from poster state prepares paused playback at 5s.
        #expect(state.handle(.seekRelative(seconds: 5)) == [.prepareAndSeek(url: clip, to: 5)])
        #expect(state.handle(.playerReady(url: clip, duration: duration)) == [.seek(to: 5)])
        #expect(state.timeline?.position.seconds == 5)
        #expect(!state.isPlaying)

        // Seek backward clamps at 0; seek forward clamps at duration.
        #expect(state.handle(.seekRelative(seconds: -12)) == [.seek(to: 0)])
        #expect(state.timeline?.position.seconds == 0)
        #expect(state.handle(.seekRelative(seconds: 30)) == [.seek(to: 20)])
        #expect(state.timeline?.position.seconds == 20)

        // Scrubbing while playing pauses, seeks, and resumes on end.
        _ = state.handle(.seekRelative(seconds: -10))
        _ = state.handle(.togglePlayPause)
        #expect(state.isPlaying)

        #expect(state.handle(.beginScrub(fraction: 0.25)) == [.pause, .seek(to: 5)])
        #expect(!state.isPlaying)
        #expect(state.handle(.updateScrub(fraction: 0.5)) == [.seek(to: 10)])
        #expect(state.handle(.endScrub(fraction: 0.75)) == [.seek(to: 15), .play])
        #expect(state.isPlaying)
        #expect(state.timeline?.position.seconds == 15)
    }

    @Test func staleURLCallbacksAndUnsupportedCodecAreHandledSafely() throws {
        var state = VideoPlaybackState.idle
        let clipA = URL(fileURLWithPath: "/tmp/a.mov")
        let clipB = URL(fileURLWithPath: "/tmp/b.mov")
        let duration = try #require(VideoDuration(seconds: 10))

        _ = state.handle(.selectVideo(url: clipA, knownDuration: duration))
        // Stale callback from clipB must be ignored.
        #expect(state.handle(.posterFailed(url: clipB, reason: "bad")).isEmpty)
        #expect(state.handle(.playerReady(url: clipB, duration: duration)).isEmpty)
        #expect(!state.isUnsupported)

        // Failure for active URL enters unsupported fallback and stops player.
        #expect(state.handle(.posterFailed(url: clipA, reason: "Unsupported codec")) == [.stopPlayer])
        #expect(state.isUnsupported)
        #expect(state.unsupportedReason == "Unsupported codec")
        #expect(!state.canControlPlayback)
        #expect(state.handle(.togglePlayPause).isEmpty)
    }

    @Test func mediaActionPolicyGuardsCompareInspectionAndExport() {
        let raw1 = makePhoto("DSC001.ARW", format: .arw)
        let raw2 = makePhoto("DSC002.ARW", format: .arw)
        let vid1 = makePhoto("CLIP001.MOV", format: .mov)
        let vid2 = makePhoto("CLIP002.MP4", format: .mp4)

        #expect(MediaActionPolicy.allowsPhotoInspection(for: raw1))
        #expect(!MediaActionPolicy.allowsPhotoInspection(for: vid1))
        #expect(!MediaActionPolicy.allowsPhotoInspection(for: nil))

        let mixed = [raw1, vid1, raw2, vid2]
        #expect(MediaActionPolicy.compareCandidateURLs(in: mixed) == [raw1.url, raw2.url])

        // Loupe Compare requires current item to be a photo and >= 2 photos visible.
        #expect(MediaActionPolicy.canEnterCompare(inGrid: false, current: raw1, selection: [], visible: mixed))
        #expect(!MediaActionPolicy.canEnterCompare(inGrid: false, current: vid1, selection: [], visible: mixed))
        #expect(!MediaActionPolicy.canEnterCompare(inGrid: false, current: raw1, selection: [], visible: [raw1, vid1]))

        // Grid Compare rejects selections containing any video.
        #expect(MediaActionPolicy.canEnterCompare(inGrid: true, current: raw1, selection: [raw1.url, raw2.url], visible: mixed))
        #expect(!MediaActionPolicy.canEnterCompare(inGrid: true, current: raw1, selection: [raw1.url, vid1.url], visible: mixed))
        #expect(!MediaActionPolicy.canEnterCompare(inGrid: true, current: vid1, selection: [], visible: mixed))

        // Export filters out videos and returns false when only videos are targeted.
        #expect(MediaActionPolicy.allowsExport(targets: [raw1.url, vid1.url], in: mixed))
        #expect(MediaActionPolicy.exportablePhotoURLs(from: [raw1.url, vid1.url, raw2.url], in: mixed) == [raw1.url, raw2.url])
        #expect(!MediaActionPolicy.allowsExport(targets: [vid1.url, vid2.url], in: mixed))
    }

    @Test func playbackStateSeededPropertySimulation() throws {
        let seed: UInt64 = 0x2026_1208_0033
        var rng = SeededRNG(seed: seed)
        let urls = [
            URL(fileURLWithPath: "/tmp/sim1.mov"),
            URL(fileURLWithPath: "/tmp/sim2.mp4"),
            URL(fileURLWithPath: "/tmp/sim3.m4v"),
        ]
        let durationA = try #require(VideoDuration(seconds: 15))
        let durationB = try #require(VideoDuration(seconds: 42.5))
        var state = VideoPlaybackState.idle

        for step in 0..<350 {
            let pickURL = urls[rng.int(in: 0...(urls.count - 1))]
            let dur = rng.int(in: 0...1) == 0 ? durationA : durationB
            let event: VideoPlaybackEvent
            switch rng.int(in: 0...12) {
            case 0: event = .selectVideo(url: pickURL, knownDuration: rng.int(in: 0...1) == 0 ? dur : nil)
            case 1: event = .clear
            case 2: event = .posterLoaded(url: pickURL, duration: dur)
            case 3: event = .posterFailed(url: pickURL, reason: "Unsupported")
            case 4: event = .togglePlayPause
            case 5: event = .seekRelative(seconds: rng.double(in: -20...20))
            case 6: event = .beginScrub(fraction: rng.double(in: -0.5...1.5))
            case 7: event = .updateScrub(fraction: rng.double(in: -0.5...1.5))
            case 8: event = .endScrub(fraction: rng.double(in: -0.5...1.5))
            case 9: event = .playerReady(url: pickURL, duration: dur)
            case 10: event = .playerProgress(url: pickURL, seconds: rng.double(in: -5...60))
            case 11: event = .playerReachedEnd(url: pickURL)
            default: event = .playerFailed(url: pickURL, reason: "Codec error")
            }

            let previousState = state
            let previousURL = state.url
            _ = state.handle(event)

            // Stale URL events must never mutate state.
            switch event {
            case .posterLoaded(let u, _), .posterFailed(let u, _), .playerReady(let u, _),
                 .playerProgress(let u, _), .playerReachedEnd(let u), .playerFailed(let u, _):
                if u != previousURL {
                    #expect(state == previousState, "seed=\(seed) step=\(step) stale event mutated state")
                }
            case .selectVideo, .clear, .togglePlayPause, .seekRelative, .beginScrub, .updateScrub, .endScrub:
                break
            }

            // Never auto-play immediately after selectVideo, clear, or failure.
            switch event {
            case .selectVideo, .clear, .posterFailed, .playerFailed:
                #expect(!state.isPlaying, "seed=\(seed) step=\(step) unexpected playing after \(event)")
            default:
                break
            }

            if let timeline = state.timeline {
                #expect(timeline.progress >= 0 && timeline.progress <= 1, "seed=\(seed) step=\(step)")
                #expect(timeline.position.seconds >= 0 && timeline.position.seconds <= timeline.duration.seconds, "seed=\(seed) step=\(step)")
            }
        }
    }
}
