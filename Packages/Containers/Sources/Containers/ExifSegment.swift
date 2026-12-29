import Foundation

/// Builds a small Exif APP1 segment and puts it into a JPEG that has none (V-13). The picture data after the
/// segment is not touched: the output is the input with one segment added.
public enum ExifSegment {
    /// What the RAW knows that its embedded preview often does not.
    public struct Fields: Sendable, Equatable {
        public var make: String?
        public var model: String?
        /// Valid EXIF orientation (1...8); nil when the RAW has none.
        public var orientation: ExifOrientation?
        /// EXIF's `yyyy:MM:dd HH:mm:ss`.
        public var dateTimeOriginal: String?

        public init(make: String? = nil, model: String? = nil, orientation: ExifOrientation? = nil, dateTimeOriginal: String? = nil) {
            self.make = make
            self.model = model
            self.orientation = orientation
            self.dateTimeOriginal = dateTimeOriginal
        }

        public var isEmpty: Bool { make == nil && model == nil && orientation == nil && dateTimeOriginal == nil }
    }

    /// The whole segment: `FF E1`, length, `Exif\0\0`, then a little-endian TIFF with IFD0 (make, model, orientation,
    /// a pointer to the Exif IFD) and the Exif IFD (`DateTimeOriginal`). Nil when `fields` is empty.
    public static func build(_ fields: Fields) -> Data? {
        guard !fields.isEmpty else { return nil }
        let writer = TIFFWriter(order: .little)

        var ifd0: [TIFFWriter.Entry] = []
        if let make = fields.make { ifd0.append(writer.asciiEntry(tag: 0x010F, text: make)) }
        if let model = fields.model { ifd0.append(writer.asciiEntry(tag: 0x0110, text: model)) }
        if let o = fields.orientation {
            ifd0.append(writer.shortEntry(tag: 0x0112, value: o.rawValue))
        }
        var exif: [TIFFWriter.Entry] = []
        if let date = fields.dateTimeOriginal { exif.append(writer.asciiEntry(tag: 0x9003, text: date)) }

        var ifds: [[TIFFWriter.Entry]] = [ifd0]
        var links: [TIFFWriter.IFDLink] = []
        if !exif.isEmpty {
            ifds[0].append(writer.longEntry(tag: 0x8769, value: 0))
            ifds.append(exif)
            links.append(TIFFWriter.IFDLink(sourceIFD: 0, pointerTag: 0x8769, targetIFD: 1))
        }
        guard let output = writer.serialize(ifds: ifds, links: links) else { return nil }
        return ExifAPP1.wrap(output.tiff)
    }

    /// `jpeg` with `segment` after the SOI (and after a JFIF APP0, which must come first). Nil if `jpeg` is not a JPEG.
    public static func insert(_ segment: Data, into jpeg: Data) -> Data? {
        JPEGSegments.rewriting(jpeg, exif: segment, xmp: nil)
    }
}
