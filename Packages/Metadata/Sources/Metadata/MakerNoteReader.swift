import Containers
import Foundation

/// Reads the lens name and the AF point from a camera's maker note (V-01). Sony, Canon, Nikon and Fujifilm; any
/// other brand, and bodies whose layout is not read, give a result without AF points. The tag layouts are written
/// from the formats' public documentation, one decoder per brand, and every read is bounds-checked.
///
/// Where each brand keeps it: ARW, CR2, NEF and DNG have the maker note in the Exif IFD (tag 0x927C); CR3 keeps it as
/// a small TIFF in its own `CMT3` box; RAF has it in the Exif of its embedded JPEG.
public enum MakerNoteReader {
    private enum Tag {
        static let make: UInt16 = 0x010F
        static let model: UInt16 = 0x0110
        static let orientation: UInt16 = 0x0112
        static let dngPrivateData: UInt16 = 0xC634
        static let exifIFD: UInt16 = 0x8769
        static let makerNote: UInt16 = 0x927C
        static let exifWidth: UInt16 = 0xA002
        static let exifHeight: UInt16 = 0xA003
        static let lensInfo: UInt16 = 0xA432
        static let lensModel: UInt16 = 0xA434
    }

    public static func read(from url: URL) -> MakerNoteInfo? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return read(from: data)
    }

    public static func read(from data: Data) -> MakerNoteInfo? {
        if let ifd0 = TIFFDirectory.firstDirectory(in: data, at: 0) { return decode(ifd0: ifd0) }
        let reader = ByteReader(data: data)
        if reader.bytes(0, 16) == Data("FUJIFILMCCD-RAW ".utf8) { return readRAF(reader, data: data) }
        if reader.bytes(4, 4) == Data("ftyp".utf8), reader.bytes(8, 4) == Data("crx ".utf8) { return readCR3(reader, data: data) }
        if let tiff = JXLMetadata.exifTIFFData(from: data),
           let ifd0 = TIFFDirectory.firstDirectory(in: tiff, at: 0) {
            return decode(ifd0: ifd0)
        }
        return nil
    }

    // MARK: containers

    /// RAF: the embedded JPEG's Exif carries the maker note.
    private static func readRAF(_ reader: ByteReader, data: Data) -> MakerNoteInfo? {
        guard let jpeg = reader.u32(0x54).map(Int.init), reader.u16(jpeg) == 0xFFD8 else { return nil }
        var position = jpeg + 2
        for _ in 0..<64 {
            guard reader.u8(position) == 0xFF, let marker = reader.u8(position + 1), let length = reader.u16(position + 2) else { return nil }
            if marker == 0xE1, reader.bytes(position + 4, 6) == Data("Exif\0\0".utf8) {
                guard let ifd0 = TIFFDirectory.firstDirectory(in: data, at: position + 10) else { return nil }
                return decode(ifd0: ifd0)
            }
            if marker == 0xDA { return nil }
            position += 2 + Int(length)
        }
        return nil
    }

    /// CR3: `CMT1` is IFD0, `CMT2` the Exif IFD and `CMT3` the Canon maker note, each a small TIFF.
    private static func readCR3(_ reader: ByteReader, data: Data) -> MakerNoteInfo? {
        var cmt: [String: Int] = [:]
        func visit(_ range: Range<Int>, depth: Int) {
            var pos = range.lowerBound
            while pos + 8 <= range.upperBound {
                guard let size32 = reader.u32(pos), let name = reader.bytes(pos + 4, 4) else { break }
                var size = Int(size32)
                var payload = pos + 8
                if size == 1 {
                    guard let big = reader.u64(pos + 8) else { break }
                    size = Int(clamping: big); payload = pos + 16
                } else if size == 0 {
                    size = range.upperBound - pos
                }
                let (end, overflowed) = pos.addingReportingOverflow(size)
                guard size >= payload - pos, !overflowed, end <= range.upperBound else { break }
                let type = String(decoding: name, as: UTF8.self)
                switch type {
                case "moov": if depth < 4 { visit(payload..<end, depth: depth + 1) }
                case "uuid":
                    // Canon's metadata box: a 16-byte id, then the CMT boxes.
                    if depth < 4, reader.bytes(payload, 4) == Data([0x85, 0xC0, 0xB6, 0x87]) { visit((payload + 16)..<end, depth: depth + 1) }
                case "CMT1", "CMT2", "CMT3": cmt[type] = payload
                default: break
                }
                pos = end
            }
        }
        visit(0..<reader.count, depth: 0)
        guard let one = cmt["CMT1"], let ifd0 = TIFFDirectory.firstDirectory(in: data, at: one) else { return nil }
        let exif = cmt["CMT2"].flatMap { TIFFDirectory.firstDirectory(in: data, at: $0) }
        let canon = cmt["CMT3"].flatMap { TIFFDirectory.firstDirectory(in: data, at: $0) }
        return decode(ifd0: ifd0, exif: exif, makerNote: canon)
    }

    // MARK: one file

    private static func decode(ifd0: TIFFDirectory, exif exifOverride: TIFFDirectory? = nil, makerNote noteOverride: TIFFDirectory? = nil) -> MakerNoteInfo? {
        var info = MakerNoteInfo()
        if let o = ifd0.integers(Tag.orientation).first.flatMap({ UInt16(exactly: $0) }).flatMap(ExifOrientation.init(rawValue:)) {
            info.orientation = o
        }
        let exif = exifOverride ?? ifd0.integers(Tag.exifIFD).first.flatMap {
            TIFFDirectory(reader: ifd0.reader, at: ifd0.base + $0, base: ifd0.base)
        }
        info.lens = exif?.string(Tag.lensModel) ?? exif.flatMap { lens(from: $0.rationals(Tag.lensInfo, limit: 4)) }

        let make = (ifd0.string(Tag.make) ?? "").uppercased()
        let model = ifd0.string(Tag.model)
        let note = noteOverride ?? locateNote(make: make, exif: exif, ifd0: ifd0)
        guard let note else { return info }
        if make.contains("SONY") {
            decodeSony(note, model: model, into: &info)
        } else if make.contains("CANON") {
            decodeCanon(note, into: &info)
        } else if make.contains("NIKON") {
            decodeNikon(note, into: &info)
        } else if make.contains("FUJIFILM") {
            decodeFuji(note, exif: exif, into: &info)
        }
        return info
    }

    /// The maker note in the Exif IFD, or, in a DNG, the copy Adobe keeps in DNGPrivateData.
    private static func locateNote(make: String, exif: TIFFDirectory?, ifd0: TIFFDirectory) -> TIFFDirectory? {
        if let exif, let e = exif.entry(Tag.makerNote), let start = exif.valuePosition(e) {
            return makerNoteDirectory(make: make, reader: exif.reader, start: start, base: exif.base)
        }
        // "Adobe\0", then blocks of a 4-letter name, a big-endian length and the data. "MakN" holds the note's byte order,
        // the offset it had in the original file (always big-endian), and the note. Its offsets still count from the original file.
        guard let e = ifd0.entry(Tag.dngPrivateData), let start = ifd0.valuePosition(e), e.count > 14,
              ifd0.reader.bytes(start, 6) == Data("Adobe\0".utf8) else { return nil }
        let end = start + min(e.count, 1 << 24)
        var pos = start + 6
        var big = ifd0.reader
        big.order = .big
        while pos + 8 <= end, let name = big.bytes(pos, 4), let length = big.u32(pos + 4).map(Int.init) {
            let payload = pos + 8
            if name == Data("MakN".utf8), length > 6, payload + length <= end {
                var reader = ifd0.reader
                switch reader.u16(payload) {
                case 0x4949: reader.order = .little
                case 0x4D4D: reader.order = .big
                default: return nil
                }
                guard let original = big.u32(payload + 2).map(Int.init) else { return nil }
                return makerNoteDirectory(make: make, reader: reader, start: payload + 6, base: payload + 6 - original)
            }
            pos = payload + length
        }
        return nil
    }

    /// Where the maker note's IFD is, given the brand's header (or none) in front of it.
    private static func makerNoteDirectory(make: String, reader: ByteReader, start: Int, base: Int) -> TIFFDirectory? {
        if make.contains("SONY") {
            let header = reader.bytes(start, 4) == Data("SONY".utf8) ? 12 : 0
            return TIFFDirectory(reader: reader, at: start + header, base: base)
        }
        if make.contains("CANON") {
            return TIFFDirectory(reader: reader, at: start, base: base)
        }
        if make.contains("NIKON") {
            guard reader.bytes(start, 6) == Data("Nikon\0".utf8), let version = reader.u8(start + 6) else { return nil }
            if version == 2 {
                // Type 3: an embedded TIFF header 10 bytes in; offsets count from it.
                return TIFFDirectory.firstDirectory(in: reader.data, at: start + 10)
            }
            return TIFFDirectory(reader: reader, at: start + 8, base: base)
        }
        if make.contains("FUJIFILM") {
            // "FUJIFILM", then the IFD's offset from the note's start. Always little-endian.
            var little = reader
            little.order = .little
            guard little.bytes(start, 8) == Data("FUJIFILM".utf8), let offset = little.u32(start + 8) else { return nil }
            return TIFFDirectory(reader: little, at: start + Int(offset), base: start)
        }
        return nil
    }

    // MARK: Sony

    private static let sonyDSCExceptions = [
        "DSC-RX10M4", "DSC-RX100M6", "DSC-RX100M7", "DSC-RX100M5A",
        "DSC-HX95", "DSC-HX99", "DSC-RX0M2", "DSC-RX1RM3",
    ]

    private static let sonyFocusModes: [UInt8: String] = [
        0: "Manual focus", 2: "AF-S", 3: "AF-C", 4: "AF-A", 6: "DMF",
    ]

    private static let sonyAreaModes: [UInt8: String] = [
        0: "Wide", 1: "Center", 3: "Flexible Spot", 4: "Flexible Spot (LA-EA4)",
        9: "Center (LA-EA4)", 11: "Zone", 12: "Expanded Flexible Spot", 13: "Custom AF Area",
    ]

    private static let sonyTrackingModes: [UInt8: String] = [
        1: "Face tracking", 2: "Lock-on AF",
    ]

    /// Legacy `DSC-` bodies always report `0` for `FocusMode` (0x201B) and `AFTracking` (0x2021), except the models listed.
    static func isExcludedSonyDSC(_ model: String?) -> Bool {
        guard let upper = model?.uppercased(), upper.hasPrefix("DSC-") else { return false }
        return !sonyDSCExceptions.contains { upper.hasPrefix($0) }
    }

    static func usesModernSonyAreaTable(_ model: String?) -> Bool {
        guard !isExcludedSonyDSC(model) else { return false }
        guard let upper = model?.uppercased() else { return true }
        return !upper.hasPrefix("SLT-") && !upper.hasPrefix("DSLR-") && !upper.hasPrefix("ILCA-")
    }

    /// Reads Sony AF tags: FocusMode (0x201B), AFAreaModeSetting (0x201C), AFTracking (0x2021), FocusLocation (0x2027),
    /// and FocusFrameSize (0x2037). Confirmed manual focus suppresses stale FocusLocation coordinates.
    private static func decodeSony(_ note: TIFFDirectory, model: String?, into info: inout MakerNoteInfo) {
        let excludedDSC = isExcludedSonyDSC(model)
        let focusMode = excludedDSC ? nil : note.byte(0x201B)
        let isManualFocus = (focusMode == 0)
        if isManualFocus {
            info.afMode = sonyFocusModes[0]
            return
        }

        let areaMode = usesModernSonyAreaTable(model) ? note.byte(0x201C).flatMap { sonyAreaModes[$0] } : nil
        let tracking = excludedDSC ? nil : note.byte(0x2021).flatMap { sonyTrackingModes[$0] }
        let parts = [focusMode.flatMap { sonyFocusModes[$0] }, areaMode, tracking].compactMap { $0 }
        if !parts.isEmpty { info.afMode = parts.joined(separator: ", ") }

        let v = note.integers(0x2027, limit: 4)
        guard v.count == 4, v[0] > 0, v[1] > 0, v[2] >= 0, v[3] >= 0, v[2] <= v[0], v[3] <= v[1] else { return }
        let frameW = v[0], frameH = v[1]

        var area: AFAreaSize?
        if let e = note.entry(0x2037),
           (e.type == .undefined && e.count == 6) || (e.type == .short && e.count == 3),
           let start = note.valuePosition(e),
           let fw = note.reader.u16(start).map(Int.init),
           let fh = note.reader.u16(start + 2).map(Int.init),
           let valid = note.reader.u16(start + 4),
           valid != 0, fw > 0, fh > 0, fw <= frameW, fh <= frameH {
            area = AFAreaSize(width: Double(fw) / Double(frameW), height: Double(fh) / Double(frameH))
        }

        info.af = AFDetection(
            points: [AFPoint(x: Double(v[2]) / Double(frameW), y: Double(v[3]) / Double(frameH), area: area)],
            frameSize: FrameDimensions(width: frameW, height: frameH)
        )
    }

    // MARK: Canon

    private static let canonAreaModes: [Int: String] = [
        0: "Off (manual focus)", 1: "AF point expansion (surround)", 2: "Single-point AF", 4: "Auto", 5: "Face detect AF",
        6: "Face + tracking", 7: "Zone AF", 8: "AF point expansion (4 point)", 9: "Spot AF",
        10: "AF point expansion (8 point)", 11: "Flexizone multi", 12: "Flexizone single", 13: "Large zone AF",
    ]

    /// 0x0095 is the lens name. 0x0026 (AFInfo2) is an array of 16-bit values: size, area mode, point count, valid
    /// count, two image sizes, the AF image size, then widths, heights, x and y of every point (x and y from the
    /// middle of the AF image, y up), then bit masks of the points in focus and selected.
    private static func decodeCanon(_ note: TIFFDirectory, into info: inout MakerNoteInfo) {
        if info.lens == nil { info.lens = note.string(0x0095) }
        let a = note.integers(0x0026)
        guard a.count > 8 else { return }
        let n = a[2], valid = a[3]
        let frameW = a[6], frameH = a[7]
        guard n > 0, n <= 256, valid > 0, valid <= n, frameW > 0, frameH > 0 else { return }
        let words = (n + 15) / 16
        guard a.count >= 8 + 4 * n + 2 * words else { return }
        info.afMode = canonAreaModes[a[1]]
        func signed(_ v: Int) -> Int { Int(Int16(truncatingIfNeeded: v)) }
        func bits(from start: Int) -> [Int] {
            (0..<n).filter { a[start + $0 / 16] >> ($0 % 16) & 1 == 1 }
        }
        let inFocus = bits(from: 8 + 4 * n)
        let chosen = inFocus.isEmpty ? bits(from: 8 + 4 * n + words) : inFocus
        let points: [AFPoint] = chosen.compactMap { i in
            guard i < valid else { return nil }
            let w = Double(a[8 + i]), h = Double(a[8 + n + i])
            let x = Double(signed(a[8 + 2 * n + i])), y = Double(signed(a[8 + 3 * n + i]))
            return AFPoint(x: 0.5 + x / Double(frameW), y: 0.5 - y / Double(frameH),
                           area: AFAreaSize(width: w / Double(frameW), height: h / Double(frameH)))
        }
        info.af = AFDetection(points: points, frameSize: FrameDimensions(width: frameW, height: frameH))
    }

    // MARK: Nikon

    /// 0x0084 is the lens as four rationals. 0x00B7 (`AFInfo2`) carries the AF image size and area:
    /// - Version `01xx` (DSLRs): fixed offsets from `0x10`, no coordinates-available flag.
    /// - Versions `0300`/`0301` (`0x2A`) and `0400`/`0401`/`0402` (`0x3E`, Z bodies): gated by `AFCoordinatesAvailable`
    ///   at offset `7 == 1`. Crop modes (`0x001B` `CropHiSpeed` + `0x0045` `CropArea`) shift the FX coordinate frame into
    ///   the centered crop of the embedded preview.
    private static func decodeNikon(_ note: TIFFDirectory, into info: inout MakerNoteInfo) {
        if info.lens == nil { info.lens = lens(from: note.rationals(0x0084, limit: 4)) }
        guard let af = note.bytes(0x00B7), af.count >= 4 else { return }
        let version = af.prefix(4)
        let base: Int
        let requiresAvailableFlag: Bool
        let supportsCropRemap: Bool
        if af.prefix(2) == Data("01".utf8) {
            base = 0x10
            requiresAvailableFlag = false
            supportsCropRemap = false
        } else if version == Data("0300".utf8) || version == Data("0301".utf8) {
            base = 0x2A
            requiresAvailableFlag = true
            supportsCropRemap = true
        } else if version == Data("0400".utf8) || version == Data("0401".utf8) || version == Data("0402".utf8) {
            base = 0x3E
            requiresAvailableFlag = true
            supportsCropRemap = true
        } else {
            return
        }
        guard af.count >= base + 12 else { return }
        let r = ByteReader(data: af, order: note.reader.order)
        if requiresAvailableFlag, r.u8(7) != 1 { return }
        guard var w = r.u16(base).map(Int.init), var h = r.u16(base + 2).map(Int.init),
              var x = r.u16(base + 4).map(Int.init), var y = r.u16(base + 6).map(Int.init),
              let aw = r.u16(base + 8).map(Int.init), let ah = r.u16(base + 10).map(Int.init),
              w > 0, h > 0, x <= w, y <= h, x > 0 || y > 0 else { return }

        if supportsCropRemap,
           let (cropW, cropH) = nikonCropSize(in: note),
           cropW > 0, cropH > 0, cropW <= w, cropH <= h, cropW < w || cropH < h {
            let dx = (w - cropW) / 2
            let dy = (h - cropH) / 2
            guard x >= dx, y >= dy, x - dx < cropW, y - dy < cropH else { return }
            (w, h, x, y) = (cropW, cropH, x - dx, y - dy)
        }

        let area: AFAreaSize? = (aw > 0 && ah > 0)
            ? AFAreaSize(width: min(Double(aw) / Double(w), 1), height: min(Double(ah) / Double(h), 1))
            : nil
        info.af = AFDetection(
            points: [AFPoint(x: Double(x) / Double(w), y: Double(y) / Double(h), area: area)],
            frameSize: FrameDimensions(width: w, height: h)
        )
    }

    private static func nikonCropSize(in note: TIFFDirectory) -> (Int, Int)? {
        guard let hi = note.exactShorts(0x001B, count: 7) else { return nil }
        let (ow, oh, cw, ch) = (hi[1], hi[2], hi[3], hi[4])
        guard cw > 0, ch > 0, cw <= ow, ch <= oh, cw < ow || ch < oh else { return nil }
        guard let area = note.exactShorts(0x0045, count: 4) else { return nil }
        return (area[2], area[3])
    }

    // MARK: Fujifilm

    /// 0x1023 FocusPixel: x and y in the pixels of the Exif image size.
    private static func decodeFuji(_ note: TIFFDirectory, exif: TIFFDirectory?, into info: inout MakerNoteInfo) {
        let v = note.integers(0x1023, limit: 2)
        guard v.count == 2, let exif,
              let w = exif.integers(Tag.exifWidth, limit: 1).first, let h = exif.integers(Tag.exifHeight, limit: 1).first,
              w > 0, h > 0, v[0] >= 0, v[1] >= 0, v[0] <= w, v[1] <= h else { return }
        info.af = AFDetection(
            points: [AFPoint(x: Double(v[0]) / Double(w), y: Double(v[1]) / Double(h))],
            frameSize: FrameDimensions(width: w, height: h)
        )
    }

    // MARK: lens text

    /// "24-70mm f/2.8" from EXIF LensInfo: shortest and longest focal length, then the apertures at both ends.
    static func lens(from info: [Double?]) -> String? {
        guard info.count == 4, let minFocal = info[0], let maxFocal = info[1],
              minFocal.isFinite, minFocal > 0, maxFocal.isFinite, maxFocal >= minFocal else { return nil }
        func num(_ v: Double) -> String {
            let one = (v * 10).rounded() / 10
            return one == one.rounded() ? String(Int(one)) : String(one)
        }
        var text = minFocal == maxFocal ? "\(num(minFocal))mm" : "\(num(minFocal))-\(num(maxFocal))mm"
        if let wide = info[2], wide.isFinite, wide > 0 {
            let tele = info[3].flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? wide
            text += wide == tele ? " f/\(num(wide))" : " f/\(num(wide))-\(num(tele))"
        }
        return text
    }
}
