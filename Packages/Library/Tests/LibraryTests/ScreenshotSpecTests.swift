import Foundation
@testable import Library
import Testing

@Test func screenshotSpecDecodesFullPartialAndEmptyJSON() throws {
    let empty = try ScreenshotSpec.decode(from: Data("{}".utf8))
    #expect(empty == .empty)

    let json = """
    {
      "tabs": ["CamA", "CamB"],
      "mergedTabs": ["CamA", "CamB"],
      "stackRule": "calendarDay",
      "collapseAllStacks": false,
      "collapsedStacks": ["2026-10-01", "DSC0002.ARW"],
      "ratings": {
        "DSC0001.ARW": { "stars": 5, "label": "Red" },
        "DSC0002.ARW": { "rejected": true }
      },
      "compare": { "select": "DSC0001.ARW", "candidate": "DSC0003.ARW", "unlink": true, "candidatePan": { "x": 12, "y": -8 } },
      "lightTable": { "photos": ["DSC0001.ARW"], "columns": "3" }
    }
    """
    let decoded = try ScreenshotSpec.decode(from: Data(json.utf8))
    #expect(decoded.tabs == ["CamA", "CamB"])
    #expect(decoded.stackRule == "calendarDay")
    #expect(decoded.ratings?["DSC0001.ARW"]?.stars == 5)
    #expect(decoded.ratings?["DSC0002.ARW"]?.rejected == true)
    #expect(decoded.compare?.candidatePan == ScreenshotPanOffset(x: 12, y: -8))
    #expect(decoded.lightTable?.columns == "3")
}

@Test func screenshotWindowGeometryFitsAndCentersAspectRatio() {
    let cases: [(x: Double, y: Double, w: Double, h: Double, expW: Double, expH: Double)] = [
        (0, 0, 1440, 875, 1440, 847),
        (0, 0, 1512, 944, 1512, 889),
        (0, 25, 2560, 1000, 1700, 1000),
        (100, 50, 800, 900, 800, 471),
    ]
    for c in cases {
        let rect = ScreenshotWindowGeometry.fittingFrame(visibleX: c.x, visibleY: c.y, visibleWidth: c.w, visibleHeight: c.h)
        #expect(rect.width == c.expW)
        #expect(rect.height == c.expH)
        #expect(rect.x >= c.x && rect.x + rect.width <= c.x + c.w)
        #expect(rect.y >= c.y && rect.y + rect.height <= c.y + c.h)
        let ratioError = abs((rect.width / rect.height) - (1600.0 / 941.0))
        #expect(ratioError < 0.005)
    }
}

@Test func screenshotShotSelectorDefaultsAndBurstMatching() throws {
    let cal = Calendar(identifier: .gregorian)
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    var calendar = cal
    calendar.timeZone = utc

    let d1 = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12, minute: 0, second: 0)))
    let d2 = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12, minute: 0, second: 0, nanosecond: 300_000_000)))
    let d3 = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 15, minute: 0, second: 0)))
    let d4 = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 15, minute: 0, second: 0, nanosecond: 400_000_000)))

    func makePhoto(_ name: String, format: PhotoFormat, at date: Date, decision: Decision = .none) -> Photo {
        var photo = Photo(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            format: format,
            fileSize: 1,
            modificationDate: date,
            captureTime: date
        )
        photo.decision = decision
        return photo
    }

    let photos = [
        makePhoto("a.jpg", format: .jpeg, at: d1, decision: Decision(rating: 2)),
        makePhoto("b1.ARW", format: .arw, at: d1, decision: Decision(rating: 5)),
        makePhoto("b2.ARW", format: .arw, at: d2, decision: Decision(rating: 3)),
        makePhoto("c1.ARW", format: .arw, at: d3, decision: Decision(rating: -1)),
        makePhoto("c2.ARW", format: .arw, at: d4, decision: .none),
    ]
    let members = BurstGrouping.members(in: photos, gapSeconds: 1.0)

    #expect(ScreenshotShotSelector.parseStackRule("calendarDay") == .calendarDay)
    #expect(ScreenshotShotSelector.parseStackRule("0.5s") == .gap(value: 0.5, unit: .seconds))
    #expect(ScreenshotShotSelector.defaultInspectPhoto(in: photos)?.name == "b1.ARW")
    let pair = try #require(ScreenshotShotSelector.defaultComparePair(in: photos, members: members))
    #expect(pair.select.name == "b1.ARW" && pair.candidate.name == "b2.ARW")

    let lt = ScreenshotShotSelector.defaultLightTablePhotos(in: photos, limit: 3)
    #expect(lt.map(\.name) == ["b1.ARW", "b2.ARW", "a.jpg"])

    let byDate = ScreenshotShotSelector.matchingBurstIDs(identifiers: ["2026-10-02"], in: photos, members: members, timeZone: utc)
    let byName = ScreenshotShotSelector.matchingBurstIDs(identifiers: ["b2.ARW"], in: photos, members: members, timeZone: utc)
    #expect(byDate.count == 1)
    #expect(byName.count == 1)
    #expect(byDate != byName)
}
