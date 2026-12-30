import CoreGraphics
import Foundation
import ImageIO
import Sidecar
import Testing
import UniformTypeIdentifiers
@testable import Library

/// Deterministic xorshift64 generator for seeded property/simulation tests.
private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    mutating func int(in range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
    mutating func double() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

private func makePhoto(_ name: String, at offset: TimeInterval?, modified: Date = Date(timeIntervalSince1970: 1_700_000_000),
                       decision: Decision = .none) -> Photo {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    var photo = Photo(url: URL(fileURLWithPath: "/tmp/\(name)"), format: .arw, fileSize: 100,
                      modificationDate: modified, captureTime: offset.map { base.addingTimeInterval($0) })
    photo.decision = decision
    return photo
}

private func writeJPEG(named name: String, dateTimeOriginal: String, subsec: String? = nil, in folder: TempFolder) throws -> URL {
    let url = folder.url.appendingPathComponent(name)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                     space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal]
    if let subsec { exif[kCGImagePropertyExifSubsecTimeOriginal] = subsec }
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    return url
}

@Suite struct BurstGroupingTests {
    @Test func groupsByGapRespectsWholeSecondTimestampsAndIgnoresMissingCaptureTime() {
        // Two bursts (0.0, 0.4, 1.4 — Leica whole-second gap 1.0s) plus a singleton at 5.0 and two photos with no EXIF date.
        let photos = [
            makePhoto("a.ARW", at: 0.0),
            makePhoto("b.ARW", at: 0.4),
            makePhoto("c.ARW", at: 1.4),
            makePhoto("d.ARW", at: 5.0),
            makePhoto("e.ARW", at: 10.0),
            makePhoto("f.ARW", at: 10.8),
            makePhoto("nodate1.ARW", at: nil),
            makePhoto("nodate2.ARW", at: nil),
        ]

        let members1s = BurstGrouping.members(in: photos, gapSeconds: 1.0)
        #expect(members1s[photos[0].url] == BurstMember(burstID: 0, position: 0, count: 3))
        #expect(members1s[photos[1].url] == BurstMember(burstID: 0, position: 1, count: 3))
        #expect(members1s[photos[2].url] == BurstMember(burstID: 0, position: 2, count: 3))
        #expect(members1s[photos[3].url] == nil) // singleton
        #expect(members1s[photos[4].url] == BurstMember(burstID: 1, position: 0, count: 2))
        #expect(members1s[photos[5].url] == BurstMember(burstID: 1, position: 1, count: 2))
        #expect(members1s[photos[6].url] == nil) // missing captureTime never grouped even though modificationDate matches
        #expect(members1s[photos[7].url] == nil)

        // With 0.5 s gap, c (1.4) splits off from a/b (0.0, 0.4), and e/f (0.8s apart) no longer group.
        let membersHalf = BurstGrouping.members(in: photos, gapSeconds: 0.5)
        #expect(membersHalf[photos[0].url] == BurstMember(burstID: 0, position: 0, count: 2))
        #expect(membersHalf[photos[1].url] == BurstMember(burstID: 0, position: 1, count: 2))
        #expect(membersHalf[photos[2].url] == nil)
        #expect(membersHalf[photos[4].url] == nil)
        #expect(membersHalf[photos[5].url] == nil)
    }

    @Test func burstSteppingJumpsAcrossMultiFrameBurstsAndSkipsSingletons() {
        let photos = [
            makePhoto("s_lead.ARW", at: 0.0),
            makePhoto("b0_0.ARW", at: 5.0),
            makePhoto("b0_1.ARW", at: 5.3),
            makePhoto("b0_2.ARW", at: 5.6),
            makePhoto("single1.ARW", at: 10.0),
            makePhoto("single2.ARW", at: 15.0),
            makePhoto("b1_0.ARW", at: 20.0),
            makePhoto("b1_1.ARW", at: 20.5),
            makePhoto("s_tail.ARW", at: 25.0),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)

        // Forward jumps strictly to the first frame of the next multi-frame burst, skipping singletons.
        #expect(BurstGrouping.step(in: photos, current: 0, direction: 1, members: members) == 1)
        #expect(BurstGrouping.step(in: photos, current: 1, direction: 1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 2, direction: 1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 3, direction: 1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 4, direction: 1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 5, direction: 1, members: members) == 6)
        // Already in or past the last burst: clamps on current.
        #expect(BurstGrouping.step(in: photos, current: 6, direction: 1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 7, direction: 1, members: members) == 7)
        #expect(BurstGrouping.step(in: photos, current: 8, direction: 1, members: members) == 8)

        // Backward lands on the start of the current burst if past it, else jumps to the previous multi-frame burst.
        #expect(BurstGrouping.step(in: photos, current: 8, direction: -1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 7, direction: -1, members: members) == 6)
        #expect(BurstGrouping.step(in: photos, current: 6, direction: -1, members: members) == 1)
        #expect(BurstGrouping.step(in: photos, current: 5, direction: -1, members: members) == 1)
        #expect(BurstGrouping.step(in: photos, current: 4, direction: -1, members: members) == 1)
        #expect(BurstGrouping.step(in: photos, current: 3, direction: -1, members: members) == 1)
        #expect(BurstGrouping.step(in: photos, current: 2, direction: -1, members: members) == 1)
        // At start of first burst or before it: clamps on current.
        #expect(BurstGrouping.step(in: photos, current: 1, direction: -1, members: members) == 1)
        #expect(BurstGrouping.step(in: photos, current: 0, direction: -1, members: members) == 0)

        // Visual marks connect adjacent burst cells and omit singletons.
        let marks = BurstGrouping.marks(for: photos, members: members)
        #expect(marks[0] == nil)
        #expect(marks[1] == BurstMark(burstID: 0, connectsPrevious: false, connectsNext: true, position: 0, count: 3))
        #expect(marks[2] == BurstMark(burstID: 0, connectsPrevious: true, connectsNext: true, position: 1, count: 3))
        #expect(marks[3] == BurstMark(burstID: 0, connectsPrevious: true, connectsNext: false, position: 2, count: 3))
        #expect(marks[4] == nil)
        #expect(marks[6]?.isConnected == true)
        #expect(marks[7]?.isConnected == true)

        // If a filter leaves only one member of burst 0 visible, it is neither visually connected nor a jump target.
        let filtered = [photos[0], photos[2], photos[6], photos[7]]
        let filteredMarks = BurstGrouping.marks(for: filtered, members: members)
        #expect(filteredMarks[1]?.isConnected == false)
        #expect(filteredMarks[1]?.position == 1 && filteredMarks[1]?.count == 3)
        #expect(BurstGrouping.step(in: filtered, current: 0, direction: 1, members: members) == 2)
        #expect(BurstGrouping.step(in: filtered, current: 2, direction: -1, members: members) == 2)
    }

