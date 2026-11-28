import Containers
import Foundation
import Testing
@testable import Metadata

/// Maker-note reading (V-01) on small built files. The corpus check against a reference extractor is `ExifCheck`
/// with PREVIEW_ORACLE; these tests need no camera files.
@Suite struct MakerNoteTests {
    let le = TIFFFixture()
    let be = TIFFFixture(bigEndian: true)

    // MARK: Sony

    private func sonyFile(
        model: String? = nil,
        orientation: Int = 1,
        location: [Int] = [7008, 4672, 3810, 2423],
        header: Bool = true,
        focusMode: UInt8? = nil,
        areaMode: UInt8? = nil,
        tracking: UInt8? = nil,
        frameSize: (width: Int, height: Int, valid: Int, asShorts: Bool)? = nil
    ) -> Data {
        let ifd0Extra = model.map { [le.ascii(0x0110, $0)] } ?? []
        return le.file(make: "SONY", orientation: orientation, exif: [le.ascii(0xA434, "Viltrox 20mm F2.8 FE")], ifd0Extra: ifd0Extra) { position in
            let prefix: [UInt8] = header ? Array("SONY DSC ".utf8) + [0, 0, 0] : []
            var entries: [TIFFFixture.Entry] = [le.shorts(0x2027, location)]
            if let focusMode { entries.append(le.bytes(0x201B, [focusMode])) }
            if let areaMode { entries.append(le.bytes(0x201C, [areaMode])) }
            if let tracking { entries.append(le.bytes(0x2021, [tracking])) }
            if let frameSize {
                if frameSize.asShorts {
                    entries.append(le.shorts(0x2037, [frameSize.width, frameSize.height, frameSize.valid]))
                } else {
                    entries.append(le.blob(0x2037, le.u16(frameSize.width) + le.u16(frameSize.height) + le.u16(frameSize.valid)))
                }
            }
            return prefix + le.ifd(entries, origin: position + prefix.count, base: 0).bytes
        }
    }

    @Test func sonyFocusLocationBecomesAFraction() throws {
        let info = try #require(MakerNoteReader.read(from: sonyFile()))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - 3810.0 / 7008) < 1e-9 && abs(p.y - 2423.0 / 4672) < 1e-9)
        #expect(info.afFrameWidth == 7008 && info.afFrameHeight == 4672)
        #expect(info.lens == "Viltrox 20mm F2.8 FE")
    }

    @Test func sonyNoteWithoutItsHeaderIsRead() throws {
        let info = try #require(MakerNoteReader.read(from: sonyFile(header: false)))
        #expect(info.afPoints.count == 1)
    }

    @Test func sonyZeroSizedFrameGivesNoPoint() throws {
        let info = try #require(MakerNoteReader.read(from: sonyFile(location: [0, 0, 0, 0])))
        #expect(info.afPoints.isEmpty)
        #expect(info.focusAnchor == nil)
    }

    @Test func sonyPointOutsideTheFrameIsRejected() throws {
        let info = try #require(MakerNoteReader.read(from: sonyFile(location: [100, 100, 500, 50])))
        #expect(info.afPoints.isEmpty)
    }

