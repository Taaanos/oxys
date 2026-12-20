import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Metadata

@Suite struct ExifFormatTests {
    @Test func shutter() {
        #expect(ExifFormat.shutter(1.0 / 250) == "1/250 s")
        #expect(ExifFormat.shutter(0.3) == "1/3 s")
        #expect(ExifFormat.shutter(1) == "1 s")
        #expect(ExifFormat.shutter(2.5) == "2.5 s")
        #expect(ExifFormat.shutter(30) == "30 s")
        #expect(ExifFormat.shutter(0) == nil)
    }

    @Test func aperture() {
        #expect(ExifFormat.aperture(2.8) == "f/2.8")
        #expect(ExifFormat.aperture(8) == "f/8")
        #expect(ExifFormat.aperture(1.4) == "f/1.4")
    }

    @Test func exposureCompensation() {
        #expect(ExifFormat.exposureCompensation(0) == "0 EV")
        #expect(ExifFormat.exposureCompensation(1.0 / 3) == "+⅓ EV")
        #expect(ExifFormat.exposureCompensation(-2.0 / 3) == "−⅔ EV")
        #expect(ExifFormat.exposureCompensation(1) == "+1 EV")
        #expect(ExifFormat.exposureCompensation(-1.0 / 3 - 1) == "−1⅓ EV")
        #expect(ExifFormat.exposureCompensation(0.5) == "+0.5 EV")
    }

    @Test func focalLength() {
        #expect(ExifFormat.focalLength(35) == "35 mm")
        #expect(ExifFormat.focalLength(35, equivalent35mm: 35) == "35 mm")
        #expect(ExifFormat.focalLength(23, equivalent35mm: 35) == "23 mm (35 mm equiv.)")
        #expect(ExifFormat.focalLength(8.8) == "8.8 mm")
    }

    @Test func cameraDoesNotRepeatTheMake() {
        #expect(ExifFormat.camera(make: "Canon", model: "Canon EOS 7D") == "Canon EOS 7D")
        #expect(ExifFormat.camera(make: "NIKON CORPORATION", model: "NIKON D850") == "NIKON D850")
        #expect(ExifFormat.camera(make: "SONY", model: "ILCE-7M4") == "SONY ILCE-7M4")
        #expect(ExifFormat.camera(make: nil, model: "X100V") == "X100V")
        #expect(ExifFormat.camera(make: "DJI", model: " ") == "DJI")
    }

    @Test func coordinates() {
        #expect(ExifFormat.coordinates(latitude: 48.8584, longitude: 2.2945) == "48.8584° N, 2.2945° E")
        #expect(ExifFormat.coordinates(latitude: -33.8568, longitude: -70.5) == "33.8568° S, 70.5° W")
    }

    @Test func flashAndModes() {
        #expect(ExifFormat.flash(0x10) == "Did not fire")
        #expect(ExifFormat.flash(0x19) == "Fired")
        #expect(ExifFormat.meteringMode(5) == "Multi-segment")
        #expect(ExifFormat.meteringMode(255) == nil)
        #expect(ExifFormat.whiteBalance(0) == "Auto")
    }

    @Test func colorSpace() {
        #expect(ExifFormat.colorSpace(profileName: "sRGB IEC61966-2.1", exifCode: 0xFFFF, interopIndex: "R03") == "sRGB IEC61966-2.1")
        #expect(ExifFormat.colorSpace(profileName: "  Display P3  ", exifCode: 1, interopIndex: nil) == "Display P3")
        #expect(ExifFormat.colorSpace(profileName: " ", exifCode: 1, interopIndex: nil) == "sRGB")
        #expect(ExifFormat.colorSpace(profileName: nil, exifCode: 0xFFFF, interopIndex: "R03") == "Adobe RGB")
        #expect(ExifFormat.colorSpace(profileName: nil, exifCode: 0xFFFF, interopIndex: "r98") == "sRGB")
        #expect(ExifFormat.colorSpace(profileName: nil, exifCode: 0xFFFF, interopIndex: nil) == "Uncalibrated")
        #expect(ExifFormat.colorSpace(profileName: nil, exifCode: nil, interopIndex: "R03") == nil)
        #expect(ExifFormat.colorSpace(profileName: nil, exifCode: 2, interopIndex: nil) == nil)
    }
}

