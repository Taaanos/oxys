import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Imaging

@Suite struct JXLWorkflowTests {
    private enum Fixtures {
        /// 64x48 16-bit lossless Display P3: 25% pure white (x<16), 25% pure black (16<=x<32), 50% mid-gray.
        static let p3_16bit = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAA9anhsY/8Ky/ADkMmNCAABAJwASzhpmMqD9ysoCIA7Nm4M1r8XiAEAEJMBIADX/x8At////+c1BFQG")!
        /// 64x48 16-bit lossy Rec. 2020 (Image I/O reports nil CGColorSpace on macOS 27).
        static let rec2020_16bit = Data(base64Encoded: "/wrL8JOQpwgAE4gCANAAtZ/gJYzN9sIgIQAuuIsVY7x4TWJxBsBBECUAgMkcJB5B40AYIL8wAmTNGGeOnbbgPW0lCQ==")!
        /// 4000x3000 (12 MP) lossy JXL.
        static let large4000x3000 = Data(base64Encoded: "/wq6XRsAEwgBABDAIAxCHczBDQRAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAGcTKA2IkpVJkCDhniWAc2XhAwIFkPU5xb7BR3j86PT5Q/AEBBhi8olm86IHjSOFj4ddwzHA3wLOE6A5EjFtpZl57vRwKj8wBgCykH3mLCaxJf8PJBoDQJaPxmx69uxM96/9/xdJIpSCSeCAGBwbV/8qMADo3aSh1fD8LSlLDuGMThkVcSkpGoiSlUmQIOGeJYBzZeEDAgWQ9TnFvsFHePzo9PlD8AQEGGLyiWbzogeNI4WPh13DMcDfAs4ToDkSMW2lmXnu9HAqPzAGALKQfeYsJrEl/w8kUwAQ84vGbHr27Ez3r/2fF0kilIJJ4IAYHBvXUIEAoIPHLeJLErDYSjTplBRRGRVxKSkaiJKVSZAg4Z4lgHNl4QMCBZD1OcW+wUd4/Oj0+UPwBAQYYvKJZvOiB40jhY+HXcMxwN8CzhOgORIxbaWZee70cCo/MAYAspB95iwmsSX/DyQWAPB/i+5M96/9t4skEUrBJHBADI6NS2gAuZILfWDX1KvOmxQNiJKVSZAg4Z4lgHNl4QMCBZD1OcW+wUd4/Oj0+UPwBAQYYvKJZvOiB40jhY+HXcMxwN8CzhOgORIxbaWZee70cCo/MAYAspB95iwmsSX/DySd94fuTPevXYuLJBFKwSRwQAyOjRtRvVTw0G/v+zDwDpgUDQcOABIARRiL3QUASCuyZ6fWsXTHl4fAvY/wBGL0hU4Vj/69Fo+BTgpNqiRIkCBBwvtjAA4AADUAAAAAAAAAAAEBAQEBAQEBAAAAAAAAAAABAQEBAQEBAQAAAAAAAAAAAQEBAQEBAQEAAAAAAAAAAAEBAQEBAQEBAAAAAAAAAAABAQEBAQEBAQAAAAAAAAAAAQEBAQEBAQEAAAAAAAAAAAEBAQEBAQEBAAAAAAAAAAABAQEBAQEBAQICAgICAgICAwMDAwMDAwMCAgICAgICAgMDAwMDAwMDAgICAgICAgIDAwMDAwMDAwICAgICAgICAwMDAwMDAwM=")!
        /// 48x32 lossless with alpha.
        static let alphaLossless = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CsXAguJCAAAAR2Jyb2JFeGlmG0cAAAQ+f/dvGwywF8WRjyCiRE8nxwe1f6cDlbU0y1M2CYXge9DOcPsb/Uc5CjbRacFXsRwfc5z7FgAAAAA3anhscIAAAAEIABAAlABLGJOOhYMJAIGM4+UCMgBM7/coULHKzj8ZZlY2wS81S/EIOIoA")!
        /// Animated bare JXL.
        static let animBare = Data(base64Encoded: "/wpDBANIKC4JABOQTFAAdAC1n+AljM32wiAh4Qxxt+dCNQ9Y4jhg+YChKKCSBAATkCwKAHgAtZ/gJYzN9sIgIeEIcTf3lJpngB3KQUcNGIoCKkkA")!
    }

