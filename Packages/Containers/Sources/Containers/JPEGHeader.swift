import Foundation

/// Metadata carried by a JPEG's APP1 Exif segment. Only present on ``JPEGHeader`` when an APP1 Exif segment exists.
public struct JPEGExifInfo: Sendable, Equatable {
    public var orientation: ExifOrientation?
    /// The Exif `InteroperabilityIndex` (`R98` sRGB, `R03` Adobe RGB), when the JPEG's own Exif has one.
    public var interopIndex: String?

    public init(orientation: ExifOrientation? = nil, interopIndex: String? = nil) {
        self.orientation = orientation
        self.interopIndex = interopIndex
    }
}

/// What a JPEG's marker segments say, read without decoding any pixels.
public struct JPEGHeader: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var componentCount: Int
    /// The SOFn marker byte. Lossless modes (SOF3, 7, 11, 15) are how raw sensor data is stored in
    /// CR2, CR3 and DNG, never a picture to show.
    public var sofMarker: UInt8
    public var isLossless: Bool { [0xC3, 0xC7, 0xCB, 0xCF].contains(sofMarker) }
    /// An APP2 `ICC_PROFILE` segment is present.
    public var hasICCProfile: Bool
    /// Present when an APP1 Exif segment is present; eliminates `(hasExif: false, orientation: some)`.
    public var exif: JPEGExifInfo?
    /// Adobe APP14 marker; some previews use it to flag their color transform.
    public var hasAdobeMarker: Bool

    public var hasExif: Bool { exif != nil }
    public var exifOrientation: ExifOrientation? { exif?.orientation }
    public var exifInteropIndex: String? { exif?.interopIndex }

    public init(width: Int, height: Int, componentCount: Int, sofMarker: UInt8 = 0xC0,
                hasICCProfile: Bool = false, exif: JPEGExifInfo? = nil, hasAdobeMarker: Bool = false) {
        self.width = width
        self.height = height
        self.componentCount = componentCount
        self.sofMarker = sofMarker
        self.hasICCProfile = hasICCProfile
        self.exif = exif
        self.hasAdobeMarker = hasAdobeMarker
    }

    /// Parses markers up to the start of scan. Returns nil if `reader` does not begin with
    /// a JPEG (SOI) at `offset` or no frame header is found.
    public static func parse(_ reader: ByteReader, at offset: Int) -> JPEGHeader? {
        var be = reader
        be.order = .big
        var frame: (width: Int, height: Int, componentCount: Int, sofMarker: UInt8)?
        var invalidFrame = false
        var hasICCProfile = false
        var exif: JPEGExifInfo?
        var hasAdobeMarker = false

        let isJPEG = JPEGSegments.scanMarkers(be, from: offset) { segment in
            let body = segment.bodyOffset
            switch segment.marker {
            case 0xC0...0xCF where segment.marker != 0xC4 && segment.marker != 0xC8 && segment.marker != 0xCC:
                guard segment.bodyLength >= 6,
                      let height = be.u16(body + 1).map(Int.init),
                      let width = be.u16(body + 3).map(Int.init),
                      let componentCount = be.u8(body + 5).map(Int.init),
                      width > 0, height > 0, componentCount > 0 else {
                    invalidFrame = true
                    return .stop
                }
                frame = (width: width, height: height, componentCount: componentCount, sofMarker: segment.marker)
            case 0xE1:
                if segment.bodyLength >= JPEGSegments.exifHeader.count,
                   be.bytes(body, JPEGSegments.exifHeader.count) == JPEGSegments.exifHeader {
                    let tiffStart = body + JPEGSegments.exifHeader.count
                    let parsed = parseExifInfo(in: be.data, tiffStart: tiffStart)
                    if var existing = exif {
                        existing.orientation = parsed.orientation ?? existing.orientation
                        existing.interopIndex = parsed.interopIndex ?? existing.interopIndex
                        exif = existing
                    } else {
                        exif = parsed
                    }
                }
            case 0xE2:
                if segment.bodyLength >= JPEGSegments.iccHeader.count,
                   be.bytes(body, JPEGSegments.iccHeader.count) == JPEGSegments.iccHeader {
                    hasICCProfile = true
                }
            case 0xEE:
                if segment.bodyLength >= 5, be.bytes(body, 5) == Data("Adobe".utf8) {
                    hasAdobeMarker = true
                }
            default:
                break
            }
            return .continue
        }

        guard isJPEG, !invalidFrame, let frame else { return nil }
        return JPEGHeader(width: frame.width, height: frame.height, componentCount: frame.componentCount,
                          sofMarker: frame.sofMarker, hasICCProfile: hasICCProfile, exif: exif,
                          hasAdobeMarker: hasAdobeMarker)
    }

    private static func parseExifInfo(in data: Data, tiffStart: Int) -> JPEGExifInfo {
        guard let ifd0 = TIFFDirectory.firstDirectory(in: data, at: tiffStart) else {
            return JPEGExifInfo()
        }
        let orientation = ifd0.integers(0x0112, limit: 1).first
            .flatMap(UInt16.init(exactly:))
            .flatMap(ExifOrientation.init(rawValue:))
        let interopIndex = ifd0.subdirectory(atPointerTag: 0x8769)?
            .subdirectory(atPointerTag: 0xA005)?
            .string(0x0001)
        return JPEGExifInfo(orientation: orientation, interopIndex: interopIndex)
    }
}
