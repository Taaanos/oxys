import Containers
import Foundation

/// Builds an Exif APP1 segment that carries what a RAW file knows: IFD0's descriptive tags (camera, date, copyright,
/// serial number...), the whole Exif IFD, the GPS IFD, the interoperability IFD and the maker note (V-13). Values are
/// copied as bytes in the RAW's own byte order. What describes the RAW's pixels (size, strips, compression, CFA,
/// DNG tags) is left out, the thumbnail IFD is left out, and the pixel size is the preview's.
///
/// Maker notes keep offsets inside themselves. For Sony and Canon (offsets from the TIFF header) they are moved by the
/// distance the note moved; Nikon type 3 and Fujifilm notes carry their own base and are copied as they are. A brand
/// that is not known is tried as one whose IFD starts the note and whose offsets count from the TIFF header; a note
/// that does not fit that, or whose offsets leave the note, is not copied, and the result says so.
public enum ExifTransplant {
    /// What happened to the RAW's maker note during transplant: eliminates impossible `(hadMakerNote: false, copied: true)`.
    public enum MakerNoteStatus: Sendable, Equatable {
        case absent
        case copied
        case dropped
    }

    public struct Result: Sendable, Equatable {
        public var segment: Data
        public var makerNote: MakerNoteStatus
        /// The RAW's own XMP packet (tag 0x02BC), for a DNG.
        public var embeddedXMP: Data?
    }

    struct Entry {
        var tag: UInt16
        var type: UInt16
        var count: UInt32
        var value: Data
        /// Where the value was in the source TIFF (out-of-line values only).
        var sourcePosition: Int?
    }

    /// The maker note's bytes paired with the offset in the source TIFF that its internal offsets count from.
    struct RawMakerNote {
        var data: Data
        var sourceOffset: Int
    }

    /// The pieces of a RAW's metadata, wherever the container keeps them.
    struct Source {
        var order: ByteOrder
        var ifd0: [Entry] = []
        var exif: [Entry] = []
        var gps: [Entry] = []
        var interop: [Entry] = []
        var makerNote: RawMakerNote?
    }

    /// `raw` is a whole RAW file (TIFF-based, or CR3). Nil for other containers and for files without Exif.
    /// `removePrivate` leaves out what says where the photo was taken and which gear made it (V-22): the GPS IFD, the
    /// camera owner name, the body and lens serial numbers, the image unique ID and the whole maker note (it holds
    /// serial numbers in a form that differs from brand to brand). The result then reports `.absent`.
    public static func segment(fromRAW raw: Data, previewWidth: Int, previewHeight: Int, orientation: ExifOrientation?,
                               removePrivate: Bool = false) -> Result? {
        guard let source = readTIFF(raw) ?? readCR3(raw) else { return nil }
        return build(source, previewWidth: previewWidth, previewHeight: previewHeight, orientation: orientation,
                     removePrivate: removePrivate)
    }

    /// The same, from the Exif APP1 segment of a JPEG (marker and length included). It is how a JPEG's own Exif gets
    /// the clean-up of `removePrivate` when the RAW's container is not read (V-22).
    public static func segment(fromExifSegment segment: Data, previewWidth: Int, previewHeight: Int, orientation: ExifOrientation?,
                               removePrivate: Bool = false) -> Result? {
        guard segment.count > 10 else { return nil }
        guard let source = readTIFF(Data(segment.dropFirst(10))) else { return nil }
        return build(source, previewWidth: previewWidth, previewHeight: previewHeight, orientation: orientation,
                     removePrivate: removePrivate)
    }

    // MARK: reading

    private static let maxEntryBytes = 1 << 21

    private static func entries(from directory: TIFFDirectory) -> [Entry] {
        directory.allEntries.compactMap { entry in
            guard let raw = directory.rawValue(entry, maxBytes: maxEntryBytes),
                  let count32 = UInt32(exactly: entry.count)
            else { return nil }
            return Entry(
                tag: entry.tag,
                type: entry.type.rawValue,
                count: count32,
                value: raw.data,
                sourcePosition: raw.sourcePosition
            )
        }
    }

