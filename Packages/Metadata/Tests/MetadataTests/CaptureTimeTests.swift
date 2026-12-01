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
