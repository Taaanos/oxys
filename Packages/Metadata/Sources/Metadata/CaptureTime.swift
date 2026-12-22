import AVFoundation
import Containers
import Foundation
import ImageIO

/// Reads when a photo was taken without decoding any pixels (M-01). `ExifReader` (M-16) reads the same properties.
public enum CaptureTime {
    /// EXIF timezone offset tags (`0x9010`, `0x9011`, `0x9012`) read directly from container headers.
    /// Apple's RawCamera plugin omits these tags when ImageIO reads RAW files.
    public struct OffsetTimes: Sendable, Equatable {
        public let offsetTime: String?
        public let offsetTimeOriginal: String?
        public let offsetTimeDigitized: String?

        public init(offsetTime: String? = nil, offsetTimeOriginal: String? = nil, offsetTimeDigitized: String? = nil) {
            self.offsetTime = offsetTime
            self.offsetTimeOriginal = offsetTimeOriginal
            self.offsetTimeDigitized = offsetTimeDigitized
        }

        public var isEmpty: Bool {
            offsetTime == nil && offsetTimeOriginal == nil && offsetTimeDigitized == nil
        }
    }

    struct Fields: Sendable, Equatable {
        let dateTimeOriginal: String
        let subseconds: String?
        let offset: String?

        var timeZone: TimeZone? {
            offset.flatMap(CaptureTime.secondsFromGMT).flatMap(TimeZone.init(secondsFromGMT:))
        }
    }

    /// `DateTimeOriginal` plus sub-seconds and the UTC offset when the camera recorded one.
    /// Reads directly from memory-mapped container headers first to avoid RawCamera concurrency races,
    /// falling back to ImageIO when needed.
    public static func read(from url: URL, timeZone: TimeZone = .current) -> Date? {
        readDirect(from: url, timeZone: timeZone) ?? readViaImageIO(from: url, timeZone: timeZone)
    }

    /// Reads `DateTimeOriginal`, `SubSecTimeOriginal`, and `OffsetTimeOriginal` directly from a memory-mapped file
    /// without calling ImageIO or RawCamera.
    public static func readDirect(from url: URL, timeZone: TimeZone = .current) -> Date? {
        readDirectFields(from: url).flatMap { parse($0, timeZone: timeZone) }
    }

    /// Pure-Swift bounds-checked capture-time reader for TIFF-based RAWs, RAF, CR3, JPEG, and JXL.
    public static func readDirect(in data: Data, timeZone: TimeZone = .current) -> Date? {
        readDirectFields(in: data).flatMap { parse($0, timeZone: timeZone) }
    }

    /// Fallback ImageIO reader for formats not handled by `readDirect` (for example HEIC).
    /// Apple's RawCamera plugin omits EXIF tag `0x9011` (`OffsetTimeOriginal`) on RAW files,
    /// so `readDirect` runs first for those containers.
    public static func readViaImageIO(from url: URL, timeZone: TimeZone = .current) -> Date? {
        readViaImageIOFields(from: url).flatMap { parse($0, timeZone: timeZone) }
    }

