import Containers
import CoreGraphics
import Diagnostics
import Foundation
import ImageIO

public enum PreviewError: Error, Equatable, Sendable {
    /// The file could not be opened or mapped.
    case unreadable(String)
    /// A RAW with no embedded JPEG (or one this reader cannot decode).
    case noPreview
    /// The bytes are there but ImageIO could not decode them: a truncated or corrupt file.
    case corrupt
    /// A recognized file format variant Oxys intentionally rejects (for example, animated or multi-frame JXL).
    case unsupported(String)
    /// The image would need more than `PreviewSource.maxDecodedPixels` pixels in memory (B-8): a header that claims
    /// 65,535 x 65,535 pixels, for example, would need about 17 GB. The value is the size in megapixels.
    case tooLarge(megapixels: Int)
}

extension PreviewError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "Can’t read this file: \(reason)"
        case .noPreview: "This file has no embedded preview."
        case .corrupt: "This file is damaged or incomplete."
        case .unsupported(let reason): reason
        case .tooLarge(let megapixels): "Preview too large to show (\(megapixels) megapixels)."
        }
    }
}

/// What a decoded preview needs on screen: pixels plus the orientation still to apply.
// SAFETY: `CGImage` and stored value fields are immutable once constructed.
public struct DecodedPreview: @unchecked Sendable {
    public let image: CGImage
    /// EXIF orientation (1...8) to apply when drawing. The pixels are stored unrotated.
    public let orientation: CGImagePropertyOrientation
    /// Size of the full preview in pixels as stored, before any downscaling to `maxPixelSize`.
    public let sourceWidth: Int
    public let sourceHeight: Int
    /// True when the source image itself declares an alpha channel (`kCGImagePropertyHasAlpha`).
    /// ImageIO can report an alpha `CGImageAlphaInfo` on opaque JXL/HEIC thumbnails even when the source is opaque.
    public let hasAlpha: Bool

    public init(image: CGImage, orientation: CGImagePropertyOrientation, sourceWidth: Int, sourceHeight: Int, hasAlpha: Bool = false) {
        self.image = image
        self.orientation = orientation
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.hasAlpha = hasAlpha
    }

    /// The size as displayed: width and height swap for the four rotated orientations.
    public var displaySize: (width: Int, height: Int) {
        orientation.swapsAxes ? (image.height, image.width) : (image.width, image.height)
    }
    public var sourceDisplaySize: (width: Int, height: Int) {
        orientation.swapsAxes ? (sourceHeight, sourceWidth) : (sourceWidth, sourceHeight)
    }
}

extension CGImagePropertyOrientation {
    var swapsAxes: Bool { rawValue >= 5 }
}

/// One file's embedded images. Opening maps the file and reads headers only; pixels are decoded on request
/// and nothing is cached here (M-04 owns caching). Value type, safe to use from any thread.
public struct PreviewSource: Sendable {
    /// RAW file extensions handled by Oxys (must match `Library.PhotoFormat` RAW cases).
    public static let rawExtensions: Set<String> = [
        "arw", "cr2", "cr3", "dng", "nef", "raf", "orf", "rw2", "pef",
    ]