    private func write(_ data: Data, in dir: URL, named name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func representativeHighBitDepthWideGamutAlphaAndLargeJXLDecodeAndHistogram() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-jxl-wf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 16-bit Display P3: preserves profile, reaches native pixels, and computes accurate clipping histogram.
        let p3URL = try write(Fixtures.p3_16bit, in: dir, named: "p3-16bit.jxl")
        let p3Source = try PreviewSource.open(p3URL, isRaw: false)
        let p3Loupe = try p3Source.decodeLoupe(maxPixelSize: 8192, deferred: true)
        #expect(p3Loupe.image.width == 64 && p3Loupe.image.height == 48)
        #expect(p3Loupe.image.bitsPerComponent >= 10)
        #expect(p3Loupe.image.colorSpace?.name == CGColorSpace.displayP3 as CFString)
        let p3Hist = try #require(Histogram.compute(p3Loupe.image, source: .preview))
        #expect(abs(p3Hist.clippedHighlightsPercent - 25.0) < 1.0)
        #expect(abs(p3Hist.clippedShadowsPercent - 25.0) < 1.0)

        // 16-bit Rec. 2020 (even when Image I/O returns nil CGColorSpace): decodes and computes histogram cleanly.
        let recURL = try write(Fixtures.rec2020_16bit, in: dir, named: "rec2020-16bit.jxl")
        let recLoupe = try PreviewSource.open(recURL, isRaw: false).decodeLoupe(maxPixelSize: 8192, deferred: true)
        #expect(recLoupe.image.width == 64 && recLoupe.image.height == 48)
        let recHist = try #require(Histogram.compute(recLoupe.image, source: .preview))
        #expect(recHist.pixelCount == 64 * 48)

        // Alpha JXL: histogram succeeds without crashing.
        let alphaURL = try write(Fixtures.alphaLossless, in: dir, named: "alpha.jxl")
        let alphaLoupe = try PreviewSource.open(alphaURL, isRaw: false).decodeLoupe()
        #expect(alphaLoupe.image.hasAlphaChannel)
        #expect(Histogram.compute(alphaLoupe.image, source: .preview) != nil)

        // Large 4000x3000 JXL: subsampled quick-frame returns nil immediately, Loupe reaches native 4000x3000,
        // and Grid scales to 512x384.
        let largeURL = try write(Fixtures.large4000x3000, in: dir, named: "large.jxl")
        let largeSource = try PreviewSource.open(largeURL, isRaw: false)
        #expect(largeSource.loupeLongEdge == 4000)
        #expect(try largeSource.decodeLoupe(subsampledBy: 2) == nil)
        let largeLoupe = try largeSource.decodeLoupe(maxPixelSize: 8192, deferred: true)
        #expect(largeLoupe.image.width == 4000 && largeLoupe.image.height == 3000)
        #expect(largeLoupe.sourceDisplaySize == (4000, 3000))
        let largeGrid = try largeSource.decodeGrid(longEdge: 512)
        #expect(largeGrid.image.width == 512 && largeGrid.image.height == 384)
    }

    @Test func pipelineCachesPrefetchesEvictsAndPropagatesJXLFailuresWithoutStaleFrames() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-jxl-pipe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let u1 = try write(Fixtures.p3_16bit, in: dir, named: "a.jxl")
        let u2 = try write(Fixtures.rec2020_16bit, in: dir, named: "b.jxl")
        let u3 = try write(Fixtures.alphaLossless, in: dir, named: "c.jxl")
        let bad = try write(Fixtures.animBare, in: dir, named: "anim.jxl")

        let now = Date()
        let k1 = FrameKey(url: u1, fileSize: Fixtures.p3_16bit.count, modified: now, isRaw: false)
        let k2 = FrameKey(url: u2, fileSize: Fixtures.rec2020_16bit.count, modified: now, isRaw: false)
        let k3 = FrameKey(url: u3, fileSize: Fixtures.alphaLossless.count, modified: now, isRaw: false)
        let kBad = FrameKey(url: bad, fileSize: Fixtures.animBare.count, modified: now, isRaw: false)

        // Budget fits 2 frames (200 bytes) so loading a 3rd evicts the oldest.
        let pipeline = FramePipeline<Int>(budget: 200) { key in
            let source = try PreviewSource.open(key.url, isRaw: key.isRaw)
            let decoded = try source.decodeLoupe(maxPixelSize: 8192, deferred: true)
            return LoadedFrame(frame: decoded.image.width * decoded.image.height, cost: 100)
        }

        // Load k1 and prefetch k2.
        let f1 = try await pipeline.frame(for: k1, prefetch: [k2])
        #expect(f1 == 64 * 48)
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await pipeline.isIdle), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await pipeline.isIdle)
        #expect(await pipeline.isCached(k1))
        #expect(await pipeline.isCached(k2))

        // Loading k3 exceeds the 200-byte budget and evicts the LRU entry.
        let f3 = try await pipeline.frame(for: k3, prefetch: [])
        #expect(f3 == 32 * 24)
        #expect(await pipeline.isCached(k3))
        #expect(await pipeline.cachedBytes <= 200)

        // Animated JXL propagates PreviewError.unsupported through the pipeline.
        do {
            _ = try await pipeline.frame(for: kBad, prefetch: [])
            Issue.record("Expected PreviewError.unsupported for animated JXL")
        } catch PreviewError.unsupported {
        }
    }
}
