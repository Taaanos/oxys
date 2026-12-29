import Foundation

/// Rewrites the marker segments in front of a JPEG's scan (V-13): takes out Exif, adds Exif and XMP. The scan data and
/// every other segment are copied byte for byte.
public enum JPEGSegments {
    public struct Segment: Sendable, Equatable {
        /// Mutually exclusive segment classification: eliminates impossible combinations like `(isExif: true, isXMP: true)`.
        public enum Kind: Sendable, Equatable {
            case jfif
            case exif
            case xmp
            case icc
            case photoshopIPTC
            case other(marker: UInt8)

            public var marker: UInt8 {
                switch self {
                case .jfif: 0xE0
                case .exif, .xmp: 0xE1
                case .icc: 0xE2
                case .photoshopIPTC: 0xED
                case .other(let m): m
                }
            }
        }

        public var kind: Kind
        /// Offsets of the whole segment, marker included.
        public var range: Range<Int>

        public var marker: UInt8 { kind.marker }
        public var isExif: Bool { kind == .exif }
        public var isXMP: Bool { kind == .xmp }
        public var isICC: Bool { kind == .icc }
    }

    public struct RawSegment: Sendable, Equatable {
        public let marker: UInt8
        public let start: Int
        public let bodyOffset: Int
        public let bodyLength: Int
        public let end: Int

        public var range: Range<Int> { start..<end }
    }

    public enum ScanControl: Sendable, Equatable {
        case `continue`
        case stop
    }

    public static let exifHeader = Data("Exif\0\0".utf8)
    public static let xmpHeader = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
    public static let iccHeader = Data("ICC_PROFILE\0".utf8)

    /// Scans JPEG marker segments from SOI (`0xFFD8`) at `offset` up to SOS (`0xFFDA`) or EOI (`0xFFD9`).
    /// Handles `0xFF` fill bytes, standalone markers (`0x01`, `0xD0...0xD8`), and overflow-checked segment lengths.
    /// Returns `true` when `offset` begins with SOI.
    @discardableResult
    public static func scanMarkers(
        _ reader: ByteReader,
        from offset: Int = 0,
        _ body: (RawSegment) -> ScanControl
    ) -> Bool {
        guard offset >= 0, reader.u8(offset) == 0xFF, reader.u8(offset + 1) == 0xD8 else { return false }
        var be = reader
        be.order = .big
        let (startPos, startOverflow) = offset.addingReportingOverflow(2)
        guard !startOverflow else { return true }
        var pos = startPos

        while let prefix = be.u8(pos), prefix == 0xFF {
            let (markerPos, markerOverflow) = pos.addingReportingOverflow(1)
            guard !markerOverflow, let marker = be.u8(markerPos) else { break }
            if marker == 0xFF {
                pos = markerPos
                continue
            }
            if marker == 0xDA || marker == 0xD9 { break }
            if marker == 0x01 || (0xD0...0xD8).contains(marker) {
                let (next, nextOverflow) = pos.addingReportingOverflow(2)
                guard !nextOverflow, next <= be.count else { break }
                pos = next
                continue
            }
            let (lenPos, lenOverflow) = pos.addingReportingOverflow(2)
            guard !lenOverflow, let rawLength = be.u16(lenPos) else { break }
            let length = Int(rawLength)
            guard length >= 2 else { break }
            let (bodyOffset, bodyOverflow) = pos.addingReportingOverflow(4)
            let (end, endOverflow) = lenPos.addingReportingOverflow(length)
            guard !bodyOverflow, !endOverflow, end <= be.count else { break }

            let segment = RawSegment(
                marker: marker,
                start: pos,
                bodyOffset: bodyOffset,
                bodyLength: length - 2,
                end: end
            )
            if body(segment) == .stop { break }
            pos = end
        }
        return true
    }

    /// Returns the TIFF header offset inside the first APP1 `Exif\0\0` segment of the JPEG starting at `offset`.
    public static func firstExifTIFFOffset(in reader: ByteReader, from offset: Int = 0) -> Int? {
        var be = reader
        be.order = .big
        var result: Int?
        scanMarkers(be, from: offset) { segment in
            guard segment.marker == 0xE1,
                  segment.bodyLength >= exifHeader.count,
                  be.bytes(segment.bodyOffset, exifHeader.count) == exifHeader
            else { return .continue }
            result = segment.bodyOffset + exifHeader.count
            return .stop
        }
        return result
    }

