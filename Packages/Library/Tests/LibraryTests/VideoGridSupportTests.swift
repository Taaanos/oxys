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

    mutating func double(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}

@Suite struct VideoGridSupportTests {
    @Test func videoDurationRejectsInvalidInputs() {
        #expect(VideoDuration(seconds: -1) == nil)
        #expect(VideoDuration(seconds: -0.01) == nil)
        #expect(VideoDuration(seconds: .nan) == nil)
        #expect(VideoDuration(seconds: .infinity) == nil)
        #expect(VideoDuration(seconds: -.infinity) == nil)
    }

    @Test func videoDurationFormatsBadgeAndSpokenSummary() throws {
        let zero = try #require(VideoDuration(seconds: 0.0))
        #expect(zero.badgeText == "0:00")
        #expect(zero.spokenSummary == "0 seconds")

        let roundedDown = try #require(VideoDuration(seconds: 0.4))
        #expect(roundedDown.badgeText == "0:00")

        let oneSecond = try #require(VideoDuration(seconds: 0.5))
        #expect(oneSecond.badgeText == "0:01")
        #expect(oneSecond.spokenSummary == "1 second")

        let twelve = try #require(VideoDuration(seconds: 12.0))
        #expect(twelve.badgeText == "0:12")
        #expect(twelve.spokenSummary == "12 seconds")

        let rollOverMinute = try #require(VideoDuration(seconds: 59.6))
        #expect(rollOverMinute.badgeText == "1:00")
        #expect(rollOverMinute.spokenSummary == "1 minute")

        let minuteFive = try #require(VideoDuration(seconds: 65.0))
        #expect(minuteFive.badgeText == "1:05")
        #expect(minuteFive.spokenSummary == "1 minute 5 seconds")

        let rollOverHour = try #require(VideoDuration(seconds: 3599.6))
        #expect(rollOverHour.badgeText == "1:00:00")
        #expect(rollOverHour.spokenSummary == "1 hour")

        let hourMinuteSecond = try #require(VideoDuration(seconds: 3661.0))
        #expect(hourMinuteSecond.badgeText == "1:01:01")
        #expect(hourMinuteSecond.spokenSummary == "1 hour 1 minute 1 second")
    }

    @Test func videoDurationSeededPropertyRoundTripAndMonotonicity() throws {
        let seed: UInt64 = 0x2026_1208_0032
        var rng = SeededRNG(seed: seed)

        for iteration in 0..<250 {
            let aSeconds = rng.double(in: 0...100_000)
            let bSeconds = rng.double(in: 0...100_000)
            let a = try #require(VideoDuration(seconds: aSeconds), "seed=\(seed) iteration=\(iteration)")
            let b = try #require(VideoDuration(seconds: bSeconds), "seed=\(seed) iteration=\(iteration)")

            let parsedTotal = parseBadgeSeconds(a.badgeText)
            #expect(parsedTotal == a.totalSeconds, "seed=\(seed) iteration=\(iteration) badge=\(a.badgeText)")

            if aSeconds < bSeconds {
                #expect(a < b, "seed=\(seed) iteration=\(iteration)")
                #expect(a.totalSeconds <= b.totalSeconds, "seed=\(seed) iteration=\(iteration)")
            }
        }
    }

    @Test func timelineSubtitleFormatsSingleMixedAndNarrowedStates() {
        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 1, totalVideos: 0, shownCount: 1, isNarrowing: false, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "1 photo")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 0, totalVideos: 1, shownCount: 1, isNarrowing: false, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "1 video")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 120, totalVideos: 14, shownCount: 134, isNarrowing: false, selectedCount: 0, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "120 photos, 14 videos")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 120, totalVideos: 14, shownCount: 14, isNarrowing: true, selectedCount: 2, newFileCount: 0),
            reloadKey: "⌥⌘R"
        ) == "14 of 134 shown · 2 selected")

        #expect(TimelineSubtitle.format(
            .init(totalPhotos: 120, totalVideos: 14, shownCount: 0, isNarrowing: true, selectedCount: 0, newFileCount: 3),
            reloadKey: "⌥⌘R"
        ) == "0 of 134 shown · 3 new files (⌥⌘R to reload)")
    }

    @Test func clearCriteriaResetsMediaTypeWhileKeepingSortAndIsOn() {
        var filter = PhotoFilter()
        filter.isOn = false
        filter.setMinimumStars(4)
        filter.labels = [.red, .blue]
        filter.noLabel = true
        filter.rejects = .hideRejected
        filter.search = "clip"
        filter.folders = [URL(fileURLWithPath: "/tmp/day1")]
        filter.mediaType = .videos
        filter.sortKey = .filename
        filter.ascending = false

        filter.clearCriteria()

        #expect(!filter.hasCriteria)
        #expect(filter.mediaType == .all)
        #expect(filter.stars.isEmpty)
        #expect(filter.labels.isEmpty)
        #expect(!filter.noLabel)
        #expect(filter.rejects == .showAll)
        #expect(filter.search.isEmpty)
        #expect(filter.folders.isEmpty)
        #expect(filter.sortKey == .filename)
        #expect(!filter.ascending)
        #expect(!filter.isOn)
    }

    @Test func durationSortKeyIsOnlyListedForVideosOnlyFilter() {
        #expect(SortKey.cases(multiFolder: false, videosOnly: false) == [.captureTime, .filename])
        #expect(SortKey.cases(multiFolder: false, videosOnly: true) == [.captureTime, .filename, .duration])
        #expect(SortKey.cases(multiFolder: true, videosOnly: false) == [.captureTime, .filename, .folder, .folderThenCaptureTime])
        #expect(SortKey.cases(multiFolder: true, videosOnly: true) == [.captureTime, .filename, .folder, .folderThenCaptureTime, .duration])
    }

    @Test func durationSortOrdersByLengthAndKeepsMissingDurationsLast() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let shortDuration = try #require(VideoDuration(seconds: 4))
        let tieDuration = try #require(VideoDuration(seconds: 12))
        let short = Photo(
            url: URL(fileURLWithPath: "/tmp/short.mp4"),
            format: .mp4,
            fileSize: 10,
            modificationDate: base,
            captureTime: base.addingTimeInterval(30),
            videoDuration: shortDuration
        )
        let tieA = Photo(
            url: URL(fileURLWithPath: "/tmp/a.mp4"),
            format: .mp4,
            fileSize: 10,
            modificationDate: base,
            captureTime: base.addingTimeInterval(10),
            videoDuration: tieDuration
        )
        let tieB = Photo(
            url: URL(fileURLWithPath: "/tmp/b.mp4"),
            format: .mp4,
            fileSize: 10,
            modificationDate: base,
            captureTime: base.addingTimeInterval(20),
            videoDuration: tieDuration
        )
        let unknown = Photo(
            url: URL(fileURLWithPath: "/tmp/unknown.mov"),
            format: .mov,
            fileSize: 10,
            modificationDate: base,
            captureTime: base
        )
        let photos = [unknown, tieB, short, tieA]

        var filter = PhotoFilter()
        filter.mediaType = .videos
        filter.sortKey = .duration
        filter.ascending = true
        #expect(filter.apply(to: photos).map(\.name) == ["short.mp4", "a.mp4", "b.mp4", "unknown.mov"])

        filter.ascending = false
        #expect(filter.apply(to: photos).map(\.name) == ["a.mp4", "b.mp4", "short.mp4", "unknown.mov"])
    }

    private func parseBadgeSeconds(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2:
            return parts[0] * 60 + parts[1]
        case 3:
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            return nil
        }
    }
}
