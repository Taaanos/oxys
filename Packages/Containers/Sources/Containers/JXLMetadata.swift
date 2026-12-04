import Compression
import Foundation

/// Reads EXIF (TIFF) and XMP (`xml `) metadata boxes from ISO/IEC 18181-2 JPEG XL containers,
/// including Brotli-compressed `brob` boxes, without decoding image pixels.
public enum JXLMetadata {
    /// Upper bound on extracted or decompressed metadata box bytes to guard against decompression bombs.
    public static let maxBoxBytes = 8 * 1024 * 1024

    private static let containerSignature = Data([
        0x00, 0x00, 0x00, 0x0C,
        0x4A, 0x58, 0x4C, 0x20,
        0x0D, 0x0A, 0x87, 0x0A,
    ])

    /// Returns true when `data` begins with the 12-byte JPEG XL ISOBMFF container signature.
    public static func isContainer(_ data: Data) -> Bool {
        data.count >= containerSignature.count && data.prefix(containerSignature.count) == containerSignature
    }

    /// Extracts the raw TIFF bytes from the first valid `Exif` or `brob`-compressed `Exif` box.
    public static func exifTIFFData(from data: Data) -> Data? {
        guard let payload = extractBoxPayload(named: "Exif", from: data) else { return nil }
        return unwrapExifTIFF(payload)
    }

    /// Extracts the raw XMP XML bytes from the first valid `xml ` or `brob`-compressed `xml ` box.
    public static func xmpData(from data: Data) -> Data? {
        extractBoxPayload(named: "xml ", from: data)
    }

    /// Strips the 4-byte big-endian `exif_tiff_header_offset` prefix defined by ISO/IEC 18181-2 for `Exif` boxes.
    private static func unwrapExifTIFF(_ payload: Data) -> Data? {
        guard payload.count > 4 else { return nil }
        let reader = ByteReader(data: payload, order: .big)
        guard let offset32 = reader.u32(0),
              offset32 <= UInt32(payload.count - 4)
        else { return nil }
        let start = 4 + Int(offset32)
        guard start < payload.count else { return nil }
        return Data(payload[(payload.startIndex + start)..<payload.endIndex])
    }

    private static func extractBoxPayload(named targetType: String, from data: Data) -> Data? {
        guard isContainer(data) else { return nil }
        let reader = ByteReader(data: data, order: .big)
        var pos = 0

        while pos < data.count {
            guard pos + 8 <= data.count,
                  let size32 = reader.u32(pos),
                  let typeBytes = reader.bytes(pos + 4, 4)
            else { return nil }

            var headerSize = 8
            let size: Int
            if size32 == 1 {
                guard pos + 16 <= data.count,
                      let big = reader.u64(pos + 8),
                      big <= UInt64(Int.max)
                else { return nil }
                size = Int(big)
                headerSize = 16
            } else if size32 == 0 {
                size = data.count - pos
            } else {
                size = Int(size32)
            }

            // Overflow-safe addition prevents traps on malformed 64-bit `largesize` boxes.
            let (end, overflowed) = pos.addingReportingOverflow(size)
            guard size >= headerSize, !overflowed, end <= data.count else { return nil }

            let payloadStart = pos + headerSize
            let boxType = String(decoding: typeBytes, as: UTF8.self)
            if boxType == targetType {
                let length = end - payloadStart
                if length > 0, length <= maxBoxBytes {
                    return Data(data[(data.startIndex + payloadStart)..<(data.startIndex + end)])
                }
            } else if boxType == "brob", end - payloadStart > 4,
                      let realTypeBytes = reader.bytes(payloadStart, 4),
                      String(decoding: realTypeBytes, as: UTF8.self) == targetType {
                let compressed = data[(data.startIndex + payloadStart + 4)..<(data.startIndex + end)]
                if let decompressed = decompressBrotli(compressed, maxOutputBytes: maxBoxBytes), !decompressed.isEmpty {
                    return decompressed
                }
            }

            pos = end
        }
        return nil
    }

    /// Decompresses a Brotli stream with a hard output cap. Returns nil on corruption, truncation, or cap overflow.
    static func decompressBrotli(_ input: Data, maxOutputBytes: Int) -> Data? {
        guard !input.isEmpty, maxOutputBytes > 0 else { return nil }
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_BROTLI) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        var scratch = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()

        return input.withUnsafeBytes { rawInput -> Data? in
            guard let base = rawInput.bindMemory(to: UInt8.self).baseAddress else { return nil }
            stream.src_ptr = base
            stream.src_size = rawInput.count

            while true {
                let status: compression_status = scratch.withUnsafeMutableBufferPointer { dst in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = dst.count
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxOutputBytes { return nil }
                    output.append(contentsOf: scratch[0..<produced])
                }
                switch status {
                case COMPRESSION_STATUS_OK:
                    // Guard against zero-progress loops on malformed streams.
                    if produced == 0 && stream.src_size == 0 { return nil }
                case COMPRESSION_STATUS_END:
                    return output
                default:
                    return nil
                }
            }
        }
    }
}
