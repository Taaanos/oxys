import Containers
import Foundation
import Testing
@testable import Metadata

// MARK: - Deterministic PRNG (SplitMix64)

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func double01() -> Double {
        Double(next() & 0x001F_FFFF_FFFF_FFFF) / Double(0x0020_0000_0000_0000)
    }

    mutating func bool(probability num: Int = 1, outOf den: Int = 2) -> Bool {
        Int(next() % UInt64(den)) < num
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[Int(next() % UInt64(items.count))]
    }
}

private func hex(_ seed: UInt64) -> String { "0x" + String(seed, radix: 16, uppercase: true) }

// MARK: - Synthetic MakerNote / EXIF Builder

private func buildRandomBrandTIFF(rng: inout SeededRNG, make forcedMake: String? = nil, validAF: Bool = false) -> Data {
    let fixture = TIFFFixture(bigEndian: rng.bool())
    let make = forcedMake ?? rng.pick(["SONY", "Canon", "NIKON CORPORATION", "FUJIFILM", "Leica Camera AG"])
    let orient = rng.int(in: 1...8)
    let dateStr = String(format: "2026:%02d:%02d %02d:%02d:%02d",
                         rng.int(in: 1...12), rng.int(in: 1...28),
                         rng.int(in: 0...23), rng.int(in: 0...59), rng.int(in: 0...59))

    let exif: [TIFFFixture.Entry] = [
        fixture.ascii(0x9003, dateStr),
        fixture.longs(0xA002, [6000]),
        fixture.longs(0xA003, [4000]),
        fixture.ascii(0xA434, "FE 35mm F1.4 GM"),
        fixture.rationals(0x920A, [(rng.int(in: 14...600), max(1, rng.int(in: 1...10)))]),
    ]

    let afX = validAF ? rng.int(in: 1...6000) : rng.int(in: 0...6000)
    let afY = validAF ? rng.int(in: 1...4000) : rng.int(in: 0...4000)
    let afMode = rng.int(in: 0...10)
    let sonyModel = validAF ? "ILCE-7RM5" : rng.pick(["ILCE-7RM5", "ILCE-7CM2", "ZV-1", "DSC-RX100M3", "DSC-RX100M7", "SLT-A99"])
    let fw = rng.int(in: 0...800)
    let fh = rng.int(in: 0...800)
    let valid = rng.pick([0, 1, 257])
    let sonyFocusMode = validAF ? UInt8(2) : UInt8(rng.pick([0, 2, 3, 4, 6]))
    let sonyAreaMode = UInt8(rng.pick([0, 1, 3, 11, 12, 13]))
    let sonyTracking = UInt8(rng.pick([0, 1, 2]))
    let nikonSub = TIFFFixture(bigEndian: rng.bool())
    let nikonVer = rng.pick(["0101", "0300", "0301", "0400", "0401", "0402"])
    let nikonCropped = validAF ? false : rng.bool()
    let nikonCropW = 3984, nikonCropH = 2656
    let nikonAFBlob: [UInt8] = {
        let base = nikonVer.hasPrefix("01") ? 0x10 : (nikonVer.hasPrefix("04") ? 0x3E : 0x2A)
        var b = [UInt8](repeating: 0, count: base + 16)
        b.replaceSubrange(0..<4, with: Array(nikonVer.utf8))
        if !nikonVer.hasPrefix("01") { b[7] = 1 }
        for (i, val) in [6000, 4000, afX, afY, 240, 200].enumerated() {
            b.replaceSubrange((base + 2 * i)..<(base + 2 * i + 2), with: nikonSub.u16(val))
        }
        return b
    }()

    return fixture.file(make: make, orientation: orient, exif: exif, ifd0Extra: [fixture.ascii(0x0110, sonyModel)]) { position in
        switch make {
        case "SONY":
            // Sony maker note IFD with FocusMode (0x201B), AFAreaModeSetting (0x201C), AFTracking (0x2021),
            // FocusLocation (0x2027), and FocusFrameSize (0x2037).
            let entries = [
                TIFFFixture.Entry(tag: 0x201B, type: 1, count: 1, data: [sonyFocusMode]),
                TIFFFixture.Entry(tag: 0x201C, type: 1, count: 1, data: [sonyAreaMode]),
                TIFFFixture.Entry(tag: 0x2021, type: 1, count: 1, data: [sonyTracking]),
                fixture.shorts(0x2027, [6000, 4000, afX, afY]),
                fixture.blob(0x2037, fixture.u16(fw) + fixture.u16(fh) + fixture.u16(valid)),
                fixture.shorts(0xB029, [afMode]),
            ]
            return fixture.ifd(entries, origin: position, base: 0).bytes
        case "Canon":
            let entries = [
                fixture.ascii(0x0095, "RF50mm F1.2 L USM"),
                fixture.shorts(0x0026, [28, 2, 1, 1, 6000, 4000, 6000, 4000, 200, 200, afX - 3000, 2000 - afY, 1, 1], signed: true),
            ]
            return fixture.ifd(entries, origin: position, base: 0).bytes
        case "NIKON CORPORATION":
            // Nikon Type 3 maker note has 10-byte "Nikon\0\2\x10\0\0" prefix followed by an embedded TIFF header.
            var entries = [
                nikonSub.rationals(0x0084, [(24, 1), (70, 1), (28, 10), (28, 10)]),
                nikonSub.blob(0x00B7, nikonAFBlob),
            ]
            if nikonCropped {
                entries.append(nikonSub.shorts(0x001B, [1, 6000, 4000, nikonCropW, nikonCropH, 0, 0]))
                entries.append(nikonSub.shorts(0x0045, [0, 0, nikonCropW, nikonCropH]))
            }
            let inner = nikonSub.header + nikonSub.ifd(entries, origin: 8, base: 0).bytes
            return Array("Nikon\0".utf8) + [2, 0x10, 0, 0] + inner
        case "FUJIFILM":
            // Fujifilm maker note: "FUJIFILM" + LE u32(12) + IFD relative to maker note start.
            let sub = TIFFFixture(bigEndian: false)
            let inner = sub.ifd([
                sub.shorts(0x1023, [afX, afY]),
            ], origin: 12, base: 0).bytes
            return Array("FUJIFILM".utf8) + sub.u32(12) + inner
        default:
            return fixture.ifd([fixture.shorts(0x0001, [1, 2, 3])], origin: position, base: 0).bytes
        }
    }
}