@Suite struct ExifParseTests {
    private let properties: [CFString: Any] = [
        kCGImagePropertyPixelWidth: 6000, kCGImagePropertyPixelHeight: 4000,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "Canon EOS R5"],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifLensModel: "RF24-70mm F2.8 L IS USM",
            kCGImagePropertyExifFocalLength: 35.0, kCGImagePropertyExifFNumber: 2.8,
            kCGImagePropertyExifExposureTime: 0.004, kCGImagePropertyExifISOSpeedRatings: [400],
            kCGImagePropertyExifExposureBiasValue: -0.3333, kCGImagePropertyExifMeteringMode: 5,
            kCGImagePropertyExifWhiteBalance: 0, kCGImagePropertyExifFlash: 16,
            kCGImagePropertyExifDateTimeOriginal: "2026:09:30 14:05:09",
        ] as [CFString: Any],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S",
            kCGImagePropertyGPSLongitude: 70.25, kCGImagePropertyGPSLongitudeRef: "W",
            kCGImagePropertyGPSAltitude: 12.0, kCGImagePropertyGPSAltitudeRef: 1,
        ] as [CFString: Any],
    ]

    @Test func readsEveryField() {
        let info = ExifReader.parse(properties)
        #expect(info.camera == "Canon EOS R5")
        #expect(info.lens == "RF24-70mm F2.8 L IS USM")
        #expect(info.focalLength == "35 mm")
        #expect(info.aperture == "f/2.8")
        #expect(info.shutter == "1/250 s")
        #expect(info.iso == "ISO 400")
        #expect(info.exposureCompensation == "−⅓ EV")
        #expect(info.metering == "Multi-segment")
        #expect(info.whiteBalance == "Auto")
        #expect(info.flash == "Did not fire")
        #expect(info.dimensions == "6000 × 4000")
        #expect(info.captureTime != nil)
        #expect(info.gps?.latitude == -33.5)
        #expect(info.gps?.longitude == -70.25)
        #expect(info.gps?.altitude == -12)
        #expect(info.gps?.mapsURL?.absoluteString.contains("ll=-33.5,-70.25") == true)
    }

    @Test func missingValuesAreLeftOut() {
        let info = ExifReader.parse([kCGImagePropertyPixelWidth: 100, kCGImagePropertyPixelHeight: 50])
        #expect(info.fields.map(\.label) == ["Dimensions"])
        #expect(info.gps == nil)
    }

    @Test func fieldsKeepAFixedOrder() {
        let labels = ExifReader.parse(properties).fields.map(\.label)
        #expect(labels == ["Camera", "Lens", "Focal length", "Aperture", "Shutter", "ISO", "Exposure bias", "White balance",
                           "Metering", "Flash", "Taken", "Dimensions", "GPS"])
    }

    @Test func parseHonorsOffsetTimeOriginal() throws {
        let withOffset: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:09:30 14:05:09",
                kCGImagePropertyExifSubsecTimeOriginal: "25",
                kCGImagePropertyExifOffsetTimeOriginal: "+02:00",
            ] as [CFString: Any],
        ]
        let parsed = ExifReader.parse(withOffset)
        let actual = try #require(parsed.captureTime)
        #expect(parsed.captureTimeZone == TimeZone(secondsFromGMT: 2 * 3600))
        let expected = try #require(CaptureTime.parse(
            dateTimeOriginal: "2026:09:30 14:05:09",
            subseconds: "25",
            offset: "+02:00"
        ))
        #expect(abs(actual.timeIntervalSince(expected)) < 1e-6)

        let withoutOffset = ExifReader.parse(properties)
        #expect(withoutOffset.captureTimeZone == nil)
    }

    @Test func captureTimeShowsOriginalAndLocalWhenOffsetDiffers() throws {
        let locale = Locale(identifier: "en_GB")
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let tokyo = try #require(TimeZone(secondsFromGMT: 9 * 3600))
        let kolkata = try #require(TimeZone(secondsFromGMT: 5 * 3600 + 1800))
        let newYork = try #require(TimeZone(secondsFromGMT: -5 * 3600))
        let utc = try #require(TimeZone(secondsFromGMT: 0))

        // 1. Nil originalTimeZone formats in localTimeZone without offset or "(… local)".
        let sameDay = try #require(CaptureTime.parse(dateTimeOriginal: "2026:10:01 18:30:00", offset: "+09:00"))
        let noOffset = ExifFormat.captureTime(sameDay, originalTimeZone: nil, localTimeZone: berlin, locale: locale)
        #expect(!noOffset.contains("local"))
        #expect(!noOffset.contains("+"))
        #expect(noOffset.contains("11:30:00"))

        // 2. Matching offset (Europe/Berlin is CEST +02:00 in summer) omits offset and "(… local)".
        let summer = try #require(CaptureTime.parse(dateTimeOriginal: "2026:07:15 14:00:00", offset: "+02:00"))
        let summerTZ = try #require(TimeZone(secondsFromGMT: 2 * 3600))
        let matching = ExifFormat.captureTime(summer, originalTimeZone: summerTZ, localTimeZone: berlin, locale: locale)
        #expect(!matching.contains("local"))
        #expect(!matching.contains("+02:00"))
        #expect(matching.contains("14:00:00"))

        // 3. Differing offset on same day includes original time, +09:00, and local time without repeating date.
        let tokyoSameDay = ExifFormat.captureTime(sameDay, originalTimeZone: tokyo, localTimeZone: berlin, locale: locale)
        #expect(tokyoSameDay.contains("18:30:00"))
        #expect(tokyoSameDay.contains("+09:00"))
        #expect(tokyoSameDay.hasSuffix("(11:30 local)"))

        // 4. Differing offset across midnight (different day, same year) includes local month and day.
        let crossDay = try #require(CaptureTime.parse(dateTimeOriginal: "2026:10:01 01:30:00", offset: "+09:00"))
        let tokyoCrossDay = ExifFormat.captureTime(crossDay, originalTimeZone: tokyo, localTimeZone: berlin, locale: locale)
        #expect(tokyoCrossDay.contains("1:30:00"))
        #expect(tokyoCrossDay.contains("+09:00"))
        #expect(tokyoCrossDay.contains("30 Sep"))
        #expect(tokyoCrossDay.contains("18:30 local)"))

        // 5. Differing offset across New Year's (different year) includes local year.
        let crossYear = try #require(CaptureTime.parse(dateTimeOriginal: "2027:01:01 02:15:00", offset: "+09:00"))
        let tokyoCrossYear = ExifFormat.captureTime(crossYear, originalTimeZone: tokyo, localTimeZone: berlin, locale: locale)
        #expect(tokyoCrossYear.contains("2:15:00"))
        #expect(tokyoCrossYear.contains("2026"))
        #expect(tokyoCrossYear.contains("18:15 local)"))

        // 6. Half-hour, negative, and zero offsets format accurately.
        #expect(ExifFormat.captureTime(sameDay, originalTimeZone: kolkata, localTimeZone: berlin, locale: locale).contains("+05:30"))
        #expect(ExifFormat.captureTime(sameDay, originalTimeZone: newYork, localTimeZone: berlin, locale: locale).contains("-05:00"))
        #expect(ExifFormat.captureTime(sameDay, originalTimeZone: utc, localTimeZone: berlin, locale: locale).contains("+00:00"))

        // 7. ExifInfo.fields(localTimeZone:locale:) wires captureTimeZone into Taken.
        var info = ExifInfo()
        info.captureTime = sameDay
        info.captureTimeZone = tokyo
        let taken = try #require(info.fields(localTimeZone: berlin, locale: locale).first(where: { $0.label == "Taken" })?.value)
        #expect(taken == tokyoSameDay)
    }

    @Test func parseColorSpaceFromProfileAndExif() {
        let withProfile: [CFString: Any] = [
            kCGImagePropertyProfileName: "Display P3",
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifColorSpace: 0xFFFF] as [CFString: Any],
        ]
        let profileInfo = ExifReader.parse(withProfile)
        #expect(profileInfo.colorSpace == "Display P3")
        #expect(profileInfo.fields == [ExifInfo.Field("Color space", "Display P3")])

        let withExifOnly: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifColorSpace: 1] as [CFString: Any],
        ]
        #expect(ExifReader.parse(withExifOnly).colorSpace == "sRGB")
    }
}

