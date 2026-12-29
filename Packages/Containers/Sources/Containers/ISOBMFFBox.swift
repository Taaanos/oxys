import Foundation

/// A single ISO base media file format box with overflow-checked payload and end offsets.
public struct ISOBMFFBox: Sendable, Equatable {
    public let type: String
    public let payload: Int
    public let end: Int

    public init(type: String, payload: Int, end: Int) {
        self.type = type
        self.payload = payload
        self.end = end
    }

    public var payloadRange: Range<Int> { payload..<end }

    public enum WalkControl: Sendable, Equatable {
        case `continue`
        case stop
    }

    public enum WalkResult: Sendable, Equatable {
        case completed
        case stopped
        case malformed
    }

    /// Reads one box header starting at `pos` within `range`. Returns `nil` when truncated or malformed.
    public static func read(from reader: ByteReader, at pos: Int, in range: Range<Int>) -> ISOBMFFBox? {
        guard pos >= range.lowerBound else { return nil }
        let (headerEnd, headerOverflow) = pos.addingReportingOverflow(8)
        guard !headerOverflow, headerEnd <= range.upperBound else { return nil }

        var big = reader
        big.order = .big
        guard let size32 = big.u32(pos), let typeBytes = big.bytes(pos + 4, 4) else { return nil }

        let headerSize: Int
        let size: Int
        if size32 == 1 {
            let (largeHeaderEnd, largeOverflow) = pos.addingReportingOverflow(16)
            guard !largeOverflow, largeHeaderEnd <= range.upperBound,
                  let bigSize = big.u64(pos + 8),
                  let exactSize = Int(exactly: bigSize)
            else { return nil }
            headerSize = 16
            size = exactSize
        } else if size32 == 0 {
            headerSize = 8
            size = range.upperBound - pos
        } else {
            headerSize = 8
            size = Int(size32)
        }

        // Compute box end with overflow checking so crafted 64-bit `largesize` boxes cannot trap.
        let (end, endOverflow) = pos.addingReportingOverflow(size)
        guard size >= headerSize, !endOverflow, end <= range.upperBound else { return nil }
        return ISOBMFFBox(
            type: String(decoding: typeBytes, as: UTF8.self),
            payload: pos + headerSize,
            end: end
        )
    }

    /// Walks consecutive boxes in `range`, reporting whether the walk completed, stopped early, or hit malformed data.
    @discardableResult
    public static func walk(
        _ reader: ByteReader,
        in range: Range<Int>,
        _ body: (ISOBMFFBox) -> WalkControl
    ) -> WalkResult {
        var pos = range.lowerBound
        while pos < range.upperBound {
            guard let box = read(from: reader, at: pos, in: range) else { return .malformed }
            if body(box) == .stop { return .stopped }
            pos = box.end
        }
        return .completed
    }

    /// Returns all valid consecutive boxes in `range`, stopping at the first truncated or malformed box.
    public static func boxes(in reader: ByteReader, range: Range<Int>) -> [ISOBMFFBox] {
        var result: [ISOBMFFBox] = []
        walk(reader, in: range) { box in
            result.append(box)
            return .continue
        }
        return result
    }
}

/// Locations of Canon CR3 metadata TIFF boxes (`CMT1`..`CMT4`) inside `moov` -> Canon metadata `uuid`.
public struct CR3MetadataBoxes: Sendable, Equatable {
    public static let canonMetadataUUID = Data([
        0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0,
        0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48,
    ])
    public static let canonPreviewUUID = Data([
        0xEA, 0xF4, 0x2B, 0x5E, 0x1C, 0x98, 0x4B, 0x88,
        0xB9, 0xFB, 0xB7, 0xDC, 0x40, 0x6E, 0x4D, 0x16,
    ])

    /// Real files nest `moov` -> `trak` -> `mdia` -> `minf` -> `stbl`, or `uuid` -> `moov`; each level costs a stack frame.
    public static let maxDepth = 8

    public var cmt1: Range<Int>?
    public var cmt2: Range<Int>?
    public var cmt3: Range<Int>?
    public var cmt4: Range<Int>?

    public init(cmt1: Range<Int>? = nil, cmt2: Range<Int>? = nil, cmt3: Range<Int>? = nil, cmt4: Range<Int>? = nil) {
        self.cmt1 = cmt1
        self.cmt2 = cmt2
        self.cmt3 = cmt3
        self.cmt4 = cmt4
    }

    public static func isCR3(_ reader: ByteReader) -> Bool {
        reader.bytes(4, 4) == Data("ftyp".utf8) && reader.bytes(8, 4) == Data("crx ".utf8)
    }

    public static func locate(in data: Data) -> CR3MetadataBoxes? {
        locate(in: ByteReader(data: data, order: .big))
    }

    public static func locate(in reader: ByteReader) -> CR3MetadataBoxes? {
        guard isCR3(reader) else { return nil }
        var found = CR3MetadataBoxes()

        func visit(_ range: Range<Int>, depth: Int) {
            guard depth < maxDepth else { return }
            ISOBMFFBox.walk(reader, in: range) { box in
                switch box.type {
                case "moov":
                    visit(box.payloadRange, depth: depth + 1)
                case "uuid":
                    guard box.end - box.payload >= 16,
                          reader.bytes(box.payload, 16) == canonMetadataUUID
                    else { return .continue }
                    visit((box.payload + 16)..<box.end, depth: depth + 1)
                case "CMT1":
                    if found.cmt1 == nil { found.cmt1 = box.payloadRange }
                case "CMT2":
                    if found.cmt2 == nil { found.cmt2 = box.payloadRange }
                case "CMT3":
                    if found.cmt3 == nil { found.cmt3 = box.payloadRange }
                case "CMT4":
                    if found.cmt4 == nil { found.cmt4 = box.payloadRange }
                default:
                    break
                }
                return .continue
            }
        }

        visit(0..<reader.count, depth: 0)
        guard found.cmt1 != nil || found.cmt2 != nil || found.cmt3 != nil || found.cmt4 != nil else {
            return nil
        }
        return found
    }
}
