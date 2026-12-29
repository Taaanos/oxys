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

@Suite struct DirectCaptureTimeTests {
    private static func appendU16LE(_ value: UInt16, to data: inout Data) {
        var v = value.littleEndian
        data.append(Data(bytes: &v, count: 2))
    }

    private static func appendU32LE(_ value: UInt32, to data: inout Data) {
        var v = value.littleEndian
        data.append(Data(bytes: &v, count: 4))
    }

    private static func appendU32BE(_ value: UInt32, to data: inout Data) {
        var v = value.bigEndian
        data.append(Data(bytes: &v, count: 4))
    }

    private static func buildTIFFWithExif(
        dateTimeOriginal: String = "2026:09:30 14:05:09",
        subseconds: String? = "25",
        offset: String? = "+02:00",
        extraStrings: [(UInt16, String)] = [],
        exifPointerType: UInt16 = 4
    ) -> Data {
        var exifStrings: [(UInt16, Data)] = [
            (0x9003, Data((dateTimeOriginal + "\0").utf8)),
        ]
        if let subseconds {
            exifStrings.append((0x9291, Data((subseconds + "\0").utf8)))
        }
        if let offset {
            exifStrings.append((0x9011, Data((offset + "\0").utf8)))
        }
        for (tag, value) in extraStrings {
            exifStrings.append((tag, Data((value + "\0").utf8)))
        }

        // TIFF header (8) + IFD0 (2 + 12 + 4 = 18) -> Exif IFD starts at offset 26.
        let exifIFDOffset = 26
        let exifIFDSize = 2 + exifStrings.count * 12 + 4
        var payloadOffset = exifIFDOffset + exifIFDSize

        var data = Data([0x49, 0x49])
        appendU16LE(42, to: &data)
        appendU32LE(8, to: &data)

        // IFD0: 1 entry (ExifIFD 0x8769)
        appendU16LE(1, to: &data)
        appendU16LE(0x8769, to: &data)
        appendU16LE(exifPointerType, to: &data)
        appendU32LE(1, to: &data)
        appendU32LE(UInt32(exifIFDOffset), to: &data)
        appendU32LE(0, to: &data)

        // Exif IFD
        appendU16LE(UInt16(exifStrings.count), to: &data)
        var extra = Data()
        for (tag, bytes) in exifStrings {
            appendU16LE(tag, to: &data)
            appendU16LE(2, to: &data) // ASCII
            appendU32LE(UInt32(bytes.count), to: &data)
            if bytes.count <= 4 {
                var padded = bytes
                padded.append(Data(repeating: 0, count: 4 - bytes.count))
                data.append(padded)
            } else {
                appendU32LE(UInt32(payloadOffset), to: &data)
                extra.append(bytes)
                payloadOffset += bytes.count
            }
        }
        appendU32LE(0, to: &data)
        data.append(extra)
        return data
    }

    private static func buildStandaloneExifTIFF(
        dateTimeOriginal: String = "2026:09:30 14:05:09",
        subseconds: String? = "25",
        offset: String? = "+02:00"
    ) -> Data {
        var exifStrings: [(UInt16, Data)] = [
            (0x9003, Data((dateTimeOriginal + "\0").utf8)),
        ]
        if let subseconds { exifStrings.append((0x9291, Data((subseconds + "\0").utf8))) }
        if let offset { exifStrings.append((0x9011, Data((offset + "\0").utf8))) }

        var payloadOffset = 8 + 2 + exifStrings.count * 12 + 4
        var data = Data([0x49, 0x49])
        appendU16LE(42, to: &data)
        appendU32LE(8, to: &data)
        appendU16LE(UInt16(exifStrings.count), to: &data)
        var extra = Data()
        for (tag, bytes) in exifStrings {
            appendU16LE(tag, to: &data)
            appendU16LE(2, to: &data)
            appendU32LE(UInt32(bytes.count), to: &data)
            if bytes.count <= 4 {
                var padded = bytes
                padded.append(Data(repeating: 0, count: 4 - bytes.count))
                data.append(padded)
            } else {
                appendU32LE(UInt32(payloadOffset), to: &data)
                extra.append(bytes)
                payloadOffset += bytes.count
            }
        }
        appendU32LE(0, to: &data)
        data.append(extra)
        return data
    }