    @Test func sonyFocusFrameSizePopulatesAreaAndSwapsWhenRotated() throws {
        // UNDEFINED[6] encoding (standard ILCE-7CM2 / ILCE-7RM5 layout) with orientation 8 (.left).
        let undefinedInfo = try #require(MakerNoteReader.read(from: sonyFile(
            model: "ILCE-7CM2", orientation: 8, frameSize: (438, 285, 257, false)
        )))
        let rawPt = try #require(undefinedInfo.afPoints.first)
        #expect(abs((rawPt.width ?? 0) - 438.0 / 7008) < 1e-9)
        #expect(abs((rawPt.height ?? 0) - 285.0 / 4672) < 1e-9)
        let uprightPt = try #require(undefinedInfo.uprightAFPoints.first)
        #expect(abs(uprightPt.x - 2423.0 / 4672) < 1e-9)
        #expect(abs(uprightPt.y - (1 - 3810.0 / 7008)) < 1e-9)
        #expect(abs((uprightPt.width ?? 0) - 285.0 / 4672) < 1e-9)
        #expect(abs((uprightPt.height ?? 0) - 438.0 / 7008) < 1e-9)

        // SHORT[3] encoding is also accepted.
        let shortInfo = try #require(MakerNoteReader.read(from: sonyFile(
            model: "ILCE-7RM5", frameSize: (208, 211, 1, true)
        )))
        #expect(abs((shortInfo.afPoints.first?.width ?? 0) - 208.0 / 7008) < 1e-9)
        #expect(abs((shortInfo.afPoints.first?.height ?? 0) - 211.0 / 4672) < 1e-9)

        // Unavailable flag (0), zero size, or size larger than frame drop area while keeping coordinates.
        for bad in [(438, 285, 0, false), (0, 285, 1, false), (8000, 285, 1, false), (438, 5000, 1, false)] {
            let info = try #require(MakerNoteReader.read(from: sonyFile(frameSize: bad)))
            let p = try #require(info.afPoints.first)
            #expect(p.area == nil)
        }
    }

    @Test func sonyManualFocusSuppressesAFPointExceptOnExcludedDSCModels() throws {
        // Confirmed manual focus on ILCE, exempt DSC, and unknown nil model suppresses stale FocusLocation.
        for model in [String?("ILCE-7CM2"), "DSC-RX100M7", nil] {
            let info = try #require(MakerNoteReader.read(from: sonyFile(
                model: model, focusMode: 0, areaMode: 3, tracking: 1, frameSize: (208, 211, 1, false)
            )))
            #expect(info.afMode == "Manual focus")
            #expect(info.af == nil)
            #expect(info.focusAnchor == nil)
            #expect(info.uprightAFPoints.isEmpty)
            #expect(info.afFields == [
                ExifInfo.Field("AF mode", "Manual focus"),
                ExifInfo.Field("AF point", "None (manual focus)"),
            ])
        }

        // Legacy DSC- models always write 0 for 0x201B and must NOT be suppressed.
        let legacyDSC = try #require(MakerNoteReader.read(from: sonyFile(
            model: "DSC-RX100M3", focusMode: 0, areaMode: 3, tracking: 1
        )))
        #expect(legacyDSC.afMode == nil)
        #expect(legacyDSC.afPoints.count == 1)

        // DMF keeps AF point.
        let dmf = try #require(MakerNoteReader.read(from: sonyFile(
            model: "ILCE-7RM5", focusMode: 6, areaMode: 3
        )))
        #expect(dmf.afMode == "DMF, Flexible Spot")
        #expect(dmf.afPoints.count == 1)
    }

    @Test func sonyAFModeCombinesFocusAreaAndTracking() throws {
        let face = try #require(MakerNoteReader.read(from: sonyFile(model: "ILCE-7CM2", focusMode: 3, areaMode: 0, tracking: 1)))
        #expect(face.afMode == "AF-C, Wide, Face tracking")

        let zone = try #require(MakerNoteReader.read(from: sonyFile(model: "ZV-1", focusMode: 3, areaMode: 11, tracking: 0)))
        #expect(zone.afMode == "AF-C, Zone")

        let spot = try #require(MakerNoteReader.read(from: sonyFile(model: "ILCE-7RM4", focusMode: 3, areaMode: 3, tracking: 0)))
        #expect(spot.afMode == "AF-C, Flexible Spot")

        let center = try #require(MakerNoteReader.read(from: sonyFile(model: "ILCE-7RM4A", focusMode: 4, areaMode: 1, tracking: 0)))
        #expect(center.afMode == "AF-A, Center")

        let lockOn = try #require(MakerNoteReader.read(from: sonyFile(model: "ILCE-7RM4", focusMode: 3, areaMode: 0, tracking: 2)))
        #expect(lockOn.afMode == "AF-C, Wide, Lock-on AF")

        // Older A-mount bodies use a different area table, so 0x201C is omitted while 0x201B stays.
        let aMount = try #require(MakerNoteReader.read(from: sonyFile(model: "SLT-A99", focusMode: 2, areaMode: 3, tracking: 0)))
        #expect(aMount.afMode == "AF-S")
    }

    @Test func theAnchorIsInTheUprightPicture() throws {
        // Orientation 8 (rotate 270 CW): the sensor's right edge is the picture's top.
        let info = try #require(MakerNoteReader.read(from: sonyFile(orientation: 8)))
        let anchor = try #require(info.focusAnchor)
        #expect(abs(anchor.x - 2423.0 / 4672) < 1e-9)
        #expect(abs(anchor.y - (1 - 3810.0 / 7008)) < 1e-9)
    }

    @Test(arguments: [
        (ExifOrientation.up, 0.25, 0.1), (.upMirrored, 0.75, 0.1), (.down, 0.75, 0.9), (.downMirrored, 0.25, 0.9),
        (.leftMirrored, 0.1, 0.25), (.right, 0.9, 0.25), (.rightMirrored, 0.9, 0.75), (.left, 0.1, 0.75),
    ])
    func everyOrientationMapsTheSensorPointUpright(orientation: ExifOrientation, x: Double, y: Double) {
        let p = AFPoint(x: 0.25, y: 0.1).upright(orientation: orientation)
        #expect(abs(p.x - x) < 1e-9 && abs(p.y - y) < 1e-9)
    }

    @Test func rotatedOrientationsSwapTheAreaSize() {
        let p = AFPoint(x: 0.5, y: 0.5, area: AFAreaSize(width: 0.1, height: 0.2)).upright(orientation: .right)
        #expect(p.width == 0.2 && p.height == 0.1)
    }

    // MARK: Canon

    /// A 19-point body like the EOS 7D: points in a grid, the one at bit `inFocus` selected.
    private func canonAFInfo2(inFocus: Int, mode: Int = 9) -> [Int] {
        let n = 19
        let xs = [-1373, -881, -881, -881, -393, -393, -393, 0, 0, 0, 0, 0, 393, 393, 393, 881, 881, 881, 1373]
        let ys = [0, 393, 0, -393, 393, 0, -393, 743, 393, 0, -393, -743, 393, 0, -393, 393, 0, -393, 0]
        func u16(_ v: Int) -> Int { v & 0xFFFF }
        var a = [0, mode, n, n, 5184, 3456, 5184, 3456]
        a += [Int](repeating: 222, count: n) + [Int](repeating: 266, count: n) + xs.map(u16) + ys.map(u16)
        let mask = [1 << (inFocus % 16), 0]
        a += inFocus < 16 ? mask : [0, 1 << (inFocus % 16)]
        a += mask + [0, 0]
        a[0] = a.count * 2
        return a
    }

    private func canonFile(afInfo: [Int], lens: String? = nil, orientation: Int = 1, exifLens: String? = "EF-S15-85mm f/3.5-5.6 IS USM") -> Data {
        le.file(make: "Canon", orientation: orientation, exif: exifLens.map { [le.ascii(0xA434, $0)] } ?? []) { position in
            var entries = [le.shorts(0x0026, afInfo)]
            if let lens { entries.append(le.ascii(0x0095, lens)) }
            return le.ifd(entries, origin: position, base: 0).bytes
        }
    }

    @Test func canonAFInfo2GivesThePointInFocus() throws {
        let info = try #require(MakerNoteReader.read(from: canonFile(afInfo: canonAFInfo2(inFocus: 10))))
        let p = try #require(info.afPoints.first)
        #expect(info.afPoints.count == 1)
        // Bit 10 is 393 units below the middle of a 3456 high AF image (y counts up).
        #expect(abs(p.x - 0.5) < 1e-9 && abs(p.y - (0.5 + 393.0 / 3456)) < 1e-9)
        #expect(abs((p.width ?? 0) - 222.0 / 5184) < 1e-9)
        #expect(info.afMode == "Spot AF")
    }

    @Test func canonPointSelectedButNotInFocusStillCounts() throws {
        var a = canonAFInfo2(inFocus: 3)
        let words = 2, n = 19
        a[8 + 4 * n] = 0   // nothing in focus; the selected mask keeps its bit
        a[8 + 4 * n + words] = 1 << 3
        let info = try #require(MakerNoteReader.read(from: canonFile(afInfo: a)))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - (0.5 - 881.0 / 5184)) < 1e-9 && abs(p.y - (0.5 + 393.0 / 3456)) < 1e-9)
    }

    @Test func canonPointsInTheSecondMaskWordAreFound() throws {
        let info = try #require(MakerNoteReader.read(from: canonFile(afInfo: canonAFInfo2(inFocus: 17))))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - (0.5 + 881.0 / 5184)) < 1e-9)
    }

    @Test func canonLensNameFallsBackToTheMakerNote() throws {
        let info = try #require(MakerNoteReader.read(from: canonFile(afInfo: canonAFInfo2(inFocus: 9), lens: "EF 50mm f/1.8 II", exifLens: nil)))
        #expect(info.lens == "EF 50mm f/1.8 II")
    }

    @Test func canonTruncatedAFInfoGivesNoPoints() throws {
        let info = try #require(MakerNoteReader.read(from: canonFile(afInfo: Array(canonAFInfo2(inFocus: 9).prefix(30)))))
        #expect(info.afPoints.isEmpty)
    }

    // MARK: Nikon

    /// A type 3 Nikon note: "Nikon\0", version, two pad bytes, then a TIFF header that its offsets count from.
    private func nikonFile(
        afInfo: [UInt8]?,
        lens: Bool = true,
        fileBigEndian: Bool = true,
        noteBigEndian: Bool = true,
        orientation: Int = 1,
        extra: [TIFFFixture.Entry] = []
    ) -> Data {
        let file = fileBigEndian ? be : le
        let noteFix = noteBigEndian ? be : le
        return file.file(make: "NIKON CORPORATION", orientation: orientation) { position in
            let start = position + 10
            var entries: [TIFFFixture.Entry] = extra
            if lens { entries.append(noteFix.rationals(0x0084, [(240, 10), (700, 10), (28, 10), (28, 10)])) }
            if let afInfo { entries.append(noteFix.blob(0x00B7, afInfo)) }
            let note = noteFix.ifd(entries, origin: start + 8, base: start).bytes
            return Array("Nikon\0".utf8) + [2, 0x10, 0, 0] + noteFix.header + note
        }
    }

    private func nikonAF(version: String = "0101", frame: (Int, Int) = (6016, 4016), x: Int = 3008, y: Int = 1000, area: (Int, Int) = (200, 150)) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 0x20)
        b.replaceSubrange(0..<4, with: Array(version.utf8))
        for (offset, value) in [(0x10, frame.0), (0x12, frame.1), (0x14, x), (0x16, y), (0x18, area.0), (0x1A, area.1)] {
            b.replaceSubrange(offset..<offset + 2, with: be.u16(value))
        }
        return b
    }

    private func nikonZAF(
        fixture: TIFFFixture,
        version: String,
        available: UInt8 = 1,
        frame: (Int, Int) = (5568, 3712),
        x: Int = 3776,
        y: Int = 1741,
        area: (Int, Int) = (552, 540)
    ) -> [UInt8] {
        let base = version.hasPrefix("04") ? 0x3E : 0x2A
        var b = [UInt8](repeating: 0, count: base + 12 + 8)
        b.replaceSubrange(0..<4, with: Array(version.utf8))
        b[4] = 2
        b[7] = available
        for (index, value) in [frame.0, frame.1, x, y, area.0, area.1].enumerated() {
            let offset = base + 2 * index
            b.replaceSubrange(offset..<offset + 2, with: fixture.u16(value))
        }
        return b
    }

    @Test func nikonAFInfo2GivesThePointAndTheArea() throws {
        let info = try #require(MakerNoteReader.read(from: nikonFile(afInfo: nikonAF())))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - 3008.0 / 6016) < 1e-9 && abs(p.y - 1000.0 / 4016) < 1e-9)
        #expect(abs((p.width ?? 0) - 200.0 / 6016) < 1e-9)
    }

    @Test func nikonLensComesFromTheMakerNoteWhenExifHasNone() throws {
        let info = try #require(MakerNoteReader.read(from: nikonFile(afInfo: nil)))
        #expect(info.lens == "24-70mm f/2.8")
        #expect(info.afPoints.isEmpty)
    }

    @Test func nikonVersionsThatAreNotReadGiveNoPoint() throws {
        for version in ["0200", "0500"] {
            let info = try #require(MakerNoteReader.read(from: nikonFile(afInfo: nikonZAF(fixture: be, version: version))))
            #expect(info.afPoints.isEmpty)
        }
    }

    @Test func nikonPointOutsideTheFrameIsRejected() throws {
        let info = try #require(MakerNoteReader.read(from: nikonFile(afInfo: nikonAF(x: 9000))))
        #expect(info.afPoints.isEmpty)
    }

    @Test func nikonZAFInfo2ReadsVersions03xxAnd04xxAcrossEndianness() throws {
        for (fileBE, noteBE) in [(false, false), (false, true), (true, true)] {
            let noteFix = noteBE ? be : le
            for version in ["0300", "0301", "0400", "0401", "0402"] {
                let blob = nikonZAF(fixture: noteFix, version: version, available: 1, frame: (5568, 3712), x: 3776, y: 1741, area: (552, 540))
                let data = nikonFile(afInfo: blob, fileBigEndian: fileBE, noteBigEndian: noteBE)
                let info = try #require(MakerNoteReader.read(from: data))
                let p = try #require(info.afPoints.first)
                #expect(info.afFrameWidth == 5568 && info.afFrameHeight == 3712)
                #expect(abs(p.x - 3776.0 / 5568) < 1e-9 && abs(p.y - 1741.0 / 3712) < 1e-9)
                #expect(abs((p.width ?? 0) - 552.0 / 5568) < 1e-9)
                #expect(abs((p.height ?? 0) - 540.0 / 3712) < 1e-9)
            }
        }
    }

    @Test func nikonZZeroAreaLeavesAreaNilAndUnavailableGivesNoPoint() throws {
        let zeroArea = nikonFile(afInfo: nikonZAF(fixture: le, version: "0301", frame: (6048, 4024), x: 3024, y: 1160, area: (0, 0)),
                                 fileBigEndian: false, noteBigEndian: false)
        let info = try #require(MakerNoteReader.read(from: zeroArea))
        let p = try #require(info.afPoints.first)
        #expect(p.area == nil)

        for blob in [
            nikonZAF(fixture: le, version: "0400", available: 0, frame: (8256, 5504), x: 4905, y: 2461, area: (291, 323)),
            nikonZAF(fixture: le, version: "0301", available: 1, frame: (8256, 5504), x: 0, y: 0, area: (291, 323)),
            nikonZAF(fixture: le, version: "0301", available: 1, frame: (0, 0), x: 4905, y: 2461, area: (291, 323)),
            Array(nikonZAF(fixture: le, version: "0301").prefix(0x2A + 10)),
        ] {
            let emptyInfo = try #require(MakerNoteReader.read(from: nikonFile(afInfo: blob, fileBigEndian: false, noteBigEndian: false)))
            #expect(emptyInfo.af == nil)
        }
    }

    @Test func nikonZCropModeRemapsPointAndAreaAndRejectsOutsideCrop() throws {
        // DX crop (3984x2656) on a 6048x4032 FX frame shifts by ((6048-3984)/2, (4032-2656)/2) = (1032, 688).
        for (fileBE, noteBE) in [(false, false), (false, true), (true, true)] {
            let fix = noteBE ? be : le
            let extra = [
                fix.shorts(0x001B, [1, 6064, 4040, 3984, 2656, 0, 0]),
                fix.shorts(0x0045, [8, 8, 3984, 2656]),
            ]
            let blob = nikonZAF(fixture: fix, version: "0401", frame: (6048, 4032), x: 4000, y: 1000, area: (300, 200))
            let info = try #require(MakerNoteReader.read(from: nikonFile(
                afInfo: blob, fileBigEndian: fileBE, noteBigEndian: noteBE, extra: extra
            )))
            let p = try #require(info.afPoints.first)
            #expect(info.afFrameWidth == 3984 && info.afFrameHeight == 2656)
            #expect(abs(p.x - 2968.0 / 3984) < 1e-9 && abs(p.y - 312.0 / 2656) < 1e-9)
            #expect(abs((p.width ?? 0) - 300.0 / 3984) < 1e-9 && abs((p.height ?? 0) - 200.0 / 2656) < 1e-9)
        }

        // Points just outside the crop rectangle [1032..<5016, 688..<3344] are dropped.
        for (x, y) in [(1031, 2016), (3023, 687), (5016, 2016), (3023, 3344)] {
            let extra = [
                be.shorts(0x001B, [1, 6064, 4040, 3984, 2656, 0, 0]),
                be.shorts(0x0045, [8, 8, 3984, 2656]),
            ]
            let blob = nikonZAF(fixture: be, version: "0401", frame: (6048, 4032), x: x, y: y, area: (300, 200))
            let info = try #require(MakerNoteReader.read(from: nikonFile(afInfo: blob, extra: extra)))
            #expect(info.af == nil)
        }

        // Uncropped, zeroed, or malformed CropArea leaves original 6048x4024 frame intact.
        for extra in [
            [le.shorts(0x001B, [1, 6064, 4040, 6064, 4040, 0, 0])],
            [le.shorts(0x001B, [1, 6064, 4040, 0, 0, 0, 0]), le.shorts(0x0045, [8, 8, 3984, 2656])],
            [le.shorts(0x001B, [1, 6064, 4040, 3984, 2656, 0, 0]), le.longs(0x0045, [8, 8, 3984, 2656])],
            [le.shorts(0x001B, [1, 6064, 4040, 3984, 2656, 0, 0]), le.shorts(0x0045, [0, 0, 3984])],
            [le.shorts(0x001B, [1, 6064, 4040, 3984, 2656, 0, 0]), le.shorts(0x0045, [8, 8, 0, 0])],
        ] {
            let blob = nikonZAF(fixture: le, version: "0301", frame: (6048, 4024), x: 1512, y: 580, area: (300, 200))
            let info = try #require(MakerNoteReader.read(from: nikonFile(
                afInfo: blob, fileBigEndian: false, noteBigEndian: false, extra: extra
            )))
            #expect(info.afFrameWidth == 6048 && info.afFrameHeight == 4024)
            let p = try #require(info.afPoints.first)
            #expect(abs(p.x - 1512.0 / 6048) < 1e-9 && abs(p.y - 580.0 / 4024) < 1e-9)
        }
    }

    // MARK: Fujifilm

    private func fujiTIFF(focus: [Int]) -> [UInt8] {
        // The note's IFD sits 12 bytes in; its offsets count from the start of the note.
        let exif = [le.longs(0xA002, [1920]), le.longs(0xA003, [1280])]
        return Array(le.file(make: "FUJIFILM", exif: exif) { position in
            Array("FUJIFILM".utf8) + le.u32(12) + le.ifd([le.shorts(0x1023, focus)], origin: position + 12, base: position).bytes
        })
    }

    @Test func fujiTIFFFocusPixelUsesTheExifImageSize() throws {
        let info = try #require(MakerNoteReader.read(from: Data(fujiTIFF(focus: [480, 320]))))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - 0.25) < 1e-9 && abs(p.y - 0.25) < 1e-9)
    }

    @Test func rafKeepsItsExifInsideTheEmbeddedJPEG() throws {
        let tiff = fujiTIFF(focus: [960, 640])
        let segment = Array("Exif\0\0".utf8) + tiff
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE1] + [UInt8((segment.count + 2) >> 8), UInt8((segment.count + 2) & 0xFF)] + segment + [0xFF, 0xD9]
        var raf = Array("FUJIFILMCCD-RAW ".utf8) + [UInt8](repeating: 0, count: 0x100 - 16)
        raf.replaceSubrange(0x54..<0x58, with: [0, 0, 1, 0])
        raf.replaceSubrange(0x58..<0x5C, with: [0, 0, UInt8(jpeg.count >> 8), UInt8(jpeg.count & 0xFF)])
        let info = try #require(MakerNoteReader.read(from: Data(raf + jpeg)))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - 0.5) < 1e-9 && abs(p.y - 0.5) < 1e-9)
    }

    // MARK: containers

    @Test func cr3KeepsItsNoteInTheCMT3Box() throws {
        func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
            let size = payload.count + 8
            return [0, 0, UInt8(size >> 8), UInt8(size & 0xFF)] + Array(type.utf8) + payload
        }
        let cmt1 = Array(le.file(make: "Canon", orientation: 6, note: nil))
        let cmt2 = le.header + le.ifd([le.ascii(0xA434, "RF24-105mm F4 L IS USM")], origin: 8, base: 0).bytes
        let cmt3 = le.header + le.ifd([le.shorts(0x0026, canonAFInfo2(inFocus: 9))], origin: 8, base: 0).bytes
        let canonID: [UInt8] = [0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0, 0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48]
        let moov = box("moov", box("uuid", canonID + box("CMT1", cmt1) + box("CMT2", cmt2) + box("CMT3", cmt3)))
        let ftyp = box("ftyp", Array("crx ".utf8) + [0, 0, 0, 1] + Array("crx isom".utf8))
        let info = try #require(MakerNoteReader.read(from: Data(ftyp + moov)))
        #expect(info.lens == "RF24-105mm F4 L IS USM")
        #expect(info.orientation == .right)
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - 0.5) < 1e-9 && abs(p.y - 0.5) < 1e-9)
    }

    @Test func dngKeepsTheNoteInAdobeMakerNoteData() throws {
        // "Adobe\0MakN", a big-endian length, the note's byte order and its offset in the original file (big-endian),
        // then the note, whose offsets still count from the original file.
        let originalOffset = 0x13F8
        let note = le.ifd([le.shorts(0x2027, [7008, 4672, 3504, 2336])], origin: originalOffset, base: 0).bytes
        let payload = Array("II".utf8) + [0, 0, 0x13, 0xF8] + note
        let private_ = Array("Adobe\0MakN".utf8) + [0, 0, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)] + payload
        let data = le.file(make: "SONY", orientation: 1, ifd0Extra: [le.blob(0xC634, private_)], note: nil)
        let info = try #require(MakerNoteReader.read(from: data))
        let p = try #require(info.afPoints.first)
        #expect(abs(p.x - 0.5) < 1e-9 && abs(p.y - 0.5) < 1e-9)
    }

    @Test func otherBrandsStillGiveTheLens() throws {
        let data = le.file(make: "Panasonic", exif: [le.ascii(0xA434, "LEICA DG 12-60mm")], note: nil)
        let info = try #require(MakerNoteReader.read(from: data))
        #expect(info.lens == "LEICA DG 12-60mm")
        #expect(info.focusAnchor == nil)
        #expect(info.afFields.last == ExifInfo.Field("AF point", "AF data not available"))
    }

    @Test func lensInfoIsUsedWhenThereIsNoLensName() throws {
        let data = le.file(make: "Panasonic", exif: [le.rationals(0xA432, [(94, 10), (257, 10), (18, 10), (28, 10)])], note: nil)
        #expect(try #require(MakerNoteReader.read(from: data)).lens == "9.4-25.7mm f/1.8-2.8")
    }

    @Test func lensTextFromFocalLengthsAndApertures() {
        #expect(MakerNoteReader.lens(from: [20, 20, 2.8, 2.8]) == "20mm f/2.8")
        #expect(MakerNoteReader.lens(from: [24, 70, 2.8, 2.8]) == "24-70mm f/2.8")
        #expect(MakerNoteReader.lens(from: [70, 200, 4, 5.6]) == "70-200mm f/4-5.6")
        #expect(MakerNoteReader.lens(from: [50, 50, 0, 0]) == "50mm")
        #expect(MakerNoteReader.lens(from: [0, 0, 0, 0]) == nil)
        #expect(MakerNoteReader.lens(from: [70, 24, 2.8, 2.8]) == nil)
        #expect(MakerNoteReader.lens(from: [nil, 70, 2.8, 2.8]) == nil)
        #expect(MakerNoteReader.lens(from: [.nan, 70, 2.8, 2.8]) == nil)
    }

    // MARK: display

    @Test func inspectorRowsShowTheModeAndThePoint() throws {
        let info = try #require(MakerNoteReader.read(from: canonFile(afInfo: canonAFInfo2(inFocus: 9))))
        #expect(info.afFields.map(\.label) == ["AF mode", "AF point"])
        #expect(info.afFields.last?.value == "50%, 50% from the top left (2592, 1728 in 5184 × 3456)")
    }

    // MARK: hostile files

    @Test func damagedFilesNeverTrap() {
        let seeds = [sonyFile(), canonFile(afInfo: canonAFInfo2(inFocus: 10)), nikonFile(afInfo: nikonAF()), Data(fujiTIFF(focus: [1, 1]))]
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: state >> 33)
        }
        for seed in seeds {
            for _ in 0..<400 {
                var bytes = Array(seed)
                for _ in 0..<(1 + next() % 6) { bytes[next() % bytes.count] = UInt8(truncatingIfNeeded: next()) }
                if next() % 4 == 0 { bytes.removeLast(next() % bytes.count) }
                _ = MakerNoteReader.read(from: Data(bytes))
            }
        }
        for length in 0..<64 { _ = MakerNoteReader.read(from: Data(repeating: 0xFF, count: length)) }
    }

    @Test func notAnImageGivesNil() {
        #expect(MakerNoteReader.read(from: Data("hello".utf8)) == nil)
        #expect(MakerNoteReader.read(from: Data()) == nil)
    }

    @Test func afDetectionRejectsEmptyPointsAndCanonWithoutChosenPointsDropsFrameSize() {
        #expect(AFDetection(points: [], frameSize: FrameDimensions(width: 100, height: 100)) == nil)
        // Clear both in-focus and selected bitmasks -> af must be nil, never partial frame dimensions.
        var a = canonAFInfo2(inFocus: 9)
        let n = 19
        for i in (8 + 4 * n)..<a.count { a[i] = 0 }
        let info = MakerNoteReader.read(from: canonFile(afInfo: a))
        #expect(info?.af == nil)
        #expect(info?.afFrameWidth == nil)
        #expect(info?.afFrameHeight == nil)
    }
}
