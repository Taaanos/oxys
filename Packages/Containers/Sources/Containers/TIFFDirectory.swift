import Foundation

/// One TIFF image file directory with overflow-safe, bounds-checked reads over untrusted bytes.
public struct TIFFDirectory: Sendable {
    public enum FieldType: UInt16, Sendable {
        case byte = 1, ascii = 2, short = 3, long = 4, rational = 5
        case sbyte = 6, undefined = 7, sshort = 8, slong = 9, srational = 10
        case float = 11, double = 12, ifd = 13

        public var unitSize: Int {
            switch self {
            case .byte, .ascii, .sbyte, .undefined: 1
            case .short, .sshort: 2
            case .long, .slong, .float, .ifd: 4
            case .rational, .srational, .double: 8
            }
        }
    }

    public struct Entry: Sendable, Equatable {
        public let tag: UInt16
        public let type: FieldType
        public let count: Int
        /// Absolute position of the entry's 4-byte value-or-offset field.
        public let field: Int

        public init(tag: UInt16, type: FieldType, count: Int, field: Int) {
            self.tag = tag
            self.type = type
            self.count = count
            self.field = field
        }
    }

    /// Standard TIFF (`42`), Olympus ORF (`RO`/`RS`), and Panasonic RW2 (`0x55`) magic numbers.
    public static let validMagics: Set<UInt16> = [42, 0x4F52, 0x5352, 0x0055]

    public let reader: ByteReader
    /// Offsets in this directory count from here (the TIFF header; a maker note may use its own origin).
    public let base: Int
    public let allEntries: [Entry]
    public let nextIFDPosition: Int?
    private let entryByTag: [UInt16: Entry]

    public init?(reader: ByteReader, at position: Int, base: Int, allowEmpty: Bool = false, maxEntries: Int = 4096) {
        guard position >= 0, let n = reader.u16(position) else { return nil }
        let entryCount = Int(n)
        guard (allowEmpty || entryCount > 0), entryCount < maxEntries else { return nil }

        var list: [Entry] = []
        list.reserveCapacity(entryCount)
        var map: [UInt16: Entry] = [:]
        map.reserveCapacity(entryCount)

        for i in 0..<entryCount {
            let (stride, strideOverflow) = i.multipliedReportingOverflow(by: 12)
            guard !strideOverflow else { break }
            let (offsetFromPos, addOverflow1) = 2.addingReportingOverflow(stride)
            guard !addOverflow1 else { break }
            let (e, addOverflow2) = position.addingReportingOverflow(offsetFromPos)
            guard !addOverflow2 else { break }
            let (field, fieldOverflow) = e.addingReportingOverflow(8)
            guard !fieldOverflow else { break }

            guard let tag = reader.u16(e), let rawType = reader.u16(e + 2), let count = reader.u32(e + 4) else { break }
            guard let type = FieldType(rawValue: rawType) else { continue }
            let entry = Entry(tag: tag, type: type, count: Int(count), field: field)
            list.append(entry)
            if map[tag] == nil { map[tag] = entry }
        }

        let (tableBytes, tableOverflow) = entryCount.multipliedReportingOverflow(by: 12)
        let (nextFieldOffset, nextOffsetOverflow) = position.addingReportingOverflow(2)
        var nextPos: Int?
        if !tableOverflow, !nextOffsetOverflow {
            let (nextField, nextFieldOverflow) = nextFieldOffset.addingReportingOverflow(tableBytes)
            if !nextFieldOverflow, let nextOffset = reader.u32(nextField), nextOffset > 0 {
                let (resolved, resolvedOverflow) = base.addingReportingOverflow(Int(nextOffset))
                if !resolvedOverflow, resolved >= 0 {
                    nextPos = resolved
                }
            }
        }

        self.reader = reader
        self.base = base
        self.allEntries = list
        self.entryByTag = map
        self.nextIFDPosition = nextPos
    }