    static func readDirectFields(from url: URL) -> Fields? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return readDirectFields(in: data)
    }

    static func readDirectFields(in data: Data) -> Fields? {
        guard let exif = exifDirectory(in: data),
              let original = exif.string(0x9003)
        else { return nil }
        return Fields(
            dateTimeOriginal: original,
            subseconds: exif.string(0x9291),
            offset: exif.string(0x9011)
        )
    }

    /// Reads EXIF `OffsetTime` (`0x9010`), `OffsetTimeOriginal` (`0x9011`), and `OffsetTimeDigitized` (`0x9012`)
    /// directly from container headers without calling ImageIO or RawCamera.
    public static func readDirectOffsetTimes(in data: Data) -> OffsetTimes {
        guard let exif = exifDirectory(in: data) else { return OffsetTimes() }
        return OffsetTimes(
            offsetTime: validatedOffset(exif.string(0x9010)),
            offsetTimeOriginal: validatedOffset(exif.string(0x9011)),
            offsetTimeDigitized: validatedOffset(exif.string(0x9012))
        )
    }

    private static func validatedOffset(_ raw: String?) -> String? {
        guard let raw, secondsFromGMT(raw) != nil else { return nil }
        return raw
    }

    static func imageIOFields(from properties: [CFString: Any]) -> Fields? {
        guard let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        return Fields(
            dateTimeOriginal: original,
            subseconds: exif[kCGImagePropertyExifSubsecTimeOriginal] as? String,
            offset: exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
        )
    }

    static func readViaImageIOFields(from url: URL) -> Fields? {
        ExifReader.properties(of: url).flatMap(imageIOFields(from:))
    }

    static func parse(_ fields: Fields, timeZone: TimeZone = .current) -> Date? {
        parse(
            dateTimeOriginal: fields.dateTimeOriginal,
            subseconds: fields.subseconds,
            offset: fields.offset,
            timeZone: timeZone
        )
    }

    static func exifDirectory(in data: Data) -> TIFFDirectory? {
        if let ifd0 = TIFFDirectory.firstDirectory(in: data, at: 0) {
            return exifSubdirectory(from: ifd0)
        }
        let reader = ByteReader(data: data)
        if reader.u16(0) == 0xFFD8 {
            return jpegExifDirectory(reader, data: data, jpegStart: 0)
        }
        if reader.bytes(0, 16) == Data("FUJIFILMCCD-RAW ".utf8),
           let jpeg = reader.u32(0x54).map(Int.init) {
            return jpegExifDirectory(reader, data: data, jpegStart: jpeg)
        }
        if reader.bytes(4, 4) == Data("ftyp".utf8), reader.bytes(8, 4) == Data("crx ".utf8) {
            return cr3ExifDirectory(reader, data: data)
        }
        if let tiff = JXLMetadata.exifTIFFData(from: data),
           let ifd0 = TIFFDirectory.firstDirectory(in: tiff, at: 0) {
            return exifSubdirectory(from: ifd0)
        }
        return nil
    }

    private static func exifSubdirectory(from ifd0: TIFFDirectory) -> TIFFDirectory? {
        guard let pointer = ifd0.integers(0x8769, limit: 1).first else { return nil }
        let (position, overflowed) = ifd0.base.addingReportingOverflow(pointer)
        guard !overflowed else { return nil }
        return TIFFDirectory(reader: ifd0.reader, at: position, base: ifd0.base)
    }

    private static func jpegExifDirectory(_ reader: ByteReader, data: Data, jpegStart: Int) -> TIFFDirectory? {
        guard jpegStart >= 0, reader.u16(jpegStart) == 0xFFD8 else { return nil }
        var position = jpegStart + 2
        for _ in 0..<64 {
            guard reader.u8(position) == 0xFF,
                  let marker = reader.u8(position + 1)
            else { return nil }
            if marker == 0xDA || marker == 0xD9 { return nil }
            if marker == 0x00 || (0xD0...0xD8).contains(marker) {
                position += 2
                continue
            }
            guard let length = reader.u16(position + 2), length >= 2 else { return nil }
            if marker == 0xE1, reader.bytes(position + 4, 6) == Data("Exif\0\0".utf8) {
                guard let ifd0 = TIFFDirectory.firstDirectory(in: data, at: position + 10) else { return nil }
                return exifSubdirectory(from: ifd0)
            }
            let (next, overflowed) = position.addingReportingOverflow(2 + Int(length))
            guard !overflowed, next <= reader.count else { return nil }
            position = next
        }
        return nil
    }

    private static func cr3ExifDirectory(_ reader: ByteReader, data: Data) -> TIFFDirectory? {
        var cmt2: Int?
        func visit(_ range: Range<Int>, depth: Int) {
            var pos = range.lowerBound
            while pos + 8 <= range.upperBound {
                guard let size32 = reader.u32(pos), let name = reader.bytes(pos + 4, 4) else { break }
                var size = Int(size32)
                var payload = pos + 8
                if size == 1 {
                    guard let big = reader.u64(pos + 8) else { break }
                    size = Int(clamping: big)
                    payload = pos + 16
                } else if size == 0 {
                    size = range.upperBound - pos
                }
                let (end, overflowed) = pos.addingReportingOverflow(size)
                guard size >= payload - pos, !overflowed, end <= range.upperBound else { break }
                let type = String(decoding: name, as: UTF8.self)
                switch type {
                case "moov":
                    if depth < 4 { visit(payload..<end, depth: depth + 1) }
                case "uuid":
                    if depth < 4, reader.bytes(payload, 4) == Data([0x85, 0xC0, 0xB6, 0x87]) {
                        visit((payload + 16)..<end, depth: depth + 1)
                    }
                case "CMT2":
                    cmt2 = payload
                    return
                default:
                    break
                }
                if cmt2 != nil { return }
                pos = end
            }
        }
        visit(0..<reader.count, depth: 0)
        return cmt2.flatMap { TIFFDirectory.firstDirectory(in: data, at: $0) }
    }

    /// `DateTimeOriginal` exactly as the camera wrote it (`yyyy:MM:dd HH:mm:ss`), read from the TIFF structure of a RAW
    /// already in memory: no file open, no decode. Nil for files that are not TIFF-based (CR3, RAF) or have no date;
    /// ``read(from:)`` covers those through ImageIO. Used by Extract (V-13), where 2.5 ms a file would be most of the job.
    public static func dateTimeOriginalString(in data: Data) -> String? {
        guard let ifd0 = TIFFDirectory.firstDirectory(in: data, at: 0),
              let pointer = ifd0.integers(0x8769, limit: 1).first,
              let exif = TIFFDirectory(reader: ifd0.reader, at: ifd0.base + pointer, base: ifd0.base),
              let text = exif.string(0x9003) else { return nil }
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == " " })
        guard parts.count == 6, parts.allSatisfy({ Int($0) != nil }), let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else { return nil }
        return text
    }

    /// `original` is EXIF's `yyyy:MM:dd HH:mm:ss`; `subseconds` the digits after the decimal point; `offset` is `±HH:MM`.
    public static func parse(dateTimeOriginal original: String, subseconds: String? = nil, offset: String? = nil,
                             timeZone: TimeZone = .current) -> Date? {
        let parts = original.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == ":" || $0 == " " })
        guard parts.count == 6, let numbers = Optional(parts.compactMap { Int($0) }), numbers.count == 6 else { return nil }

        var zone = timeZone
        if let offset, let seconds = secondsFromGMT(offset), let tz = TimeZone(secondsFromGMT: seconds) { zone = tz }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var components = DateComponents()
        components.year = numbers[0]; components.month = numbers[1]; components.day = numbers[2]
        components.hour = numbers[3]; components.minute = numbers[4]; components.second = numbers[5]
        // Cameras write all zeros or blanks for "unset"; Calendar would turn month 0 into a real date.
        guard (1...12).contains(numbers[1]), (1...31).contains(numbers[2]),
              let date = calendar.date(from: components) else { return nil }

        guard let subseconds, let fraction = Double("0." + subseconds.trimmingCharacters(in: .whitespaces)) else { return date }
        return date.addingTimeInterval(fraction)
    }

    /// QuickTime `mvhd` uses 1904-01-01 00:00:00 UTC as its epoch zero; timestamps at or before 1904-01-02 indicate unset dates.
    private static let quickTimeEpochThreshold: TimeInterval = -2_082_758_400

    /// Filters out unset QuickTime epoch-zero dates while preserving valid capture timestamps.
    public static func normalizeVideoDate(_ date: Date) -> Date? {
        guard date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 > quickTimeEpochThreshold else { return nil }
        return date
    }

    /// Parses QuickTime ISO-8601 and user-data creation-date strings into a normalized `Date`.
    /// Floating wall-clock strings without a time-zone offset use `timeZone`, matching EXIF `DateTimeOriginal`.
    public static func parseVideoCreationDate(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        guard chars.count >= 19 else { return nil }

        let dateSep = chars[4]
        guard (dateSep == "-" || dateSep == ":"), chars[7] == dateSep else { return nil }
        let dateTimeSep = chars[10]
        guard dateTimeSep == "T" || dateTimeSep == "t" || dateTimeSep == " " else { return nil }
        guard chars[13] == ":", chars[16] == ":" else { return nil }

        guard let year = asciiInt(chars[0..<4]),
              let month = asciiInt(chars[5..<7]),
              let day = asciiInt(chars[8..<10]),
              let hour = asciiInt(chars[11..<13]),
              let minute = asciiInt(chars[14..<16]),
              let second = asciiInt(chars[17..<19]) else { return nil }

        guard year > 1904,
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else { return nil }

        var cursor = 19
        var fraction: TimeInterval = 0
        if cursor < chars.count, chars[cursor] == "." || chars[cursor] == "," {
            cursor += 1
            let fracStart = cursor
            while cursor < chars.count, chars[cursor].isASCII, chars[cursor].isNumber {
                cursor += 1
            }
            guard cursor > fracStart else { return nil }
            let digits = String(chars[fracStart..<cursor])
            guard let parsedFraction = Double("0." + digits) else { return nil }
            fraction = parsedFraction
        }

        while cursor < chars.count, chars[cursor] == " " {
            cursor += 1
        }

        let zone: TimeZone
        if cursor < chars.count {
            let offsetText = String(chars[cursor...])
            guard let seconds = secondsFromGMT(offsetText),
                  let resolved = TimeZone(secondsFromGMT: seconds) else { return nil }
            zone = resolved
        } else {
            zone = timeZone
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let baseDate = calendar.date(from: components) else { return nil }

        let roundTrip = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: baseDate)
        guard roundTrip.year == year,
              roundTrip.month == month,
              roundTrip.day == day,
              roundTrip.hour == hour,
              roundTrip.minute == minute,
              roundTrip.second == second else { return nil }

        return normalizeVideoDate(baseDate.addingTimeInterval(fraction))
    }

    /// Normalizes video capture time, preferring QuickTime `creationdate` string over the `mvhd` container date.
    public static func normalize(
        quickTimeCreationDate: String?,
        containerCreationDate: Date?,
        timeZone: TimeZone = .current
    ) -> Date? {
        if let quickTimeCreationDate,
           let parsed = parseVideoCreationDate(quickTimeCreationDate, timeZone: timeZone) {
            return parsed
        }
        if let containerCreationDate,
           let normalized = normalizeVideoDate(containerCreationDate) {
            return normalized
        }
        return nil
    }

    /// Capture time and container duration read from a single `AVURLAsset` pass.
    public struct VideoMetadata: Sendable, Equatable {
        public let captureTime: Date?
        public let durationSeconds: Double?

        public init(captureTime: Date?, durationSeconds: Double?) {
            self.captureTime = captureTime
            self.durationSeconds = durationSeconds
        }
    }

    /// Reads the normalized capture time of a video file without decoding video frames.
    public static func readVideo(from url: URL, timeZone: TimeZone = .current) async -> Date? {
        await readVideoMetadata(from: url, timeZone: timeZone).captureTime
    }

    /// Reads capture time and duration from one `AVURLAsset` without decoding video frames.
    public static func readVideoMetadata(from url: URL, timeZone: TimeZone = .current) async -> VideoMetadata {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return VideoMetadata(captureTime: nil, durationSeconds: nil)
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let captureTime = await readVideoCaptureTime(from: asset, timeZone: timeZone)
        let durationSeconds = await readVideoDuration(from: asset)
        return VideoMetadata(captureTime: captureTime, durationSeconds: durationSeconds)
    }

    private static func readVideoDuration(from asset: AVURLAsset) async -> Double? {
        guard let cmDuration = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(cmDuration)
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    private static func readVideoCaptureTime(from asset: AVURLAsset, timeZone: TimeZone) async -> Date? {
        if let qtItems = try? await asset.loadMetadata(for: .quickTimeMetadata) {
            for item in qtItems where item.identifier == .quickTimeMetadataCreationDate || item.commonKey == .commonKeyCreationDate {
                if let date = await normalizedDate(from: item, timeZone: timeZone) {
                    return date
                }
            }
        }

        if let commonItems = try? await asset.load(.commonMetadata) {
            for item in commonItems where item.commonKey == .commonKeyCreationDate {
                if let date = await normalizedDate(from: item, timeZone: timeZone) {
                    return date
                }
            }
        }

        if let creationItem = try? await asset.load(.creationDate),
           let date = await normalizedDate(from: creationItem, timeZone: timeZone) {
            return date
        }

        return nil
    }

    private static func normalizedDate(from item: AVMetadataItem, timeZone: TimeZone) async -> Date? {
        if let text = try? await item.load(.stringValue),
           let parsed = parseVideoCreationDate(text, timeZone: timeZone) {
            return parsed
        }
        if let date = try? await item.load(.dateValue),
           let normalized = normalizeVideoDate(date) {
            return normalized
        }
        return nil
    }

    private static func asciiInt(_ slice: ArraySlice<Character>) -> Int? {
        guard !slice.isEmpty, slice.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(String(slice))
    }

    static func secondsFromGMT(_ offset: String) -> Int? {
        let text = offset.trimmingCharacters(in: .whitespaces)
        if text == "Z" || text == "z" { return 0 }
        guard let sign = text.first, sign == "+" || sign == "-" else { return nil }
        let rest = text.dropFirst()
        let hours: Int
        let minutes: Int
        if rest.contains(":") {
            let fields = rest.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 2,
                  fields[0].count == 2, fields[1].count == 2,
                  let h = Int(fields[0]), let m = Int(fields[1]) else { return nil }
            hours = h
            minutes = m
        } else if rest.count == 4, rest.allSatisfy({ $0.isASCII && $0.isNumber }) {
            guard let h = Int(rest.prefix(2)), let m = Int(rest.suffix(2)) else { return nil }
            hours = h
            minutes = m
        } else {
            return nil
        }
        guard hours <= 14, minutes < 60 else { return nil }
        let total = hours * 3600 + minutes * 60
        return sign == "-" ? -total : total
    }
}
