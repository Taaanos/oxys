import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Canvas

@Suite struct JXLOverlaysTests {
    /// 64x48 16-bit lossless Display P3: x<16 white (25%), 16<=x<32 black (25%), x>=32 mid-gray (50%).
    private static let p3_16bit = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAJanhsbAoAAAA9anhsY/8Ky/ADkMmNCAABAJwASzhpmMqD9ysoCIA7Nm4M1r8XiAEAEJMBIADX/x8At////+c1BFQG")!
    /// 48x32 lossy JXL with codestream Orientation 6 (.right) -> 32x48 upright.
    private static let orient6 = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAUanhscAAAAAD/CgctkFBcEgAAAEticm9iRXhpZhtTAAAEqnZ7f00TBxQFUSRPEFGi75TTwALkQJMWXG7nw8YYeKrVU7SZnN9BaOJ90eE/WgzbHFwyIFbkltkFAAAAADxqeGxwgAAAAQATiAIApAC1n+AljM32wiAhAC6IkVJkZGSDWM+zAIKh9ATA/QwUJmcpbECA0bKSBA==")!
    /// 64x48 16-bit lossy Rec. 2020 (Image I/O returns nil CGColorSpace on macOS 27).
    private static let rec2020_16bit = Data(base64Encoded: "/wrL8JOQpwgAE4gCANAAtZ/gJYzN9sIgIQAuuIsVY7x4TWJxBsBBECUAgMkcJB5B40AYIL8wAmTNGGeOnbbgPW0lCQ==")!
    /// 4000x3000 (12 MP) lossy JXL.
    private static let large4000x3000 = Data(base64Encoded: "/wq6XRsAEwgBABDAIAxCHczBDQRAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAARAAGcTKA2IkpVJkCDhniWAc2XhAwIFkPU5xb7BR3j86PT5Q/AEBBhi8olm86IHjSOFj4ddwzHA3wLOE6A5EjFtpZl57vRwKj8wBgCykH3mLCaxJf8PJBoDQJaPxmx69uxM96/9/xdJIpSCSeCAGBwbV/8qMADo3aSh1fD8LSlLDuGMThkVcSkpGoiSlUmQIOGeJYBzZeEDAgWQ9TnFvsFHePzo9PlD8AQEGGLyiWbzogeNI4WPh13DMcDfAs4ToDkSMW2lmXnu9HAqPzAGALKQfeYsJrEl/w8kUwAQ84vGbHr27Ez3r/2fF0kilIJJ4IAYHBvXUIEAoIPHLeJLErDYSjTplBRRGRVxKSkaiJKVSZAg4Z4lgHNl4QMCBZD1OcW+wUd4/Oj0+UPwBAQYYvKJZvOiB40jhY+HXcMxwN8CzhOgORIxbaWZee70cCo/MAYAspB95iwmsSX/DyQWAPB/i+5M96/9t4skEUrBJHBADI6NS2gAuZILfWDX1KvOmxQNiJKVSZAg4Z4lgHNl4QMCBZD1OcW+wUd4/Oj0+UPwBAQYYvKJZvOiB40jhY+HXcMxwN8CzhOgORIxbaWZee70cCo/MAYAspB95iwmsSX/DySd94fuTPevXYuLJBFKwSRwQAyOjRtRvVTw0G/v+zDwDpgUDQcOABIARRiL3QUASCuyZ6fWsXTHl4fAvY/wBGL0hU4Vj/69Fo+BTgpNqiRIkCBBwvtjAA4AADUAAAAAAAAAAAEBAQEBAQEBAAAAAAAAAAABAQEBAQEBAQAAAAAAAAAAAQEBAQEBAQEAAAAAAAAAAAEBAQEBAQEBAAAAAAAAAAABAQEBAQEBAQAAAAAAAAAAAQEBAQEBAQEAAAAAAAAAAAEBAQEBAQEBAAAAAAAAAAABAQEBAQEBAQICAgICAgICAwMDAwMDAwMCAgICAgICAgMDAwMDAwMDAgICAgICAgIDAwMDAwMDAwICAgICAgICAwMDAwMDAwM=")!

    private static func decodeJXL(_ data: Data) throws -> (image: CGImage, orientation: CGImagePropertyOrientation) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let raw = props?[kCGImagePropertyOrientation] as? UInt32
        let orientation = raw.flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
        return (image, orientation)
    }

    @Test func jxlClippingFocusPeakingColorProfileAndOrientationWorkOnGPU() async throws {
        let gpu = try #require(LoupeGPU.shared)

        // 16-bit Display P3 JXL: color profile preserved, clipping matches 25% highlight + 25% shadow,
        // focus peaking detects the sharp black/white/gray edges in both modes.
        let p3 = try Self.decodeJXL(Self.p3_16bit)
        let (preparedP3, _) = try #require(try await gpu.prepare(p3.image, orientation: p3.orientation) { _ in true })
        #expect(preparedP3.displaySize == CGSize(width: 64, height: 48))
        #expect(preparedP3.colorSpace.name == CGColorSpace.displayP3 as CFString)

        let stats = try #require(gpu.clippingStats(of: preparedP3, thresholds: ClippingThresholds()))
        #expect(stats.totalPixels == 64 * 48)
        #expect(stats.highlightPixels == 16 * 48)
        #expect(stats.shadowPixels == 16 * 48)

        let edgesDensity = try #require(gpu.peakingDensity(of: preparedP3, style: PeakingStyle(mode: .edges)))
        let fineDensity = try #require(gpu.peakingDensity(of: preparedP3, style: PeakingStyle(mode: .fineDetail)))
        #expect(edgesDensity > 0.01)
        #expect(fineDensity > 0.01)

        // Orientation 6 JXL swaps upright displaySize to 32x48.
        let rot = try Self.decodeJXL(Self.orient6)
        let preparedRot = try #require(gpu.prepare(rot.image, orientation: rot.orientation))
        #expect(preparedRot.orientation == .right)
        #expect(preparedRot.displaySize == CGSize(width: 32, height: 48))

        // 16-bit Rec. 2020 JXL (nil CGColorSpace) uploads cleanly without failing.
        let rec = try Self.decodeJXL(Self.rec2020_16bit)
        let preparedRec = try #require(gpu.prepare(rec.image, orientation: rec.orientation))
        #expect(preparedRec.displaySize == CGSize(width: 64, height: 48))

        // Large 4000x3000 JXL uploads at native pixel dimensions for full-resolution 1:1 zoom.
        let large = try Self.decodeJXL(Self.large4000x3000)
        let preparedLarge = try #require(gpu.prepare(large.image, orientation: large.orientation))
        #expect(preparedLarge.displaySize == CGSize(width: 4000, height: 3000))
    }
}
