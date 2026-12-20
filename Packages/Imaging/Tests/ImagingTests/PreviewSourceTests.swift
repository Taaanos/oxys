import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Imaging

// MARK: - Synthetic files (no camera files are committed)

/// A real, decodable JPEG of a flat color, optionally with an Exif orientation.
private func makeJPEG(width: Int, height: Int, orientation: UInt32? = nil) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [:]
    if let orientation { props[kCGImagePropertyOrientation] = orientation }
    CGImageDestinationAddImage(dest, context.makeImage()!, props as CFDictionary)
    CGImageDestinationFinalize(dest)
    return out as Data
}

private func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
private func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]) }

/// A little-endian TIFF with IFD0 (optional orientation) whose next IFD holds `jpeg` as a JPEGInterchangeFormat thumbnail
/// large enough to count as a preview.
private func makeTIFFContainer(jpeg: Data, orientation: UInt16? = nil) -> Data {
    var d = Data("II".utf8) + Data([42, 0, 8, 0, 0, 0])
    let ifd0Entries = orientation.map { [(UInt16(0x0112), UInt16(3), UInt32($0))] } ?? []
    let ifd0Size = 2 + ifd0Entries.count * 12 + 4
    let ifd1 = 8 + ifd0Size
    d += le16(UInt16(ifd0Entries.count))
    for e in ifd0Entries { d += le16(e.0) + le16(e.1) + le32(1) + le16(UInt16(e.2)) + Data([0, 0]) }
    d += le32(UInt32(ifd1))
    let blob = ifd1 + 2 + 2 * 12 + 4
    d += le16(2)
    d += le16(0x0201) + le16(4) + le32(1) + le32(UInt32(blob))
    d += le16(0x0202) + le16(4) + le32(1) + le32(UInt32(jpeg.count))
    d += le32(0)
    d += jpeg
    return d
}

private func write(_ data: Data, named name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-\(UUID().uuidString)-\(name)")
    try data.write(to: url)
    return url
}

// MARK: - RAW containers

@Test func rawPreviewUsesContainerOrientationWhenJPEGHasNone() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1024, height: 683), orientation: 6), named: "a.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: true)
    let decoded = try source.decodeLoupe()
    #expect(source.kind == .raw)
    #expect(decoded.orientation == .right)
    #expect(decoded.image.width == 1024 && decoded.image.height == 683)
    #expect(decoded.displaySize.width == 683 && decoded.displaySize.height == 1024)
    #expect(source.loupePixelSize?.width == 683)
}

@Test func previewsOwnExifOrientationBeatsTheContainers() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1024, height: 683, orientation: 3), orientation: 6), named: "b.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try PreviewSource.open(url, isRaw: true).decodeLoupe().orientation == .down)
}

@Test func loupeDecodesDownToTheRequestedLongEdge() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1200, height: 800)), named: "c.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: true)
    let small = try source.decodeLoupe(maxPixelSize: 600)
    #expect(max(small.image.width, small.image.height) == 600)
    #expect(small.sourceWidth == 1200)
    let never = try source.decodeLoupe(maxPixelSize: 5000)   // never upscaled past the preview
    #expect(never.image.width == 1200)
}

@Test func untaggedPreviewIsSRGBAndInteropR03IsAdobeRGB() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 800, height: 600)), named: "d.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let decoded = try PreviewSource.open(url, isRaw: true).decodeLoupe()
    #expect(decoded.image.colorSpace?.name == CGColorSpace.sRGB as CFString)
    #expect(PreviewSource.colorSpace(hasICC: false, interop: "R03").name == CGColorSpace.adobeRGB1998 as CFString)
    #expect(PreviewSource.colorSpace(hasICC: false, interop: "R98").name == CGColorSpace.sRGB as CFString)
    #expect(PreviewSource.colorSpace(hasICC: false, interop: nil).name == CGColorSpace.sRGB as CFString)
}

// MARK: - Originals