    /// Validates a TIFF header at `start` (`II` or `MM`, valid magic, and first IFD pointer).
    public static func header(in data: Data, at start: Int = 0) -> (reader: ByteReader, firstIFDPosition: Int)? {
        guard start >= 0 else { return nil }
        var reader = ByteReader(data: data)
        switch reader.u16(start) {
        case 0x4949: reader.order = .little
        case 0x4D4D: reader.order = .big
        default: return nil
        }
        guard let magic = reader.u16(start + 2), validMagics.contains(magic),
              let first = reader.u32(start + 4) else { return nil }
        let (position, overflowed) = start.addingReportingOverflow(Int(first))
        guard !overflowed, position >= 0 else { return nil }
        return (reader, position)
    }

    /// The first directory of a TIFF header at `start` (II or MM, 42 / ORF / RW2 magic, offset of the first directory).
    public static func firstDirectory(
        in data: Data,
        at start: Int = 0,
        allowEmpty: Bool = false,
        maxEntries: Int = 4096
    ) -> TIFFDirectory? {
        guard let (reader, position) = header(in: data, at: start) else { return nil }
        return TIFFDirectory(reader: reader, at: position, base: start, allowEmpty: allowEmpty, maxEntries: maxEntries)
    }

    public func nextDirectory(allowEmpty: Bool = false, maxEntries: Int = 4096) -> TIFFDirectory? {
        guard let nextIFDPosition else { return nil }
        return TIFFDirectory(reader: reader, at: nextIFDPosition, base: base, allowEmpty: allowEmpty, maxEntries: maxEntries)
    }

    public func subdirectory(atPointerTag tag: UInt16, allowEmpty: Bool = false, maxEntries: Int = 4096) -> TIFFDirectory? {
        guard let pointer = integers(tag, limit: 1).first else { return nil }
        let (position, overflowed) = base.addingReportingOverflow(pointer)
        guard !overflowed, position >= 0 else { return nil }
        return TIFFDirectory(reader: reader, at: position, base: base, allowEmpty: allowEmpty, maxEntries: maxEntries)
    }

    public func entry(_ tag: UInt16) -> Entry? { entryByTag[tag] }

    /// Absolute position of the entry's value bytes: in the field itself when it fits in four bytes.
    /// `base` may be negative for relocated DNG `MakN` notes, so only the resolved position is required to be `>= 0`.
    public func valuePosition(_ e: Entry) -> Int? {
        let unit = e.type.unitSize
        guard e.count >= 0, e.count <= 1 << 24 else { return nil }
        let (totalBytes, mulOverflow) = unit.multipliedReportingOverflow(by: e.count)
        guard !mulOverflow else { return nil }
        if totalBytes <= 4 { return e.field }
        guard let offset = reader.u32(e.field) else { return nil }
        let (pos, addOverflow) = base.addingReportingOverflow(Int(offset))
        guard !addOverflow, pos >= 0 else { return nil }
        return pos
    }

    /// Raw bytes for an entry paired with the source offset when stored out-of-line.
    public func rawValue(_ e: Entry, maxBytes: Int = 1 << 21) -> (data: Data, sourcePosition: Int?)? {
        let unit = e.type.unitSize
        guard e.count >= 0 else { return nil }
        let (totalBytes, mulOverflow) = unit.multipliedReportingOverflow(by: e.count)
        guard !mulOverflow, totalBytes <= maxBytes else { return nil }
        if totalBytes <= 4 {
            guard let data = reader.bytes(e.field, totalBytes) else { return nil }
            return (data, nil)
        }
        guard let offset = reader.u32(e.field) else { return nil }
        let (pos, addOverflow) = base.addingReportingOverflow(Int(offset))
        guard !addOverflow, pos >= 0, let data = reader.bytes(pos, totalBytes) else { return nil }
        return (data, pos)
    }

    /// Single BYTE value, bounds-checked.
    public func byte(_ tag: UInt16) -> UInt8? {
        guard let e = entry(tag), e.type == .byte, e.count == 1, let start = valuePosition(e) else { return nil }
        return reader.u8(start)
    }

