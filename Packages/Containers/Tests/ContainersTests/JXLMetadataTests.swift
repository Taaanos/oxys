import Compression
import Containers
import Foundation
import Testing

@Suite struct JXLMetadataTests {
    private static let containerHeader: Data = {
        var data = Data([
            0x00, 0x00, 0x00, 0x0C,
            0x4A, 0x58, 0x4C, 0x20,
            0x0D, 0x0A, 0x87, 0x0A,
        ])
        data.append(box(type: "ftyp", payload: Data("jxl \0\0\0\0jxl ".utf8)))
        return data
    }()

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

    @Test func extractsUncompressedExifAndXMPBoxes() {
        let tiff = Data("II*\0\u{08}\0\0\0".utf8)
        var exifPayload = Data([0, 0, 0, 2, 0xAA, 0xBB]) // tiffHeaderOffset = 2
        exifPayload.append(tiff)
        let xmp = Data("<x:xmpmeta><rdf:RDF/></x:xmpmeta>".utf8)

        var file = Self.containerHeader
        file.append(Self.box(type: "Exif", payload: exifPayload))
        file.append(Self.box(type: "xml ", payload: xmp))

        #expect(JXLMetadata.exifTIFFData(from: file) == tiff)
        #expect(JXLMetadata.xmpData(from: file) == xmp)
    }

    @Test func extractsBrotliCompressedExifAndXMPBoxes() {
        let tiff = Data("MM\0*\0\0\0\u{08}".utf8) + Data(repeating: 0x42, count: 64)
        var exifPayload = Data([0, 0, 0, 0])
        exifPayload.append(tiff)
        let xmp = Data("""
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4" xmp:Label="Green"/>
          </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)

        var file = Self.containerHeader
        file.append(Self.box(type: "brob", payload: Data("Exif".utf8) + Self.compressBrotli(exifPayload)))
        file.append(Self.box(type: "brob", payload: Data("xml ".utf8) + Self.compressBrotli(xmp)))

        #expect(JXLMetadata.exifTIFFData(from: file) == tiff)
        #expect(JXLMetadata.xmpData(from: file) == xmp)
    }

    @Test func rejectsNonContainersCorruptBrotliAndBadOffsets() {
        let bareJXL = Data([0xFF, 0x0A, 0x00, 0x00])
        #expect(JXLMetadata.exifTIFFData(from: bareJXL) == nil)
        #expect(JXLMetadata.xmpData(from: bareJXL) == nil)

        var badOffset = Self.containerHeader
        badOffset.append(Self.box(type: "Exif", payload: Data([0, 0, 0, 99, 0x49, 0x49])))
        #expect(JXLMetadata.exifTIFFData(from: badOffset) == nil)

        var corruptBrob = Self.containerHeader
        corruptBrob.append(Self.box(type: "brob", payload: Data("xml ".utf8) + Data([0xFF, 0xFE, 0xFD, 0xFC])))
        #expect(JXLMetadata.xmpData(from: corruptBrob) == nil)

        // Real cjxl container fixture with brob-compressed Exif box (from B-22 fixtures).
        let realJXL = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CgfBguJCAAAARmJyb2JFeGlmG0cAAARKdvfbYMBRHEUygogSfZ0cH9T+nQ5U1tIsT9kkFILvQTvD6W/0H+UoWESnBV/FcnzMde7bAAAAADJqeGxwgAAAAQgAEACAAEsYixUA1Igx7m6Me4AhgLkOgCI2CiAQzy8EG/My2zL+")!
        let extracted = JXLMetadata.exifTIFFData(from: realJXL)
        #expect(extracted != nil)
        #expect(extracted?.prefix(2) == Data("II".utf8) || extracted?.prefix(2) == Data("MM".utf8))
    }

    @Test(arguments: [UInt64(0xB230_0001), 0xB230_0002, 0xB230_0003, 0xB230_0004])
    func seededMutationFuzzNeverCrashes(seed: UInt64) {
        var rng = SplitMix64(state: seed)
        let tiff = Data("II*\0\u{08}\0\0\0".utf8)
        let xmp = Data("<rdf:RDF/>".utf8)
        var valid = Self.containerHeader
        valid.append(Self.box(type: "brob", payload: Data("Exif".utf8) + Self.compressBrotli(Data([0, 0, 0, 0]) + tiff)))
        valid.append(Self.box(type: "brob", payload: Data("xml ".utf8) + Self.compressBrotli(xmp)))

        for i in 0..<200 {
            var bytes = valid
            let mode = rng.next() % 4
            switch mode {
            case 0:
                let cut = Int(rng.next() % UInt64(max(bytes.count, 1)))
                bytes = bytes.prefix(cut)
            case 1:
                let flips = Int(rng.next() % 8) + 1
                for _ in 0..<flips where !bytes.isEmpty {
                    let idx = Int(rng.next() % UInt64(bytes.count))
                    bytes[idx] ^= UInt8(truncatingIfNeeded: rng.next() | 1)
                }
            case 2:
                // Inject crafted 64-bit largesize box header.
                var crafted = Self.containerHeader
                var one = UInt32(1).bigEndian
                crafted.append(Data(bytes: &one, count: 4))
                crafted.append(contentsOf: "Exif".utf8)
                var huge = rng.next().bigEndian
                crafted.append(Data(bytes: &huge, count: 8))
                bytes = crafted
            default:
                bytes.append(contentsOf: (0..<16).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            }
            let e = JXLMetadata.exifTIFFData(from: bytes)
            let x = JXLMetadata.xmpData(from: bytes)
            if let e {
                #expect(e.count <= JXLMetadata.maxBoxBytes, "seed=\(seed) iter=\(i): exif exceeded cap")
            }
            if let x {
                #expect(x.count <= JXLMetadata.maxBoxBytes, "seed=\(seed) iter=\(i): xmp exceeded cap")
            }
        }
    }
}

private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
