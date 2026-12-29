import Containers
import Diagnostics
import Foundation
import ImageIO
import Imaging
import Metadata

/// Develops each RAW at the decoder's defaults and writes a JPEG (8-bit sRGB) or a HEIC (10-bit Display P3) into a
/// folder (V-21). The file keeps the RAW's metadata:
///
/// - **JPEG**: the Exif is the one V-13 builds from the RAW (camera, lens, exposure, date, GPS, maker note), with
///   orientation 1 and the developed size. If the RAW's container is not read, ImageIO's copy of the Exif stays.
/// - **HEIC**: ImageIO writes the Exif, GPS and IPTC. It cannot write a maker note, so a HEIC has none.
/// - **XMP**: the Oxys sidecar's packet (rating and label), or a DNG's own, without its develop settings.
/// - **File**: dates, permissions and extended attributes, as in V-13.
///
/// With `removePrivate` (V-22) the file holds no GPS value, no owner name, no serial number and no maker note, in the
/// Exif, the XMP and the IPTC.
public enum DevelopedExporter {
    struct DevelopedSource {
        let rawData: Data
        let pixels: CGImage
        let sourceProperties: [CFString: Any]
    }

    static func developSource(
        _ source: URL,
        as format: DevelopedFormat,
        renderer: DevelopedRenderer,
        recordPerf: Bool = false,
        isCancelled: () -> Bool = { false }
    ) throws -> DevelopedSource {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        let preview = PreviewLocator.locate(in: data)?.largest
        let minLongEdge = max(512, preview.map { max($0.width, $0.height) } ?? 0)

        let developToken = recordPerf ? Perf.begin(.exportDevelop) : nil
        let pixels: CGImage
        do {
            pixels = try renderer.render(try renderer.develop(source, minLongEdge: minLongEdge), as: format)
        } catch {
            if let developToken { Perf.end(developToken) }
            throw ExportFailure.cannotDevelop(describe(error))
        }
        if let developToken { Perf.end(developToken) }
        if isCancelled() { throw CancellationError() }

        let sourceProperties = CGImageSourceCreateWithURL(source as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        return DevelopedSource(rawData: data, pixels: pixels, sourceProperties: sourceProperties)
    }

    struct PreparedMetadata {
        let properties: [CFString: Any]
        let transplant: ExifTransplant.Result?
        let xmp: CGImageMetadata?
        let xmpSegment: Data?
        let iccProfile: Data?
        let hasPacket: Bool
        let hasSourceExif: Bool

        var exifAdded: Bool { transplant != nil || hasSourceExif }
        var xmpAdded: Bool { xmp != nil }
        var xmpSkipped: Bool { hasPacket && xmp == nil }
        var makerNoteSkipped: Bool { transplant?.makerNote == .dropped }
    }

    static func prepareMetadata(
        sourceData: Data,
        sourceProperties: [CFString: Any],
        width: Int,
        height: Int,
        sidecar: URL?,
        removePrivate: Bool
    ) -> PreparedMetadata {
        // Apple's RawCamera plugin omits EXIF OffsetTime* tags (0x9010-0x9012) when ImageIO reads RAW files.
        let offsets = CaptureTime.readDirectOffsetTimes(in: sourceData)
        let properties = ExportMetadata.properties(
            from: sourceProperties,
            width: width,
            height: height,
            removePrivate: removePrivate,
            offsetTime: offsets.offsetTime,
            offsetTimeOriginal: offsets.offsetTimeOriginal,
            offsetTimeDigitized: offsets.offsetTimeDigitized
        )
        let transplant = ExifTransplant.segment(fromRAW: sourceData, previewWidth: width, previewHeight: height,
                                                orientation: .up, removePrivate: removePrivate)
        let packet = sidecar.flatMap { try? Data(contentsOf: $0) } ?? transplant?.embeddedXMP
        let xmp = packet.flatMap { ExportMetadata.developedXMP(from: $0, removePrivate: removePrivate) }
        let xmpSegment = xmp.flatMap(ExportMetadata.packet(of:)).flatMap(JPEGSegments.xmpSegment)
        // sRGB has no profile in ImageIO's output; say so in the file, whatever the RAW's Exif ColorSpace says.
        let iccProfile = CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData().flatMap { JPEGSegments.iccSegment($0 as Data) }
        return PreparedMetadata(
            properties: properties,
            transplant: transplant,
            xmp: xmp,
            xmpSegment: xmpSegment,
            iccProfile: iccProfile,
            hasPacket: packet != nil,
            hasSourceExif: sourceProperties[kCGImagePropertyExifDictionary] != nil
        )
    }

    static func encodePrepared(
        pixels: CGImage,
        as format: DevelopedFormat,
        quality: Double,
        metadata: PreparedMetadata
    ) throws(DevelopedError) -> Data {
        switch format {
        case .heic:
            // ImageIO has no way to write a maker note. This is known for the format, so the summary says it once
            // and does not list every file.
            return try DevelopedRenderer.encode(pixels, as: .heic, quality: quality, properties: metadata.properties, xmp: metadata.xmp)
        case .jpeg:
            let bytes = try DevelopedRenderer.encode(pixels, as: .jpeg, quality: quality, properties: metadata.properties)
            if let rewritten = JPEGSegments.rewriting(bytes, exif: metadata.transplant?.segment, xmp: metadata.xmpSegment, icc: metadata.iccProfile, replacingXMP: true) {
                return rewritten
            }
            return bytes
        }
    }

    /// Develops and writes one file. Never overwrites: a taken name gets `-1`, `-2`... The file appears whole or not at
    /// all. `isCancelled` is checked after the render, the slow step; a render that has started cannot be stopped.
    public static func export(_ source: URL, into folder: URL, as format: DevelopedFormat, sizing: ExportSizing? = nil,
                              sidecar: URL? = nil, removePrivate: Bool = false, renderer: DevelopedRenderer,
                              stemOverride: String? = nil,
                              isCancelled: () -> Bool = { false }) throws -> ExportedFile {
        if let known = PhotoFormat(pathExtension: source.pathExtension), !known.isRaw { throw ExportFailure.notRaw }
        let developed = try developSource(source, as: format, renderer: renderer, recordPerf: true, isCancelled: isCancelled)

        let encodeToken = Perf.begin(.exportEncode)
        defer { Perf.end(encodeToken) }
        let metadata = prepareMetadata(
            sourceData: developed.rawData,
            sourceProperties: developed.sourceProperties,
            width: developed.pixels.width,
            height: developed.pixels.height,
            sidecar: sidecar,
            removePrivate: removePrivate
        )

        let bytes: Data
        let exceededMaxFileSizeBytes: Int?
        do {
            switch sizing ?? .quality(format.defaultQuality) {
            case .quality(let quality):
                bytes = try autoreleasepool {
                    try encodePrepared(pixels: developed.pixels, as: format, quality: quality, metadata: metadata)
                }
                exceededMaxFileSizeBytes = nil
            case .maxFileSize(let maxBytes):
                let solved = try SizeCappedSolver.solve(maxBytes: maxBytes, isCancelled: isCancelled) { probeQuality in
                    try autoreleasepool {
                        try encodePrepared(pixels: developed.pixels, as: format, quality: probeQuality, metadata: metadata)
                    }
                }
                bytes = solved.data
                exceededMaxFileSizeBytes = solved.hitFloor ? solved.data.count : nil
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ExportFailure.cannotDevelop(describe(error))
        }

        let placed = try SafeWrite.place(bytes, in: folder, stem: stemOverride ?? source.deletingPathExtension().lastPathComponent,
                                         ext: format.fileExtension, attributesFrom: source)
        return ExportedFile(output: placed.output, renamed: placed.renamed,
                            exifAdded: metadata.exifAdded,
                            xmpAdded: metadata.xmpAdded, makerNoteSkipped: format == .jpeg ? metadata.makerNoteSkipped : false,
                            xmpSkipped: metadata.xmpSkipped, attributeWarnings: placed.warnings,
                            exceededMaxFileSizeBytes: exceededMaxFileSizeBytes)
    }

    /// Runs the job and returns when it is done (see ``ExportRunner``). One file at a time by default: a develop of a
    /// 61 MP RAW holds about half a gigabyte of pixels, and the decoder already uses every core.
    public static func run(_ sources: [URL], into folder: URL, as format: DevelopedFormat, sizing: ExportSizing? = nil,
                           layout: ExportLayout = .singleFolder, sessionFolders: [URL] = [],
                           sidecars: [URL: URL] = [:], removePrivate: Bool = false, parallelism: Int = 1,
                           progress: @Sendable (Int) -> Void = { _ in }, isCancelled: @Sendable () -> Bool = { false }) -> ExportSummary {
        let renderer = DevelopedRenderer()
        let maxFileSizeBytes: Int? = if case .maxFileSize(let bytes) = sizing { bytes } else { nil }
        let destinations = ExportDestinationPlanner.destinations(for: sources, under: folder, layout: layout, sessionFolders: sessionFolders)
        return ExportRunner.run(sources, into: folder, parallelism: parallelism, removedPrivate: removePrivate, maxFileSizeBytes: maxFileSizeBytes, progress: progress, isCancelled: isCancelled) { source in
            let targetFolder = destinations[source] ?? folder
            if layout == .mirrorSourceFolders {
                try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            }
            // Core Image and ImageIO hand back autoreleased objects, and a worker's loop never returns to a run loop
            // to drain them: without a pool per file the pixels of every file stay in memory until the job ends.
            return try autoreleasepool {
                try export(source, into: targetFolder, as: format, sizing: sizing, sidecar: sidecars[source], removePrivate: removePrivate, renderer: renderer, isCancelled: isCancelled)
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case RawDevelopError.unsupported: "The system can’t develop this RAW"
        case RawDevelopError.unreadable: "The file can’t be read"
        case DevelopedError.cannotRender: "The image couldn’t be rendered"
        case DevelopedError.cannotEncode: "The image couldn’t be encoded"
        default: error.localizedDescription
        }
    }
}
