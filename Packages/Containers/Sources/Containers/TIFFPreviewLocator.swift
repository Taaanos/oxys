import Foundation

/// Locates embedded JPEGs in TIFF-based RAW files (ARW, DNG, and by the same structure CR2,
/// NEF, ORF, RW2, PEF) by walking the IFD chain, SubIFDs and the Exif and Interop IFDs.
/// Only headers are touched; the JPEG bytes are not read beyond the marker scan for the size.
public enum TIFFPreviewLocator {
    private enum Tag {
        static let newSubfileType: UInt16 = 0x00FE
        static let compression: UInt16 = 0x0103
        static let photometric: UInt16 = 0x0106
        static let make: UInt16 = 0x010F
        static let model: UInt16 = 0x0110
        static let stripOffsets: UInt16 = 0x0111
        static let orientation: UInt16 = 0x0112
        static let stripByteCounts: UInt16 = 0x0117
        static let subIFDs: UInt16 = 0x014A
        static let tileWidth: UInt16 = 0x0142
        static let jpegInterchangeFormat: UInt16 = 0x0201
        static let jpegInterchangeFormatLength: UInt16 = 0x0202
        static let panasonicJpgFromRaw: UInt16 = 0x002E
        static let exifIFD: UInt16 = 0x8769
        static let colorSpace: UInt16 = 0xA001
        static let interopIFD: UInt16 = 0xA005
        static let interopIndex: UInt16 = 0x0001
    }

    /// Real files nest IFD0 → SubIFD → (rarely) one more level; each level costs a stack frame.
    private static let maxDepth = 8
    /// Total IFDs read per file. Real files have well under 20; a crafted one can make every byte offset an IFD.
    private static let maxIFDs = 256
    /// SubIFD offsets followed per entry. Real files list 1 to 3.
    private static let maxSubIFDsPerEntry = 8

    private struct Walker {
        var reader: ByteReader
        var previews: [EmbeddedJPEG] = []
        var skipped: [SkippedImage] = []
        var info = ContainerInfo()
        var visited: Set<Int> = []
        var subIFDCount = 0
        var ifdCount = 0

        mutating func walkChain(from first: Int, name: (Int) -> String) {
            var ifd = first
            var index = 0
            while ifd > 0, ifdCount < TIFFPreviewLocator.maxIFDs, visited.insert(ifd).inserted,
                  let dir = TIFFDirectory(reader: reader, at: ifd, base: 0, allowEmpty: true) {
                ifdCount += 1
                walk(dir: dir, name: name(index), depth: 0)
                ifd = dir.nextIFDPosition ?? 0
                index += 1
            }
        }

        mutating func walk(dir: TIFFDirectory, name: String, depth: Int) {
            let es = dir.allEntries
            let first: (UInt16) -> Int? = { tag in dir.integers(tag, limit: 1).first }
            if name == "IFD0" {
                info.make = dir.string(Tag.make, maxLength: 256)
                info.model = dir.string(Tag.model, maxLength: 256)
                info.orientation = first(Tag.orientation).flatMap(UInt16.init(exactly:)).flatMap(ExifOrientation.init(rawValue:))
            }
            classify(dir, name: name, first: first)

            for e in es {
                switch e.tag {
                case Tag.subIFDs:
                    guard depth < TIFFPreviewLocator.maxDepth else { break }
                    for offset in dir.integers(for: e, limit: 1024).prefix(TIFFPreviewLocator.maxSubIFDsPerEntry) {
                        guard ifdCount < TIFFPreviewLocator.maxIFDs,
                              visited.insert(offset).inserted,
                              let sub = TIFFDirectory(reader: reader, at: offset, base: 0, allowEmpty: true) else { continue }
                        ifdCount += 1
                        let subName = subIFDCount == 0 ? "SubIFD" : "SubIFD\(subIFDCount)"
                        subIFDCount += 1
                        walk(dir: sub, name: subName, depth: depth + 1)
                    }
                case Tag.exifIFD:
                    if let offset = dir.integers(for: e, limit: 1).first,
                       ifdCount < TIFFPreviewLocator.maxIFDs,
                       visited.insert(offset).inserted,
                       let exif = TIFFDirectory(reader: reader, at: offset, base: 0, allowEmpty: true) {
                        ifdCount += 1
                        walkExif(exif)
                    }
                default:
                    break
                }
            }
        }