    private static func wrapInJPEG(tiff: Data) -> Data {
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE1])
        let length = UInt16(2 + 6 + tiff.count)
        var lenBE = length.bigEndian
        jpeg.append(Data(bytes: &lenBE, count: 2))
        jpeg.append(Data("Exif\0\0".utf8))
        jpeg.append(tiff)
        jpeg.append(Data([0xFF, 0xD9]))
        return jpeg
    }

    private static func box(type: String, payload: Data) -> Data {
        var out = Data()
        appendU32BE(UInt32(8 + payload.count), to: &out)
        out.append(Data(type.utf8))
        out.append(payload)
        return out
    }

    @Test func readsDirectFromTIFFJPEGRAFCR3AndRejectsMalformed() throws {
        let expected = try #require(CaptureTime.parse(
            dateTimeOriginal: "2026:09:30 14:05:09",
            subseconds: "25",
            offset: "+02:00"
        ))

        // 1. TIFF with LONG ExifIFD pointer
        let tiff = Self.buildTIFFWithExif(exifPointerType: 4)
        let tiffDate = try #require(CaptureTime.readDirect(in: tiff))
        #expect(abs(tiffDate.timeIntervalSince(expected)) < 1e-6)

        // 2. TIFF with IFD (type 13) ExifIFD pointer
        let ifdTypedTiff = Self.buildTIFFWithExif(exifPointerType: 13)
        let ifdTypedDate = try #require(CaptureTime.readDirect(in: ifdTypedTiff))
        #expect(abs(ifdTypedDate.timeIntervalSince(expected)) < 1e-6)

        // 3. JPEG APP1 Exif
        let jpeg = Self.wrapInJPEG(tiff: tiff)
        let jpegDate = try #require(CaptureTime.readDirect(in: jpeg))
        #expect(abs(jpegDate.timeIntervalSince(expected)) < 1e-6)

        // 4. RAF embedded JPEG
        var raf = Data("FUJIFILMCCD-RAW ".utf8)
        raf.append(Data(repeating: 0, count: 0x54 - raf.count))
        let jpegOffset = 0x100
        Self.appendU32BE(UInt32(jpegOffset), to: &raf)
        raf.append(Data(repeating: 0, count: jpegOffset - raf.count))
        raf.append(jpeg)
        let rafDate = try #require(CaptureTime.readDirect(in: raf))
        #expect(abs(rafDate.timeIntervalSince(expected)) < 1e-6)

        // 5. CR3 (ftyp crx -> moov -> uuid canonMetadataUUID -> CMT2)
        let ftyp = Self.box(type: "ftyp", payload: Data("crx \0\0\0\0crx isom".utf8))
        let cmt2 = Self.box(type: "CMT2", payload: Self.buildStandaloneExifTIFF())
        var uuidPayload = CR3MetadataBoxes.canonMetadataUUID
        uuidPayload.append(cmt2)
        let uuid = Self.box(type: "uuid", payload: uuidPayload)
        let moov = Self.box(type: "moov", payload: uuid)
        let cr3 = ftyp + moov
        let cr3Date = try #require(CaptureTime.readDirect(in: cr3))
        #expect(abs(cr3Date.timeIntervalSince(expected)) < 1e-6)

        // 6. Malformed and empty inputs return nil safely
        #expect(CaptureTime.readDirect(in: Data()) == nil)
        #expect(CaptureTime.readDirect(in: Data("not an image".utf8)) == nil)
        #expect(CaptureTime.readDirect(in: Data(tiff.prefix(10))) == nil)
    }

    @Test func readDirectFieldsUsesOnlyOffsetTimeOriginal() throws {
        let conflicting = Self.buildTIFFWithExif(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: "525",
            offset: "+01:00",
            extraStrings: [(0x9010, "+02:00"), (0x9012, "+03:00")]
        )
        let conflictingFields = try #require(CaptureTime.readDirectFields(in: conflicting))
        #expect(conflictingFields == CaptureTime.Fields(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: "525",
            offset: "+01:00"
        ))

        let missingOriginalOffset = Self.buildTIFFWithExif(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: nil,
            offset: nil,
            extraStrings: [(0x9010, "+02:00"), (0x9012, "+03:00")]
        )
        let missingFields = try #require(CaptureTime.readDirectFields(in: missingOriginalOffset))
        #expect(missingFields == CaptureTime.Fields(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: nil,
            offset: nil
        ))
    }

    @Test func readDirectOffsetTimesReadsDistinctTagsAndFiltersUnsetPlaceholders() {
        let distinct = Self.buildTIFFWithExif(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: "525",
            offset: "+06:00",
            extraStrings: [(0x9010, "+02:00"), (0x9012, "-05:30")]
        )
        #expect(CaptureTime.readDirectOffsetTimes(in: distinct) == CaptureTime.OffsetTimes(
            offsetTime: "+02:00",
            offsetTimeOriginal: "+06:00",
            offsetTimeDigitized: "-05:30"
        ))

        let unset = Self.buildTIFFWithExif(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: nil,
            offset: "   :  ",
            extraStrings: [(0x9010, "   :  "), (0x9012, "+06:00")]
        )
        #expect(CaptureTime.readDirectOffsetTimes(in: unset) == CaptureTime.OffsetTimes(
            offsetTime: nil,
            offsetTimeOriginal: nil,
            offsetTimeDigitized: "+06:00"
        ))
    }

    @Test func syntheticTIFFAgreesAcrossDirectImageIOAndExifReader() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-capturetime-tiff-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: url) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:09:30 14:05:09",
                kCGImagePropertyExifSubsecTimeOriginal: "25",
                kCGImagePropertyExifOffsetTimeOriginal: "+02:00",
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let expected = try #require(CaptureTime.parse(
            dateTimeOriginal: "2026:09:30 14:05:09",
            subseconds: "25",
            offset: "+02:00",
            timeZone: utc
        ))
        let direct = try #require(CaptureTime.readDirect(from: url, timeZone: utc))
        let viaImageIO = try #require(CaptureTime.readViaImageIO(from: url, timeZone: utc))
        let read = try #require(CaptureTime.read(from: url, timeZone: utc))
        let exif = try #require(ExifReader.read(from: url)?.captureTime)

        #expect(abs(direct.timeIntervalSince(expected)) < 1e-6)
        #expect(abs(viaImageIO.timeIntervalSince(expected)) < 1e-6)
        #expect(abs(read.timeIntervalSince(expected)) < 1e-6)
        #expect(abs(exif.timeIntervalSince(expected)) < 1e-6)
    }

    @Test func directFuzzNeverTrapsAcrossSeededMutations() {
        struct SplitMix64 {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E3779B97F4A7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                return z ^ (z >> 31)
            }
        }

        let seed: UInt64 = 0x5EED_C497_0123_4567
        var rng = SplitMix64(state: seed)
        let baseTIFF = Self.buildTIFFWithExif()
        let baseJPEG = Self.wrapInJPEG(tiff: baseTIFF)
        let bases = [baseTIFF, baseJPEG, Data("FUJIFILMCCD-RAW ".utf8), Data("ftypcrx ".utf8)]

        for iteration in 0..<400 {
            var buffer = bases[Int(rng.next() % UInt64(bases.count))]
            let targetLen = Int(rng.next() % 256)
            if buffer.count > targetLen {
                buffer = Data(buffer.prefix(targetLen))
            } else {
                while buffer.count < targetLen {
                    buffer.append(UInt8(truncatingIfNeeded: rng.next()))
                }
            }
            if !buffer.isEmpty {
                let mutations = Int(rng.next() % 8)
                for _ in 0..<mutations {
                    let idx = Int(rng.next() % UInt64(buffer.count))
                    buffer[idx] = UInt8(truncatingIfNeeded: rng.next())
                }
            }
            _ = CaptureTime.readDirect(in: buffer)
            _ = iteration
        }
    }

    @Test func cr3TruncatedCanonUUIDIsRejectedAcrossMetadataReaders() {
        let ftyp = Self.box(type: "ftyp", payload: Data("crx \0\0\0\0crx isom".utf8))
        let cmt1 = Self.box(type: "CMT1", payload: Self.buildTIFFWithExif(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: nil,
            offset: nil
        ))
        let cmt2 = Self.box(type: "CMT2", payload: Self.buildStandaloneExifTIFF())
        var badUUIDPayload = Data([0x85, 0xC0, 0xB6, 0x87])
        badUUIDPayload.append(Data(repeating: 0, count: 12))
        badUUIDPayload.append(cmt1)
        badUUIDPayload.append(cmt2)
        let badCR3 = ftyp + Self.box(type: "moov", payload: Self.box(type: "uuid", payload: badUUIDPayload))

        #expect(CaptureTime.readDirect(in: badCR3) == nil)
        #expect(MakerNoteReader.read(from: badCR3) == nil)
        #expect(ExifTransplant.segment(fromRAW: badCR3, previewWidth: 100, previewHeight: 100, orientation: nil) == nil)
    }

    @Test func readDirectHandlesJPEGFillBytesStandaloneMarkersAndTIFFPointerOverflow() throws {
        let exifTIFF = Self.buildTIFFWithExif(
            dateTimeOriginal: "2026:08:25 13:37:24",
            subseconds: "500",
            offset: "+02:00"
        )
        let exifBody = Data("Exif\0\0".utf8) + exifTIFF
        var jpeg = Data([0xFF, 0xD8])
        jpeg += Data([0xFF, 0xFF, 0x01, 0xFF, 0xD0])
        jpeg += Data([0xFF, 0xFF, 0xE1, UInt8((exifBody.count + 2) >> 8), UInt8((exifBody.count + 2) & 0xFF)]) + exifBody
        jpeg += Data([0xFF, 0xDA, 0, 2, 0xFF, 0xD9])

        let expected = try #require(CaptureTime.parse(dateTimeOriginal: "2026:08:25 13:37:24", subseconds: "500", offset: "+02:00"))
        let jpegDate = try #require(CaptureTime.readDirect(in: jpeg))
        #expect(abs(jpegDate.timeIntervalSince(expected)) < 1e-6)

        var raf = Data("FUJIFILMCCD-RAW ".utf8)
        raf.append(Data(repeating: 0, count: 0x54 - raf.count))
        Self.appendU32BE(0x100, to: &raf)
        raf.append(Data(repeating: 0, count: 0x100 - raf.count))
        raf.append(jpeg)
        let rafDate = try #require(CaptureTime.readDirect(in: raf))
        #expect(abs(rafDate.timeIntervalSince(expected)) < 1e-6)

        // Crafted TIFF with ExifIFD pointer near UInt32.max must return nil without trapping.
        var overflowTIFF = Data("II".utf8) + Data([42, 0, 8, 0, 0, 0])
        overflowTIFF += Data([1, 0])
        overflowTIFF += Data([0x69, 0x87, 4, 0, 1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])
        overflowTIFF += Data([0, 0, 0, 0])
        #expect(CaptureTime.dateTimeOriginalString(in: overflowTIFF) == nil)
    }
}

