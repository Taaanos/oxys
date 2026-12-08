import AVFoundation
import CoreGraphics
import Foundation
import Containers
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Metadata

@Suite struct CaptureTimeTests {
    let utc = TimeZone(secondsFromGMT: 0)!

    @Test func parsesPlainTimeInTheGivenZone() throws {
        let date = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", timeZone: utc))
        #expect(date.timeIntervalSince1970 == 1_790_777_109)
    }

    @Test func subsecondsKeepBurstFramesInOrder() throws {
        let a = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", subseconds: "07", timeZone: utc))
        let b = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", subseconds: "35", timeZone: utc))
        #expect(a < b)
        #expect(abs(b.timeIntervalSince(a) - 0.28) < 0.0001)
    }

    @Test func offsetOverridesTheMacZone() throws {
        let plus2 = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", offset: "+02:00", timeZone: utc))
        let none = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", timeZone: utc))
        #expect(none.timeIntervalSince(plus2) == 7200)
    }

    @Test func negativeOffset() throws {
        let minus = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", offset: "-03:30", timeZone: utc))
        let none = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", timeZone: utc))
        #expect(minus.timeIntervalSince(none) == 3.5 * 3600)
    }

    @Test(arguments: ["", "0000:00:00 00:00:00", "    :  :     :  :  ", "2026:09:30", "garbage", "2026:13:01 00:00:00"])
    func rejectsUnsetOrMalformed(_ text: String) {
        #expect(CaptureTime.parse(dateTimeOriginal: text, timeZone: utc) == nil)
    }

    @Test(arguments: ["+15:00", "-15:00", "+02:70", "+99:00"])
    func badOffsetFallsBackToTheGivenZone(_ offset: String) throws {
        let a = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", offset: offset, timeZone: utc))
        let b = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", timeZone: utc))
        #expect(a == b)
    }

    @Test func missingFileHasNoTime() {
        #expect(CaptureTime.read(from: URL(fileURLWithPath: "/nonexistent/IMG_0001.ARW")) == nil)
    }

    @Test func readsCaptureTimeFromAJPEGOnDisk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-capturetime-test-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:09:30 14:05:09",
                kCGImagePropertyExifSubsecTimeOriginal: "25",
                "OffsetTimeOriginal" as CFString: "+02:00",
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let actual = try #require(CaptureTime.read(from: url))
        let expected = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", subseconds: "25", offset: "+02:00"))
        #expect(abs(actual.timeIntervalSince(expected)) < 1e-6)
    }
}

@Suite struct DateTimeOriginalStringTests {
    /// The TIFF inside a segment built by `ExifSegment` is a TIFF with an Exif IFD, which is what a RAW has.
    private func tiff(_ fields: ExifSegment.Fields) throws -> Data {
        let segment = try #require(ExifSegment.build(fields))
        return Data(segment.dropFirst(10))
    }

    @Test func readsTheCameraTextWithoutDecoding() throws {
        let data = try tiff(.init(make: "SONY", orientation: .right, dateTimeOriginal: "2026:10:02 12:35:49"))
        #expect(CaptureTime.dateTimeOriginalString(in: data) == "2026:10:02 12:35:49")
    }

    @Test func noDateUnsetDateAndGarbageGiveNil() throws {
        #expect(CaptureTime.dateTimeOriginalString(in: try tiff(.init(orientation: .right))) == nil)
        #expect(CaptureTime.dateTimeOriginalString(in: try tiff(.init(dateTimeOriginal: "0000:00:00 00:00:00"))) == nil)
        #expect(CaptureTime.dateTimeOriginalString(in: Data("garbage, not a TIFF".utf8)) == nil)
    }
}

@Suite struct VideoCaptureTimeTests {
    let utc = TimeZone(secondsFromGMT: 0)!