        mutating func walkExif(_ exif: TIFFDirectory) {
            if let v = exif.integers(Tag.colorSpace, limit: 1).first,
               let colorSpace = UInt16(exactly: v) {
                info.exifColorSpace = colorSpace
            }
            if let interop = exif.subdirectory(atPointerTag: Tag.interopIFD, allowEmpty: true) {
                info.interopIndex = interop.string(Tag.interopIndex, maxLength: 256)
            }
        }

        mutating func classify(_ dir: TIFFDirectory, name: String, first: (UInt16) -> Int?) {
            let es = dir.allEntries
            let compression = first(Tag.compression)
            let photometric = first(Tag.photometric)
            let subfileType = first(Tag.newSubfileType) ?? 0
            let tiled = dir.entry(Tag.tileWidth) != nil
            let orientation = first(Tag.orientation).flatMap(UInt16.init(exactly:)).flatMap(ExifOrientation.init(rawValue:))

            // Photometric 32803 is CFA and 34892 Linear Raw: those carry raw samples even when
            // the strips or tiles are JPEG-compressed (lossless JPEG in DNG). 52527 is a
            // semantic mask (Apple's portrait mattes), not a picture.
            if let photometric, [32803, 34892, 52527].contains(photometric) {
                let what = photometric == 52527 ? "semantic mask" : "raw samples"
                if first(Tag.jpegInterchangeFormat) != nil || compression != nil {
                    skipped.append(SkippedImage(location: name, reason: what))
                }
                return
            }
            if subfileType & 0x4 != 0 {
                skipped.append(SkippedImage(location: name, reason: "mask subfile"))
                return
            }

            var span: (offset: Int, length: Int)?
            if let blob = es.first(where: { $0.tag == Tag.panasonicJpgFromRaw && $0.type == .undefined && $0.count > 4 }),
               let o = reader.u32(blob.field) {
                // RW2 keeps its JPEG as an undefined-type blob in IFD0: count is the length, the value the offset.
                span = (Int(o), blob.count)
            } else if let o = first(Tag.jpegInterchangeFormat), let l = first(Tag.jpegInterchangeFormatLength) {
                span = (o, l)
            } else if let compression {
                switch compression {
                case 6, 7, 34892:
                    guard !tiled else { skipped.append(SkippedImage(location: name, reason: "tiled JPEG (raw data)")); return }
                    let offs = dir.integers(Tag.stripOffsets, limit: 1024)
                    let lens = dir.integers(Tag.stripByteCounts, limit: 1024)
                    if offs.count == 1, lens.count == 1 { span = (offs[0], lens[0]) }
                    else if !offs.isEmpty { skipped.append(SkippedImage(location: name, reason: "multi-strip JPEG")) }
                case 52546:
                    skipped.append(SkippedImage(location: name, reason: "JPEG XL"))
                case 1:
                    skipped.append(SkippedImage(location: name, reason: "uncompressed pixels"))
                default:
                    break
                }
            }
            guard let (offset, length) = span, length > 4, offset >= 0 else { return }
            let (end, overflowed) = offset.addingReportingOverflow(length)
            guard !overflowed, end <= reader.count else { return }
            guard let header = JPEGHeader.parse(reader, at: offset) else {
                skipped.append(SkippedImage(location: name, reason: "not a JPEG at offset \(offset)"))
                return
            }
            if header.isLossless {
                skipped.append(SkippedImage(location: name, reason: "lossless JPEG (raw data)"))
                return
            }
            previews.append(EmbeddedJPEG(location: name, offset: offset, length: length,
                                         containerOrientation: orientation, header: header))
        }
    }

    public static func locate(in data: Data) -> LocatedPreviews? {
        guard let (reader, firstIFDPosition) = TIFFDirectory.header(in: data, at: 0) else { return nil }
        var walker = Walker(reader: reader)
        walker.walkChain(from: firstIFDPosition) { "IFD\($0)" }
        return LocatedPreviews(format: "TIFF", info: walker.info, previews: walker.previews, skipped: walker.skipped)
    }
}
