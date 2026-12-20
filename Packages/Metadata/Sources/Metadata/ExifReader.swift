import Containers
import Foundation
import ImageIO
import Synchronization

/// Reads EXIF through ImageIO without decoding pixels (M-16). Capture times prefer direct header reads
/// so the info panel and M-01's folder scan agree.
public enum ExifReader {
    public static func read(from url: URL) -> ExifInfo? {
        guard let properties = properties(of: url) else { return nil }
        var info = parse(properties)
        let mapped = try? Data(contentsOf: url, options: .alwaysMapped)
        // Apple's RawCamera plugin omits EXIF tag 0x9011 on RAW files; read directly so M-16 matches M-01.
        if let mapped,
           let directFields = CaptureTime.readDirectFields(in: mapped),
           let directTime = CaptureTime.parse(directFields) {
            info.captureTime = directTime
            info.captureTimeZone = directFields.timeZone
        }
        if info.colorSpace == "Uncalibrated", let mapped, let interop = interopIndex(in: mapped),
           let resolved = ExifFormat.colorSpace(profileName: nil, exifCode: 0xFFFF, interopIndex: interop) {
            info.colorSpace = resolved
        }
        info.maker = mapped.flatMap(MakerNoteReader.read(from:))
        if info.lens == nil { info.lens = info.maker?.lens }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize { info.fileSize = ExifFormat.fileSize(size) }
        return info
    }

    /// The first image's property dictionary; no pixels are decoded and nothing is cached by ImageIO.
    static func properties(of url: URL) -> [CFString: Any]? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any]
    }

    /// Split from `read` so tests can feed a dictionary.
    public static func parse(_ properties: [CFString: Any]) -> ExifInfo {
        var info = ExifInfo()
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        info.camera = ExifFormat.camera(make: tiff[kCGImagePropertyTIFFMake] as? String,
                                        model: tiff[kCGImagePropertyTIFFModel] as? String)
        info.lens = (exif[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let mm = number(exif[kCGImagePropertyExifFocalLength]) {
            info.focalLength = ExifFormat.focalLength(mm, equivalent35mm: number(exif[kCGImagePropertyExifFocalLenIn35mmFilm]))
        }
        info.aperture = number(exif[kCGImagePropertyExifFNumber]).flatMap(ExifFormat.aperture)
        info.shutter = number(exif[kCGImagePropertyExifExposureTime]).flatMap(ExifFormat.shutter)
        if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [Any], let first = isos.first.flatMap(number) {
            info.iso = ExifFormat.iso(Int(first))
        }
        info.exposureCompensation = number(exif[kCGImagePropertyExifExposureBiasValue]).flatMap(ExifFormat.exposureCompensation)
        info.whiteBalance = number(exif[kCGImagePropertyExifWhiteBalance]).flatMap { ExifFormat.whiteBalance(Int($0)) }
        info.metering = number(exif[kCGImagePropertyExifMeteringMode]).flatMap { ExifFormat.meteringMode(Int($0)) }
        info.flash = number(exif[kCGImagePropertyExifFlash]).map { ExifFormat.flash(Int($0)) }

        if let fields = CaptureTime.imageIOFields(from: properties),
           let parsed = CaptureTime.parse(fields) {
            info.captureTime = parsed
            info.captureTimeZone = fields.timeZone
        }
        if let w = number(properties[kCGImagePropertyPixelWidth]), let h = number(properties[kCGImagePropertyPixelHeight]), w > 0, h > 0 {
            info.dimensions = "\(Int(w)) × \(Int(h))"
        }
        info.colorSpace = ExifFormat.colorSpace(
            profileName: properties[kCGImagePropertyProfileName] as? String,
            exifCode: number(exif[kCGImagePropertyExifColorSpace]).map(Int.init),
            interopIndex: nil
        )
        if let lat = number(gps[kCGImagePropertyGPSLatitude]), let lon = number(gps[kCGImagePropertyGPSLongitude]) {
            let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S"
            let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W"
            var altitude = number(gps[kCGImagePropertyGPSAltitude])
            if let a = altitude, number(gps[kCGImagePropertyGPSAltitudeRef]) == 1 { altitude = -a }
            info.gps = ExifInfo.GPS(latitude: south ? -abs(lat) : abs(lat), longitude: west ? -abs(lon) : abs(lon), altitude: altitude)
        }
        return info
    }

    private static func interopIndex(in data: Data) -> String? {
        guard let exif = CaptureTime.exifDirectory(in: data),
              let pointer = exif.integers(0xA005, limit: 1).first else { return nil }
        let (position, overflowed) = exif.base.addingReportingOverflow(pointer)
        guard !overflowed, let interop = TIFFDirectory(reader: exif.reader, at: position, base: exif.base) else { return nil }
        return interop.string(0x0001)
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }
}

/// Reads are lazy and cached per file (M-16). Bounded, so a 10,000-photo folder does not keep every entry;
/// when it is full the oldest half goes. A file that has no EXIF is remembered too.
public final class ExifCache: Sendable {
    /// A cached lookup result: distinguishes "read, had EXIF" from "read, no EXIF" without double optionals.
    public enum Entry: Sendable, Equatable {
        case info(ExifInfo)
        case absent

        public var info: ExifInfo? {
            if case .info(let info) = self { info } else { nil }
        }
    }

    private struct State {
        var entries: [URL: Entry] = [:]
        var order: [URL] = []
    }
    private let state = Mutex(State())
    private let capacity: Int

    public init(capacity: Int = 2000) { self.capacity = capacity }

    /// The cached entry, or nil when the file has not been read yet.
    public func cached(_ url: URL) -> Entry? { state.withLock { $0.entries[url] } }

    /// Reads on the calling thread when not cached; call from a background task.
    public func info(for url: URL) -> ExifInfo? {
        if let hit = cached(url) { return hit.info }
        let info = ExifReader.read(from: url)
        let entry: Entry = info.map(Entry.info) ?? .absent
        state.withLock { state in
            if state.entries.updateValue(entry, forKey: url) == nil { state.order.append(url) }
            if state.order.count > capacity {
                for old in state.order.prefix(capacity / 2) { state.entries[old] = nil }
                state.order.removeFirst(capacity / 2)
            }
        }
        return info
    }

    public func removeAll() { state.withLock { $0 = State() } }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