    @Test func parsesQuickTimeOffsetsAndSubseconds() throws {
        let withColon = try #require(CaptureTime.parseVideoCreationDate("2026-09-30T14:05:09+02:00"))
        let withCompact = try #require(CaptureTime.parseVideoCreationDate("2026-09-30T14:05:09+0200"))
        let asUTC = try #require(CaptureTime.parseVideoCreationDate("2026-09-30T12:05:09Z"))
        let exif = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", offset: "+02:00"))

        #expect(withColon == withCompact)
        #expect(withColon == asUTC)
        #expect(withColon == exif)

        let fractional = try #require(CaptureTime.parseVideoCreationDate("2026-09-30T14:05:09.250+02:00"))
        let exifSub = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", subseconds: "25", offset: "+02:00"))
        #expect(abs(fractional.timeIntervalSince(exifSub)) < 1e-6)
    }

    @Test func floatingWallClockUsesGivenTimeZoneAndMatchesExif() throws {
        let tokyo = try #require(TimeZone(secondsFromGMT: 9 * 3600))
        let videoSpace = try #require(CaptureTime.parseVideoCreationDate("2026-09-30 14:05:09", timeZone: tokyo))
        let videoExifStyle = try #require(CaptureTime.parseVideoCreationDate("2026:09:30 14:05:09", timeZone: tokyo))
        let exif = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", timeZone: tokyo))
        #expect(videoSpace == exif)
        #expect(videoExifStyle == exif)
    }

    @Test(arguments: [
        "",
        "0000-00-00T00:00:00Z",
        "1904-01-01T00:00:00Z",
        "2026-02-30T10:00:00Z",
        "2026-13-01T10:00:00Z",
        "2026-09-30T14:05:09+15:00",
        "2026-09-30T14:05:09+02:70",
        "2026-09-30T14:05:09.",
        "garbage"
    ])
    func rejectsUnsetOrMalformedVideoDates(_ text: String) {
        #expect(CaptureTime.parseVideoCreationDate(text, timeZone: utc) == nil)
    }

    @Test func normalizesPrecedenceAndRejectsQuickTimeEpochZero() throws {
        let qtEpochZero = Date(timeIntervalSince1970: -2_082_844_800)
        #expect(CaptureTime.normalizeVideoDate(qtEpochZero) == nil)
        #expect(CaptureTime.normalize(quickTimeCreationDate: "1904-01-01T00:00:00Z", containerCreationDate: qtEpochZero) == nil)

        let validContainer = Date(timeIntervalSince1970: 1_790_777_109)
        #expect(CaptureTime.normalize(quickTimeCreationDate: nil, containerCreationDate: validContainer) == validContainer)

        let qtPreferred = try #require(
            CaptureTime.normalize(
                quickTimeCreationDate: "2026-09-30T14:05:09+02:00",
                containerCreationDate: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let expected = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", offset: "+02:00"))
        #expect(qtPreferred == expected)
    }

    @Test func readsCaptureTimeFromSyntheticMovWithoutModifyingOriginal() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-video-capturetime-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }

        try await writeSyntheticMov(at: url, creationDate: "2026-09-30T14:05:09+02:00")
        let beforeBytes = try Data(contentsOf: url)

        let actual = try #require(await CaptureTime.readVideo(from: url))
        let expected = try #require(CaptureTime.parse(dateTimeOriginal: "2026:09:30 14:05:09", offset: "+02:00"))
        #expect(abs(actual.timeIntervalSince(expected)) < 1e-6)

        let afterBytes = try Data(contentsOf: url)
        #expect(afterBytes == beforeBytes)
    }

    @Test func missingVideoFileReturnsNil() async {
        #expect(await CaptureTime.readVideo(from: URL(fileURLWithPath: "/nonexistent/clip.mov")) == nil)
    }

    private func writeSyntheticMov(at url: URL, creationDate: String) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataCreationDate
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = creationDate as NSString
        writer.metadata = [item]

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.jpeg,
            AVVideoWidthKey: 16,
            AVVideoHeightKey: 16,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: .zero)
        receiver.finish()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }
}