    /// The segments from after the SOI up to the start of scan. Nil if `jpeg` does not start with SOI.
    public static func list(_ jpeg: Data) -> [Segment]? {
        guard jpeg.count > 4 else { return nil }
        let reader = ByteReader(data: jpeg, order: .big)
        var out: [Segment] = []
        let isJPEG = scanMarkers(reader, from: 0) { segment in
            let kind: Segment.Kind = switch segment.marker {
            case 0xE0:
                .jfif
            case 0xE1 where segment.bodyLength >= exifHeader.count
                && reader.bytes(segment.bodyOffset, exifHeader.count) == exifHeader:
                .exif
            case 0xE1 where segment.bodyLength >= xmpHeader.count
                && reader.bytes(segment.bodyOffset, xmpHeader.count) == xmpHeader:
                .xmp
            case 0xE2 where segment.bodyLength >= iccHeader.count
                && reader.bytes(segment.bodyOffset, iccHeader.count) == iccHeader:
                .icc
            case 0xED:
                .photoshopIPTC
            default:
                .other(marker: segment.marker)
            }
            out.append(Segment(kind: kind, range: segment.range))
            return .continue
        }
        return isJPEG ? out : nil
    }

    /// Returns `jpeg` with `exif`, `xmp`, and `icc` (whole segments, marker included) placed after the JFIF APP0 if present.
    /// Existing Exif segments stay when `exif` is `nil` and `droppingExif` is `false`.
    /// Set `exif` or `droppingExif: true` to drop existing Exif segments.
    /// By default, an `xmp` or `icc` segment is added only when the JPEG has none of its own.
    /// Returns `nil` if `jpeg` is not a JPEG.
    ///
    /// `droppingXMPAndIPTC` (V-22) removes the JPEG's own XMP and Photoshop/IPTC segment (APP13), which can hold a place
    /// name or contact details; `xmp`, if given, is then added.
    /// `replacingXMP` drops the JPEG's own XMP when `xmp` is non-nil, while keeping IPTC and other segments intact.
    public static func rewriting(
        _ jpeg: Data,
        exif: Data?,
        xmp: Data?,
        icc: Data? = nil,
        droppingExif: Bool = false,
        droppingXMPAndIPTC: Bool = false,
        replacingXMP: Bool = false
    ) -> Data? {
        guard let segments = list(jpeg) else { return nil }
        let base = jpeg.startIndex
        let dropExistingExif = droppingExif || exif != nil
        let dropExistingXMP = droppingXMPAndIPTC || (replacingXMP && xmp != nil)
        let hasXMP = !dropExistingXMP && segments.contains { $0.kind == .xmp }
        let hasICC = segments.contains { $0.kind == .icc }
        var out = Data(capacity: jpeg.count + (exif?.count ?? 0) + (xmp?.count ?? 0) + (icc?.count ?? 0))
        out.append(jpeg[base..<(base + 2)])
        var cursor = 2
        var inserted = false
        func insert() {
            guard !inserted else { return }
            inserted = true
            if let exif { out.append(exif) }
            if let xmp, !hasXMP { out.append(xmp) }
            if let icc, !hasICC { out.append(icc) }
        }
        for (i, s) in segments.enumerated() {
            if i == 0, s.kind == .jfif {
                out.append(jpeg[(base + cursor)..<(base + s.range.upperBound)])
                cursor = s.range.upperBound
                insert()
                continue
            }
            insert()
            let drop: Bool = switch s.kind {
            case .exif: dropExistingExif
            case .xmp: dropExistingXMP
            case .photoshopIPTC: droppingXMPAndIPTC
            case .jfif, .icc, .other: false
            }
            if drop {
                out.append(jpeg[(base + cursor)..<(base + s.range.lowerBound)])
                cursor = s.range.upperBound
            }
        }
        insert()
        out.append(jpeg[(base + cursor)...])
        return out
    }

    /// An XMP APP1 segment around a packet. Nil when the packet does not fit in one segment (65,502 bytes).
    public static func xmpSegment(_ packet: Data) -> Data? {
        let length = 2 + xmpHeader.count + packet.count
        guard !packet.isEmpty, length <= 0xFFFF else { return nil }
        return Data([0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)]) + xmpHeader + packet
    }

    /// An ICC APP2 segment around a whole profile. Nil when the profile does not fit in one segment (65,519 bytes),
    /// which no display profile does.
    public static func iccSegment(_ profile: Data) -> Data? {
        let length = 2 + iccHeader.count + 2 + profile.count
        guard !profile.isEmpty, length <= 0xFFFF else { return nil }
        return Data([0xFF, 0xE2, UInt8(length >> 8), UInt8(length & 0xFF)]) + iccHeader + Data([1, 1]) + profile
    }
}