    private static func readTIFF(_ raw: Data) -> Source? {
        guard let ifd0Dir = TIFFDirectory.firstDirectory(in: raw, at: 0, maxEntries: 1024) else { return nil }
        var source = Source(order: ifd0Dir.reader.order, ifd0: entries(from: ifd0Dir))
        if let exifDir = ifd0Dir.subdirectory(atPointerTag: 0x8769, maxEntries: 1024) {
            source.exif = entries(from: exifDir)
            if let interopDir = exifDir.subdirectory(atPointerTag: 0xA005, maxEntries: 1024) {
                source.interop = entries(from: interopDir)
            }
        }
        if let gpsDir = ifd0Dir.subdirectory(atPointerTag: 0x8825, maxEntries: 1024) {
            source.gps = entries(from: gpsDir)
        }
        if let note = source.exif.first(where: { $0.tag == 0x927C }), let at = note.sourcePosition {
            source.makerNote = RawMakerNote(data: note.value, sourceOffset: at)
        }
        return source
    }

    /// CR3: `CMT1` is IFD0, `CMT2` the Exif IFD, `CMT3` the Canon maker note and `CMT4` the GPS IFD; each is a small TIFF
    /// whose offsets count from its own header.
    private static func readCR3(_ data: Data) -> Source? {
        guard let boxes = CR3MetadataBoxes.locate(in: data),
              let cmt1Range = boxes.cmt1,
              let ifd0Dir = TIFFDirectory.firstDirectory(in: data, at: cmt1Range.lowerBound, maxEntries: 1024)
        else { return nil }
        var source = Source(order: ifd0Dir.reader.order, ifd0: entries(from: ifd0Dir))
        if let cmt2Range = boxes.cmt2,
           let exifDir = TIFFDirectory.firstDirectory(in: data, at: cmt2Range.lowerBound, maxEntries: 1024) {
            source.exif = entries(from: exifDir).filter { $0.tag != 0xA005 }
        }
        if let cmt4Range = boxes.cmt4,
           let gpsDir = TIFFDirectory.firstDirectory(in: data, at: cmt4Range.lowerBound, maxEntries: 1024) {
            source.gps = entries(from: gpsDir)
        }
        // The note is the IFD without the TIFF header (offsets count from the header, which is 8 bytes before the IFD).
        if let cmt3Range = boxes.cmt3,
           TIFFDirectory.header(in: data, at: cmt3Range.lowerBound) != nil,
           cmt3Range.count > 8,
           cmt3Range.upperBound <= data.count {
            let start = data.startIndex + cmt3Range.lowerBound + 8
            let end = data.startIndex + cmt3Range.upperBound
            source.makerNote = RawMakerNote(data: data.subdata(in: start..<end), sourceOffset: 8)
        }
        return source
    }

    // MARK: writing

    private static let ifd0Keep: Set<UInt16> = [
        0x010E, 0x010F, 0x0110, 0x011A, 0x011B, 0x0128, 0x0131, 0x0132, 0x013B, 0x013E, 0x013F,
        0x0211, 0x0213, 0x0214, 0x8298, 0xC62F, 0xC614, 0xA430, 0xA431,
    ]
    /// Pointers are written by us; the thumbnail and the sizes are the preview's, not the RAW's.
    private static let exifDrop: Set<UInt16> = [0xA005, 0x927C, 0xA002, 0xA003, 0x8769]
    /// Tags that name the owner or the gear (V-22): IFD0 DNG camera serial `0xC62F`; Exif camera owner `0xA430`, body
    /// serial `0xA431`, lens serial `0xA435` and image unique ID `0xA420`. Artist and Copyright stay: they are the
    /// credit the photographer chose to publish.
    static let privateTags: Set<UInt16> = [0xC62F, 0xA430, 0xA431, 0xA435, 0xA420]

