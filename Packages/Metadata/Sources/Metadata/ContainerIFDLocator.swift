import Containers
import Foundation

/// Dispatches container formats (TIFF/ORF/RW2, JPEG, RAF, CR3, JXL) to shared `Containers` parsers.
enum ContainerIFDLocator {
    struct MakerNoteDirectories {
        let ifd0: TIFFDirectory
        let exif: TIFFDirectory?
        let makerNote: TIFFDirectory?
    }

    private static let rafMagic = Data("FUJIFILMCCD-RAW ".utf8)
    private static let exifIFDTag: UInt16 = 0x8769

    static func exifDirectory(in data: Data) -> TIFFDirectory? {
        if let ifd0 = TIFFDirectory.firstDirectory(in: data, at: 0) {
            return ifd0.subdirectory(atPointerTag: exifIFDTag)
        }
        let reader = ByteReader(data: data)
        if reader.u16(0) == 0xFFD8 {
            return jpegIFD0(reader, data: data, jpegStart: 0)?.subdirectory(atPointerTag: exifIFDTag)
        }
        if reader.bytes(0, 16) == rafMagic, let jpeg = reader.u32(0x54).map(Int.init) {
            return jpegIFD0(reader, data: data, jpegStart: jpeg)?.subdirectory(atPointerTag: exifIFDTag)
        }
        if let cr3 = CR3MetadataBoxes.locate(in: reader) {
            return cr3.cmt2.flatMap { TIFFDirectory.firstDirectory(in: data, at: $0.lowerBound) }
        }
        if let tiff = JXLMetadata.exifTIFFData(from: data),
           let ifd0 = TIFFDirectory.firstDirectory(in: tiff, at: 0) {
            return ifd0.subdirectory(atPointerTag: exifIFDTag)
        }
        return nil
    }

    static func makerNoteDirectories(in data: Data) -> MakerNoteDirectories? {
        if let ifd0 = TIFFDirectory.firstDirectory(in: data, at: 0) {
            return MakerNoteDirectories(ifd0: ifd0, exif: nil, makerNote: nil)
        }
        let reader = ByteReader(data: data)
        if reader.bytes(0, 16) == rafMagic,
           let jpeg = reader.u32(0x54).map(Int.init),
           let ifd0 = jpegIFD0(reader, data: data, jpegStart: jpeg) {
            return MakerNoteDirectories(ifd0: ifd0, exif: nil, makerNote: nil)
        }
        if let cr3 = CR3MetadataBoxes.locate(in: reader),
           let cmt1 = cr3.cmt1,
           let ifd0 = TIFFDirectory.firstDirectory(in: data, at: cmt1.lowerBound) {
            let exif = cr3.cmt2.flatMap { TIFFDirectory.firstDirectory(in: data, at: $0.lowerBound) }
            let makerNote = cr3.cmt3.flatMap { TIFFDirectory.firstDirectory(in: data, at: $0.lowerBound) }
            return MakerNoteDirectories(ifd0: ifd0, exif: exif, makerNote: makerNote)
        }
        if let tiff = JXLMetadata.exifTIFFData(from: data),
           let ifd0 = TIFFDirectory.firstDirectory(in: tiff, at: 0) {
            return MakerNoteDirectories(ifd0: ifd0, exif: nil, makerNote: nil)
        }
        return nil
    }

    private static func jpegIFD0(_ reader: ByteReader, data: Data, jpegStart: Int) -> TIFFDirectory? {
        guard let tiffStart = JPEGSegments.firstExifTIFFOffset(in: reader, from: jpegStart) else {
            return nil
        }
        return TIFFDirectory.firstDirectory(in: data, at: tiffStart)
    }
}
