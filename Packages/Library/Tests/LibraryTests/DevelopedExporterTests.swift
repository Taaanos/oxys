import Containers
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Imaging
import Metadata
import Testing
@testable import Library

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func names(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

@Test func safeWriteNeverOverwritesAndNamesTheSuffix() throws {
    let dir = try scratch(), out = try scratch()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
    let source = dir.appendingPathComponent("A.ARW")
    try Data("raw".utf8).write(to: source)
    let first = try SafeWrite.place(Data("one".utf8), in: out, stem: "A", ext: "heic", attributesFrom: source)
    let second = try SafeWrite.place(Data("two".utf8), in: out, stem: "A", ext: "heic", attributesFrom: source)
    #expect(first.output.lastPathComponent == "A.heic" && !first.renamed)
    #expect(second.output.lastPathComponent == "A-1.heic" && second.renamed)
    #expect(try Data(contentsOf: first.output) == Data("one".utf8))
    #expect(names(out) == ["A-1.heic", "A.heic"])      // no temporary file is left
}

@Test func safeWriteCopiesDatesPermissionsAndExtendedAttributes() throws {
    let dir = try scratch(), out = try scratch()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
    let source = dir.appendingPathComponent("A.ARW")
    try Data("raw".utf8).write(to: source)
    let created = Date(timeIntervalSince1970: 1_500_000_000), modified = Date(timeIntervalSince1970: 1_600_000_000)
    try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified, .posixPermissions: 0o600], ofItemAtPath: source.path)
    #expect(setxattr(source.path, "com.apple.metadata:test", "tag", 3, 0, 0) == 0)

    let placed = try SafeWrite.place(Data("x".utf8), in: out, stem: "A", ext: "jpg", attributesFrom: source)
    #expect(placed.warnings.isEmpty)
    let attributes = try FileManager.default.attributesOfItem(atPath: placed.output.path)
    #expect(attributes[.creationDate] as? Date == created)
    #expect(attributes[.modificationDate] as? Date == modified)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    var buffer = [UInt8](repeating: 0, count: 8)
    #expect(getxattr(placed.output.path, "com.apple.metadata:test", &buffer, 8, 0, 0) == 3)
}

@Test func aJPEGOriginalIsNotRawAndATextFileCannotBeDeveloped() throws {
    let dir = try scratch(), out = try scratch()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
    let jpeg = dir.appendingPathComponent("A.jpg")
    let broken = dir.appendingPathComponent("B.dng")
    try Data("not an image".utf8).write(to: jpeg)
    try Data("not a raw".utf8).write(to: broken)
    let renderer = DevelopedRenderer()
    #expect(throws: ExportFailure.notRaw) { try DevelopedExporter.export(jpeg, into: out, as: .jpeg, renderer: renderer) }
    do {
        _ = try DevelopedExporter.export(broken, into: out, as: .heic, renderer: renderer)
        Issue.record("a broken RAW was written")
    } catch ExportFailure.cannotDevelop {
    }
    #expect(names(out).isEmpty)
}

@Test func theSummaryListsWhatCouldNotBeDevelopedAndLeavesNoFile() throws {
    let dir = try scratch(), out = try scratch()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
    let jpeg = dir.appendingPathComponent("A.jpg"), broken = dir.appendingPathComponent("B.dng")
    try Data("x".utf8).write(to: jpeg)
    try Data("x".utf8).write(to: broken)
    let summary = DevelopedExporter.run([jpeg, broken], into: out, as: .jpeg)
    #expect(summary.total == 2 && summary.written == 0)
    #expect(summary.notRaw == ["A.jpg"])
    #expect(summary.couldNotDevelop.map(\.name) == ["B.dng"])
    #expect(summary.hasProblems && !summary.cancelled)
    #expect(summary.destination == out)
    #expect(names(out).isEmpty)
}