    private static func build(_ source: Source, previewWidth: Int, previewHeight: Int, orientation: ExifOrientation?,
                              removePrivate: Bool) -> Result? {
        var source = source
        if removePrivate {
            source.gps = []
            source.makerNote = nil
            source.ifd0.removeAll { privateTags.contains($0.tag) }
            source.exif.removeAll { privateTags.contains($0.tag) }
        }
        let order = source.order
        let writer = TIFFWriter(order: order)

        func writerEntries(_ list: [Entry]) -> [TIFFWriter.Entry] {
            list.map { TIFFWriter.Entry(tag: $0.tag, type: $0.type, count: $0.count, value: $0.value) }
        }

        var ifd0 = source.ifd0.filter { ifd0Keep.contains($0.tag) }
        // Require real EXIF or GPS metadata before synthesizing JPEG tags so RW2 and Exif-less TIFFs fall back intact.
        guard !source.exif.isEmpty || !source.gps.isEmpty else { return nil }
        if let o = orientation {
            let entry = writer.shortEntry(tag: 0x0112, value: o.rawValue)
            ifd0.append(Entry(tag: entry.tag, type: entry.type, count: entry.count, value: entry.value, sourcePosition: nil))
        }
        // A JPEG's IFD0 must have this one; a RAW often does not.
        if !ifd0.contains(where: { $0.tag == 0x0213 }) {
            let entry = writer.shortEntry(tag: 0x0213, value: 1)
            ifd0.append(Entry(tag: entry.tag, type: entry.type, count: entry.count, value: entry.value, sourcePosition: nil))
        }
        let embeddedXMP = source.ifd0.first { $0.tag == 0x02BC }?.value

        func assemble(includeNote: Bool, userComment: Bool) -> (tiff: Data, noteOffset: Int?)? {
            var exif = source.exif.filter { !exifDrop.contains($0.tag) && (userComment || $0.tag != 0x9286) }
            if previewWidth > 0, previewHeight > 0,
               let width32 = UInt32(exactly: previewWidth),
               let height32 = UInt32(exactly: previewHeight) {
                let w = writer.longEntry(tag: 0xA002, value: width32)
                let h = writer.longEntry(tag: 0xA003, value: height32)
                exif.append(Entry(tag: w.tag, type: w.type, count: w.count, value: w.value, sourcePosition: nil))
                exif.append(Entry(tag: h.tag, type: h.type, count: h.count, value: h.value, sourcePosition: nil))
            }
            if includeNote, let note = source.makerNote, let count32 = UInt32(exactly: note.data.count) {
                exif.append(Entry(tag: 0x927C, type: TIFFDirectory.FieldType.undefined.rawValue,
                                  count: count32, value: note.data, sourcePosition: nil))
            }
            var i0 = writerEntries(ifd0)
            var x = writerEntries(exif)
            let gps = writerEntries(source.gps)
            let interop = writerEntries(source.interop)
            var links: [TIFFWriter.IFDLink] = []
            if !interop.isEmpty {
                x.append(writer.longEntry(tag: 0xA005, value: 0))
                links.append(TIFFWriter.IFDLink(sourceIFD: 1, pointerTag: 0xA005, targetIFD: 3))
            }
            if !x.isEmpty {
                i0.append(writer.longEntry(tag: 0x8769, value: 0))
                links.append(TIFFWriter.IFDLink(sourceIFD: 0, pointerTag: 0x8769, targetIFD: 1))
            }
            if !gps.isEmpty {
                i0.append(writer.longEntry(tag: 0x8825, value: 0))
                links.append(TIFFWriter.IFDLink(sourceIFD: 0, pointerTag: 0x8825, targetIFD: 2))
            }
            guard let output = writer.serialize(ifds: [i0, x, gps, interop], links: links) else { return nil }
            let noteOffset = includeNote ? output.valueOffsets[TIFFWriter.ValueKey(ifdIndex: 1, tag: 0x927C)] : nil
            return (output.tiff, noteOffset)
        }

        let make = String(decoding: (source.ifd0.first { $0.tag == 0x010F }?.value ?? Data()).prefix { $0 != 0 }, as: UTF8.self).uppercased()
        if let makerNote = source.makerNote {
            if let (placed, offset) = assemble(includeNote: true, userComment: true),
               let offset,
               let moved = rebase(makerNote.data, make: make, order: order, from: makerNote.sourceOffset, to: offset),
               let final = replacingNote(in: placed, at: offset, with: moved),
               let segment = ExifAPP1.wrap(final) {
                return Result(segment: segment, makerNote: .copied, embeddedXMP: embeddedXMP)
            }
        }
        // Without the note, and then without the user comment, until the segment fits in 64 KB.
        let fallbackStatus: MakerNoteStatus = source.makerNote == nil ? .absent : .dropped
        for userComment in [true, false] {
            if let (tiff, _) = assemble(includeNote: false, userComment: userComment),
               let segment = ExifAPP1.wrap(tiff) {
                return Result(segment: segment, makerNote: fallbackStatus, embeddedXMP: embeddedXMP)
            }
        }
        return nil
    }

