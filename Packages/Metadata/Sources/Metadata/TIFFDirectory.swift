import Containers
import Foundation

/// One TIFF image file directory: the entries, and where its offsets count from. Every read is bounds-checked
/// (the bytes come from files we do not control) and returns nil or an empty list instead of trapping.
struct TIFFDirectory {
    enum FieldType: UInt16 {
        case byte = 1, ascii = 2, short = 3, long = 4, rational = 5
        case sbyte = 6, undefined = 7, sshort = 8, slong = 9, srational = 10
        case float = 11, double = 12, ifd = 13

        var unitSize: Int {
            switch self {
            case .byte, .ascii, .sbyte, .undefined: 1
            case .short, .sshort: 2
            case .long, .slong, .float, .ifd: 4
            case .rational, .srational, .double: 8
            }
        }
    }

    struct Entry {
        let tag: UInt16
        let type: FieldType
        let count: Int
        /// Absolute position of the entry's 4-byte value-or-offset field.
        let field: Int
    }

    let reader: ByteReader
    /// Offsets in this directory count from here (the TIFF header; a maker note may use its own start).
    let base: Int
    private let entries: [UInt16: Entry]

    init?(reader: ByteReader, at position: Int, base: Int) {
        guard position >= 0, let n = reader.u16(position), n > 0, n < 1024 else { return nil }
        var map: [UInt16: Entry] = [:]
        for i in 0..<Int(n) {
            let e = position + 2 + i * 12
            guard let tag = reader.u16(e), let rawType = reader.u16(e + 2), let count = reader.u32(e + 4) else { break }
            guard let type = FieldType(rawValue: rawType) else { continue }
            map[tag] = Entry(tag: tag, type: type, count: Int(count), field: e + 8)
        }
        self.reader = reader
        self.base = base
        self.entries = map
    }

    /// The directory of a TIFF header at `start` (II or MM, 42 / ORF / RW2 magic, offset of the first directory).
    static func firstDirectory(in data: Data, at start: Int) -> TIFFDirectory? {
        var reader = ByteReader(data: data)
        switch reader.u16(start) {
        case 0x4949: reader.order = .little
        case 0x4D4D: reader.order = .big
        default: return nil
        }
        guard let magic = reader.u16(start + 2), [42, 0x4F52, 0x5352, 0x0055].contains(magic),
              let first = reader.u32(start + 4) else { return nil }
        return TIFFDirectory(reader: reader, at: start + Int(first), base: start)
    }

    func entry(_ tag: UInt16) -> Entry? { entries[tag] }

    /// Absolute position of the entry's value bytes: in the field itself when it fits in four bytes.
    func valuePosition(_ e: Entry) -> Int? {
        let unit = e.type.unitSize
        guard e.count >= 0, e.count <= 1 << 24 else { return nil }
        if unit * e.count <= 4 { return e.field }
        guard let offset = reader.u32(e.field) else { return nil }
        return base + Int(offset)
    }

    /// Single BYTE value, bounds-checked.
    func byte(_ tag: UInt16) -> UInt8? {
        guard let e = entry(tag), e.type == .byte, e.count == 1, let start = valuePosition(e) else { return nil }
        return reader.u8(start)
    }

    /// Fixed-length array of unsigned SHORT values, bounds-checked.
    func exactShorts(_ tag: UInt16, count: Int) -> [Int]? {
        guard count > 0, let e = entry(tag), e.type == .short, e.count == count, let start = valuePosition(e) else { return nil }
        var values: [Int] = []
        values.reserveCapacity(count)
        for i in 0..<count {
            guard let v = reader.u16(start + i * 2) else { return nil }
            values.append(Int(v))
        }
        return values
    }

    /// Integer values of BYTE, SHORT, LONG, IFD and their signed kinds, up to `limit` of them.
    func integers(_ tag: UInt16, limit: Int = 4096) -> [Int] {
        guard let e = entry(tag), let start = valuePosition(e) else { return [] }
        let unit = e.type.unitSize
        switch e.type {
        case .byte, .undefined, .sbyte, .short, .sshort, .long, .slong, .ifd: break
        case .ascii, .rational, .srational, .float, .double: return []
        }
        return (0..<min(e.count, limit)).compactMap { i in
            let p = start + i * unit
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
    func rationals(_ tag: UInt16, limit: Int = 16) -> [Double?] {
        guard let e = entry(tag), e.type == .rational || e.type == .srational, let start = valuePosition(e) else { return [] }
        var out: [Double?] = []
        for i in 0..<min(e.count, limit) {
            let p = start + i * 8
            guard let n = reader.u32(p), let d = reader.u32(p + 4) else { break }
            guard d != 0 else { out.append(nil); continue }
            out.append(e.type == .rational ? Double(n) / Double(d) : Double(Int32(bitPattern: n)) / Double(Int32(bitPattern: d)))
        }
        return out
    }

    func string(_ tag: UInt16) -> String? {
        guard let e = entry(tag), e.type == .ascii || e.type == .undefined, e.count > 0, e.count < 512,
              let start = valuePosition(e), let raw = reader.bytes(start, e.count) else { return nil }
        let text = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The raw bytes of a value (an UNDEFINED blob such as a maker note), capped at 64 KB.
    func bytes(_ tag: UInt16, limit: Int = 1 << 16) -> Data? {
        guard let e = entry(tag), let start = valuePosition(e) else { return nil }
        return reader.bytes(start, min(e.type.unitSize * e.count, limit))
    }
}