@Test func jpegOriginalIsItsOwnPreviewWithItsOrientation() throws {
    let url = try write(makeJPEG(width: 640, height: 480, orientation: 8), named: "e.jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: false)
    let decoded = try source.decodeLoupe()
    #expect(source.kind == .original)
    #expect(decoded.orientation == .left)
    #expect(decoded.sourceDisplaySize.width == 480)
    let grid = try source.decodeGrid(longEdge: 160)
    #expect(max(grid.image.width, grid.image.height) == 160)
}

// MARK: - Failures

@Test func rawWithNoPreviewThrowsNoPreview() throws {
    let url = try write(Data("II".utf8) + Data([42, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0]), named: "f.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(throws: PreviewError.noPreview) { try PreviewSource.open(url, isRaw: true) }
}

@Test func truncatedRawNeverCrashes() throws {
    let full = makeTIFFContainer(jpeg: makeJPEG(width: 1024, height: 683), orientation: 1)
    let fullURL = try write(full, named: "g-full.dng")
    defer { try? FileManager.default.removeItem(at: fullURL) }
    let fullDecoded = try PreviewSource.open(fullURL, isRaw: true).decodeLoupe()
    #expect(fullDecoded.image.width == 1024 && fullDecoded.image.height == 683)

    var failures = 0
    for cut in stride(from: 0, to: full.count, by: max(1, full.count / 40)) {
        let url = try write(full.prefix(cut), named: "g.dng")
        defer { try? FileManager.default.removeItem(at: url) }
        if cut < 16 {
            #expect(throws: PreviewError.noPreview) { try PreviewSource.open(url, isRaw: true) }
            failures += 1
            continue
        }
        // Either it refuses to open, or it opens and decodes or throws a PreviewError: nothing traps.
        do {
            let source = try PreviewSource.open(url, isRaw: true)
            _ = try source.decodeLoupe()
        } catch {
            failures += 1
        }
    }
    #expect(failures > 0)
}

@Test func corruptJPEGBytesThrowCorrupt() throws {
    var jpeg = makeJPEG(width: 1024, height: 683)
    let sos = try #require((0..<(jpeg.count - 3)).first { jpeg[$0] == 0xFF && jpeg[$0 + 1] == 0xDA })
    jpeg.replaceSubrange(sos..<jpeg.count, with: Data(repeating: 0xAB, count: jpeg.count - sos))
    let url = try write(makeTIFFContainer(jpeg: jpeg), named: "h.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: true)
    #expect(throws: PreviewError.corrupt) { try source.decodeLoupe() }
}

@Test func missingFileThrowsUnreadable() {
    let url = URL(fileURLWithPath: "/nonexistent/oxys/x.arw")
    do {
        _ = try PreviewSource.open(url, isRaw: true)
        Issue.record("Expected PreviewError.unreadable")
    } catch PreviewError.unreadable {
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test func garbageOriginalThrowsCorrupt() throws {
    let url = try write(Data(repeating: 0x42, count: 2000), named: "i.jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: false)
    #expect(throws: PreviewError.corrupt) { try source.decodeLoupe() }
}

// MARK: - P-02: deferred decode and scaling

@Test func deferredDecodeKeepsSizeOrientationAndPixels() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1024, height: 683), orientation: 6), named: "p2a.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: true)
    let eager = try source.decodeLoupe(maxPixelSize: 8192)
    let deferred = try source.decodeLoupe(maxPixelSize: 8192, deferred: true)
    #expect(deferred.image.width == eager.image.width && deferred.image.height == eager.image.height)
    #expect(deferred.orientation == eager.orientation)
    // Drawing the deferred image gives the pixels the eager one has.
    func firstPixel(_ image: CGImage) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixel
    }
    #expect(firstPixel(deferred.image) == firstPixel(eager.image))
}

@Test func deferredDecodeStillScalesWhenTheLimitIsBelowTheImage() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1200, height: 800)), named: "p2b.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let small = try PreviewSource.open(url, isRaw: true).decodeLoupe(maxPixelSize: 600, deferred: true)
    #expect(max(small.image.width, small.image.height) == 600)
}