    private static func replacingNote(in tiff: Data, at offset: Int, with note: Data) -> Data? {
        guard offset + note.count <= tiff.count else { return nil }
        var out = tiff
        out.replaceSubrange(offset..<(offset + note.count), with: note)
        return out
    }

    /// The note with its internal offsets moved for a new place, or nil when it cannot be moved safely.
    /// `from` and `to` are positions in the TIFF their offsets count from.
    static func rebase(_ note: Data, make: String, order: ByteOrder, from: Int, to: Int) -> Data? {
        let r = ByteReader(data: note, order: order)
        func ifdStart() -> Int? {
            if make.contains("SONY") { return r.bytes(0, 4) == Data("SONY".utf8) ? 12 : 0 }
            // Canon, and any brand not known: the IFD starts the note and its offsets count from the TIFF header. For a
            // brand not known that is a guess, which the checks below turn down when the note does not fit it.
            return 0
        }
        if make.contains("FUJIFILM") { return note }
        if make.contains("NIKON") {
            // Type 3 has its own TIFF header 10 bytes in: nothing to move. Older types are not copied.
            return r.bytes(0, 6) == Data("Nikon\0".utf8) && r.u8(6) == 2 ? note : nil
        }
        guard let ifd = ifdStart(), let n = r.u16(ifd), n > 0, n < 1024 else { return nil }
        let delta = to - from
        var out = note
        func put(_ v: Int, at p: Int) {
            let b = (0..<4).map { UInt8((v >> ($0 * 8)) & 0xFF) }
            out.replaceSubrange(p..<(p + 4), with: order == .little ? b : b.reversed())
        }
        for i in 0..<Int(n) {
            let e = ifd + 2 + i * 12
            guard let type = r.u16(e + 2), let count = r.u32(e + 4) else { return nil }
            guard let fieldType = TIFFDirectory.FieldType(rawValue: type) else { return nil }
            let (size, overflow) = fieldType.unitSize.multipliedReportingOverflow(by: Int(count))
            guard !overflow else { return nil }
            if size <= 4 { continue }
            guard let offset = r.u32(e + 8).map(Int.init) else { return nil }
            // The value must lie inside the note; otherwise the note needs more than it carries.
            guard offset >= from else { return nil }
            let (valueEnd, valueEndOverflow) = (offset - from).addingReportingOverflow(size)
            guard !valueEndOverflow, valueEnd <= note.count, offset + delta >= 0 else { return nil }
            put(offset + delta, at: e + 8)
        }
        // Canon ends its note with a footer: a TIFF header and the offset the note had in the file.
        if make.contains("CANON"), note.count >= 8, r.u16(note.count - 8) == (order == .little ? 0x4949 : 0x4D4D),
           r.u32(note.count - 4).map(Int.init) == from {
            put(to, at: note.count - 4)
        }
        return out
    }
}