@Test func cancelBeforeTheFirstFileDoesNothingAndSaysSo() throws {
    let dir = try scratch(), out = try scratch()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
    let broken = dir.appendingPathComponent("B.dng")
    try Data("x".utf8).write(to: broken)
    let summary = DevelopedExporter.run([broken], into: out, as: .heic, isCancelled: { true })
    #expect(summary.cancelled && summary.written == 0 && summary.couldNotDevelop.isEmpty)
    #expect(names(out).isEmpty)
}

@Test func exportRunnerRecordsMaxFileSizeAndFloorExceedances() throws {
    let dir = try scratch(), out = try scratch()
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
    let a = dir.appendingPathComponent("A.ARW")
    let b = dir.appendingPathComponent("B.ARW")
    try Data("a".utf8).write(to: a)
    try Data("b".utf8).write(to: b)

    let summary = ExportRunner.run(
        [a, b],
        into: out,
        parallelism: 1,
        maxFileSizeBytes: 4_000_000,
        progress: { _ in },
        isCancelled: { false }
    ) { source in
        let exceeded = source.lastPathComponent == "A.ARW" ? 4_600_000 : nil
        return ExportedFile(
            output: out.appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".jpg"),
            renamed: false,
            exifAdded: true,
            xmpAdded: false,
            makerNoteSkipped: false,
            attributeWarnings: [],
            exceededMaxFileSizeBytes: exceeded
        )
    }

    #expect(summary.written == 2)
    #expect(summary.maxFileSizeBytes == 4_000_000)
    #expect(summary.exceededMaxFileSize == [ExportSummary.Item(name: "A.jpg", detail: "4.6 MB")])
    #expect(!summary.hasProblems)
}