@Test func deferredDecodeOfAnOriginalWorks() throws {
    let url = try write(makeJPEG(width: 640, height: 480, orientation: 8), named: "p2c.jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let decoded = try PreviewSource.open(url, isRaw: false).decodeLoupe(maxPixelSize: 8192, deferred: true)
    #expect(decoded.image.width == 640 && decoded.orientation == .left)
}

@Test func downscaledKeepsTheAspectAndNeverEnlarges() throws {
    let big = try #require(makeImage(width: 3000, height: 2000))
    let small = try #require(big.downscaled(longEdge: 512))
    #expect(small.width == 512 && small.height == 341)
    let same = try #require(small.downscaled(longEdge: 512))
    #expect(same.width == 512)
    let tallSource = try #require(makeImage(width: 1000, height: 4000))
    let tall = try #require(tallSource.downscaled(longEdge: 400))
    #expect(tall.width == 100 && tall.height == 400)
}

private func makeImage(width: Int, height: Int) -> CGImage? {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
}

// MARK: - P-03: decode at a fraction of the size

@Test func aSubsampledDecodeHasAFractionOfThePixelsAndKeepsOrientationAndSourceSize() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1600, height: 1000), orientation: 6), named: "p3a.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: true)
    let half = try #require(try source.decodeLoupe(subsampledBy: 2))
    #expect((half.image.width, half.image.height) == (800, 500))
    #expect(half.orientation == .right)
    #expect((half.sourceWidth, half.sourceHeight) == (1600, 1000))
    #expect(half.sourceDisplaySize == (1000, 1600))
    let eighth = try #require(try source.decodeLoupe(subsampledBy: 8))
    #expect((eighth.image.width, eighth.image.height) == (200, 125))
}

@Test func aSubsampledDecodeOfAJpegOriginalWorks() throws {
    let url = try write(makeJPEG(width: 640, height: 480), named: "p3b.jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let quarter = try #require(try PreviewSource.open(url, isRaw: false).decodeLoupe(subsampledBy: 4))
    #expect((quarter.image.width, quarter.image.height) == (160, 120))
}

@Test func theLongEdgeOfThePreviewIsKnownWithoutDecoding() throws {
    let raw = try write(makeTIFFContainer(jpeg: makeJPEG(width: 1600, height: 1000)), named: "p3c.dng")
    let jpeg = try write(makeJPEG(width: 640, height: 480), named: "p3d.jpg")
    defer { try? FileManager.default.removeItem(at: raw); try? FileManager.default.removeItem(at: jpeg) }
    #expect(try PreviewSource.open(raw, isRaw: true).loupeLongEdge == 1600)
    #expect(try PreviewSource.open(jpeg, isRaw: false).loupeLongEdge == 640)
}

// MARK: - B-8: pixel limit

/// A decodable JPEG whose frame header (SOF) says `width` x `height`. The entropy data does not match, so a decode fails,
/// but ImageIO and the locators read the claimed size.
private func makeJPEGClaiming(width: Int, height: Int) -> Data {
    var jpeg = makeJPEG(width: 64, height: 64)
    let marker = (0..<(jpeg.count - 1)).first { jpeg[$0] == 0xFF && (jpeg[$0 + 1] == 0xC0 || jpeg[$0 + 1] == 0xC2) }!
    let sof = marker + 5  // FF C0, length (2), precision (1), then height and width
    jpeg[sof] = UInt8(height >> 8); jpeg[sof + 1] = UInt8(height & 0xFF)
    jpeg[sof + 2] = UInt8(width >> 8); jpeg[sof + 3] = UInt8(width & 0xFF)
    return jpeg
}

@Test func decodedPixelsFollowTheSizeOptions() {
    #expect(PreviewSource.decodedPixels(width: 6000, height: 4000, maxPixelSize: nil, subsample: nil) == 24_000_000)
    #expect(PreviewSource.decodedPixels(width: 6000, height: 4000, maxPixelSize: 3000, subsample: nil) == 3000 * 2000)
    #expect(PreviewSource.decodedPixels(width: 6000, height: 4000, maxPixelSize: 9000, subsample: nil) == 24_000_000)
    #expect(PreviewSource.decodedPixels(width: 6000, height: 4000, maxPixelSize: nil, subsample: 4) == 1500 * 1000)
    #expect(PreviewSource.decodedPixels(width: 65535, height: 65535, maxPixelSize: 8192, subsample: nil) == 8192 * 8192)
}

@Test func theLimitIsAboutTheOutputNotTheSource() throws {
    try PreviewSource.checkSize(width: 65535, height: 65535, maxPixelSize: 8192, subsample: nil)
    try PreviewSource.checkSize(width: 65535, height: 65535, maxPixelSize: nil, subsample: 8)
    try PreviewSource.checkSize(width: 14_000, height: 14_000, maxPixelSize: nil, subsample: nil)
    #expect(throws: PreviewError.tooLarge(megapixels: 4295)) {
        try PreviewSource.checkSize(width: 65535, height: 65535, maxPixelSize: nil, subsample: nil)
    }
    #expect(throws: PreviewError.tooLarge(megapixels: 4295)) {
        try PreviewSource.checkSize(width: 65535, height: 65535, maxPixelSize: 8192, subsample: nil, inputLimited: true)
    }
}