    /// All still-photo file extensions handled by Oxys (must match `Library.PhotoFormat` photo cases).
    public static let photoExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "heic", "tif", "tiff", "jxl",
    ])

    public enum Kind: Sendable, Equatable {
        /// A RAW container: show its embedded JPEG.
        case raw
        /// JPEG, HEIC or TIFF: the file is its own preview.
        case original
    }

    /// The container backing this file: a RAW always carries non-empty located previews and its largest preview;
    /// an original file is decoded directly (and may optionally have located previews or a parsed JXL header).
    public enum Backing: Sendable {
        case raw(LocatedPreviews, largest: EmbeddedJPEG)
        case original(LocatedPreviews?, jxl: JXLHeader?)
    }

    public let url: URL
    public let backing: Backing
    private let data: Data

    public var kind: Kind {
        switch backing {
        case .raw: .raw
        case .original: .original
        }
    }

    public var located: LocatedPreviews? {
        switch backing {
        case .raw(let located, _): located
        case .original(let located, _): located
        }
    }

    /// The most pixels one decode may produce (B-8). About 1 GB as RGBA. Real previews are far smaller (a 150 MP camera
    /// makes a JPEG of that size, and Loupe decodes it at 8192 px on the long edge), and the Metal texture limit is
    /// 16,384 px per side. A larger request is refused before ImageIO allocates anything.
    public static let maxDecodedPixels = 250_000_000

    /// Pixels a decode of a `width` x `height` image would produce, for the size options the decoders accept.
    static func decodedPixels(width: Int, height: Int, maxPixelSize: Int?, subsample: Int?) -> Int {
        if let subsample, subsample > 1 {
            return ((width + subsample - 1) / subsample) * ((height + subsample - 1) / subsample)
        }
        let long = max(width, height)
        guard let maxPixelSize, maxPixelSize < long, long > 0 else { return width * height }
        let scale = Double(maxPixelSize) / Double(long)
        return Int((Double(width) * scale).rounded(.up)) * Int((Double(height) * scale).rounded(.up))
    }

    /// Throws `.tooLarge` when decoding would need more than `maxDecodedPixels` (`maxPixelSize` and `subsample` shrink
    /// the output, so they count). `inputLimited` is for formats whose decoder reads the whole image even to make a
    /// thumbnail (everything but JPEG, which ImageIO scales while it decodes): the source size counts then.
    static func checkSize(width: Int, height: Int, maxPixelSize: Int?, subsample: Int?,
                          inputLimited: Bool = false) throws(PreviewError) {
        let produced = decodedPixels(width: width, height: height, maxPixelSize: maxPixelSize, subsample: subsample)
        let worst = inputLimited ? max(produced, width * height) : produced
        if worst > maxDecodedPixels { throw .tooLarge(megapixels: (width * height + 500_000) / 1_000_000) }
    }

    /// Below this long edge a TIFF-container image is a thumbnail, not evidence that the file is a RAW.
    static let minimumRawPreviewLongEdge = 512

    /// Maps `url` and locates its embedded previews. `isRaw` is the caller's guess from the extension;
    /// a file named `.tiff` that really is a DNG, PEF or NEF is detected here by its content.
    public static func open(_ url: URL, isRaw: Bool) throws(PreviewError) -> PreviewSource {
        let token = Perf.begin(.previewRead)
        defer { Perf.end(token) }
        let data: Data
        do { data = try Data(contentsOf: url, options: .alwaysMapped) } catch {
            throw .unreadable(error.localizedDescription)
        }
        let located = PreviewLocator.locate(in: data)
        let rawByContent = located?.previews.contains { $0.longEdge >= minimumRawPreviewLongEdge } == true
        if isRaw || rawByContent {
            guard let located, let largest = located.largest else { throw .noPreview }
            return PreviewSource(url: url, backing: .raw(located, largest: largest), data: data)
        }
        let jxl: JXLHeader?
        switch JXLHeader.inspect(data) {
        case .notJXL:
            jxl = nil
        case .corrupt:
            throw .corrupt
        case .valid(let header):
            if header.hasAnimation {
                throw .unsupported("Animated JXL files are not supported.")
            }
            jxl = header
        }
        return PreviewSource(url: url, backing: .original(located, jxl: jxl), data: data)
    }

    /// The embedded JPEG Loupe shows (RAW only; originals show themselves).
    public var loupePreview: EmbeddedJPEG? {
        switch backing {
        case .raw(_, let largest): largest
        case .original(let located, _): located?.largest
        }
    }

    /// Long edge in pixels of the Loupe image, upright, without decoding it. Nil when unknown (an original).
    public var loupePixelSize: (width: Int, height: Int)? {
        guard case .raw(let located, let p) = backing else { return nil }
        return Self.orientation(of: p, in: located.info).swapsAxes ? (p.height, p.width) : (p.width, p.height)
    }

    /// Long edge in pixels of the Loupe image as stored, read from headers only (no decode). Nil when unknown.
    public var loupeLongEdge: Int? {
        switch backing {
        case .raw(_, let largest):
            return largest.longEdge
        case .original(_, let jxl):
            if let jxl { return max(jxl.width, jxl.height) }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int
            else { return nil }
            return max(width, height)
        }
    }

    /// Decodes the Loupe image, at most `maxPixelSize` on its long edge (nil: full size).
    ///
    /// `deferred` (P-02): when the image needs no downscaling, the result is not decoded yet. ImageIO decodes it
    /// into whatever bitmap the caller draws it into, so a caller that draws it once (the texture upload) never
    /// holds a second full-size copy. A deferred image decodes on every draw; draw it once. A corrupt file shows
    /// up at that draw, as a blank image, instead of here.
    public func decodeLoupe(maxPixelSize: Int? = nil, deferred: Bool = false) throws(PreviewError) -> DecodedPreview {
        try decode(wanting: nil, maxPixelSize: maxPixelSize, deferred: deferred)
    }

    /// P-03: the Loupe image at 1/`factor` of its size (2, 4 or 8), cut down by the JPEG decoder itself. Like a
    /// `deferred` image it is not decoded yet: ImageIO decodes it, at the reduced size, into the bitmap the caller
    /// draws it into, so there is no intermediate copy. Nil when the image is not one ImageIO can subsample (not a
    /// JPEG): the caller then loads in one step.
    public func decodeLoupe(subsampledBy factor: Int) throws(PreviewError) -> DecodedPreview? {
        let token = Perf.begin(.decode)
        defer { Perf.end(token) }
        let decoded: DecodedPreview
        switch backing {
        case .raw(let located, let preview):
            decoded = try decodeEmbedded(preview, info: located.info, maxPixelSize: nil, deferred: false, subsample: factor)
        case .original(_, let jxl):
            // Image I/O ignores kCGImageSourceSubsampleFactor for JXL; return nil to avoid a discarded full decode.
            if jxl != nil { return nil }
            decoded = try decodeOriginal(gridEdge: nil, maxPixelSize: nil, deferred: false, subsample: factor, jxl: nil)
        }
        // A file that cannot be subsampled comes back at full size.
        let expected = (max(decoded.sourceWidth, decoded.sourceHeight) + factor - 1) / factor
        return abs(max(decoded.image.width, decoded.image.height) - expected) <= 1 ? decoded : nil
    }

    /// Decodes the smallest image whose long edge is at least `longEdge`, downscaled to exactly that long edge
    /// when it is larger.
    public func decodeGrid(longEdge: Int) throws(PreviewError) -> DecodedPreview {
        try decode(wanting: longEdge, maxPixelSize: longEdge)
    }

    /// A thumbnail of exactly `longEdge` (or the source's own size when it is smaller) that is never taken from a
    /// source smaller than `sourceAtLeast`. A camera's tiny EXIF thumbnail (160 px) is often padded with black to
    /// 4:3, so a portrait frame comes out with bars; the film strip (V-20) therefore scales down a real preview.
    public func decodeGrid(longEdge: Int, sourceAtLeast: Int) throws(PreviewError) -> DecodedPreview {
        switch backing {
        case .raw: try decode(wanting: sourceAtLeast, maxPixelSize: longEdge)
        case .original(_, let jxl): try decodeOriginal(gridEdge: nil, maxPixelSize: longEdge, deferred: false, jxl: jxl)
        }
    }

    private func decode(wanting gridEdge: Int?, maxPixelSize: Int?, deferred: Bool = false) throws(PreviewError) -> DecodedPreview {
        let token = Perf.begin(.decode)
        defer { Perf.end(token) }
        switch backing {
        case .raw(let located, let largest):
            let preview = gridEdge.flatMap(located.smallestAdequate) ?? largest
            return try decodeEmbedded(preview, info: located.info, maxPixelSize: maxPixelSize, deferred: deferred)
        case .original(_, let jxl):
            return try decodeOriginal(gridEdge: gridEdge, maxPixelSize: maxPixelSize, deferred: deferred, jxl: jxl)
        }
    }

    // MARK: Embedded JPEG

    private func decodeEmbedded(_ preview: EmbeddedJPEG, info: ContainerInfo, maxPixelSize: Int?,
                                deferred: Bool, subsample: Int? = nil) throws(PreviewError) -> DecodedPreview {
        try Self.checkSize(width: preview.width, height: preview.height, maxPixelSize: maxPixelSize, subsample: subsample)
        let bytes = PreviewLocator.bytes(of: preview, in: data)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let decoded = Self.thumbnail(of: source, maxPixelSize: maxPixelSize.map { min($0, preview.longEdge) },
                                           fromEmbeddedThumbnail: false,
                                           deferringBelow: deferred ? preview.longEdge : nil, subsample: subsample)
        else { throw .corrupt }
        let space = Self.colorSpace(hasICC: preview.header.hasICCProfile,
                                    interop: preview.header.exifInteropIndex ?? info.interopIndex)
        let image = preview.header.hasICCProfile ? decoded : (decoded.copy(colorSpace: space) ?? decoded)
        return DecodedPreview(image: image, orientation: Self.orientation(of: preview, in: info),
                              sourceWidth: preview.width, sourceHeight: preview.height, hasAlpha: false)
    }

    /// The preview's own Exif orientation, else its container's tag, else the main image's (DNG reduced previews).
    static func orientation(of preview: EmbeddedJPEG, in info: ContainerInfo?) -> CGImagePropertyOrientation {
        let value = preview.header.exifOrientation ?? preview.containerOrientation ?? info?.orientation ?? .up
        return CGImagePropertyOrientation(rawValue: UInt32(value.rawValue)) ?? .up
    }

    /// An embedded ICC profile is honored by ImageIO. Without one, `R03` means Adobe RGB and anything else sRGB.
    static func colorSpace(hasICC: Bool, interop: String?) -> CGColorSpace {
        interop == "R03" ? CGColorSpace(name: CGColorSpace.adobeRGB1998)! : CGColorSpace(name: CGColorSpace.sRGB)!
    }

    // MARK: Originals

    private func decodeOriginal(gridEdge: Int?, maxPixelSize: Int?, deferred: Bool,
                                subsample: Int? = nil, jxl: JXLHeader? = nil) throws(PreviewError) -> DecodedPreview {
        // A JPEG states its size in its own header: check that before ImageIO sees the file. JXL is checked from its
        // codestream header too. Other formats are checked with the size ImageIO reports.
        let jpegHeader = jxl == nil ? JPEGHeader.parse(ByteReader(data: data), at: 0) : nil
        if let jpegHeader {
            try Self.checkSize(width: jpegHeader.width, height: jpegHeader.height, maxPixelSize: maxPixelSize, subsample: subsample)
        } else if let jxl {
            try Self.checkSize(width: jxl.width, height: jxl.height, maxPixelSize: maxPixelSize, subsample: subsample, inputLimited: true)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw .corrupt }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else { throw .corrupt }
        if jxl != nil && frameCount > 1 {
            throw .unsupported("Multi-frame JXL files are not supported.")
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { throw .corrupt }
        if jpegHeader == nil && jxl == nil {
            try Self.checkSize(width: width, height: height, maxPixelSize: maxPixelSize, subsample: subsample, inputLimited: true)
        }
        let raw = props[kCGImagePropertyOrientation] as? UInt32
        let orientation = raw.flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        let hasAlpha = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false
        // Do not defer JXL decodes: ImageIO reports statusComplete on truncated codestreams and only fails when
        // pixels are materialized.
        let deferringEdge = (deferred && jxl == nil) ? max(width, height) : nil
        guard let decoded = Self.thumbnail(of: source, maxPixelSize: maxPixelSize.map { min($0, max(width, height)) },
                                           fromEmbeddedThumbnail: gridEdge != nil,
                                           deferringBelow: deferringEdge, subsample: subsample)
        else { throw .corrupt }
        if jxl != nil && decoded.dataProvider?.data == nil {
            throw .corrupt
        }
        // A JPEG with no ICC profile is sRGB, or Adobe RGB when its Exif says so. HEIC, TIFF, and JXL carry their own.
        var image = decoded
        if let header = jpegHeader, !header.hasICCProfile {
            let space = Self.colorSpace(hasICC: false, interop: header.exifInteropIndex)
            image = decoded.copy(colorSpace: space) ?? decoded
        }
        return DecodedPreview(image: image, orientation: orientation, sourceWidth: width, sourceHeight: height, hasAlpha: hasAlpha)
    }

    // MARK: ImageIO

    /// Decodes without applying orientation (callers get it separately). `fromEmbeddedThumbnail` lets ImageIO use
    /// the file's own thumbnail when it is big enough; if it is too small the full image is decoded instead.
    /// `deferringBelow`: the image's long edge when the caller wants an undecoded image; it applies only when
    /// `maxPixelSize` does not shrink the image.
    static func thumbnail(of source: CGImageSource, maxPixelSize: Int?, fromEmbeddedThumbnail: Bool,
                          deferringBelow fullEdge: Int? = nil, subsample: Int? = nil) -> CGImage? {
        if let subsample {
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceSubsampleFactor: subsample,
                                                               kCGImageSourceShouldCache: false] as CFDictionary)
        }
        if let fullEdge, maxPixelSize.map({ $0 >= fullEdge }) ?? true {
            // No ImageIO cache either: the default would keep the decoded pixels after the first draw.
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        }
        guard let maxPixelSize else {
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        var options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if fromEmbeddedThumbnail {
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            if let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               max(small.width, small.height) >= maxPixelSize { return small }
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