@Test func developedJPEGReplacesImageIOSynthesizedXMPWithSidecarRatingAndLabel() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }

    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil,
        width: 64,
        height: 48,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let pixels = try #require(context.makeImage())

    let sourceProperties: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "SONY",
            kCGImagePropertyTIFFModel: "ZV-1",
            kCGImagePropertyTIFFSoftware: "ZV-1 v2.01",
            kCGImagePropertyTIFFDateTime: "2026:10:24 13:10:38",
        ] as [CFString: Any],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:10:24 13:10:38",
        ] as [CFString: Any],
    ]

    let sidecar = dir.appendingPathComponent("A.xmp")
    let packet = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4" xmp:Label="Green"/>\
    </rdf:RDF></x:xmpmeta>
    """
    try Data(packet.utf8).write(to: sidecar)

    let metadata = DevelopedExporter.prepareMetadata(
        sourceData: Data(),
        sourceProperties: sourceProperties,
        width: pixels.width,
        height: pixels.height,
        sidecar: sidecar,
        removePrivate: false
    )
    let encoded = try DevelopedExporter.encodePrepared(pixels: pixels, as: .jpeg, quality: 0.9, metadata: metadata)
    let segments = try #require(JPEGSegments.list(encoded))
    #expect(segments.filter(\.isXMP).count == 1)

    let source = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
    let xmp = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
    let rating = try #require(CGImageMetadataCopyStringValueWithPath(xmp, nil, "xmp:Rating" as CFString))
    let label = try #require(CGImageMetadataCopyStringValueWithPath(xmp, nil, "xmp:Label" as CFString))
    #expect(rating as String == "4")
    #expect(label as String == "Green")
}

private func buildSyntheticRAWWithOffsetTimes(
    dateTime: String,
    subSec: String,
    offsetTime: String,
    offsetTimeOriginal: String,
    offsetTimeDigitized: String
) -> Data {
    var data = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
    func appendU16(_ v: UInt16) {
        data.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
    }
    func appendU32(_ v: UInt32) {
        data.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
    }

    // IFD0 at offset 8 with 2 entries: Make (0x010F), ExifIFD (0x8769)
    let ifd0Offset = 8
    let makeBytes = Data("SONY\0".utf8)
    let exifIFDOffset = ifd0Offset + 2 + 2 * 12 + 4
    let exifTags: [(UInt16, String)] = [
        (0x9003, dateTime),
        (0x9004, dateTime),
        (0x9010, offsetTime),
        (0x9011, offsetTimeOriginal),
        (0x9012, offsetTimeDigitized),
        (0x9290, subSec),
        (0x9291, subSec),
        (0x9292, subSec),
    ]
    let valuesStart = exifIFDOffset + 2 + exifTags.count * 12 + 4
    var values = Data()
    let makeOffset = UInt32(valuesStart + values.count)
    values.append(makeBytes)
    if values.count % 2 == 1 { values.append(0) }

    var exifEntries: [(tag: UInt16, count: UInt32, inlineOrOffset: Data)] = []
    for (tag, text) in exifTags {
        var bytes = Data(text.utf8)
        bytes.append(0)
        if bytes.count <= 4 {
            var padded = bytes
            padded.append(contentsOf: repeatElement(0, count: 4 - padded.count))
            exifEntries.append((tag, UInt32(bytes.count), padded))
        } else {
            let offset = UInt32(valuesStart + values.count)
            values.append(bytes)
            if values.count % 2 == 1 { values.append(0) }
            let offData = Data([UInt8(offset & 0xFF), UInt8((offset >> 8) & 0xFF), UInt8((offset >> 16) & 0xFF), UInt8((offset >> 24) & 0xFF)])
            exifEntries.append((tag, UInt32(bytes.count), offData))
        }
    }

    appendU16(2)
    appendU16(0x010F); appendU16(2); appendU32(UInt32(makeBytes.count)); appendU32(makeOffset)
    appendU16(0x8769); appendU16(4); appendU32(1); appendU32(UInt32(exifIFDOffset))
    appendU32(0)

    appendU16(UInt16(exifEntries.count))
    for entry in exifEntries {
        appendU16(entry.tag); appendU16(2); appendU32(entry.count)
        data.append(entry.inlineOrOffset)
    }
    appendU32(0)
    data.append(values)
    return data
}

@Test func developedExportPreservesOffsetTimesWhenImageIOOmitsThem() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }

    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let context = try #require(CGContext(
        data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let pixels = try #require(context.makeImage())

    let rawData = buildSyntheticRAWWithOffsetTimes(
        dateTime: "2026:09:01 11:44:54",
        subSec: "218",
        offsetTime: "+06:00",
        offsetTimeOriginal: "+06:00",
        offsetTimeDigitized: "+06:00"
    )
    // Simulate Apple RawCamera omitting OffsetTime* tags from CGImageSourceCopyPropertiesAtIndex.
    let sourceProperties: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "SONY",
            kCGImagePropertyTIFFDateTime: "2026:09:01 11:44:54",
        ] as [CFString: Any],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:09:01 11:44:54",
            kCGImagePropertyExifDateTimeDigitized: "2026:09:01 11:44:54",
            kCGImagePropertyExifSubsecTime: "218",
            kCGImagePropertyExifSubsecTimeOriginal: "218",
            kCGImagePropertyExifSubsecTimeDigitized: "218",
        ] as [CFString: Any],
    ]

    let sidecar = dir.appendingPathComponent("A.xmp")
    try Data("""
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"/>\
    </rdf:RDF></x:xmpmeta>
    """.utf8).write(to: sidecar)

    for (label, sc) in [("no-sidecar", nil as URL?), ("with-sidecar", sidecar)] {
        let metadata = DevelopedExporter.prepareMetadata(
            sourceData: rawData,
            sourceProperties: sourceProperties,
            width: pixels.width,
            height: pixels.height,
            sidecar: sc,
            removePrivate: false
        )
        let jpegBytes = try DevelopedExporter.encodePrepared(pixels: pixels, as: .jpeg, quality: 0.9, metadata: metadata)
        let jpegSrc = try #require(CGImageSourceCreateWithData(jpegBytes as CFData, nil))
        let jpegExif = try #require((CGImageSourceCopyPropertiesAtIndex(jpegSrc, 0, nil) as? [CFString: Any])?[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(jpegExif[kCGImagePropertyExifOffsetTime] as? String == "+06:00", "\(label) jpeg OffsetTime")
        #expect(jpegExif[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+06:00", "\(label) jpeg OffsetTimeOriginal")
        #expect(jpegExif[kCGImagePropertyExifOffsetTimeDigitized] as? String == "+06:00", "\(label) jpeg OffsetTimeDigitized")
        #expect(jpegExif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:09:01 11:44:54")
        #expect(jpegExif[kCGImagePropertyExifDateTimeDigitized] as? String == "2026:09:01 11:44:54")
        #expect(jpegExif[kCGImagePropertyExifSubsecTimeOriginal] as? String == "218")

        if DevelopedRenderer.isSupported(.heic) {
            let heicBytes = try DevelopedExporter.encodePrepared(pixels: pixels, as: .heic, quality: 0.8, metadata: metadata)
            let heicSrc = try #require(CGImageSourceCreateWithData(heicBytes as CFData, nil))
            let heicExif = try #require((CGImageSourceCopyPropertiesAtIndex(heicSrc, 0, nil) as? [CFString: Any])?[kCGImagePropertyExifDictionary] as? [CFString: Any])
            #expect(heicExif[kCGImagePropertyExifOffsetTime] as? String == "+06:00", "\(label) heic OffsetTime")
            #expect(heicExif[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+06:00", "\(label) heic OffsetTimeOriginal")
            #expect(heicExif[kCGImagePropertyExifOffsetTimeDigitized] as? String == "+06:00", "\(label) heic OffsetTimeDigitized")
            #expect(heicExif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:09:01 11:44:54")
            #expect(heicExif[kCGImagePropertyExifDateTimeDigitized] as? String == "2026:09:01 11:44:54")
            #expect(heicExif[kCGImagePropertyExifSubsecTimeOriginal] as? String == "218")
        }
    }
}

private let developedCorpusDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("TestData")

@Suite struct DevelopedExporterCorpusTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: developedCorpusDir.appendingPathComponent("DSC09025.ARW").path)))
    func realRAWExportPreservesOffsetTimesAndSubSecInHEICAndJPEG() throws {
        let raw = developedCorpusDir.appendingPathComponent("DSC09025.ARW")
        let rawData = try Data(contentsOf: raw, options: .alwaysMapped)
        let expectedOffsets = CaptureTime.readDirectOffsetTimes(in: rawData)
        #expect(expectedOffsets.offsetTime != nil)
        #expect(expectedOffsets.offsetTimeOriginal != nil)
        #expect(expectedOffsets.offsetTimeDigitized != nil)

        let out = try scratch()
        defer { try? FileManager.default.removeItem(at: out) }
        let renderer = DevelopedRenderer()

        for format in [DevelopedFormat.heic, .jpeg] {
            let exported = try DevelopedExporter.export(raw, into: out, as: format, renderer: renderer)
            let src = try #require(CGImageSourceCreateWithURL(exported.output as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
            let exif = try #require(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
            #expect(exif[kCGImagePropertyExifOffsetTime] as? String == expectedOffsets.offsetTime, "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String == expectedOffsets.offsetTimeOriginal, "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifOffsetTimeDigitized] as? String == expectedOffsets.offsetTimeDigitized, "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:09:23 17:49:03", "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifDateTimeDigitized] as? String == "2026:09:23 17:49:03", "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifSubsecTime] as? String == "233", "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifSubsecTimeOriginal] as? String == "233", "\(format.rawValue)")
            #expect(exif[kCGImagePropertyExifSubsecTimeDigitized] as? String == "233", "\(format.rawValue)")
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: developedCorpusDir.appendingPathComponent("Fujifilm - X-M1 - 12bit 12bit uncompressed (3_2).RAF").path)))
    func realRAFExportPreservesExifAndTIFFInJPEG() throws {
        let raw = developedCorpusDir.appendingPathComponent("Fujifilm - X-M1 - 12bit 12bit uncompressed (3_2).RAF")
        let out = try scratch()
        defer { try? FileManager.default.removeItem(at: out) }
        let renderer = DevelopedRenderer()

        let exported = try DevelopedExporter.export(raw, into: out, as: .jpeg, renderer: renderer)
        let src = try #require(CGImageSourceCreateWithURL(exported.output as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        let tiff = try #require(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        let exif = try #require(props[kCGImagePropertyExifDictionary] as? [CFString: Any])

        #expect(tiff[kCGImagePropertyTIFFMake] as? String == "FUJIFILM")
        #expect(tiff[kCGImagePropertyTIFFModel] as? String == "X-M1")
        #expect(props[kCGImagePropertyOrientation] as? Int == 1)
        #expect(exif[kCGImagePropertyExifFNumber] as? Double == 4)
        #expect(exif[kCGImagePropertyExifExposureTime] != nil)
        #expect(exif[kCGImagePropertyExifISOSpeedRatings] as? [Int] == [200])
        #expect(exif[kCGImagePropertyExifFocalLength] as? Double == 25.4)
        #expect(exif[kCGImagePropertyExifLensModel] as? String == "XF18-135mmF3.5-5.6R LM OIS WR")
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] != nil)
        #expect(exif[kCGImagePropertyExifPixelXDimension] as? Int == props[kCGImagePropertyPixelWidth] as? Int)
        #expect(exif[kCGImagePropertyExifPixelYDimension] as? Int == props[kCGImagePropertyPixelHeight] as? Int)
    }
}

@Test func developedJPEGKeepsImageIOExifWhenTransplantIsUnavailable() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }

    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let pixels = try #require(context.makeImage())

    let sourceProperties: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "FUJIFILM",
            kCGImagePropertyTIFFModel: "X-M1",
        ] as [CFString: Any],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifFNumber: 4.0,
            kCGImagePropertyExifDateTimeOriginal: "2026:09:01 11:44:54",
            kCGImagePropertyExifOffsetTime: "+02:00",
            kCGImagePropertyExifOffsetTimeOriginal: "+02:00",
            kCGImagePropertyExifOffsetTimeDigitized: "+02:00",
        ] as [CFString: Any],
    ]

    let sidecar = dir.appendingPathComponent("A.xmp")
    try Data("""
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/>\
    </rdf:RDF></x:xmpmeta>
    """.utf8).write(to: sidecar)

    let metadata = DevelopedExporter.prepareMetadata(
        sourceData: Data("FUJIFILMCCD-RAW ".utf8),
        sourceProperties: sourceProperties,
        width: pixels.width,
        height: pixels.height,
        sidecar: sidecar,
        removePrivate: false
    )
    #expect(metadata.transplant == nil)

    let encoded = try DevelopedExporter.encodePrepared(pixels: pixels, as: .jpeg, quality: 0.9, metadata: metadata)
    let src = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
    let tiff = try #require(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
    let exif = try #require(props[kCGImagePropertyExifDictionary] as? [CFString: Any])

    #expect(props[kCGImagePropertyOrientation] as? Int == 1)
    #expect(tiff[kCGImagePropertyTIFFMake] as? String == "FUJIFILM")
    #expect(tiff[kCGImagePropertyTIFFModel] as? String == "X-M1")
    #expect(exif[kCGImagePropertyExifFNumber] as? Double == 4.0)
    #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:09:01 11:44:54")
    #expect(exif[kCGImagePropertyExifOffsetTime] as? String == "+02:00")
    #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+02:00")
    #expect(exif[kCGImagePropertyExifOffsetTimeDigitized] as? String == "+02:00")
}