@Test func aHugeJPEGIsRefusedAtFullSizeBeforeItIsDecoded() throws {
    let url = try write(makeJPEGClaiming(width: 65535, height: 65535), named: "huge.jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: false)
    #expect(throws: PreviewError.tooLarge(megapixels: 4295)) { try source.decodeLoupe() }
    #expect(throws: PreviewError.tooLarge(megapixels: 4295)) { try source.decodeLoupe(maxPixelSize: nil, deferred: true) }
    // Scaled down, the size is allowed: the decode goes ahead and fails on the bad bytes, not on the limit.
    #expect(throws: PreviewError.corrupt) { try source.decodeLoupe(maxPixelSize: 8192, deferred: true) }
    #expect(throws: PreviewError.corrupt) { try source.decodeGrid(longEdge: 320) }
}

@Test func aHugeEmbeddedPreviewIsRefusedAtFullSize() throws {
    let url = try write(makeTIFFContainer(jpeg: makeJPEGClaiming(width: 30000, height: 30000)), named: "huge.dng")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try PreviewSource.open(url, isRaw: true)
    #expect(throws: PreviewError.tooLarge(megapixels: 900)) { try source.decodeLoupe() }
    #expect(PreviewError.tooLarge(megapixels: 900).errorDescription == "Preview too large to show (900 megapixels).")
}

// MARK: - B-22: JPEG XL

private enum JXLTestFixtures {
    static let lossyBare = Data(base64Encoded: "/wrLQEJxIQATiAIAvAC1n+AljM32wiAhAC6Id9LFePEawJoiA3LiUfETAx5wGBRmZmQDCBG9xRkuva0kAQ==")!
    static let losslessContainer = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CgfBguJCAAAARmJyb2JFeGlmG0cAAARKdvfbYMBRHEUygogSfZ0cH9T+nQ5U1tIsT9kkFILvQTvD6W/0H+UoWESnBV/FcnzMde7bAAAAADJqeGxwgAAAAQgAEACAAEsYixUA1Igx7m6Me4AhgLkOgCI2CiAQzy8EG/My2zL+")!
    static let orient6 = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAUanhscAAAAAD/CgctkFBcEgAAAEticm9iRXhpZhtTAAAEqnZ7f00TBxQFUSRPEFGi75TTwALkQJMWXG7nw8YYeKrVU7SZnN9BaOJ90eE/WgzbHFwyIFbkltkFAAAAADxqeGxwgAAAAQATiAIApAC1n+AljM32wiAhAC6IkVJkZGSDWM+zAIKh9ATA/QwUJmcpbECA0bKSBA==")!
    static let alphaLossless = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CsXAguJCAAAAR2Jyb2JFeGlmG0cAAAQ+f/dvGwywF8WRjyCiRE8nxwe1f6cDlbU0y1M2CYXge9DOcPsb/Uc5CjbRacFXsRwfc5z7FgAAAAA3anhscIAAAAEIABAAlABLGJOOhYMJAIGM4+UCMgBM7/coULHKzj8ZZlY2wS81S/EIOIoA")!
    static let displayP3 = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAUanhscAAAAAD/CsVAQiY3AgAAAD5icm9iRXhpZhs7AAAEYnlfBQF2URx5BCOaaOCQ40AtvVBLs8BDtjcCClB3mX0g/+FGqjLR0zd9liUAAAAAOWp4bHCAAAABABOIAgCYALWf4CWMzfbCICHhDK0zXB+25rMFgAcNAH0QADKcbQvIlZrVShIA")!
    static let animBare = Data(base64Encoded: "/wpDBANIKC4JABOQTFAAdAC1n+AljM32wiAh4Qxxt+dCNQ9Y4jhg+YChKKCSBAATkCwKAHgAtZ/gJYzN9sIgIeEIcTf3lJpngB3KQUcNGIoCKkkA")!
    static let animContainer = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAVanhscAAAAAD/CkMEA0goLgkAAABGYnJvYkV4aWYbRwAABGp49xWE8QBHHsGIJvo6OT6o/TsdqLTAMstTNgmF4HvQ7HJ7G/1HOQoO0WnBV7EcH2+cewEAAAAAMWp4bHAAAAABABOQTFAAdAC1n+AljM32wiAh4Qxxt+dCNQ9Y4jhg+YChKKCSBAAAADJqeGxwgAAAAgATkCwKAHgAtZ/gJYzN9sIgIeEIcTf3lJpngB3KQUcNGIoCKkkA")!
}

@Test func jxlLossyAndLosslessDecodeForGridAndLoupeAndKeepSourceUnchanged() throws {
    for (name, bytes, expectedW, expectedH) in [
        ("lossy.jxl", JXLTestFixtures.lossyBare, 64, 48),
        ("lossless.jxl", JXLTestFixtures.losslessContainer, 48, 32),
    ] {
        let url = try write(bytes, named: name)
        defer { try? FileManager.default.removeItem(at: url) }
        let beforeHash = SHA256.hash(data: try Data(contentsOf: url))
        let beforeAttrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let beforeMod = beforeAttrs[.modificationDate] as? Date

        let source = try PreviewSource.open(url, isRaw: false)
        #expect(source.kind == .original)
        #expect(source.loupeLongEdge == max(expectedW, expectedH))

        let grid = try source.decodeGrid(longEdge: 32)
        #expect(max(grid.image.width, grid.image.height) == 32)
        #expect(grid.orientation == .up)

        let loupe = try source.decodeLoupe(maxPixelSize: 8192, deferred: true)
        #expect(loupe.image.width == expectedW && loupe.image.height == expectedH)
        #expect(loupe.sourceWidth == expectedW && loupe.sourceHeight == expectedH)

        let afterHash = SHA256.hash(data: try Data(contentsOf: url))
        let afterMod = (try FileManager.default.attributesOfItem(atPath: url.path))[.modificationDate] as? Date
        #expect(beforeHash == afterHash)
        #expect(beforeMod == afterMod)
    }
}

@Test func jxlAppliesOrientationAndColorProfileAndPreservesAlpha() throws {
    let orientURL = try write(JXLTestFixtures.orient6, named: "orient6.jxl")
    defer { try? FileManager.default.removeItem(at: orientURL) }
    let orientSource = try PreviewSource.open(orientURL, isRaw: false)
    let orientLoupe = try orientSource.decodeLoupe()
    #expect(orientLoupe.orientation == .right)
    #expect(orientLoupe.displaySize == (32, 48))

    let p3URL = try write(JXLTestFixtures.displayP3, named: "p3.jxl")
    defer { try? FileManager.default.removeItem(at: p3URL) }
    let p3Loupe = try PreviewSource.open(p3URL, isRaw: false).decodeLoupe()
    #expect(p3Loupe.image.colorSpace?.name == CGColorSpace.displayP3 as CFString)

    let alphaURL = try write(JXLTestFixtures.alphaLossless, named: "alpha.jxl")
    defer { try? FileManager.default.removeItem(at: alphaURL) }
    let alphaSource = try PreviewSource.open(alphaURL, isRaw: false)
    let alphaLoupe = try alphaSource.decodeLoupe()
    #expect(alphaLoupe.image.hasAlphaChannel)
    #expect(alphaLoupe.hasAlpha)
    let alphaGrid = try alphaSource.decodeGrid(longEdge: 32)
    #expect(alphaGrid.image.hasAlphaChannel)
    #expect(alphaGrid.hasAlpha)
    let ready = try #require(alphaGrid.image.displayReady(alphaGrid.orientation))
    #expect(ready.hasAlphaChannel)

    // Opaque JXL files report `hasAlpha == false` so DiskThumbnailCache writes compact JPEG bytes.
    let opaqueURL = try write(JXLTestFixtures.lossyBare, named: "opaque.jxl")
    defer { try? FileManager.default.removeItem(at: opaqueURL) }
    let opaqueGrid = try PreviewSource.open(opaqueURL, isRaw: false).decodeGrid(longEdge: 32)
    #expect(!opaqueGrid.hasAlpha)

    let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-jxl-alpha-cache-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: cacheDir) }
    let cache = DiskThumbnailCache(directory: cacheDir)
    let modified = Date(timeIntervalSince1970: 1_000)

    cache.store(opaqueGrid.image, orientation: opaqueGrid.orientation, path: opaqueURL.path, size: 1,
                modified: modified, longEdge: 32, preserveAlpha: opaqueGrid.hasAlpha)
    let opaqueBytes = try Data(contentsOf: cache.fileURL(path: opaqueURL.path, size: 1, modified: modified, longEdge: 32))
    #expect(opaqueBytes.prefix(2) == Data([0xFF, 0xD8]))

    cache.store(alphaGrid.image, orientation: alphaGrid.orientation, path: alphaURL.path, size: 1,
                modified: modified, longEdge: 32, preserveAlpha: alphaGrid.hasAlpha)
    let alphaBytes = try Data(contentsOf: cache.fileURL(path: alphaURL.path, size: 1, modified: modified, longEdge: 32))
    #expect(alphaBytes.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
}