    @Test func rejectRestPreservesKeeperAndStarredSiblings() {
        let photos = [
            makePhoto("k.ARW", at: 0.0, decision: Decision(rating: 4)),       // keeper
            makePhoto("s.ARW", at: 0.2, decision: Decision(rating: 3)),       // starred sibling — must be kept!
            makePhoto("u1.ARW", at: 0.4, decision: .none),                    // unstarred — reject
            makePhoto("u2.ARW", at: 0.6, decision: Decision(rating: 0, label: .green)), // unstarred labeled — reject
            makePhoto("r.ARW", at: 0.8, decision: Decision(rating: -1)),      // already rejected — skip
            makePhoto("other.ARW", at: 5.0, decision: .none),                 // outside burst — untouched
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
        let result = BurstGrouping.rejectRest(keeping: photos[0].url, in: photos, members: members)

        #expect(result.rejected == [photos[2].url, photos[3].url])
        #expect(result.keptStarredCount == 1)
        #expect(result.alreadyRejectedCount == 1)
        #expect(result.summary == "Rejected 2 frames in stack (1 starred kept)")
    }

    @Test func rejectRestMultiKeeperPreservesEverySelectedKeeperAcrossBursts() {
        let photos = [
            makePhoto("a0.ARW", at: 0.0),
            makePhoto("a1.ARW", at: 0.2),
            makePhoto("a2.ARW", at: 0.4),
            makePhoto("a3.ARW", at: 0.6, decision: Decision(rating: 5)),
            makePhoto("b0.ARW", at: 5.0),
            makePhoto("b1.ARW", at: 5.3),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
        // Two unstarred keepers selected in burst A (a0, a2) plus one in burst B (b0).
        let res = BurstGrouping.rejectRest(keeping: [photos[0].url, photos[2].url, photos[4].url], in: photos, members: members)
        #expect(res.rejected == [photos[1].url, photos[5].url])
        #expect(res.keptStarredCount == 1)
    }

    @Test func exactFloatingPointBoundaryAtModernEpochStaysGrouped() {
        // At 2026 epoch (~8.12e8 s since 2001), binary64 ULP is ~1.19e-7 s: +0.3 rounds down while +0.6 rounds up,
        // making t1.timeIntervalSince(t0) strictly > 0.3 s without BurstGrouping's sub-millisecond tolerance.
        let epoch2026 = Date(timeIntervalSinceReferenceDate: 812_548_800.0)
        let t0 = epoch2026.addingTimeInterval(0.3)
        let t1 = epoch2026.addingTimeInterval(0.6)
        let t2 = epoch2026.addingTimeInterval(1.1)
        let delta01 = t1.timeIntervalSince(t0)
        #expect(delta01 > 0.3 && delta01 <= 0.3 + 1e-4)

        let p0 = Photo(url: URL(fileURLWithPath: "/tmp/e0.ARW"), format: .arw, fileSize: 100,
                       modificationDate: epoch2026, captureTime: t0)
        let p1 = Photo(url: URL(fileURLWithPath: "/tmp/e1.ARW"), format: .arw, fileSize: 100,
                       modificationDate: epoch2026, captureTime: t1)
        let p2 = Photo(url: URL(fileURLWithPath: "/tmp/e2.ARW"), format: .arw, fileSize: 100,
                       modificationDate: epoch2026, captureTime: t2)

        let membersTight = BurstGrouping.members(in: [p0, p1, p2], gapSeconds: 0.3)
        #expect(membersTight[p0.url] == BurstMember(burstID: 0, position: 0, count: 2))
        #expect(membersTight[p1.url] == BurstMember(burstID: 0, position: 1, count: 2))
        #expect(membersTight[p2.url] == nil)

        let membersHalf = BurstGrouping.members(in: [p0, p1, p2], gapSeconds: 0.5)
        #expect(membersHalf[p0.url] == BurstMember(burstID: 0, position: 0, count: 3))
        #expect(membersHalf[p1.url] == BurstMember(burstID: 0, position: 1, count: 3))
        #expect(membersHalf[p2.url] == BurstMember(burstID: 0, position: 2, count: 3))
    }

    @Test func compareBurstSteppingNeverLandsOnTheOtherPane() {
        let photos = [
            makePhoto("b0_0.ARW", at: 0.0),
            makePhoto("b0_1.ARW", at: 0.3),
            makePhoto("single.ARW", at: 5.0),
            makePhoto("b1_0.ARW", at: 10.0),
            makePhoto("b1_1.ARW", at: 10.4),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)

        // Forward from b0_0 skips singleton (index 2) and lands on b1_0 (index 3); if b1_0 is blocked, lands on b1_1 (4).
        #expect(BurstGrouping.step(in: photos, current: 0, direction: 1, members: members, avoiding: photos[2].url) == 3)
        #expect(BurstGrouping.step(in: photos, current: 0, direction: 1, members: members, avoiding: photos[3].url) == 4)
        // Forward from singleton when b1_0 (index 3) is on the other pane: lands on b1_1 (index 4).
        #expect(BurstGrouping.step(in: photos, current: 2, direction: 1, members: members, avoiding: photos[3].url) == 4)
        // Backward from b1_1 when b1_0 (index 3) is on the other pane: skips b1_0 and singleton to b0_0 (index 0).
        #expect(BurstGrouping.step(in: photos, current: 4, direction: -1, members: members, avoiding: photos[3].url) == 0)
        // Backward from b0_1 when b0_0 (index 0) is on the other pane: cannot move further left, stays on index 1.
        #expect(BurstGrouping.step(in: photos, current: 1, direction: -1, members: members, avoiding: photos[0].url) == 1)
    }

    @Test func bandSegmentsHandleGridRowWrapsDescendingOrderAndWholeBurstDimming() {
        // 4-frame burst spanning indices 2, 3, 4, 5 in a 4-column Grid (wraps from row 0 to row 1).
        let photos = [
            makePhoto("s0.ARW", at: 0.0),
            makePhoto("s1.ARW", at: 5.0),
            makePhoto("b0.ARW", at: 10.0, decision: .none),              // keeper (unrejected) on row 0
            makePhoto("b1.ARW", at: 10.2, decision: Decision(rating: -1)),
            makePhoto("b2.ARW", at: 10.4, decision: Decision(rating: -1)), // row 1 — all rejected on this row
            makePhoto("b3.ARW", at: 10.6, decision: Decision(rating: -1)),
            makePhoto("c0.ARW", at: 20.0, decision: Decision(rating: -1)), // fully rejected 2-frame burst
            makePhoto("c1.ARW", at: 20.3, decision: Decision(rating: -1)),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
        let marks = BurstGrouping.marks(for: photos, members: members)

        // Grid with 4 columns: itemSize=120, spacing=6, inset=8, trailingInset=18 => width 530 fits 4 columns.
        let gridGeo = GridGeometry.grid(itemSize: 120, width: 530)
        #expect(gridGeo.columns == 4)
        let gridSegs = BurstGrouping.gridSegments(photos: photos, marks: marks, visible: 0..<8, geometry: gridGeo)
        #expect(gridSegs.count == 3)
        // Row 0 segment of burst B (indices 2..3): rounded left, open right, NOT dimmed (b0 is kept).
        #expect(gridSegs[0].roundLeading && !gridSegs[0].roundTrailing && !gridSegs[0].dimmed)
        // Row 1 segment of burst B (indices 4..5): open left, rounded right, still NOT dimmed because b0 is kept!
        #expect(!gridSegs[1].roundLeading && gridSegs[1].roundTrailing && !gridSegs[1].dimmed)
        // Fully rejected burst C (indices 6..7): rounded both ends AND dimmed.
        #expect(gridSegs[2].roundLeading && gridSegs[2].roundTrailing && gridSegs[2].dimmed)

        // Film strip scrolled so b0 (index 2) is off-screen left (visible 4..<8): burst B still must NOT dim!
        let stripGeo = FilmStripGeometry(width: 400)
        let stripSegs = BurstGrouping.filmStripSegments(photos: photos, marks: marks, visible: 4..<8, geometry: stripGeo)
        #expect(stripSegs.count == 2)
        #expect(!stripSegs[0].dimmed) // whole burst B has keeper b0
        #expect(stripSegs[1].dimmed)  // whole burst C is all rejected

        // Descending capture-time order still groups adjacent burst frames cleanly.
        let descending = Array(photos.reversed())
        let descMarks = BurstGrouping.marks(for: descending, members: members)
        #expect(descMarks[0]?.burstID == 1 && descMarks[0]?.connectsNext == true)
        #expect(descMarks[1]?.burstID == 1 && descMarks[1]?.connectsPrevious == true)
        #expect(BurstGrouping.step(in: descending, current: 0, direction: 1, members: members) == 2)
    }

    @Test @MainActor func folderModelRejectRestWritesSidecarsAndUndoesAtomically() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try writeJPEG(named: "01.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "100", in: folder)
        _ = try writeJPEG(named: "02.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "400", in: folder)
        _ = try writeJPEG(named: "03.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "700", in: folder)
        _ = try writeJPEG(named: "04.jpg", dateTimeOriginal: "2026:10:01 12:00:05", subsec: "000", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(30))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let u0 = try #require(model.photos.first { $0.name == "01.jpg" }?.url)
        let u1 = try #require(model.photos.first { $0.name == "02.jpg" }?.url)
        let u2 = try #require(model.photos.first { $0.name == "03.jpg" }?.url)
        let u3 = try #require(model.photos.first { $0.name == "04.jpg" }?.url)

        #expect(model.burstMember(for: u0) == BurstMember(burstID: 0, position: 0, count: 3))
        #expect(model.burstMember(for: u3) == nil)

        // Star u1 (sibling) and keep u0; reject rest should reject only u2 and preserve u1's 4 stars.
        model.apply(.setRating(4), to: u1)
        model.setCurrent(u0)
        let outcome = model.rejectRestOfBurst()
        model.flushSidecarWrites()

        #expect(outcome.rejected == [u2])
        #expect(outcome.keptStarredCount == 1)
        #expect(model.decision(for: u0) == Decision.none)
        #expect(model.decision(for: u1)?.stars == 4)
        #expect(model.decision(for: u2)?.isReject == true)
        #expect(model.decision(for: u3) == Decision.none)
        #expect(model.undoName == "Reject Rest of Stack")
        #expect(try XMPReader.parse(Data(contentsOf: folder.url.appendingPathComponent("03.xmp"))).rating == -1)

        // Single undo reverts Reject Rest completely and removes the newly created sidecar.
        model.undo()
        model.flushSidecarWrites()
        #expect(model.decision(for: u2) == Decision.none)
        #expect(model.decision(for: u1)?.stars == 4)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("03.xmp").path))

        // Turning stacking off disables membership, marks, and stack stepping.
        model.stackRule = .off
        #expect(model.burstMember(for: u0) == nil)
        #expect(model.burstMarks(for: model.visible).allSatisfy { $0 == nil })
        #expect(!model.moveBurst(direction: 1))
    }

    @Test func seededBurstGroupingAndRejectRestSimulationInvariants() {
        let seed: UInt64 = 0xB057_2026_1128
        var rng = SeededRNG(seed: seed)
        var totalBursts = 0
        var totalForwardMoves = 0
        var totalBackwardMoves = 0

        for trial in 0..<80 {
            let count = rng.int(in: 2..<40)
            var t = 0.0
            var photos: [Photo] = []
            for i in 0..<count {
                // 10% missing capture times, 50% tight burst steps, 40% wide gaps.
                let roll = rng.int(in: 0..<10)
                let captureOffset: TimeInterval?
                if roll == 0 {
                    captureOffset = nil
                } else {
                    t += roll <= 5 ? rng.double() * 0.9 : 1.5 + rng.double() * 8.0
                    captureOffset = t
                }
                let ratingRoll = rng.int(in: 0..<7) // 0=unrated, 1..5=stars, 6=reject
                let rating = ratingRoll == 6 ? -1 : ratingRoll
                let label: ColorLabel? = rng.int(in: 0..<4) == 0 ? ColorLabel.allCases[rng.int(in: 0..<ColorLabel.allCases.count)] : nil
                photos.append(makePhoto(String(format: "p%03d.ARW", i), at: captureOffset, decision: Decision(rating: rating, label: label)))
            }

            let gaps = [0.5, 1.0, 2.0]
            let gap = gaps[rng.int(in: 0..<gaps.count)]
            let members = BurstGrouping.members(in: photos, gapSeconds: gap)

            // Invariant 1: Every returned member belongs to a multi-frame burst with valid positions and non-nil captureTime,
            // and every adjacent stamped pair within `gap` shares a burst (maximality/completeness oracle).
            var byBurst: [Int: [Photo]] = [:]
            for photo in photos {
                if let member = members[photo.url] {
                    #expect(member.count >= 2, "seed=\(seed) trial=\(trial) singleton in burst")
                    #expect(member.position >= 0 && member.position < member.count, "seed=\(seed) trial=\(trial)")
                    #expect(photo.captureTime != nil, "seed=\(seed) trial=\(trial) nil captureTime grouped")
                    byBurst[member.burstID, default: []].append(photo)
                }
            }
            for (burstID, group) in byBurst {
                let ordered = group.sorted(by: Photo.isOrderedBefore)
                #expect(ordered.count >= 2, "seed=\(seed) trial=\(trial) burst=\(burstID)")
                for i in 1..<ordered.count {
                    let delta = ordered[i].captureTime!.timeIntervalSince(ordered[i - 1].captureTime!)
                    #expect(delta >= 0 && delta <= gap + 1e-4, "seed=\(seed) trial=\(trial) burst=\(burstID) delta=\(delta)")
                }
            }
            let stamped = photos.filter { $0.captureTime != nil }.sorted(by: Photo.isOrderedBefore)
            for i in 1..<stamped.count {
                let prevPhoto = stamped[i - 1]
                let curPhoto = stamped[i]
                let delta = curPhoto.captureTime!.timeIntervalSince(prevPhoto.captureTime!)
                if delta <= gap {
                    let prevMember = members[prevPhoto.url]
                    let curMember = members[curPhoto.url]
                    #expect(prevMember != nil && curMember != nil,
                            "seed=\(seed) trial=\(trial) adjacent pair with delta=\(delta) <= \(gap) missing from members")
                    if let prevMember, let curMember {
                        #expect(curMember.burstID == prevMember.burstID && curMember.position == prevMember.position + 1,
                                "seed=\(seed) trial=\(trial) adjacent pair not contiguous in same burst")
                    }
                } else if delta > gap + 1e-3, let prevMember = members[prevPhoto.url], let curMember = members[curPhoto.url] {
                    #expect(curMember.burstID != prevMember.burstID,
                            "seed=\(seed) trial=\(trial) gap delta=\(delta) > \(gap) unexpectedly grouped")
                }
            }
            totalBursts += byBurst.count

            // Invariant 2: RejectRest never touches keeper, starred siblings, already-rejected siblings, or photos outside the burst.
            let keeper = photos[rng.int(in: 0..<photos.count)]
            let res = BurstGrouping.rejectRest(keeping: keeper.url, in: photos, members: members)
            let rejectedSet = Set(res.rejected)
            #expect(!rejectedSet.contains(keeper.url), "seed=\(seed) trial=\(trial) keeper rejected")
            if let keeperMember = members[keeper.url] {
                for photo in photos where photo.url != keeper.url {
                    let inSameBurst = members[photo.url]?.burstID == keeperMember.burstID
                    if rejectedSet.contains(photo.url) {
                        #expect(inSameBurst, "seed=\(seed) trial=\(trial) rejected outside burst")
                        #expect(photo.decision.stars == 0, "seed=\(seed) trial=\(trial) starred frame rejected")
                        #expect(!photo.decision.isReject, "seed=\(seed) trial=\(trial) already-rejected frame re-rejected")
                    } else if inSameBurst {
                        #expect(photo.decision.stars > 0 || photo.decision.isReject, "seed=\(seed) trial=\(trial) missed unstarred sibling")
                    }
                }
            } else {
                #expect(res == .empty, "seed=\(seed) trial=\(trial) non-burst produced rejectRest result")
            }

            // Invariant 3: Stepping stays within bounds, matches the next/previous visible burst start oracle,
            // and avoiding a URL never lands on it.
            let visible = photos.sorted(by: Photo.isOrderedBefore)
            let visibleMarks = BurstGrouping.marks(for: visible, members: members)
            let burstStarts = visible.indices.filter {
                visibleMarks[$0]?.isConnected == true && visibleMarks[$0]?.connectsPrevious == false
            }
            for idx in visible.indices {
                let next = BurstGrouping.step(in: visible, current: idx, direction: 1, members: members)
                let prev = BurstGrouping.step(in: visible, current: idx, direction: -1, members: members)
                let currentRunEnd = visibleMarks[idx].map { mark -> Int in
                    guard mark.isConnected else { return idx }
                    var end = idx
                    while end + 1 < visible.count, visibleMarks[end + 1]?.burstID == mark.burstID { end += 1 }
                    return end
                } ?? idx
                let expectedNext = burstStarts.first { $0 > currentRunEnd } ?? idx
                let expectedPrev = burstStarts.last { $0 < idx } ?? idx
                #expect(next == expectedNext, "seed=\(seed) trial=\(trial) forward step \(next) != expected \(expectedNext)")
                #expect(prev == expectedPrev, "seed=\(seed) trial=\(trial) backward step \(prev) != expected \(expectedPrev)")
                if next != idx { totalForwardMoves += 1 }
                if prev != idx { totalBackwardMoves += 1 }

                if visible.count >= 2 {
                    let otherIdx = (idx + 1 + rng.int(in: 0..<(visible.count - 1))) % visible.count
                    let blocked = visible[otherIdx].url
                    let nextAvoid = BurstGrouping.step(in: visible, current: idx, direction: 1, members: members, avoiding: blocked)
                    let prevAvoid = BurstGrouping.step(in: visible, current: idx, direction: -1, members: members, avoiding: blocked)
                    #expect(visible[nextAvoid].url != blocked, "seed=\(seed) trial=\(trial) forward hit blocked")
                    #expect(visible[prevAvoid].url != blocked, "seed=\(seed) trial=\(trial) backward hit blocked")
                    if nextAvoid != idx {
                        #expect(visibleMarks[nextAvoid]?.isConnected == true, "seed=\(seed) trial=\(trial) forward avoid landed on singleton")
                    }
                    if prevAvoid != idx {
                        #expect(visibleMarks[prevAvoid]?.isConnected == true, "seed=\(seed) trial=\(trial) backward avoid landed on singleton")
                    }
                }
            }
        }

        #expect(totalBursts > 0, "seed=\(seed) generated zero bursts across all trials")
        #expect(totalForwardMoves > 0 && totalBackwardMoves > 0, "seed=\(seed) never exercised burst stepping")
    }

    @Test func coverPhotoPicksHighestStarredElseFirst() {
        let unstarred = [
            makePhoto("a.ARW", at: 0.0),
            makePhoto("b.ARW", at: 0.2),
            makePhoto("c.ARW", at: 0.4),
        ]
        #expect(BurstGrouping.coverPhoto(in: unstarred[...]).url == unstarred[0].url)

        let starredTie = [
            makePhoto("a.ARW", at: 0.0, decision: Decision(rating: 2)),
            makePhoto("b.ARW", at: 0.2, decision: Decision(rating: 4)),
            makePhoto("c.ARW", at: 0.4, decision: Decision(rating: 4)),
        ]
        #expect(BurstGrouping.coverPhoto(in: starredTie[...]).url == starredTie[1].url)
    }

    @Test func gridEntriesFoldCollapsedBurstsAndKeepExpandedRuns() {
        let photos = [
            makePhoto("s0.ARW", at: 0.0),
            makePhoto("b0_0.ARW", at: 5.0),
            makePhoto("b0_1.ARW", at: 5.3, decision: Decision(rating: 3)),
            makePhoto("b0_2.ARW", at: 5.6),
            makePhoto("b1_0.ARW", at: 20.0),
            makePhoto("b1_1.ARW", at: 20.4),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
        var state = BurstExpansionState(defaultMode: .collapsed)

        let allCollapsed = BurstGrouping.gridEntries(from: photos, members: members, expansion: state)
        #expect(allCollapsed.count == 3)
        #expect(allCollapsed[0].burst == nil)
        #expect(allCollapsed[1].photo.url == photos[2].url)
        #expect(allCollapsed[1].burst == .collapsed(burstID: 0, count: 3, memberURLs: [photos[1].url, photos[2].url, photos[3].url]))
        #expect(allCollapsed[2].photo.url == photos[4].url)
        #expect(allCollapsed[2].burst == .collapsed(burstID: 1, count: 2, memberURLs: [photos[4].url, photos[5].url]))

        // Expanding burst 0 keeps burst 1 collapsed.
        state.toggle(0)
        let mixed = BurstGrouping.gridEntries(from: photos, members: members, expansion: state)
        #expect(mixed.count == 5)
        #expect(mixed[1].burst == .expanded(burstID: 0, count: 3, isFirst: true, isLast: false))
        #expect(mixed[2].burst == .expanded(burstID: 0, count: 3, isFirst: false, isLast: false))
        #expect(mixed[3].burst == .expanded(burstID: 0, count: 3, isFirst: false, isLast: true))
        #expect(mixed[4].burst?.isCollapsed == true)

        // Stepping in Grid lands on both expanded and collapsed bursts.
        #expect(BurstGrouping.stepInGrid(entries: mixed, current: 0, direction: 1) == 1)
        #expect(BurstGrouping.stepInGrid(entries: mixed, current: 1, direction: 1) == 4)
        #expect(BurstGrouping.stepInGrid(entries: mixed, current: 4, direction: -1) == 1)
    }

    @Test func burstExpansionStateMachineTransitions() {
        var state = BurstExpansionState(defaultMode: .expanded)
        let ids: Set<Int> = [0, 1, 2]
        #expect(!state.areAllCollapsed(in: ids))
        #expect(state.toggleAll(in: ids) == .collapsed)
        #expect(state.areAllCollapsed(in: ids))
        state.setExpanded(1)
        #expect(!state.isCollapsed(1))
        #expect(state.isCollapsed(0))
        #expect(!state.areAllCollapsed(in: ids))
        // Toggling all when mixed collapses all, then toggling again expands all.
        #expect(state.toggleAll(in: ids) == .collapsed)
        #expect(state.areAllCollapsed(in: ids))
        #expect(state.toggleAll(in: ids) == .expanded)
        #expect(!state.isCollapsed(0) && !state.isCollapsed(1) && !state.isCollapsed(2))
    }

    @Test func decisionWithRatingPreservesLabelAndSets() throws {
        let selects = Set([try #require(SelectionSet("Selects")), try #require(SelectionSet("Partner"))])
        let original = Decision(rating: 3, label: .yellow, sets: selects)
        let rejected = original.withRating(.rejected)
        #expect(rejected == Decision(rating: .rejected, label: .yellow, sets: selects))
    }

    @MainActor
    @Test func rejectRestOfBurstPreservesSelectionSetsAcrossUndoAndRedo() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try writeJPEG(named: "00_b0.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "000", in: folder)
        _ = try writeJPEG(named: "01_b1.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "300", in: folder)
        _ = try writeJPEG(named: "02_b2.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "600", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        model.stopWatcher()

        let b0 = try #require(model.photos.first { $0.name == "00_b0.jpg" }).url
        let b1 = try #require(model.photos.first { $0.name == "01_b1.jpg" }).url
        let b2 = try #require(model.photos.first { $0.name == "02_b2.jpg" }).url
        let heroSet = try #require(SelectionSet("Hero"))
        model.apply(.toggleLabel(.red), to: b1)
        model.apply(.addToSet(heroSet), to: b1)
        model.apply(.addToSet(heroSet), to: b2)

        let result = model.rejectRestOfBurst(keeping: [b0])
        #expect(Set(result.rejected) == [b1, b2])
        #expect(model.decision(for: b1) == Decision(rating: .rejected, label: .red, sets: [heroSet]))
        #expect(model.decision(for: b2) == Decision(rating: .rejected, label: nil, sets: [heroSet]))

        _ = model.undo()
        #expect(model.decision(for: b1) == Decision(rating: 0, label: .red, sets: [heroSet]))
        #expect(model.decision(for: b2) == Decision(rating: 0, label: nil, sets: [heroSet]))

        _ = model.redo()
        #expect(model.decision(for: b1) == Decision(rating: .rejected, label: .red, sets: [heroSet]))
        #expect(model.decision(for: b2) == Decision(rating: .rejected, label: nil, sets: [heroSet]))
    }

    @Test func seededGridProjectionPreservesAllVisiblePhotos() {
        let seed: UInt64 = 0x5EED_C011_A95E_0001
        var rng = SeededRNG(seed: seed)

        for trial in 0..<80 {
            let count = rng.int(in: 1..<35)
            var t: TimeInterval = 0
            var photos: [Photo] = []
            for i in 0..<count {
                t += rng.double() < 0.65 ? rng.double() * 0.9 : 2.0 + rng.double() * 5.0
                let stars = rng.double() < 0.25 ? rng.int(in: 1..<6) : 0
                let decision = stars > 0 ? Decision(rating: stars) : .none
                photos.append(makePhoto("p\(i).ARW", at: t, decision: decision))
            }
            let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
            var state = BurstExpansionState(defaultMode: rng.double() < 0.5 ? .collapsed : .expanded)
            for id in Set(members.values.map(\.burstID)) where rng.double() < 0.4 {
                state.toggle(id)
            }
            let entries = BurstGrouping.gridEntries(from: photos, members: members, expansion: state)
            // Every visible photo must appear in exactly one Grid entry (either directly or inside a collapsed stack).
            var accounted = 0
            for entry in entries {
                switch entry.burst {
                case .collapsed(_, let c, let urls):
                    #expect(c == urls.count && c >= 2, "seed=\(seed) trial=\(trial) invalid collapsed count")
                    #expect(urls.contains(entry.photo.url), "seed=\(seed) trial=\(trial) cover not in burst")
                    accounted += c
                case .expanded, nil:
                    accounted += 1
                }
            }
            #expect(accounted == photos.count, "seed=\(seed) trial=\(trial) accounted=\(accounted) != count=\(photos.count)")
            for photo in photos {
                let matching = entries.filter { $0.contains(photo.url) }
                #expect(matching.count == 1, "seed=\(seed) trial=\(trial) photo in \(matching.count) entries")
                if let entry = matching.first {
                    #expect(BurstGrouping.gridCoverURL(for: photo.url, in: entries) == entry.photo.url,
                            "seed=\(seed) trial=\(trial) gridCoverURL mismatch")
                }
            }
        }
    }

    @Test func stackRuleStorageMigratesLegacyValuesAndRoundTripsCustomRules() {
        #expect(StackRule(storageValue: "off") == .off)
        #expect(StackRule(storageValue: "0.5") == .gap(value: 0.5, unit: .seconds))
        #expect(StackRule(storageValue: "1") == .gap(value: 1, unit: .seconds))
        #expect(StackRule(storageValue: "2") == .gap(value: 2, unit: .seconds))
        #expect(StackRule(storageValue: "invalid") == nil)
        #expect(StackRule(storageValue: "gap:-5:ms") == nil)

        let rules: [StackRule] = [
            .off,
            .calendarDay,
            .gap(value: 100, unit: .milliseconds),
            .gap(value: 5, unit: .seconds),
            .gap(value: 15, unit: .minutes),
            .gap(value: 2, unit: .hours),
            .gap(value: 1, unit: .days),
            .gap(value: 3, unit: .days),
        ]
        for rule in rules {
            #expect(StackRule(storageValue: rule.storageValue) == rule)
        }
        #expect(StackRule.gap(value: 100, unit: .milliseconds).title == "100 ms")
        #expect(StackRule.gap(value: 1, unit: .days).title == "1 day")
        #expect(StackRule.gap(value: 2, unit: .days).title == "2 days")
        #expect(StackRule.calendarDay.title == "Calendar Day")
        #expect(StackTimeUnit.milliseconds.clampedValue(0) == 1)
        #expect(StackTimeUnit.milliseconds.clampedValue(.nan) == 1)
        #expect(StackTimeUnit.days.clampedValue(5000) == 365)
    }

    @Test func customMillisecondGapAndLargeStackConfirmationThreshold() {
        let photos = [
            makePhoto("a0.ARW", at: 0.000),
            makePhoto("a1.ARW", at: 0.080),
            makePhoto("a2.ARW", at: 0.210),
            makePhoto("a3.ARW", at: 0.300),
        ]
        let members = BurstGrouping.members(in: photos, rule: .gap(value: 100, unit: .milliseconds))
        #expect(members[photos[0].url] == BurstMember(burstID: 0, position: 0, count: 2))
        #expect(members[photos[1].url] == BurstMember(burstID: 0, position: 1, count: 2))
        #expect(members[photos[2].url] == BurstMember(burstID: 1, position: 0, count: 2))
        #expect(members[photos[3].url] == BurstMember(burstID: 1, position: 1, count: 2))
        #expect(members[photos[0].url]?.badgeText == "Stack 1/2")
        #expect(members[photos[0].url]?.spokenSummary == "stack 1 of 2")

        let below = RejectRestResult(rejected: Array(repeating: photos[0].url, count: 24), keptStarredCount: 0, alreadyRejectedCount: 0)
        let atLimit = RejectRestResult(rejected: Array(repeating: photos[0].url, count: 25), keptStarredCount: 0, alreadyRejectedCount: 0)
        #expect(!below.requiresConfirmation)
        #expect(atLimit.requiresConfirmation)
    }

    @Test func calendarDayRuleSeparatesAcrossMidnightUnlikeRolling24Hours() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func photo(_ name: String, year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Photo {
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
            return Photo(url: URL(fileURLWithPath: "/tmp/\(name)"), format: .arw, fileSize: 100,
                         modificationDate: date, captureTime: date)
        }
        let d1Late = photo("d1_late.ARW", year: 2026, month: 6, day: 10, hour: 22, minute: 0)
        let d2Early = photo("d2_early.ARW", year: 2026, month: 6, day: 11, hour: 8, minute: 0)
        let d2Late = photo("d2_late.ARW", year: 2026, month: 6, day: 11, hour: 23, minute: 55)
        let unstamped = Photo(url: URL(fileURLWithPath: "/tmp/no_exif.ARW"), format: .arw, fileSize: 100,
                              modificationDate: d2Early.captureTime!, captureTime: nil)

        // 22:00 Day 1 to 08:00 Day 2 is 10 hours: calendarDay keeps Day 1 separate as a singleton, stacks Day 2's pair.
        let byDay = BurstGrouping.members(in: [d1Late, d2Early, d2Late, unstamped], rule: .calendarDay, calendar: calendar)
        #expect(byDay[d1Late.url] == nil)
        #expect(byDay[d2Early.url] == BurstMember(burstID: 0, position: 0, count: 2))
        #expect(byDay[d2Late.url] == BurstMember(burstID: 0, position: 1, count: 2))
        #expect(byDay[unstamped.url] == nil)

        // Contrast: a 1-day rolling gap merges all three stamped photos into one stack.
        let byRollingDay = BurstGrouping.members(in: [d1Late, d2Early, d2Late, unstamped], rule: .gap(value: 1, unit: .days), calendar: calendar)
        #expect(byRollingDay[d1Late.url] == BurstMember(burstID: 0, position: 0, count: 3))
        #expect(byRollingDay[d2Late.url] == BurstMember(burstID: 0, position: 2, count: 3))
    }

    @Test func seededCalendarDayAndCustomUnitGroupingInvariants() {
        let seed: UInt64 = 0x57AC_2026_1204
        var rng = SeededRNG(seed: seed)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)

        for trial in 0..<80 {
            let count = rng.int(in: 2..<35)
            var photos: [Photo] = []
            for i in 0..<count {
                let captureTime: Date? = rng.int(in: 0..<10) == 0 ? nil : epoch.addingTimeInterval(Double(rng.int(in: 0..<(5 * 86_400))))
                photos.append(Photo(url: URL(fileURLWithPath: "/tmp/s\(trial)_\(i).ARW"),
                                    format: .arw, fileSize: 100, modificationDate: epoch, captureTime: captureTime))
            }

            let byDay = BurstGrouping.members(in: photos, rule: .calendarDay, calendar: calendar)
            let sortedStamped = photos.filter { $0.captureTime != nil }.sorted(by: Photo.isOrderedBefore)
            for photo in photos where photo.captureTime == nil {
                #expect(byDay[photo.url] == nil, "seed=\(seed) trial=\(trial) unstamped photo grouped")
            }
            for i in 0..<sortedStamped.count {
                let p = sortedStamped[i]
                let day = calendar.dateComponents([.era, .year, .month, .day], from: p.captureTime!)
                if let m = byDay[p.url] {
                    #expect(m.count >= 2, "seed=\(seed) trial=\(trial) singleton in calendarDay stack")
                }
                if i + 1 < sortedStamped.count {
                    let next = sortedStamped[i + 1]
                    let nextDay = calendar.dateComponents([.era, .year, .month, .day], from: next.captureTime!)
                    if day == nextDay {
                        #expect(byDay[p.url]?.burstID != nil && byDay[p.url]?.burstID == byDay[next.url]?.burstID,
                                "seed=\(seed) trial=\(trial) same-day photos split")
                    } else if let a = byDay[p.url], let b = byDay[next.url] {
                        #expect(a.burstID != b.burstID, "seed=\(seed) trial=\(trial) different days merged")
                    }
                }
            }

            let unit = StackTimeUnit.allCases[rng.int(in: 0..<StackTimeUnit.allCases.count)]
            let rawValue = unit.clampedValue(Double(rng.int(in: 1..<500)))
            let rule = StackRule.gap(value: rawValue, unit: unit)
            #expect(StackRule(storageValue: rule.storageValue) == rule, "seed=\(seed) trial=\(trial) storage round-trip failed")
            let byGap = BurstGrouping.members(in: photos, rule: rule, calendar: calendar)
            for (_, member) in byGap {
                #expect(member.count >= 2, "seed=\(seed) trial=\(trial) singleton in custom gap stack")
            }
        }
    }

    @Test func gridCoverURLResolvesHiddenCollapsedMembersToCover() {
        let photos = [
            makePhoto("s0.ARW", at: 0.0),
            makePhoto("b0_0.ARW", at: 5.0),
            makePhoto("b0_1.ARW", at: 5.3, decision: Decision(rating: 4)),
            makePhoto("b0_2.ARW", at: 5.6),
            makePhoto("b1_0.ARW", at: 20.0),
            makePhoto("b1_1.ARW", at: 20.4),
            makePhoto("b2_0.ARW", at: 30.0),
            makePhoto("b2_1.ARW", at: 30.2),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
        var state = BurstExpansionState(defaultMode: .collapsed)
        state.setExpanded(2)
        let entries = BurstGrouping.gridEntries(from: photos, members: members, expansion: state)

        // Highest-rated frame is the cover for burst 0; non-cover members resolve to it.
        #expect(BurstGrouping.gridCoverURL(for: photos[1].url, in: entries) == photos[2].url)
        #expect(BurstGrouping.gridCoverURL(for: photos[3].url, in: entries) == photos[2].url)
        #expect(BurstGrouping.gridCoverURL(for: photos[2].url, in: entries) == photos[2].url)

        // Default first-frame cover for unrated burst 1.
        #expect(BurstGrouping.gridCoverURL(for: photos[5].url, in: entries) == photos[4].url)
        #expect(BurstGrouping.gridCoverURL(for: photos[4].url, in: entries) == photos[4].url)

        // Expanded burst members and singletons resolve to themselves.
        #expect(BurstGrouping.gridCoverURL(for: photos[0].url, in: entries) == photos[0].url)
        #expect(BurstGrouping.gridCoverURL(for: photos[6].url, in: entries) == photos[6].url)
        #expect(BurstGrouping.gridCoverURL(for: photos[7].url, in: entries) == photos[7].url)

        // Nil and absent URLs pass through unchanged.
        #expect(BurstGrouping.gridCoverURL(for: nil, in: entries) == nil)
        let missing = URL(fileURLWithPath: "/tmp/missing.ARW")
        #expect(BurstGrouping.gridCoverURL(for: missing, in: entries) == missing)
    }

    @MainActor
    @Test func normalizeForGridEntrySyncsCollapsedCoverAndDropsStaleSelection() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try writeJPEG(named: "01.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "100", in: folder)
        _ = try writeJPEG(named: "02.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "400", in: folder)
        _ = try writeJPEG(named: "03.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "700", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.burstExpansion = BurstExpansionState(defaultMode: .collapsed)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let entries = model.gridEntries
        #expect(entries.count == 1)
        guard case .collapsed(_, _, let memberURLs) = entries[0].burst, memberURLs.count == 3 else {
            Issue.record("Expected 1 collapsed burst of 3 photos")
            return
        }
        let initialCover = entries[0].photo.url
        let hiddenFrame = memberURLs.first { $0 != initialCover }!

        // Simulate stepping to a hidden non-cover frame in Loupe, then returning to Grid.
        #expect(model.setCurrent(hiddenFrame))
        #expect(model.currentURL == hiddenFrame)
        #expect(model.normalizeForGridEntry())
        #expect(model.currentURL == initialCover)
        #expect(model.cullTargets == [initialCover])
        #expect(model.fileActionTargets(in: .grid) == [initialCover])
        #expect(!model.normalizeForGridEntry())

        // Select the old cover in Grid, then rate a different frame in Loupe so the cover changes.
        model.clickInGrid(initialCover, mode: .replace)
        #expect(model.selection.contains(initialCover))
        #expect(model.setCurrent(hiddenFrame))
        model.apply(.setRating(5))
        let newCover = model.gridEntries[0].photo.url
        #expect(newCover == hiddenFrame)

        // Returning to Grid drops stale old-cover selection and keeps currentURL on the new cover.
        #expect(!model.normalizeForGridEntry())
        #expect(!model.selection.contains(initialCover))
        #expect(model.currentURL == newCover)
        #expect(model.cullTargets == [newCover])
        #expect(model.fileActionTargets(in: .grid) == [newCover])
    }

    @MainActor
    @Test func gridBulkSelectionAndFilterSortRespectCollapsedStacks() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        // Lead singleton, 3-frame burst (frame 2 starred 5★ so it is the non-first cover), trailing singleton.
        _ = try writeJPEG(named: "00_lead.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "000", in: folder)
        _ = try writeJPEG(named: "01_b0.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "100", in: folder)
        _ = try writeJPEG(named: "02_b1.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "400", in: folder)
        _ = try writeJPEG(named: "03_b2.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "700", in: folder)
        _ = try writeJPEG(named: "04_tail.jpg", dateTimeOriginal: "2026:10:01 12:00:20", subsec: "000", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.burstExpansion = BurstExpansionState(defaultMode: .collapsed)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let lead = try #require(model.photos.first { $0.name == "00_lead.jpg" }).url
        let b0 = try #require(model.photos.first { $0.name == "01_b0.jpg" }).url
        let b1 = try #require(model.photos.first { $0.name == "02_b1.jpg" }).url
        let b2 = try #require(model.photos.first { $0.name == "03_b2.jpg" }).url
        let tail = try #require(model.photos.first { $0.name == "04_tail.jpg" }).url

        model.apply(.setRating(5), to: b1)
        let expectedGrid = [lead, b1, tail]
        #expect(model.gridEntries.map(\.photo.url) == expectedGrid)

        // selectAll scopes to visible Grid cells only.
        model.selectAll()
        #expect(model.selection.urls == Set(expectedGrid))
        #expect(model.cullTargets == expectedGrid)
        #expect(model.fileActionTargets(in: .grid) == expectedGrid)

        // invertSelection inverts over visible Grid cells and never selects hidden frames.
        model.clickInGrid(lead, mode: .replace)
        model.invertSelection()
        #expect(model.selection.urls == [b1, tail])
        #expect(!model.selection.contains(b0) && !model.selection.contains(b2))

        // select(matching:) skips hidden frames and includes the visible cover.
        model.select(matching: .init(rating: .unrated))
        #expect(model.selection.urls == [lead, tail])
        model.select(matching: .init(rating: .exactly(5)))
        #expect(model.selection.urls == [b1])

        // Loupe selection still operates across all visible frames.
        model.selectAllInLoupe()
        #expect(model.loupeSelection.urls == Set([lead, b0, b1, b2, tail]))
        model.clickInLoupe(lead, mode: .replace)
        model.invertLoupeSelection()
        #expect(model.loupeSelection.urls == Set([b0, b1, b2, tail]))
        model.selectInLoupe(matching: .init(rating: .unrated))
        #expect(model.loupeSelection.urls == Set([lead, b0, b2, tail]))

        // Switching sort from .filename to .captureTime trims newly hidden stack frames from Grid selection.
        model.updateFilter { $0.sortKey = .filename }
        model.selectAll()
        #expect(model.selection.urls == Set([lead, b0, b1, b2, tail]))
        model.updateFilter { $0.sortKey = .captureTime }
        #expect(model.selection.urls == Set(expectedGrid))
    }

    @MainActor
    @Test func gridAdvanceSkipsHiddenBurstFramesAndStepsIntoExpandedLivePhotoVideo() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try writeJPEG(named: "00_lead.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "000", in: folder)
        _ = try writeJPEG(named: "01_b0.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "100", in: folder)
        _ = try writeJPEG(named: "02_b1.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "400", in: folder)
        _ = try writeJPEG(named: "03_b2.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "700", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.burstExpansion = BurstExpansionState(defaultMode: .collapsed)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let lead = try #require(model.photos.first { $0.name == "00_lead.jpg" }).url
        let b1 = try #require(model.photos.first { $0.name == "02_b1.jpg" }).url
        model.apply(.setRating(5), to: b1)
        model.selectNone()
        model.setCurrent(lead)

        // Rating and advancing in Grid lands on the starred non-first cover, not hidden frame b0.
        model.apply(.setRating(3), toAll: model.cullTargets)
        #expect(model.moveInGrid(.next))
        #expect(model.currentURL == b1)
    }

    @MainActor
    @Test func seededGridSelectionRespectsCollapsedStackBoundaries() async throws {
        let seed: UInt64 = 0xB065_C011_A95E_0005
        var rng = SeededRNG(seed: seed)
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try writeJPEG(named: "00.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "000", in: folder)
        _ = try writeJPEG(named: "01.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "100", in: folder)
        _ = try writeJPEG(named: "02.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "400", in: folder)
        _ = try writeJPEG(named: "03.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "700", in: folder)
        _ = try writeJPEG(named: "04.jpg", dateTimeOriginal: "2026:10:01 12:00:20", subsec: "000", in: folder)
        _ = try writeJPEG(named: "05.jpg", dateTimeOriginal: "2026:10:01 12:00:20", subsec: "300", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        model.stopWatcher()

        let burstIDs = Array(model.visibleBurstIDs).sorted()
        for step in 0..<120 {
            let op = rng.int(in: 0..<10)
            switch op {
            case 0:
                if !burstIDs.isEmpty { model.toggleBurst(burstIDs[rng.int(in: 0..<burstIDs.count)]) }
            case 1:
                _ = model.toggleAllBursts()
            case 2:
                model.selectAll()
            case 3:
                model.invertSelection()
            case 4:
                let criteria: SelectionCriteria = rng.int(in: 0..<2) == 0
                    ? .init(rating: .unrated)
                    : .init(rating: .atLeast(rng.int(in: 1..<6)))
                model.select(matching: criteria)
            case 5:
                let entries = model.gridEntries
                if !entries.isEmpty {
                    let target = entries[rng.int(in: 0..<entries.count)].photo.url
                    let mode: FolderModel.ClickMode = [.replace, .toggle, .range][rng.int(in: 0..<3)]
                    model.clickInGrid(target, mode: mode)
                }
            case 6:
                _ = model.moveInGrid(rng.int(in: 0..<2) == 0 ? .next : .previous)
            case 7:
                model.apply(.setRating(rng.int(in: 0..<6)), toAll: model.cullTargets)
                model.normalizeForGridEntry()
            case 8:
                let nextSort: SortKey = rng.int(in: 0..<2) == 0 ? .captureTime : .filename
                model.updateFilter { $0.sortKey = nextSort }
            default:
                model.selectNone()
            }

            let gridURLs = model.gridEntries.map(\.photo.url)
            let gridSet = Set(gridURLs)
            #expect(model.selection.urls.isSubset(of: gridSet),
                    "seed=\(seed) step=\(step) op=\(op): selection contains hidden frame")
            if !model.selection.isEmpty {
                let expectedTargets = gridURLs.filter { model.selection.contains($0) }
                #expect(model.cullTargets == expectedTargets,
                        "seed=\(seed) step=\(step) op=\(op): cullTargets mismatch")
            }
            if op == 6, let current = model.currentURL {
                #expect(gridSet.contains(current),
                        "seed=\(seed) step=\(step): moveInGrid landed on hidden frame")
            }
        }
    }

    @Test func indexAfterStackNeverSkipsFollowingSingletonOrLandsInsideStack() {
        let photos = [
            makePhoto("b0_0.ARW", at: 0.0),
            makePhoto("b0_1.ARW", at: 0.3),
            makePhoto("b0_2.ARW", at: 0.6),
            makePhoto("single.ARW", at: 5.0),
            makePhoto("b1_0.ARW", at: 10.0),
            makePhoto("b1_1.ARW", at: 10.3),
        ]
        let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)

        // From any frame in burst 0, lands on the immediately following singleton (index 3), not burst 1 (index 4).
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 0, members: members) == 3)
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 1, members: members) == 3)
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 2, members: members) == 3)
        // From singleton, lands on first frame of burst 1.
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 3, members: members) == 4)
        // From final stack, returns nil rather than jumping inside the same stack.
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 4, members: members) == nil)
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 5, members: members) == nil)
        // Avoiding the Compare other pane skips only that URL.
        #expect(BurstGrouping.indexAfterStack(in: photos, current: 0, members: members, avoiding: photos[3].url) == 4)

        var collapsed = BurstExpansionState(defaultMode: .collapsed)
        let collapsedEntries = BurstGrouping.gridEntries(from: photos, members: members, expansion: collapsed)
        #expect(BurstGrouping.indexAfterStackInGrid(entries: collapsedEntries, current: 0) == 1)
        #expect(collapsedEntries[1].photo.url == photos[3].url)
        #expect(BurstGrouping.indexAfterStackInGrid(entries: collapsedEntries, current: 2) == nil)

        collapsed.setExpanded(0)
        let expandedEntries = BurstGrouping.gridEntries(from: photos, members: members, expansion: collapsed)
        #expect(BurstGrouping.indexAfterStackInGrid(entries: expandedEntries, current: 0) == 3)
        #expect(expandedEntries[3].photo.url == photos[3].url)
    }

    @Test func indexAfterStackPropertyInvariant() {
        let seed: UInt64 = 0xB470_2026_1229_0001
        var state = seed
        func nextInt(_ upper: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int(((z ^ (z >> 31)) >> 11) % UInt64(max(1, upper)))
        }

        for trial in 0..<200 {
            let count = 1 + nextInt(20)
            var t = 0.0
            var photos: [Photo] = []
            for i in 0..<count {
                t += nextInt(2) == 0 ? 0.3 : 3.0
                photos.append(makePhoto("p\(i).ARW", at: t))
            }
            let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)
            for idx in photos.indices {
                let currentBurst = members[photos[idx].url]?.burstID
                var expectedEnd = idx
                if let currentBurst {
                    while expectedEnd + 1 < photos.count, members[photos[expectedEnd + 1].url]?.burstID == currentBurst {
                        expectedEnd += 1
                    }
                }
                let expected = expectedEnd + 1 < photos.count ? expectedEnd + 1 : nil
                let actual = BurstGrouping.indexAfterStack(in: photos, current: idx, members: members)
                #expect(actual == expected, "seed=\(seed) trial=\(trial) idx=\(idx): \(String(describing: actual)) != \(String(describing: expected))")
            }
        }
    }

    @MainActor
    @Test func rejectRestFollowedByMoveAfterBurstWorksWithHideRejectedOffAndOn() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        _ = try writeJPEG(named: "00_b0.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "000", in: folder)
        _ = try writeJPEG(named: "01_b1.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "300", in: folder)
        _ = try writeJPEG(named: "02_b2.jpg", dateTimeOriginal: "2026:10:01 12:00:00", subsec: "600", in: folder)
        _ = try writeJPEG(named: "03_single.jpg", dateTimeOriginal: "2026:10:01 12:00:05", subsec: "000", in: folder)
        _ = try writeJPEG(named: "04_b1_0.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "000", in: folder)
        _ = try writeJPEG(named: "05_b1_1.jpg", dateTimeOriginal: "2026:10:01 12:00:10", subsec: "300", in: folder)

        let model = FolderModel()
        model.stackRule = .gap(value: 1, unit: .seconds)
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        model.stopWatcher()

        let b0 = try #require(model.photos.first { $0.name == "00_b0.jpg" }).url
        let single = try #require(model.photos.first { $0.name == "03_single.jpg" }).url
        model.setCurrent(b0)
        _ = model.rejectRestOfBurst(keeping: [b0])
        #expect(model.moveAfterBurst())
        #expect(model.currentURL == single)

        model.updateFilter { $0.rejects = .hideRejected; $0.isOn = true }
        model.setCurrent(b0)
        #expect(model.moveAfterBurstInGrid())
        #expect(model.currentURL == single)

        // BUG-34: non-capture-time sort disables post-stack advance in both Loupe and Grid.
        model.updateFilter { $0.sortKey = .filename; $0.rejects = .showAll; $0.isOn = false }
        model.setCurrent(b0)
        #expect(!model.moveAfterBurst())
        #expect(!model.moveAfterBurstInGrid())
        #expect(model.currentURL == b0)
    }
}