@Suite struct ExifCacheTests {
    @Test func remembersAFileWithNoExif() {
        let cache = ExifCache()
        let url = URL(fileURLWithPath: "/nonexistent/none.jpg")
        #expect(cache.cached(url) == nil)
        #expect(cache.info(for: url) == nil)
        #expect(cache.cached(url) == .absent)   // read once, nothing there
    }

    @Test func staysWithinCapacity() {
        let cache = ExifCache(capacity: 10)
        for i in 0..<25 { _ = cache.info(for: URL(fileURLWithPath: "/nonexistent/\(i).jpg")) }
        let kept = (0..<25).filter { cache.cached(URL(fileURLWithPath: "/nonexistent/\($0).jpg")) != nil }
        #expect(kept.count <= 10)
        #expect(kept.contains(24))
    }

    @Test func readsAndCachesExifFromAJPEGOnDisk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-exif-test-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Sony",
                kCGImagePropertyTIFFModel: "ILCE-7RM5",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "FE 35mm F1.4 GM",
                kCGImagePropertyExifFocalLength: 35.0,
                kCGImagePropertyExifFNumber: 1.4,
                kCGImagePropertyExifExposureTime: 1.0 / 500,
                kCGImagePropertyExifISOSpeedRatings: [100],
                kCGImagePropertyExifDateTimeOriginal: "2026:10:01 12:34:56",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 47.82,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 13.05,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let direct = try #require(ExifReader.read(from: url))
        #expect(direct.camera == "Sony ILCE-7RM5")
        #expect(direct.lens == "FE 35mm F1.4 GM")
        #expect(direct.focalLength == "35 mm")
        #expect(direct.aperture == "f/1.4")
        #expect(direct.shutter == "1/500 s")
        #expect(direct.iso == "ISO 100")
        #expect(direct.dimensions == "4 × 2")
        #expect(direct.fileSize != nil)
        #expect(direct.captureTime != nil)
        #expect(direct.gps == ExifInfo.GPS(latitude: 47.82, longitude: 13.05, altitude: nil))

