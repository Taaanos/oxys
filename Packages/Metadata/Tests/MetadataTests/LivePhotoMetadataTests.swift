import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Metadata

private func makeSyntheticImage(
    at url: URL,
    type: UTType,
    contentIdentifier: String?
) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(
        data: nil,
        width: 4,
        height: 4,
        bitsPerComponent: 8,
        bytesPerRow: 16,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    var properties: [CFString: Any] = [:]
    if let contentIdentifier {
        properties[kCGImagePropertyMakerAppleDictionary] = ["17" as CFString: contentIdentifier]
    }
    CGImageDestinationAddImage(dest, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

private func makeSyntheticMov(at url: URL, contentIdentifier: String?) async throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    if let contentIdentifier {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = contentIdentifier as NSString
        writer.metadata = [item]
    }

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

@Suite struct LivePhotoMetadataTests {
    @Test func parsesStillContentIdentifierFromPropertiesDictionary() {
        let props: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17" as CFString: "  534B2E83-A863-42B6-910F-630955D7271E \n"],
        ]
        #expect(LivePhotoMetadata.parseStillContentIdentifier(from: props) == "534B2E83-A863-42B6-910F-630955D7271E")

        let emptyProps: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17" as CFString: "   "],
        ]
        #expect(LivePhotoMetadata.parseStillContentIdentifier(from: emptyProps) == nil)
        #expect(LivePhotoMetadata.parseStillContentIdentifier(from: [:]) == nil)
    }

    @Test func readsStillContentIdentifierFromHEICAndJPEG() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-lp-meta-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let heicURL = root.appendingPathComponent("IMG_0001.HEIC")
        let jpegURL = root.appendingPathComponent("IMG_0002.JPG")
        let plainURL = root.appendingPathComponent("IMG_0003.HEIC")

        try makeSyntheticImage(at: heicURL, type: .heic, contentIdentifier: "534B2E83-A863-42B6-910F-630955D7271E")
        try makeSyntheticImage(at: jpegURL, type: .jpeg, contentIdentifier: "200918EA-A945-4FFD-A3C8-1FB911EE4DE6")
        try makeSyntheticImage(at: plainURL, type: .heic, contentIdentifier: nil)

        #expect(LivePhotoMetadata.readStillContentIdentifier(from: heicURL) == "534B2E83-A863-42B6-910F-630955D7271E")
        #expect(LivePhotoMetadata.readStillContentIdentifier(from: jpegURL) == "200918EA-A945-4FFD-A3C8-1FB911EE4DE6")
        #expect(LivePhotoMetadata.readStillContentIdentifier(from: plainURL) == nil)
    }

    @Test func readsVideoContentIdentifierFromMOV() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-lp-mov-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let pairedMOV = root.appendingPathComponent("IMG_0001.MOV")
        let plainMOV = root.appendingPathComponent("IMG_0002.MOV")

        try await makeSyntheticMov(at: pairedMOV, contentIdentifier: "534B2E83-A863-42B6-910F-630955D7271E")
        try await makeSyntheticMov(at: plainMOV, contentIdentifier: nil)

        #expect(await LivePhotoMetadata.readVideoContentIdentifier(from: pairedMOV) == "534B2E83-A863-42B6-910F-630955D7271E")
        #expect(await LivePhotoMetadata.readVideoContentIdentifier(from: plainMOV) == nil)
    }
}
