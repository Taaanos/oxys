// B-21 spike tool: native macOS JXL decode, thumbnail, metadata, and encode capability probe.
//   JxlSpike capabilities
//   JxlSpike inspect <files...>

import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

@main
struct JxlSpike {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            usage()
            exit(2)
        }
        switch command {
        case "capabilities":
            runCapabilities()
        case "inspect":
            let files = Array(args.dropFirst())
            guard !files.isEmpty else {
                usage()
                exit(2)
            }
            for path in files {
                inspectFile(URL(fileURLWithPath: path))
            }
        default:
            usage()
            exit(2)
        }
    }

    static func usage() {
        FileHandle.standardError.write(Data("usage: JxlSpike capabilities | inspect <files...>\n".utf8))
    }

    // MARK: - Capabilities

    static func runCapabilities() {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        print("=== System ===")
        print("OS:", os)
        print("UTType.jpegxl:", UTType.jpegxl.identifier)

        let sourceTypes = (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? []
        let destTypes = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        print("\n=== Image I/O ===")
        print("Source types include public.jpeg-xl:", sourceTypes.contains(UTType.jpegxl.identifier))
        print("Destination types include public.jpeg-xl:", destTypes.contains(UTType.jpegxl.identifier))
        print("All destination types (\(destTypes.count)):")
        for t in destTypes {
            print("  -", t)
        }

        let data = NSMutableData()
        let memDest = CGImageDestinationCreateWithData(data, UTType.jpegxl.identifier as CFString, 1, nil)
        print("CGImageDestinationCreateWithData(public.jpeg-xl):", memDest != nil ? "non-nil" : "nil")

        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("jxl-probe-\(UUID().uuidString).jxl")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let fileDest = CGImageDestinationCreateWithURL(tmpURL as CFURL, UTType.jpegxl.identifier as CFString, 1, nil)
        print("CGImageDestinationCreateWithURL(public.jpeg-xl):", fileDest != nil ? "non-nil" : "nil")

        print("\n=== VideoToolbox ===")
        var list: CFArray?
        let listStatus = VTCopyVideoEncoderList(nil, &list)
        print("VTCopyVideoEncoderList status:", listStatus)
        var jxlEncoders: [String] = []
        if let arr = list as? [[String: Any]] {
            for item in arr {
                let name = (item[kVTVideoEncoderList_EncoderName as String] as? String) ?? ""
                let id = (item[kVTVideoEncoderList_EncoderID as String] as? String) ?? ""
                let codec = (item[kVTVideoEncoderList_CodecType as String] as? UInt32) ?? 0
                if codec == kCMVideoCodecType_JPEG_XL || name.lowercased().contains("jxl") || id.lowercased().contains("jxl") {
                    jxlEncoders.append("\(fourCCString(codec)) | \(id) | \(name)")
                }
            }
        }
        print("Matching JXL encoders:", jxlEncoders.isEmpty ? "none" : jxlEncoders.joined(separator: ", "))

        var session: VTCompressionSession?
        let createStatus = VTCompressionSessionCreate(
            allocator: nil,
            width: 64,
            height: 64,
            codecType: kCMVideoCodecType_JPEG_XL,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        print("VTCompressionSessionCreate(kCMVideoCodecType_JPEG_XL = 'jxlc') status:", createStatus, "session:", session != nil ? "non-nil" : "nil")
        if let session {
            VTCompressionSessionInvalidate(session)
        }

        print("\n=== CoreImage ===")
        print("CIContext representation APIs in macOS 27.2 SDK: JPEG, PNG, TIFF, HEIF, OpenEXR only (no JXL representation API)")
    }

    // MARK: - File Inspection

    static func inspectFile(_ url: URL) {
        print("\n============================================================")
        print("FILE:", url.lastPathComponent)
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        print("Bytes:", fileSize)

        let noCache: CFDictionary = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, noCache) else {
            print("CGImageSourceCreateWithURL: nil")
            return
        }

        let urlType = CGImageSourceGetType(source) as String? ?? "nil"
        let urlStatus = statusName(CGImageSourceGetStatus(source))
        let count = CGImageSourceGetCount(source)
        print("URL Source: type=\(urlType), status=\(urlStatus), count=\(count)")

        if let data = try? Data(contentsOf: url),
           let dataSource = CGImageSourceCreateWithData(data as CFData, noCache) {
            let dataType = CGImageSourceGetType(dataSource) as String? ?? "nil"
            let dataStatus = statusName(CGImageSourceGetStatus(dataSource))
            let dataCount = CGImageSourceGetCount(dataSource)
            print("Data Sniff (no hint): type=\(dataType), status=\(dataStatus), count=\(dataCount)")
        } else {
            print("Data Sniff (no hint): nil")
        }

        if let containerProps = CGImageSourceCopyProperties(source, noCache) as? [CFString: Any] {
            var summary: [String] = []
            for key in containerProps.keys.map({ $0 as String }).sorted() {
                if key == "{FileContents}" {
                    summary.append("\(key)=<omitted>")
                } else {
                    summary.append("\(key)=\(containerProps[key as CFString]!)")
                }
            }
            print("Container properties:", summary.joined(separator: ", "))
        } else {
            print("Container properties: nil")
        }

        let idx0Status = statusName(CGImageSourceGetStatusAtIndex(source, 0))
        print("Index 0 status:", idx0Status)

        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any]) ?? [:]
        printPropertiesSummary(props)

        print("Metadata (CGImageSourceCopyMetadataAtIndex):")
        if let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            printXMPMetadata(meta)
        } else {
            print("  nil")
        }

        print("Full Decode (default options):")
        decodeFull(url: url, allowFloat: false)

        print("Full Decode (kCGImageSourceShouldAllowFloat: true):")
        decodeFull(url: url, allowFloat: true)

        print("Thumbnail (embedded only, IfAbsent=false):")
        decodeThumbnail(source: source, ifAbsent: false)

        print("Thumbnail (max 512, IfAbsent=true, WithTransform=true):")
        decodeThumbnail(source: source, ifAbsent: true)

        var animFrames = 0
        let animStatus = CGAnimateImageAtURLWithBlock(url as CFURL, nil) { _, _, stop in
            animFrames += 1
            stop.pointee = true
        }
        print("CGAnimateImageAtURLWithBlock: status=\(animStatus), callbackFrames=\(animFrames)")
    }

    static func printPropertiesSummary(_ props: [CFString: Any]) {
        let topKeys = props.keys.map { $0 as String }.sorted()
        print("Index 0 property keys:", topKeys.joined(separator: ", "))
        let scalarKeys: [CFString] = [
            kCGImagePropertyPixelWidth,
            kCGImagePropertyPixelHeight,
            kCGImagePropertyOrientation,
            kCGImagePropertyDepth,
            kCGImagePropertyHasAlpha,
            kCGImagePropertyColorModel,
            kCGImagePropertyProfileName,
            kCGImagePropertyDPIWidth,
            kCGImagePropertyDPIHeight,
        ]
        var scalars: [String] = []
        for k in scalarKeys {
            if let v = props[k] {
                scalars.append("\(k as String)=\(v)")
            }
        }
        print("  Scalars:", scalars.joined(separator: ", "))

        for key in topKeys where key.hasPrefix("{") {
            if let dict = props[key as CFString] as? [String: Any] {
                let subKeys = dict.keys.sorted()
                print("  \(key) (\(subKeys.count) keys):", subKeys.prefix(15).joined(separator: ", "))
                if key == "{Exif}" {
                    let interesting = ["Make", "Model", "LensModel", "FocalLength", "FNumber", "ExposureTime", "ISOSpeedRatings", "ExposureBiasValue", "DateTimeOriginal", "BodySerialNumber", "LensSerialNumber", "MakerNote", "PixelXDimension", "PixelYDimension"]
                    for ik in interesting where dict[ik] != nil {
                        let val = dict[ik]!
                        if let d = val as? Data {
                            print("    Exif.\(ik): Data(\(d.count) bytes)")
                        } else {
                            print("    Exif.\(ik): \(val)")
                        }
                    }
                } else if key == "{TIFF}" {
                    for tk in ["Make", "Model", "Orientation", "DateTime", "Software"] where dict[tk] != nil {
                        print("    TIFF.\(tk): \(dict[tk]!)")
                    }
                } else if key == "{GPS}" {
                    for gk in ["Latitude", "LatitudeRef", "Longitude", "LongitudeRef", "Altitude", "AltitudeRef"] where dict[gk] != nil {
                        print("    GPS.\(gk): \(dict[gk]!)")
                    }
                } else if key.hasPrefix("{Maker") {
                    for mk in subKeys.prefix(6) {
                        print("    \(key).\(mk): \(dict[mk]!)")
                    }
                } else if key == "{JXL}" || key == "{GIF}" || key == "{PNG}" || key == "{HEICS}" {
                    for jk in subKeys {
                        print("    \(key).\(jk): \(dict[jk]!)")
                    }
                }
            }
        }
    }

    static func printXMPMetadata(_ meta: CGImageMetadata) {
        guard let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] else {
            print("  0 tags")
            return
        }
        var prefixes: [String: Int] = [:]
        var highlights: [String] = []
        for tag in tags {
            let prefix = (CGImageMetadataTagCopyPrefix(tag) as String?) ?? "?"
            let name = (CGImageMetadataTagCopyName(tag) as String?) ?? "?"
            prefixes[prefix, default: 0] += 1
            let path = "\(prefix):\(name)"
            if prefix == "xmp" || prefix == "drone-dji" || prefix == "apdi" || prefix == "crs" || prefix == "aux" || ["exif:ExposureTime", "exif:FNumber", "dc:creator"].contains(path) {
                let value = CGImageMetadataTagCopyValue(tag)
                highlights.append("\(path)=\(String(describing: value))")
            }
        }
        let prefixSummary = prefixes.keys.sorted().map { "\($0)(\(prefixes[$0]!))" }.joined(separator: ", ")
        print("  Total tags: \(tags.count); prefixes: \(prefixSummary)")
        if !highlights.isEmpty {
            print("  Highlights:", highlights.joined(separator: "; "))
        }
    }

    static func decodeFull(url: URL, allowFloat: Bool) {
        var opts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if allowFloat {
            opts[kCGImageSourceShouldAllowFloat] = true
        }
        let cfOpts = opts as CFDictionary
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary

        var timesMs: [Double] = []
        var decoded: CGImage?
        var renderedPixels: [UInt8] = []
        for i in 0..<5 {
            let start = ContinuousClock.now
            let src = CGImageSourceCreateWithURL(url as CFURL, noCache)
            let img = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, cfOpts) }
            if let img, i == 0 || timesMs.count < 5 {
                let w = img.width, h = img.height
                if w > 0, h > 0 {
                    var buf = [UInt8](repeating: 0, count: w * h * 4)
                    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                    buf.withUnsafeMutableBytes { raw in
                        if let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info.rawValue) {
                            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                        }
                    }
                    if i == 0 {
                        decoded = img
                        renderedPixels = buf
                    }
                }
            }
            let elapsed = ContinuousClock.now - start
            let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
            timesMs.append(ms)
        }
        guard let image = decoded else {
            print("  FAILED (nil)")
            return
        }
        let medianMs = timesMs.sorted()[timesMs.count / 2]
        let csName = (image.colorSpace?.name as String?) ?? "nil"
        let csModel = colorSpaceModelName(image.colorSpace?.model)
        let alphaStr = alphaInfoName(image.alphaInfo)
        let isFloat = image.bitmapInfo.contains(.floatComponents)
        let allRuns = timesMs.map { String(format: "%.1f", $0) }.joined(separator: ",")
        print(String(format: "  %dx%d, bpc=%d, bpp=%d, float=%@, alpha=%@, cs=%@ (%@), median=%.2f ms [runs: %@]",
                     image.width, image.height, image.bitsPerComponent, image.bitsPerPixel,
                     isFloat ? "yes" : "no", alphaStr, csName, csModel, medianMs, allRuns))
        sampleRenderedRGBA(renderedPixels, width: image.width, height: image.height)
    }

    static func sampleRenderedRGBA(_ buf: [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, buf.count >= width * height * 4 else { return }
        func px(_ x: Int, _ y: Int) -> String {
            let i = (y * width + x) * 4
            return "(\(buf[i]),\(buf[i+1]),\(buf[i+2]),\(buf[i+3]))"
        }
        let pts = [
            ("left", width / 6, height / 2),
            ("mid", width / 2, height / 2),
            ("right", (5 * width) / 6, height / 2),
            ("br", width - 1, height - 1),
        ]
        let out = pts.map { "\($0.0)=\(px($0.1, $0.2))" }.joined(separator: " ")
        print("  RGBA8 samples:", out)
    }

    static func decodeThumbnail(source: CGImageSource, ifAbsent: Bool) {
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: ifAbsent,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
        ]
        let start = ContinuousClock.now
        let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        let elapsed = ContinuousClock.now - start
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        guard let thumb else {
            print("  nil (absent)")
            return
        }
        let csName = (thumb.colorSpace?.name as String?) ?? "nil"
        print(String(format: "  %dx%d, bpc=%d, alpha=%@, cs=%@, time=%.2f ms",
                     thumb.width, thumb.height, thumb.bitsPerComponent, alphaInfoName(thumb.alphaInfo), csName, ms))
    }

    static func samplePixels(_ image: CGImage) {
        guard image.width > 0, image.height > 0,
              let data = image.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            return
        }
        let len = CFDataGetLength(data)
        let bppBytes = max(1, image.bitsPerPixel / 8)
        let bpr = image.bytesPerRow
        let pts: [(String, Int, Int)] = [
            ("tl", 0, 0),
            ("center", image.width / 2, image.height / 2),
            ("br", image.width - 1, image.height - 1),
        ]
        var samples: [String] = []
        for (label, x, y) in pts {
            let offset = y * bpr + x * bppBytes
            guard offset + bppBytes <= len else { continue }
            var bytes: [String] = []
            for i in 0..<min(bppBytes, 8) {
                bytes.append(String(format: "%02x", ptr[offset + i]))
            }
            samples.append("\(label)=0x\(bytes.joined())")
        }
        print("  Raw bytes:", samples.joined(separator: " "))
    }

    // MARK: - Helpers

    static func statusName(_ s: CGImageSourceStatus) -> String {
        switch s {
        case .statusUnexpectedEOF: return "unexpectedEOF"
        case .statusInvalidData: return "invalidData"
        case .statusUnknownType: return "unknownType"
        case .statusReadingHeader: return "readingHeader"
        case .statusIncomplete: return "incomplete"
        case .statusComplete: return "complete"
        @unknown default: return "unknown(\(s.rawValue))"
        }
    }

    static func alphaInfoName(_ a: CGImageAlphaInfo) -> String {
        switch a {
        case .none: return "none"
        case .premultipliedLast: return "premultipliedLast"
        case .premultipliedFirst: return "premultipliedFirst"
        case .last: return "last"
        case .first: return "first"
        case .noneSkipLast: return "noneSkipLast"
        case .noneSkipFirst: return "noneSkipFirst"
        case .alphaOnly: return "alphaOnly"
        @unknown default: return "unknown(\(a.rawValue))"
        }
    }

    static func colorSpaceModelName(_ m: CGColorSpaceModel?) -> String {
        guard let m else { return "nil" }
        switch m {
        case .unknown: return "unknown"
        case .monochrome: return "monochrome"
        case .rgb: return "rgb"
        case .cmyk: return "cmyk"
        case .lab: return "lab"
        case .deviceN: return "deviceN"
        case .indexed: return "indexed"
        case .pattern: return "pattern"
        case .XYZ: return "XYZ"
        @unknown default: return "other"
        }
    }

    static func fourCCString(_ code: UInt32) -> String {
        let bytes = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08x", code)
    }
}