@Test func jxlRejectsAnimatedAndCorruptFilesWithoutCrashing() throws {
    for (name, bytes) in [("anim-bare.jxl", JXLTestFixtures.animBare),
                          ("anim-container.jxl", JXLTestFixtures.animContainer)] {
        let url = try write(bytes, named: name)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try PreviewSource.open(url, isRaw: false)
            Issue.record("Expected PreviewError.unsupported for \(name)")
        } catch PreviewError.unsupported {
        }
    }

    // Truncated container fails at open; garbage fails at decode.
    let truncContainer = try write(JXLTestFixtures.losslessContainer.prefix(48), named: "trunc-container.jxl")
    defer { try? FileManager.default.removeItem(at: truncContainer) }
    #expect(throws: PreviewError.corrupt) { try PreviewSource.open(truncContainer, isRaw: false) }

    let garbage = try write(Data("not a jpeg xl image at all".utf8), named: "garbage.jxl")
    defer { try? FileManager.default.removeItem(at: garbage) }
    let garbageSource = try PreviewSource.open(garbage, isRaw: false)
    #expect(throws: PreviewError.corrupt) { try garbageSource.decodeLoupe() }
    #expect(throws: PreviewError.corrupt) { try garbageSource.decodeGrid(longEdge: 160) }

    // Truncated bare codestream fails at decode instead of returning a blank frame.
    let truncBare = try write(JXLTestFixtures.lossyBare.prefix(16), named: "trunc-bare.jxl")
    defer { try? FileManager.default.removeItem(at: truncBare) }
    let truncBareSource = try PreviewSource.open(truncBare, isRaw: false)
    #expect(throws: PreviewError.corrupt) { try truncBareSource.decodeLoupe(maxPixelSize: 8192, deferred: true) }
    #expect(throws: PreviewError.corrupt) { try truncBareSource.decodeGrid(longEdge: 32) }
}