        let cache = ExifCache()
        #expect(cache.cached(url) == nil)
        let loaded = try #require(cache.info(for: url))
        #expect(loaded == direct)
        #expect(cache.cached(url) == .info(direct))
    }

    @Test func readFromDiskPreservesOffsetTimeOriginal() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-exif-offset-test-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:10:01 18:30:00",
                kCGImagePropertyExifOffsetTimeOriginal: "+09:00",
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let info = try #require(ExifReader.read(from: url))
        #expect(info.captureTimeZone == TimeZone(secondsFromGMT: 9 * 3600))
    }
}

@Suite struct ExifCompareTests {
    private func info(focal: String? = "50 mm", aperture: String? = "f/2.8", shutter: String? = "1/250", iso: String? = "ISO 100") -> ExifInfo {
        var info = ExifInfo()
        info.focalLength = focal
        info.aperture = aperture
        info.shutter = shutter
        info.iso = iso
        return info
    }

    @Test func equalSettingsMarkNothing() {
        let fields = info().compareFields(against: info())
        #expect(fields.map(\.label) == ["Focal length", "Aperture", "Shutter", "ISO"])
        #expect(fields.allSatisfy { !$0.differs })
    }

    @Test func aDifferingValueIsMarkedOnBothSides() {
        let a = info(shutter: "1/250"), b = info(shutter: "1/500")
        #expect(a.compareFields(against: b).filter(\.differs).map(\.value) == ["1/250"])
        #expect(b.compareFields(against: a).filter(\.differs).map(\.value) == ["1/500"])
    }

    @Test func otherSettingsAppearOnlyWhenTheyDiffer() {
        var a = info(), b = info()
        a.whiteBalance = "Auto"
        b.whiteBalance = "Auto"
        a.exposureCompensation = "+0.7 EV"
        b.exposureCompensation = "0 EV"
        let labels = a.compareFields(against: b).map(\.label)
        #expect(labels.contains("Exposure bias"))
        #expect(!labels.contains("White balance"))
    }

    @Test func aValueOnlyTheOtherPhotoHasIsADifference() {
        let a = info(focal: nil), b = info(focal: "50 mm")
        let field = a.compareFields(against: b).first { $0.label == "Focal length" }
        #expect(field == CompareField(label: "Focal length", value: "none", differs: true))
        // And the photo that has it is marked too.
        #expect(b.compareFields(against: a).first { $0.label == "Focal length" }?.differs == true)
    }

    @Test func timeSizeAndPlaceAreNeverSettings() {
        var a = info(), b = info()
        a.captureTime = .distantPast
        b.captureTime = .now
        a.dimensions = "6000 × 4000"
        b.dimensions = "4000 × 3000"
        a.fileSize = "20 MB"
        b.fileSize = "30 MB"
        a.gps = ExifInfo.GPS(latitude: 47.82, longitude: 13.05, altitude: 420)
        b.gps = ExifInfo.GPS(latitude: 35.68, longitude: 139.77, altitude: 40)
        let fields = a.compareFields(against: b)
        #expect(fields.count == 4)
        #expect(fields.allSatisfy { !$0.differs })
    }

    @Test func withoutTheOtherPhotoNothingIsMarked() {
        let fields = info().compareFields(against: nil)
        #expect(fields.map(\.label) == ["Focal length", "Aperture", "Shutter", "ISO"])
        #expect(fields.allSatisfy { !$0.differs })
    }
}
