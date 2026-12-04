import Compression
import CryptoKit
import Foundation
import Testing
@testable import Sidecar

@Suite struct JXLEmbeddedXMPTests {
    private static let minimalCodestream = Data(base64Encoded: "/wrLQEJxIQATiAIAvAC1n+AljM32wiAhAC6Id9LFePEawJoiA3LiUfETAx5wGBRmZmQDCBG9xRkuva0kAQ==")!

    private static func jxlContainer(xmp: String?, compressXMP: Bool = false) -> Data {
        var data = Data([
            0x00, 0x00, 0x00, 0x0C,
            0x4A, 0x58, 0x4C, 0x20,
            0x0D, 0x0A, 0x87, 0x0A,
        ])
        data.append(box(type: "ftyp", payload: Data("jxl \0\0\0\0jxl ".utf8)))
        if let xmp {
            let xmpData = Data(xmp.utf8)
            if compressXMP {
                data.append(box(type: "brob", payload: Data("xml ".utf8) + compressBrotli(xmpData)))
            } else {
                data.append(box(type: "xml ", payload: xmpData))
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

    private static let embeddedXMP = """
    <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4" xmp:Label="Blue"/>
      </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """

    @Test func readsEmbeddedXMPFromUncompressedAndBrotliJXLWhenNoSidecarExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-jxl-xmp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for (name, compressed) in [("plain.jxl", false), ("brob.jxl", true)] {
            let url = dir.appendingPathComponent(name)
            try Self.jxlContainer(xmp: Self.embeddedXMP, compressXMP: compressed).write(to: url)
            let result = SidecarReader.read(photo: url, embeddedFallback: true, index: SidecarIndex(folder: dir), naming: .stem)
            #expect(result == .embedded(XMPProperties(rating: 4, label: "Blue")))
        }

        // JXL without embedded XMP returns .none.
        let emptyURL = dir.appendingPathComponent("empty.jxl")
        try Self.jxlContainer(xmp: nil).write(to: emptyURL)
        let emptyResult = SidecarReader.read(photo: emptyURL, embeddedFallback: true, index: SidecarIndex(folder: dir), naming: .stem)
        #expect(emptyResult == .none)
    }

    @Test func sidecarTakesPrecedenceOverEmbeddedXMPAndWriteNeverModifiesJXLSource() throws {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("oxys-jxl-sidecar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jxlURL = dir.appendingPathComponent("IMG_0042.jxl")
        let bytes = Self.jxlContainer(xmp: Self.embeddedXMP, compressXMP: true)
        try bytes.write(to: jxlURL)
        let beforeHash = SHA256.hash(data: try Data(contentsOf: jxlURL))
        let beforeMod = (try FileManager.default.attributesOfItem(atPath: jxlURL.path))[.modificationDate] as? Date

        // Before sidecar exists, embedded rating/label are read.
        let before = SidecarReader.read(photo: jxlURL, embeddedFallback: true, index: SidecarIndex(folder: dir), naming: .stem)
        #expect(before == .embedded(XMPProperties(rating: 4, label: "Blue")))

        // Writing a new decision creates IMG_0042.xmp and leaves IMG_0042.jxl untouched.
        let sidecarURL = dir.appendingPathComponent(SidecarNaming.stem.fileName(for: jxlURL.lastPathComponent))
        let outcome = SidecarWriter.write(SidecarEdit(rating: 5, label: .set("Green")),
                                          to: SidecarTarget(primary: sidecarURL))
        #expect(outcome == .written(sidecarURL))

        let after = SidecarReader.read(photo: jxlURL, embeddedFallback: true, index: SidecarIndex(folder: dir), naming: .stem)
        guard case .sidecar(let files, let props) = after else {
            Issue.record("Expected sidecar result, got \(after)")
            return
        }
        #expect(files.primary.lastPathComponent == "IMG_0042.xmp")
        #expect(props == XMPProperties(rating: 5, label: "Green"))

        let afterHash = SHA256.hash(data: try Data(contentsOf: jxlURL))
        let afterMod = (try FileManager.default.attributesOfItem(atPath: jxlURL.path))[.modificationDate] as? Date
        #expect(beforeHash == afterHash)
        #expect(beforeMod == afterMod)
    }
}