// MARK: - Suite: Metadata Fuzzing & Property Tests

@Suite struct MetadataFuzzTests {
    @Test(arguments: [UInt64(0x7001), 0x7002, 0x7003, 0x7004, 0x7005, 0x7006])
    func mutatedMetadataNeverTrapsAndPreservesInvariants(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)

        for brand in ["SONY", "Canon", "NIKON CORPORATION", "FUJIFILM"] {
            let unmutated = buildRandomBrandTIFF(rng: &rng, make: brand, validAF: true)
            let note = try #require(MakerNoteReader.read(from: unmutated), "seed=\(hex(seed)) brand=\(brand): nil MakerNoteInfo")
            #expect(note.af != nil, "seed=\(hex(seed)) brand=\(brand): nil AFDetection")
            let transplanted = try #require(
                ExifTransplant.segment(fromRAW: unmutated, previewWidth: 1600, previewHeight: 1200, orientation: .up),
                "seed=\(hex(seed)) brand=\(brand): nil ExifTransplant"
            )
            #expect(transplanted.makerNote == .copied, "seed=\(hex(seed)) brand=\(brand): makerNote not copied")
        }

        var makerNoteHits = 0
        var afHits = 0
        var transplantHits = 0
        var app1TransplantHits = 0
        var dateTimeHits = 0

        for i in 0..<300 {
            var bytes: [UInt8]
            if rng.bool(probability: 4, outOf: 5) {
                bytes = [UInt8](buildRandomBrandTIFF(rng: &rng))
            } else {
                let len = rng.int(in: 0...256)
                bytes = (0..<len).map { _ in UInt8(rng.int(in: 0...255)) }
            }

            // Apply 1..3 structural mutations (including zero denominators, cyclic IFDs, huge counts, truncation).
            for _ in 0..<rng.int(in: 1...3) where !bytes.isEmpty {
                switch rng.int(in: 0...4) {
                case 0:
                    let cut = rng.int(in: 0...(bytes.count - 1))
                    bytes = Array(bytes.prefix(cut))
                case 1:
                    for _ in 0..<rng.int(in: 1...10) {
                        bytes[rng.int(in: 0...(bytes.count - 1))] = UInt8(rng.int(in: 0...255))
                    }
                case 2:
                    let pos = rng.int(in: 0...max(0, bytes.count - 4))
                    let poison: [UInt8] = rng.pick([[0, 0, 0, 0], [0xFF, 0xFF, 0xFF, 0xFF],
                                                    [0x7F, 0xFF, 0xFF, 0xFF], [8, 0, 0, 0], [0, 0, 0, 8]])
                    for (k, b) in poison.enumerated() where pos + k < bytes.count { bytes[pos + k] = b }
                case 3:
                    // Zero out a rational denominator or count region
                    let start = rng.int(in: 0...(bytes.count - 1))
                    let len = min(bytes.count - start, rng.int(in: 2...8))
                    for k in start..<(start + len) { bytes[k] = 0 }
                default:
                    let start = rng.int(in: 0...(bytes.count - 1))
                    let len = min(bytes.count - start, rng.int(in: 1...16))
                    bytes.removeSubrange(start..<(start + len))
                }
            }

            let data = Data(bytes)

            // 1. MakerNoteReader: never traps/loops; any decoded AF points must have finite coordinates.
            if let note = MakerNoteReader.read(from: data) {
                makerNoteHits += 1
                if let af = note.af {
                    afHits += 1
                    #expect(!af.points.isEmpty, "seed=\(hex(seed)) case=\(i): AFDetection had empty points")
                    for pt in af.points {
                        #expect(pt.x.isFinite && pt.y.isFinite,
                                "seed=\(hex(seed)) case=\(i): non-finite AFPoint (\(pt.x), \(pt.y))")
                        if let area = pt.area {
                            #expect(area.width.isFinite && area.height.isFinite,
                                    "seed=\(hex(seed)) case=\(i): non-finite AFAreaSize")
                        }
                    }
                }
            }

            // 2. ExifTransplant from RAW: never traps; any emitted APP1 segment has valid framing.
            let orient = rng.pick(ExifOrientation.allCases)
            if let transplanted = ExifTransplant.segment(fromRAW: data, previewWidth: 1600, previewHeight: 1200,
                                                         orientation: orient, removePrivate: rng.bool()) {
                transplantHits += 1
                let seg = transplanted.segment
                #expect(seg.count >= 10 && seg[seg.startIndex] == 0xFF && seg[seg.startIndex + 1] == 0xE1,
                        "seed=\(hex(seed)) case=\(i): invalid APP1 prefix")
                let declaredLen = (Int(seg[seg.startIndex + 2]) << 8) | Int(seg[seg.startIndex + 3])
                #expect(declaredLen == seg.count - 2,
                        "seed=\(hex(seed)) case=\(i): APP1 length field \(declaredLen) != \(seg.count - 2)")
            }

            // 3. ExifTransplant from APP1 Exif segment wrapper: never traps.
            let app1 = Data([0xFF, 0xE1, UInt8(((data.count + 8) >> 8) & 0xFF), UInt8((data.count + 8) & 0xFF)])
                + Data("Exif\0\0".utf8) + data
            if ExifTransplant.segment(fromExifSegment: app1, previewWidth: 1600, previewHeight: 1200, orientation: orient) != nil {
                app1TransplantHits += 1
            }

            // 4. CaptureTime string extraction: never traps.
            if CaptureTime.dateTimeOriginalString(in: data) != nil {
                dateTimeHits += 1
            }
        }

        #expect(makerNoteHits > 0, "seed=\(hex(seed)): MakerNoteReader.read never succeeded")
        #expect(afHits > 0, "seed=\(hex(seed)): MakerNoteReader never decoded AF")
        #expect(transplantHits > 0, "seed=\(hex(seed)): ExifTransplant.segment(fromRAW:) never succeeded")
        #expect(app1TransplantHits > 0, "seed=\(hex(seed)): ExifTransplant.segment(fromExifSegment:) never succeeded")
        #expect(dateTimeHits > 0, "seed=\(hex(seed)): CaptureTime.dateTimeOriginalString never succeeded")
    }

    @Test(arguments: [UInt64(0x8001), 0x8002, 0x8003, 0x8004])
    func afPointUprightGroupAndBoundsProperties(seed: UInt64) {
        var rng = SeededRNG(seed: seed)
        let eps = 1e-12

        for step in 0..<200 {
            let x = rng.double01()
            let y = rng.double01()
            let w = rng.double01() * 0.25
            let h = rng.double01() * 0.25
            let pt = AFPoint(x: x, y: y, area: AFAreaSize(width: w, height: h))

            // Every orientation keeps coordinates inside [0, 1] and preserves area dimensions (possibly swapped).
            for o in ExifOrientation.allCases {
                let u = pt.upright(orientation: o)
                #expect(u.x >= -eps && u.x <= 1 + eps && u.y >= -eps && u.y <= 1 + eps,
                        "seed=\(hex(seed)) step=\(step) orient=\(o): out of [0,1]")
                if o.swapsAxes {
                    #expect(u.area?.width == h && u.area?.height == w)
                } else {
                    #expect(u.area?.width == w && u.area?.height == h)
                }
            }

            // 4x 90-degree rotations (.right) return to identity.
            let rot4 = pt.upright(orientation: .right).upright(orientation: .right)
                .upright(orientation: .right).upright(orientation: .right)
            #expect(abs(rot4.x - x) < eps && abs(rot4.y - y) < eps,
                    "seed=\(hex(seed)) step=\(step): 4x .right != identity")

            // .right followed by .left is identity.
            let rl = pt.upright(orientation: .right).upright(orientation: .left)
            #expect(abs(rl.x - x) < eps && abs(rl.y - y) < eps,
                    "seed=\(hex(seed)) step=\(step): .right + .left != identity")

            // Involutions: .up, .upMirrored, .down, .downMirrored, .leftMirrored, .rightMirrored are self-inverse.
            for inv in [ExifOrientation.up, .upMirrored, .down, .downMirrored, .leftMirrored, .rightMirrored] {
                let twice = pt.upright(orientation: inv).upright(orientation: inv)
                #expect(abs(twice.x - x) < eps && abs(twice.y - y) < eps,
                        "seed=\(hex(seed)) step=\(step): \(inv) not self-inverse")
            }
        }
    }

    @Test(arguments: [UInt64(0x9001), 0x9002, 0x9003, 0x9004])
    func captureTimeParseOffsetAndSubsecondInvariants(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)

        for step in 0..<200 {
            let year = rng.int(in: 2000...2035)
            let month = rng.int(in: 1...12)
            let day = rng.int(in: 1...28)
            let hour = rng.int(in: 0...23)
            let minute = rng.int(in: 0...59)
            let second = rng.int(in: 0...58)
            let offHours = rng.int(in: -11...11)
            let offMins = rng.pick([0, 30])
            let sign = offHours >= 0 ? "+" : "-"
            let offsetStr = String(format: "%@%02d:%02d", sign, abs(offHours), offMins)
            let offsetSeconds = (offHours >= 0 ? 1 : -1) * (abs(offHours) * 3600 + offMins * 60)

            let base = String(format: "%04d:%02d:%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
            let nextSec = String(format: "%04d:%02d:%02d %02d:%02d:%02d", year, month, day, hour, minute, second + 1)

            let dUTC = try #require(CaptureTime.parse(dateTimeOriginal: base, offset: "+00:00"))
            let dOff = try #require(CaptureTime.parse(dateTimeOriginal: base, offset: offsetStr))
            let dNext = try #require(CaptureTime.parse(dateTimeOriginal: nextSec, offset: "+00:00"))
            let dSub = try #require(CaptureTime.parse(dateTimeOriginal: base, subseconds: "50", offset: "+00:00"))

            // Same wall clock at +offset is `offsetSeconds` earlier in UTC epoch.
            #expect(abs(dUTC.timeIntervalSince(dOff) - Double(offsetSeconds)) < 1e-6,
                    "seed=\(hex(seed)) step=\(step): offset arithmetic mismatch for \(offsetStr)")
            #expect(abs(dNext.timeIntervalSince(dUTC) - 1.0) < 1e-6,
                    "seed=\(hex(seed)) step=\(step): +1s mismatch")
            #expect(abs(dSub.timeIntervalSince(dUTC) - 0.5) < 1e-6,
                    "seed=\(hex(seed)) step=\(step): subsecond 0.5s mismatch")
        }
    }

    /// Independent privacy differential oracle (V-22): populates randomized multi-brand RAWs with GPS IFD,
    /// camera owner name, body/lens serial numbers, image unique ID, and maker notes, then verifies that
    /// `removePrivate: true` strips every private tag and leaves non-private EXIF intact.
    @Test(arguments: [UInt64(0x9501), 0x9502, 0x9503, 0x9504, 0x9505, 0x9506])
    func exifTransplantRemovePrivateStripsAllSensitiveTags(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let privateExifTags: Set<UInt16> = [0xA420, 0xA430, 0xA431, 0xA435, 0x927C] // ImageUniqueID, Owner, BodySN, LensSN, MakerNote
        let privateIFD0Tags: Set<UInt16> = [0x8825] // GPSInfoIFDPointer

        for step in 0..<40 {
            let bigEndian = rng.bool()
            let fixture = TIFFFixture(bigEndian: bigEndian)
            let make = rng.pick(["SONY", "Canon", "NIKON CORPORATION", "FUJIFILM"])
            let model = "Model-\(rng.int(in: 1...999))"
            let dateStr = "2026:10:01 12:00:00"
            let orient = rng.pick(ExifOrientation.allCases)
            let w = rng.int(in: 800...6000)
            let h = rng.int(in: 600...4000)

            // Build a small GPS IFD placed inside IFD0 extra via a synthetic RAW with GPS + all private EXIF tags.
            let owner = "Photographer_\(rng.int(in: 1...999))"
            let bodySN = "BODY\(rng.int(in: 10000...99999))"
            let lensSN = "LENS\(rng.int(in: 10000...99999))"
            let uniqueID = "UID\(rng.int(in: 10000...99999))"
            let exifEntries: [TIFFFixture.Entry] = [
                fixture.ascii(0x9003, dateStr),
                fixture.ascii(0xA420, uniqueID),
                fixture.ascii(0xA430, owner),
                fixture.ascii(0xA431, bodySN),
                fixture.ascii(0xA435, lensSN),
                fixture.ascii(0xA434, "35mm f/1.4"),
            ]
            // Build base TIFF with Model, Exif IFD (including brand-valid MakerNote), and GPS IFD (tag 0x8825).
            func ifd0Entries(exifAt: Int, gpsAt: Int) -> [TIFFFixture.Entry] {
                [
                    fixture.ascii(0x010F, make),
                    fixture.ascii(0x0110, model),
                    fixture.shorts(0x0112, [Int(orient.rawValue)]),
                    fixture.longs(0x8769, [exifAt]),
                    fixture.longs(0x8825, [gpsAt]),
                ]
            }
            func makeNote(at position: Int) -> [UInt8] {
                switch make {
                case "NIKON CORPORATION":
                    let inner = fixture.header + fixture.ifd([fixture.ascii(0x0095, "PRIVATE_NOTE_SN")], origin: 8, base: 0).bytes
                    return Array("Nikon\0".utf8) + [2, 0x10, 0, 0] + inner
                case "FUJIFILM":
                    let le = TIFFFixture(bigEndian: false)
                    let inner = le.ifd([le.ascii(0x0095, "PRIVATE_NOTE_SN")], origin: 12, base: 0).bytes
                    return Array("FUJIFILM".utf8) + le.u32(12) + inner
                default:
                    return fixture.ifd([fixture.ascii(0x0095, "PRIVATE_NOTE_SN")], origin: position, base: 0).bytes
                }
            }
            let gpsEntries: [TIFFFixture.Entry] = [
                fixture.ascii(0x0001, "N"),
                fixture.rationals(0x0002, [(47, 1), (49, 1), (18, 1)]),
            ]
            let ifd0Size = fixture.ifd(ifd0Entries(exifAt: 0, gpsAt: 0), origin: 8, base: 0).bytes.count
            let exifOrigin = 8 + ifd0Size
            let probeExif = exifEntries + [fixture.blob(0x927C, makeNote(at: 0))]
            let notePos = fixture.ifd(probeExif, origin: exifOrigin, base: 0).blobs[0x927C] ?? 0
            let exifBytes = fixture.ifd(exifEntries + [fixture.blob(0x927C, makeNote(at: notePos))],
                                        origin: exifOrigin, base: 0).bytes
            let gpsOrigin = exifOrigin + exifBytes.count
            let gpsBytes = fixture.ifd(gpsEntries, origin: gpsOrigin, base: 0).bytes
            let base = Data(fixture.header
                            + fixture.ifd(ifd0Entries(exifAt: exifOrigin, gpsAt: gpsOrigin), origin: 8, base: 0).bytes
                            + exifBytes + gpsBytes)

            let kept = try #require(ExifTransplant.segment(fromRAW: base, previewWidth: w, previewHeight: h,
                                                           orientation: orient, removePrivate: false),
                                    "seed=\(hex(seed)) step=\(step): transplant(removePrivate: false) returned nil")
            let stripped = try #require(ExifTransplant.segment(fromRAW: base, previewWidth: w, previewHeight: h,
                                                               orientation: orient, removePrivate: true),
                                        "seed=\(hex(seed)) step=\(step): transplant(removePrivate: true) returned nil")

            #expect(kept.makerNote == .copied,
                    "seed=\(hex(seed)) step=\(step): removePrivate: false did not copy makerNote for \(make)")
            let keptIFD0 = try #require(TIFFDirectory.firstDirectory(in: Data(kept.segment.dropFirst(10)), at: 0),
                                        "seed=\(hex(seed)) step=\(step): kept APP1 has unreadable IFD0")
            #expect(keptIFD0.entry(0x8825) != nil,
                    "seed=\(hex(seed)) step=\(step): GPS IFD pointer missing when removePrivate: false")
            #expect(stripped.makerNote == .absent,
                    "seed=\(hex(seed)) step=\(step): removePrivate did not report .absent makerNote")

            // Byte-level leak check: none of the secret strings may appear anywhere in the stripped APP1 segment!
            for secret in [owner, bodySN, lensSN, uniqueID, "PRIVATE_NOTE_SN"] {
                #expect(stripped.segment.range(of: Data(secret.utf8)) == nil,
                        "seed=\(hex(seed)) step=\(step): leaked private string \(secret)!")
                #expect(kept.segment.range(of: Data(secret.utf8)) != nil,
                        "seed=\(hex(seed)) step=\(step): control check failed for \(secret)")
            }

            // Structural TIFF directory check on the stripped APP1 payload (after 4-byte APP1 header + 6-byte "Exif\0\0").
            let tiffData = Data(stripped.segment.dropFirst(10))
            let ifd0 = try #require(TIFFDirectory.firstDirectory(in: tiffData, at: 0),
                                    "seed=\(hex(seed)) step=\(step): stripped APP1 has unreadable IFD0")
            #expect(ifd0.string(0x010F) == make, "seed=\(hex(seed)) step=\(step): Make lost")
            #expect(ifd0.string(0x0110) == model, "seed=\(hex(seed)) step=\(step): Model lost")
            #expect(ifd0.integers(0x0112).first == Int(orient.rawValue), "seed=\(hex(seed)) step=\(step): Orientation lost")
            for tag in privateIFD0Tags {
                #expect(ifd0.entry(tag) == nil, "seed=\(hex(seed)) step=\(step): private IFD0 tag 0x\(String(tag, radix: 16)) survived")
            }

            let exifOffset = try #require(ifd0.integers(0x8769).first,
                                          "seed=\(hex(seed)) step=\(step): Exif IFD pointer missing after strip")
            let exifIFD = try #require(TIFFDirectory(reader: ifd0.reader, at: exifOffset, base: 0),
                                       "seed=\(hex(seed)) step=\(step): Exif IFD unreadable after strip")
            #expect(exifIFD.string(0x9003) == dateStr, "seed=\(hex(seed)) step=\(step): DateTimeOriginal lost")
            #expect(exifIFD.integers(0xA002).first == w && exifIFD.integers(0xA003).first == h,
                    "seed=\(hex(seed)) step=\(step): preview dimensions lost")
            for tag in privateExifTags {
                #expect(exifIFD.entry(tag) == nil, "seed=\(hex(seed)) step=\(step): private Exif tag 0x\(String(tag, radix: 16)) survived")
            }
        }
    }

    /// Property test for Compare mode EXIF diffing (V-09): symmetry, reflexivity, and nil-peer safety.
    @Test(arguments: [UInt64(0x9601), 0x9602, 0x9603, 0x9604, 0x9605, 0x9606])
    func exifCompareFieldsAreSymmetricAndReflexive(seed: UInt64) {
        var rng = SeededRNG(seed: seed)

        func randomExif() -> ExifInfo {
            var info = ExifInfo()
            info.camera = rng.pick([nil, "Sony A7R V", "Canon R5", "Fujifilm X-T5"])
            info.lens = rng.pick([nil, "35mm f/1.4", "50mm f/1.2", "24-70mm f/2.8"])
            info.focalLength = rng.pick([nil, "35mm", "50mm", "85mm"])
            info.aperture = rng.pick([nil, "f/1.4", "f/2.8", "f/8"])
            info.shutter = rng.pick([nil, "1/1000", "1/250", "1/60"])
            info.iso = rng.pick([nil, "ISO 100", "ISO 800", "ISO 3200"])
            info.exposureCompensation = rng.pick([nil, "+0.3 EV", "-1.0 EV", "0 EV"])
            info.whiteBalance = rng.pick([nil, "Auto", "Daylight", "Cloudy"])
            info.metering = rng.pick([nil, "Pattern", "Spot", "Center"])
            info.flash = rng.pick([nil, "Off", "Fired"])
            return info
        }

        let coreLabels: Set<String> = ["Focal length", "Aperture", "Shutter", "ISO"]
        var fullCoreSteps = 0
        var diffSteps = 0

        for step in 0..<200 {
            let a = randomExif()
            let b = randomExif()

            // 1. Reflexivity: comparing against self never marks anything as differing and includes all populated core fields.
            let selfFields = a.compareFields(against: a)
            let expectedCoreCount = [a.focalLength, a.aperture, a.shutter, a.iso].compactMap { $0 }.count
            if expectedCoreCount == 4 { fullCoreSteps += 1 }
            #expect(selfFields.count == expectedCoreCount,
                    "seed=\(hex(seed)) step=\(step): compareFields(against: self) count \(selfFields.count) != \(expectedCoreCount)")
            #expect(selfFields.allSatisfy { !$0.differs },
                    "seed=\(hex(seed)) step=\(step): compareFields(against: self) marked a difference")
            #expect(selfFields.allSatisfy { coreLabels.contains($0.label) },
                    "seed=\(hex(seed)) step=\(step): compareFields(against: self) included non-core field")

            // 2. Nil peer (still loading): nothing marked differing.
            let nilFields = a.compareFields(against: nil)
            #expect(nilFields.count == expectedCoreCount,
                    "seed=\(hex(seed)) step=\(step): compareFields(against: nil) count \(nilFields.count) != \(expectedCoreCount)")
            #expect(nilFields.allSatisfy { !$0.differs && coreLabels.contains($0.label) },
                    "seed=\(hex(seed)) step=\(step): compareFields(against: nil) marked a difference")

            // 3. Oracle completeness and symmetry: every differing core/extra field is flagged on both sides.
            let oraclePairs: [(String, String?, String?)] = [
                ("Focal length", a.focalLength, b.focalLength),
                ("Aperture", a.aperture, b.aperture),
                ("Shutter", a.shutter, b.shutter),
                ("ISO", a.iso, b.iso),
                ("Exposure bias", a.exposureCompensation, b.exposureCompensation),
                ("White balance", a.whiteBalance, b.whiteBalance),
                ("Metering", a.metering, b.metering),
                ("Flash", a.flash, b.flash),
                ("Lens", a.lens, b.lens),
                ("Camera", a.camera, b.camera),
            ]
            let expectedDiff = Set(oraclePairs.compactMap { label, av, bv in av != bv ? label : nil })
            let abDiff = Set(a.compareFields(against: b).filter(\.differs).map(\.label))
            let baDiff = Set(b.compareFields(against: a).filter(\.differs).map(\.label))
            #expect(abDiff == expectedDiff,
                    "seed=\(hex(seed)) step=\(step): EXIF diff oracle mismatch (\(abDiff) != \(expectedDiff))")
            #expect(abDiff == baDiff,
                    "seed=\(hex(seed)) step=\(step): EXIF diff not symmetric (\(abDiff) != \(baDiff))")
            if !expectedDiff.isEmpty {
                #expect(!abDiff.isEmpty)
                diffSteps += 1
            }
        }

        #expect(fullCoreSteps > 0, "seed=\(hex(seed)): never saw all 4 core fields populated")
        #expect(diffSteps > 0, "seed=\(hex(seed)): never observed differing EXIF pairs")
    }

    @Test(arguments: [UInt64(0x9801), 0x9802, 0x9803, 0x9804])
    func sonyAFDecodingInvariants(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let exemptDSCs = ["DSC-RX100M7", "DSC-RX10M4", "DSC-HX99"]
        let excludedDSCs = ["DSC-RX100M3", "DSC-RX10M2", "DSC-W800"]
        let models: [String?] = [nil, "ILCE-7RM5", "ILCE-7CM2", "ZV-1", "SLT-A99"] + exemptDSCs + excludedDSCs
        let eps = 1e-9

        for step in 0..<200 {
            let fixture = TIFFFixture(bigEndian: rng.bool())
            let model = rng.pick(models)
            let orient = rng.pick(ExifOrientation.allCases)
            let frameW = rng.int(in: 1200...9504)
            let frameH = rng.int(in: 800...6336)
            let x = rng.int(in: 0...frameW)
            let y = rng.int(in: 0...frameH)
            let focusMode = rng.pick([UInt8(0), 2, 3, 4, 6, 99])
            let areaMode = rng.pick([UInt8(0), 1, 3, 11, 12, 13, 99])
            let tracking = rng.pick([UInt8(0), 1, 2, 99])
            let valid = rng.pick([0, 1, 257])
            let fw = rng.int(in: 0...(frameW + 200))
            let fh = rng.int(in: 0...(frameH + 200))
            let asShorts = rng.bool()

            let ifd0Extra = model.map { [fixture.ascii(0x0110, $0)] } ?? []
            let data = fixture.file(make: "SONY", orientation: Int(orient.rawValue), ifd0Extra: ifd0Extra) { pos in
                var entries: [TIFFFixture.Entry] = [
                    TIFFFixture.Entry(tag: 0x201B, type: 1, count: 1, data: [focusMode]),
                    TIFFFixture.Entry(tag: 0x201C, type: 1, count: 1, data: [areaMode]),
                    TIFFFixture.Entry(tag: 0x2021, type: 1, count: 1, data: [tracking]),
                    fixture.shorts(0x2027, [frameW, frameH, x, y]),
                ]
                if asShorts {
                    entries.append(fixture.shorts(0x2037, [fw, fh, valid]))
                } else {
                    entries.append(fixture.blob(0x2037, fixture.u16(fw) + fixture.u16(fh) + fixture.u16(valid)))
                }
                return fixture.ifd(entries, origin: pos, base: 0).bytes
            }

            let info = try #require(MakerNoteReader.read(from: data), "seed=\(hex(seed)) step=\(step): nil MakerNoteInfo")
            let isExcludedDSC = model.map { excludedDSCs.contains($0) } ?? false
            let suppressedManual = focusMode == 0 && !isExcludedDSC

            if suppressedManual {
                #expect(info.af == nil && info.afMode == "Manual focus",
                        "seed=\(hex(seed)) step=\(step): manual focus did not suppress AF on \(String(describing: model))")
            } else {
                let af = try #require(info.af, "seed=\(hex(seed)) step=\(step): expected AFDetection")
                let pt = try #require(af.points.first)
                #expect(abs(pt.x - Double(x) / Double(frameW)) < eps && abs(pt.y - Double(y) / Double(frameH)) < eps,
                        "seed=\(hex(seed)) step=\(step): normalized point mismatch")
                let expectArea = valid != 0 && fw > 0 && fh > 0 && fw <= frameW && fh <= frameH
                if expectArea {
                    let area = try #require(pt.area, "seed=\(hex(seed)) step=\(step): missing valid FocusFrameSize")
                    #expect(abs(area.width - Double(fw) / Double(frameW)) < eps &&
                            abs(area.height - Double(fh) / Double(frameH)) < eps,
                            "seed=\(hex(seed)) step=\(step): area size mismatch")
                } else {
                    #expect(pt.area == nil, "seed=\(hex(seed)) step=\(step): invalid FocusFrameSize kept")
                }

                for up in info.uprightAFPoints {
                    #expect(up.x >= -1e-12 && up.x <= 1 + 1e-12 && up.y >= -1e-12 && up.y <= 1 + 1e-12,
                            "seed=\(hex(seed)) step=\(step): upright point out of [0,1]")
                }
            }
        }
    }

    @Test(arguments: [UInt64(0x9701), 0x9702, 0x9703, 0x9704])
    func nikonZCropRemapInvariants(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let versions = ["0300", "0301", "0400", "0401", "0402"]
        let eps = 1e-9

        for step in 0..<200 {
            let fileFix = TIFFFixture(bigEndian: rng.bool())
            let noteFix = TIFFFixture(bigEndian: rng.bool())
            let version = rng.pick(versions)
            let base = version.hasPrefix("04") ? 0x3E : 0x2A
            let sensorW = rng.int(in: 4000...8256)
            let sensorH = rng.int(in: 2600...5504)
            let cropW = rng.int(in: 1800...(sensorW - 2))
            let cropH = rng.int(in: 1200...(sensorH - 2))
            let cropped = rng.bool()
            let x = rng.int(in: 1...sensorW)
            let y = rng.int(in: 1...sensorH)
            let aw = rng.int(in: 0...400)
            let ah = rng.int(in: 0...400)

            var afBlob = [UInt8](repeating: 0, count: base + 16)
            afBlob.replaceSubrange(0..<4, with: Array(version.utf8))
            afBlob[7] = 1
            for (i, val) in [sensorW, sensorH, x, y, aw, ah].enumerated() {
                afBlob.replaceSubrange((base + 2 * i)..<(base + 2 * i + 2), with: noteFix.u16(val))
            }

            let data = fileFix.file(make: "NIKON CORPORATION") { _ in
                var entries = [noteFix.blob(0x00B7, afBlob)]
                if cropped {
                    entries.append(noteFix.shorts(0x001B, [1, sensorW, sensorH, cropW, cropH, 0, 0]))
                    entries.append(noteFix.shorts(0x0045, [0, 0, cropW, cropH]))
                }
                let inner = noteFix.header + noteFix.ifd(entries, origin: 8, base: 0).bytes
                return Array("Nikon\0".utf8) + [2, 0x10, 0, 0] + inner
            }

            let info = try #require(MakerNoteReader.read(from: data), "seed=\(hex(seed)) step=\(step): nil MakerNoteInfo")
            if !cropped {
                let p = try #require(info.afPoints.first, "seed=\(hex(seed)) step=\(step): expected uncropped point")
                #expect(info.afFrameWidth == sensorW && info.afFrameHeight == sensorH)
                #expect(abs(p.x - Double(x) / Double(sensorW)) < eps && abs(p.y - Double(y) / Double(sensorH)) < eps)
            } else {
                let dx = (sensorW - cropW) / 2
                let dy = (sensorH - cropH) / 2
                let inside = x >= dx && y >= dy && x - dx < cropW && y - dy < cropH
                if inside {
                    let p = try #require(info.afPoints.first, "seed=\(hex(seed)) step=\(step): expected remapped crop point")
                    #expect(info.afFrameWidth == cropW && info.afFrameHeight == cropH)
                    #expect(abs(p.x - Double(x - dx) / Double(cropW)) < eps &&
                            abs(p.y - Double(y - dy) / Double(cropH)) < eps,
                            "seed=\(hex(seed)) step=\(step): crop shift mismatch")
                    if aw > 0 && ah > 0 {
                        let area = try #require(p.area)
                        #expect(abs(area.width - min(Double(aw) / Double(cropW), 1)) < eps &&
                                abs(area.height - min(Double(ah) / Double(cropH), 1)) < eps)
                    } else {
                        #expect(p.area == nil)
                    }
                } else {
                    #expect(info.af == nil, "seed=\(hex(seed)) step=\(step): out-of-crop point should be nil")
                }
            }
        }
    }

    @Test(arguments: [UInt64(0xC001), 0xC002, 0xC003, 0xC004, 0xC005, 0xC006])
    func captureTimeFormattingInvariants(seed: UInt64) throws {
        var rng = SeededRNG(seed: seed)
        let locale = Locale(identifier: "en_GB")
        let offsets = [-12 * 3600, -5 * 3600, -3 * 3600 - 1800, 0, 1 * 3600, 2 * 3600,
                       5 * 3600 + 1800, 5 * 3600 + 2700, 9 * 3600, 14 * 3600]
        let localZoneIDs = ["UTC", "Europe/Berlin", "America/New_York", "Asia/Tokyo", "Asia/Kolkata", "Pacific/Auckland"]

        for step in 0..<150 {
            let timestamp = Double(rng.int(in: 1_577_836_800...1_893_456_000)) // 2020-01-01 to 2030-01-01
            let date = Date(timeIntervalSince1970: timestamp)
            let originalSeconds = rng.pick(offsets)
            let originalTZ = try #require(TimeZone(secondsFromGMT: originalSeconds))
            let localTZ = try #require(TimeZone(identifier: rng.pick(localZoneIDs)))

            let formatted = ExifFormat.captureTime(date, originalTimeZone: originalTZ, localTimeZone: localTZ, locale: locale)
            let differs = originalTZ.secondsFromGMT(for: date) != localTZ.secondsFromGMT(for: date)

            #expect(!formatted.isEmpty, "seed=\(hex(seed)) step=\(step): empty output")
            if differs {
                let offsetText = ExifFormat.utcOffset(originalSeconds)
                #expect(formatted.contains(" \(offsetText) ("), "seed=\(hex(seed)) step=\(step): missing offset \(offsetText) in \(formatted)")
                #expect(formatted.hasSuffix(" local)"), "seed=\(hex(seed)) step=\(step): missing local suffix in \(formatted)")
            } else {
                #expect(!formatted.contains(" local)"), "seed=\(hex(seed)) step=\(step): unexpected local suffix in \(formatted)")
            }
        }
    }
}
