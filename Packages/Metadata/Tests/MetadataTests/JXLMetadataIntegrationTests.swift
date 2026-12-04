import Compression
import Containers
import Foundation
import Testing
@testable import Metadata

@Suite struct JXLMetadataIntegrationTests {
    /// Minimal valid 64x48 bare JXL codestream from B-22 fixtures.
    private static let minimalCodestream = Data(base64Encoded: "/wrLQEJxIQATiAIAvAC1n+AljM32wiAhAC6Id9LFePEawJoiA3LiUfETAx5wGBRmZmQDCBG9xRkuva0kAQ==")!

    private static func jxlContainer(exifTIFF: Data?, compressExif: Bool = false) -> Data {
        var data = Data([
            0x00, 0x00, 0x00, 0x0C,
            0x4A, 0x58, 0x4C, 0x20,
            0x0D, 0x0A, 0x87, 0x0A,
        ])
        data.append(box(type: "ftyp", payload: Data("jxl \0\0\0\0jxl ".utf8)))
        if let exifTIFF {
            let exifPayload = Data([0, 0, 0, 0]) + exifTIFF
            if compressExif {
                data.append(box(type: "brob", payload: Data("Exif".utf8) + compressBrotli(exifPayload)))
            } else {
                data.append(box(type: "Exif", payload: exifPayload))
            }
        }
        data.append(box(type: "jxlc", payload: minimalCodestream))
        return data
    }

    private static func box(type: String, payload: Data) -> Data {
        var out = Data()
        var size = UInt32(8 + payload.count).bigEndian
        out.append(Data(bytes: &size, count: 4))
        out.append(contentsOf: type.utf8)
        out.append(payload)
        return out
    }

    private static func compressBrotli(_ input: Data) -> Data {
        var dst = [UInt8](repeating: 0, count: max(input.count * 2 + 64, 256))
        let count = input.withUnsafeBytes { raw in
            compression_encode_buffer(
                &dst, dst.count,
                raw.bindMemory(to: UInt8.self).baseAddress!, raw.count,
                nil, COMPRESSION_BROTLI
            )
        }
        return Data(dst.prefix(count))
    }

    private static func sonyExifTIFF() -> Data {
        let le = TIFFFixture()
        return le.file(
            make: "SONY",
            orientation: 1,
            exif: [
                le.ascii(0x9003, "2026:05:14 10:20:30"),
                le.ascii(0x9011, "+02:00"),
                le.ascii(0xA434, "FE 35mm F1.4 GM"),
                le.shorts(0x8827, [400]),
                le.rationals(0x829A, [(1, 250)]),
                le.rationals(0x829D, [(28, 10)]),
                le.rationals(0x920A, [(35, 1)]),
            ],
            ifd0Extra: [le.ascii(0x0110, "ILCE-7CM2")]
        ) { position in
            let prefix = Array("SONY DSC ".utf8) + [0, 0, 0]
            let entries: [TIFFFixture.Entry] = [
                le.bytes(0x201B, [3]), // AF-C
                le.bytes(0x201C, [3]), // Flexible Spot
                le.shorts(0x2027, [7008, 4672, 3504, 2336]),
            ]
            return prefix + le.ifd(entries, origin: position + prefix.count, base: 0).bytes
        }
    }

    @Test func readsSonyMakerNotesFromUncompressedAndBrotliJXL() throws {
        let tiff = Self.sonyExifTIFF()
        for compressed in [false, true] {
            let jxl = Self.jxlContainer(exifTIFF: tiff, compressExif: compressed)
            let maker = try #require(MakerNoteReader.read(from: jxl))
            #expect(maker.lens == "FE 35mm F1.4 GM")
            #expect(maker.afMode == "AF-C, Flexible Spot")
            let pt = try #require(maker.afPoints.first)
            #expect(abs(pt.x - 0.5) < 1e-6)
            #expect(abs(pt.y - 0.5) < 1e-6)
        }
    }

    @Test func exifReaderExposesJXLMetadataAndKeepsMissingFieldsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-jxl-meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Full JXL container with brob-compressed EXIF + Sony maker note.
        let fullURL = dir.appendingPathComponent("sony.jxl")
        try Self.jxlContainer(exifTIFF: Self.sonyExifTIFF(), compressExif: true).write(to: fullURL)

        let info = try #require(ExifReader.read(from: fullURL))
        #expect(info.camera == "SONY ILCE-7CM2")
        #expect(info.lens == "FE 35mm F1.4 GM")
        #expect(info.aperture == "f/2.8")
        #expect(info.shutter == "1/250 s")
        #expect(info.iso == "ISO 400")
        #expect(info.focalLength == "35 mm")
        #expect(info.dimensions == "64 × 48")
        #expect(info.captureTime != nil)
        #expect(CaptureTime.read(from: fullURL) == info.captureTime)
        #expect(info.maker?.afMode == "AF-C, Flexible Spot")
        #expect(info.maker?.afPoints.count == 1)
        // Missing fields remain nil without misleading defaults.
        #expect(info.gps == nil)
        #expect(info.exposureCompensation == nil)
        #expect(info.flash == nil)

        // Bare JXL with no EXIF: dimensions and file size exist, camera fields remain nil.
        let bareURL = dir.appendingPathComponent("bare.jxl")
        try Self.minimalCodestream.write(to: bareURL)

        let bare = try #require(ExifReader.read(from: bareURL))
        #expect(bare.dimensions == "64 × 48")
        #expect(bare.fileSize != nil)
        #expect(bare.camera == nil)
        #expect(bare.lens == nil)
        #expect(bare.aperture == nil)
        #expect(bare.shutter == nil)
        #expect(bare.iso == nil)
        #expect(bare.captureTime == nil)
        #expect(bare.gps == nil)
        #expect(bare.maker == nil)
    }
}