    /// Fixed-length array of unsigned SHORT values, bounds-checked.
    public func exactShorts(_ tag: UInt16, count: Int) -> [Int]? {
        guard count > 0, let e = entry(tag), e.type == .short, e.count == count, let start = valuePosition(e) else { return nil }
        var values: [Int] = []
        values.reserveCapacity(count)
        for i in 0..<count {
            let (step, stepOverflow) = i.multipliedReportingOverflow(by: 2)
            guard !stepOverflow else { return nil }
            let (pos, posOverflow) = start.addingReportingOverflow(step)
            guard !posOverflow, let v = reader.u16(pos) else { return nil }
            values.append(Int(v))
        }
        return values
    }

    /// Integer values of BYTE, SHORT, LONG, IFD and their signed kinds, up to `limit` of them.
    public func integers(_ tag: UInt16, limit: Int = 4096) -> [Int] {
        guard let e = entry(tag) else { return [] }
        return integers(for: e, limit: limit)
    }

    /// Integer values of a specific entry, up to `limit` of them.
    public func integers(for e: Entry, limit: Int = 4096) -> [Int] {
        guard limit > 0, let start = valuePosition(e) else { return [] }
        let unit = e.type.unitSize
        switch e.type {
        case .byte, .undefined, .sbyte, .short, .sshort, .long, .slong, .ifd: break
        case .ascii, .rational, .srational, .float, .double: return []
        }
        return (0..<min(e.count, limit)).compactMap { i in
            let (step, stepOverflow) = i.multipliedReportingOverflow(by: unit)
            guard !stepOverflow else { return nil }
            let (p, pOverflow) = start.addingReportingOverflow(step)
            guard !pOverflow else { return nil }
            switch e.type {
            case .byte, .undefined: return reader.u8(p).map(Int.init)
            case .sbyte: return reader.u8(p).map { Int(Int8(bitPattern: $0)) }
            case .short: return reader.u16(p).map(Int.init)
            case .sshort: return reader.u16(p).map { Int(Int16(bitPattern: $0)) }
            case .long, .ifd: return reader.u32(p).map(Int.init)
            case .slong: return reader.u32(p).map { Int(Int32(bitPattern: $0)) }
            case .ascii, .rational, .srational, .float, .double: return nil
            }
        }
    }

    /// RATIONAL and SRATIONAL values; a zero denominator gives `nil` (positional, no `.nan` sentinel).
    public func rationals(_ tag: UInt16, limit: Int = 16) -> [Double?] {
        guard limit > 0, let e = entry(tag), e.type == .rational || e.type == .srational, let start = valuePosition(e) else { return [] }
        var out: [Double?] = []
        for i in 0..<min(e.count, limit) {
            let (step, stepOverflow) = i.multipliedReportingOverflow(by: 8)
            guard !stepOverflow else { break }
            let (p, pOverflow) = start.addingReportingOverflow(step)
            guard !pOverflow, let n = reader.u32(p), let d = reader.u32(p + 4) else { break }
            guard d != 0 else { out.append(nil); continue }
            out.append(e.type == .rational ? Double(n) / Double(d) : Double(Int32(bitPattern: n)) / Double(Int32(bitPattern: d)))
        }
        return out
    }

    public func string(_ tag: UInt16, maxLength: Int = 512) -> String? {
        guard let e = entry(tag) else { return nil }
        return string(for: e, maxLength: maxLength)
    }

    public func string(for e: Entry, maxLength: Int = 512) -> String? {
        guard (e.type == .ascii || e.type == .undefined), e.count > 0, e.count < maxLength,
              let start = valuePosition(e), let raw = reader.bytes(start, e.count) else { return nil }
        let text = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The raw bytes of a value (an UNDEFINED blob such as a maker note), capped at `limit` bytes.
    public func bytes(_ tag: UInt16, limit: Int = 1 << 16) -> Data? {
        guard limit >= 0, let e = entry(tag), let start = valuePosition(e) else { return nil }
        let (total, overflow) = e.type.unitSize.multipliedReportingOverflow(by: e.count)
        let length = overflow ? limit : min(total, limit)
        return reader.bytes(start, length)
    }
}
