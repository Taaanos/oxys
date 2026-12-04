import Foundation

/// Outcome of inspecting candidate bytes as a JPEG XL file.
public enum JXLParseResult: Sendable, Equatable {
    case notJXL
    case valid(JXLHeader)
    case corrupt
}

/// Codestream and container summary parsed from a JPEG XL header without decoding pixels.
public struct JXLHeader: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let orientation: ExifOrientation
    public let hasAnimation: Bool
    public let isContainer: Bool

    public init(width: Int, height: Int, orientation: ExifOrientation, hasAnimation: Bool, isContainer: Bool) {
        self.width = width
        self.height = height
        self.orientation = orientation
        self.hasAnimation = hasAnimation
        self.isContainer = isContainer
    }

    private static let containerSignature = Data([
        0x00, 0x00, 0x00, 0x0C,
        0x4A, 0x58, 0x4C, 0x20,
        0x0D, 0x0A, 0x87, 0x0A,
    ])
    private static let headerSampleLimit = 512

    /// Inspects `data` for either a bare JXL codestream (`0xFF 0x0A`) or an ISO/IEC 18181-2 container.
    public static func inspect(_ data: Data) -> JXLParseResult {
        if data.count >= 2,
           data[data.startIndex] == 0xFF,
           data[data.startIndex + 1] == 0x0A {
            let end = min(data.count, headerSampleLimit)
            let slice = data.subdata(in: (data.startIndex + 2)..<(data.startIndex + end))
            guard let parsed = parseCodestreamHeader(slice) else { return .corrupt }
            return .valid(JXLHeader(width: parsed.width, height: parsed.height,
                                    orientation: parsed.orientation, hasAnimation: parsed.hasAnimation,
                                    isContainer: false))
        }

        if data.count >= containerSignature.count,
           data.prefix(containerSignature.count) == containerSignature {
            guard let codestreamPrefix = extractContainerCodestreamPrefix(data),
                  codestreamPrefix.count >= 2,
                  codestreamPrefix[codestreamPrefix.startIndex] == 0xFF,
                  codestreamPrefix[codestreamPrefix.startIndex + 1] == 0x0A,
                  let parsed = parseCodestreamHeader(Data(codestreamPrefix.dropFirst(2)))
            else { return .corrupt }
            return .valid(JXLHeader(width: parsed.width, height: parsed.height,
                                    orientation: parsed.orientation, hasAnimation: parsed.hasAnimation,
                                    isContainer: true))
        }

        return .notJXL
    }

    /// Walks all top-level ISOBMFF boxes to verify structural integrity and gather up to `headerSampleLimit` bytes
    /// of the primary codestream from either a `jxlc` box or a complete `jxlp` sequence.
    private static func extractContainerCodestreamPrefix(_ data: Data) -> Data? {
        let reader = ByteReader(data: data, order: .big)
        var pos = 0
        var codestream = Data()
        codestream.reserveCapacity(headerSampleLimit)
        var sawJxlc = false
        var sawJxlp = false
        var sawFinalJxlp = false
        var expectedJxlpIndex: UInt32 = 0

        while pos < data.count {
            guard pos + 8 <= data.count,
                  let size32 = reader.u32(pos),
                  let typeBytes = reader.bytes(pos + 4, 4)
            else { return nil }

            var headerSize = 8
            var size: Int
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

            // Use overflow-safe addition so crafted 64-bit `largesize` boxes cannot trap.
            let (end, overflowed) = pos.addingReportingOverflow(size)
            guard size >= headerSize, !overflowed, end <= data.count else { return nil }

            let payload = pos + headerSize
            let boxType = String(decoding: typeBytes, as: UTF8.self)
            switch boxType {
            case "jxlc":
                guard !sawJxlc, !sawJxlp else { return nil }
                sawJxlc = true
                appendPrefix(from: data, range: payload..<end, into: &codestream)
            case "jxlp":
                guard !sawJxlc, !sawFinalJxlp, end - payload >= 4,
                      let indexField = reader.u32(payload)
                else { return nil }
                let sequenceIndex = indexField & 0x7FFF_FFFF
                guard sequenceIndex == expectedJxlpIndex else { return nil }
                sawJxlp = true
                expectedJxlpIndex &+= 1
                if (indexField & 0x8000_0000) != 0 {
                    sawFinalJxlp = true
                }
                appendPrefix(from: data, range: (payload + 4)..<end, into: &codestream)
            default:
                break
            }
            pos = end
        }

        if sawJxlp && !sawFinalJxlp { return nil }
        guard sawJxlc || sawJxlp else { return nil }
        return codestream
    }

    private static func appendPrefix(from data: Data, range: Range<Int>, into target: inout Data) {
        let remaining = headerSampleLimit - target.count
        guard remaining > 0, !range.isEmpty else { return }
        let take = min(remaining, range.count)
        let start = data.startIndex + range.lowerBound
        target.append(data[start..<(start + take)])
    }

    // MARK: - Codestream header (ISO/IEC 18181-1, LSB-first bits)

    private struct ParsedCodestream {
        let width: Int
        let height: Int
        let orientation: ExifOrientation
        let hasAnimation: Bool
    }

    private static func parseCodestreamHeader(_ bytesAfterSignature: Data) -> ParsedCodestream? {
        var bits = LSBinaryBitReader(data: bytesAfterSignature)
        guard let (width, height) = readSizeHeader(&bits) else { return nil }
        guard let allDefault = bits.readBit() else { return nil }
        if allDefault == 1 {
            return ParsedCodestream(width: width, height: height, orientation: .up, hasAnimation: false)
        }
        guard let extraFields = bits.readBit() else { return nil }
        if extraFields == 0 {
            return ParsedCodestream(width: width, height: height, orientation: .up, hasAnimation: false)
        }
        guard let orientRaw = bits.readBits(3),
              let haveIntrinsicSize = bits.readBit()
        else { return nil }
        let orientation = ExifOrientation(rawValue: UInt16(orientRaw) + 1) ?? .up
        if haveIntrinsicSize == 1, readSizeHeader(&bits) == nil {
            return nil
        }
        guard let havePreview = bits.readBit() else { return nil }
        if havePreview == 1, !skipPreviewHeader(&bits) {
            return nil
        }
        guard let hasAnimation = bits.readBit() else { return nil }
        return ParsedCodestream(width: width, height: height, orientation: orientation, hasAnimation: hasAnimation == 1)
    }

    private static func readSizeHeader(_ bits: inout LSBinaryBitReader) -> (width: Int, height: Int)? {
        guard let ysize = readDimension(&bits, div8: true),
              let ratio = bits.readBits(3)
        else { return nil }
        let xsize: UInt64
        switch ratio {
        case 0:
            guard let explicit = readDimension(&bits, div8: true) else { return nil }
            xsize = explicit
        case 1: xsize = ysize
        case 2: xsize = (ysize * 12) / 10
        case 3: xsize = (ysize * 4) / 3
        case 4: xsize = (ysize * 3) / 2
        case 5: xsize = (ysize * 16) / 9
        case 6: xsize = (ysize * 5) / 4
        case 7: xsize = ysize * 2
        default: return nil
        }
        guard xsize > 0, ysize > 0, xsize <= UInt64(Int.max), ysize <= UInt64(Int.max) else { return nil }
        return (Int(xsize), Int(ysize))
    }

    private static func skipPreviewHeader(_ bits: inout LSBinaryBitReader) -> Bool {
        guard let div8 = bits.readBit() else { return false }
        if div8 == 1 {
            guard bits.readBits(5) != nil else { return false }
        } else {
            guard bits.readU32(6, 8, 10, 12) != nil else { return false }
        }
        guard let ratio = bits.readBits(3) else { return false }
        if ratio == 0 {
            guard let wDiv8 = bits.readBit() else { return false }
            if wDiv8 == 1 {
                guard bits.readBits(5) != nil else { return false }
            } else {
                guard bits.readU32(6, 8, 10, 12) != nil else { return false }
            }
        }
        return true
    }

    private static func readDimension(_ bits: inout LSBinaryBitReader, div8: Bool) -> UInt64? {
        guard let isDiv8 = bits.readBit() else { return nil }
        if isDiv8 == 1 {
            guard let v = bits.readBits(5) else { return nil }
            return (UInt64(v) + 1) * 8
        }
        guard let v = bits.readU32(9, 13, 18, 30) else { return nil }
        return UInt64(v) + 1
    }
}

/// Reads bits in LSB-first order within each byte, matching JPEG XL's codestream bit reader.
private struct LSBinaryBitReader {
    private let data: Data
    private var byteOffset = 0
    private var bitOffset = 0

    init(data: Data) {
        self.data = data
    }

    mutating func readBit() -> UInt32? {
        readBits(1)
    }

    mutating func readBits(_ count: Int) -> UInt32? {
        guard count >= 0, count <= 32 else { return nil }
        var result: UInt32 = 0
        for shift in 0..<count {
            guard byteOffset < data.count else { return nil }
            let byte = data[data.startIndex + byteOffset]
            let bit = UInt32((byte >> bitOffset) & 1)
            result |= (bit << shift)
            bitOffset += 1
            if bitOffset == 8 {
                bitOffset = 0
                byteOffset += 1
            }
        }
        return result
    }

    mutating func readU32(_ b0: Int, _ b1: Int, _ b2: Int, _ b3: Int) -> UInt32? {
        guard let selector = readBits(2) else { return nil }
        switch selector {
        case 0: return readBits(b0)
        case 1: return readBits(b1)
        case 2: return readBits(b2)
        case 3: return readBits(b3)
        default: return nil
        }
    }
}
