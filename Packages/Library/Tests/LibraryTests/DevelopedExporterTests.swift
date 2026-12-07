import Containers
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Imaging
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