private let captureTimeTestDataDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("TestData")

@Suite struct CaptureTimeCorpusTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: captureTimeTestDataDir.path)))
    func directMatchesImageIOOnRealTestDataFiles() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let entries = try FileManager.default.contentsOfDirectory(
            at: captureTimeTestDataDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let photoExts: Set<String> = ["arw", "cr2", "cr3", "nef", "raf", "dng", "orf", "rw2", "pef", "tiff", "tif", "jpg", "jpeg"]
        let files = entries.filter { photoExts.contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }

        var compared = 0
        var withOffset = 0
        var withoutOffset = 0
        for url in files {
            // Sequential: ImageIO / RawCamera must not be called concurrently in tests.
            guard let imageIOFields = CaptureTime.readViaImageIOFields(from: url) else { continue }
            let directFields = try #require(
                CaptureTime.readDirectFields(from: url),
                "readDirectFields returned nil for \(url.lastPathComponent)"
            )
            #expect(directFields.dateTimeOriginal == imageIOFields.dateTimeOriginal, "DateTimeOriginal mismatch for \(url.lastPathComponent)")
            #expect(directFields.subseconds == imageIOFields.subseconds, "SubsecTimeOriginal mismatch for \(url.lastPathComponent)")

            let viaImageIO = try #require(CaptureTime.readViaImageIO(from: url, timeZone: utc))
            let direct = try #require(CaptureTime.readDirect(from: url, timeZone: utc))
            if directFields.offset == imageIOFields.offset {
                #expect(abs(direct.timeIntervalSince(viaImageIO)) < 1e-6, "Mismatch for \(url.lastPathComponent)")
            } else {
                #expect(imageIOFields.offset == nil, "ImageIO reported unexpected offset \(String(describing: imageIOFields.offset)) for \(url.lastPathComponent)")
                let directOffset = try #require(directFields.offset, "Missing direct offset for \(url.lastPathComponent)")
                let offsetSeconds = try #require(CaptureTime.secondsFromGMT(directOffset), "Invalid direct offset \(directOffset) for \(url.lastPathComponent)")
                #expect(abs(viaImageIO.timeIntervalSince(direct) - Double(offsetSeconds)) < 1e-6, "Offset mismatch for \(url.lastPathComponent)")
            }

            let expectedRead = try #require(CaptureTime.read(from: url), "CaptureTime.read returned nil for \(url.lastPathComponent)")
            let exifRead = try #require(ExifReader.read(from: url)?.captureTime, "ExifReader.read returned nil captureTime for \(url.lastPathComponent)")
            #expect(abs(exifRead.timeIntervalSince(expectedRead)) < 1e-6, "ExifReader parity mismatch for \(url.lastPathComponent)")

            if directFields.offset != nil {
                withOffset += 1
            } else {
                withoutOffset += 1
            }
            compared += 1
        }
        #expect(compared > 0)
        #expect(withOffset > 0)
        #expect(withoutOffset > 0)
    }
}
