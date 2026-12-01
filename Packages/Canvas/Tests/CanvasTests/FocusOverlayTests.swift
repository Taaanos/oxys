import CoreGraphics
import Metal
import Testing
@testable import Canvas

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

    mutating func cgFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        let u = CGFloat(next() & 0x001F_FFFF_FFFF_FFFF) / CGFloat(0x0020_0000_0000_0000)
        return range.lowerBound + u * (range.upperBound - range.lowerBound)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool() -> Bool { (next() & 1) == 1 }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

private func hex(_ seed: UInt64) -> String { "0x" + String(seed, radix: 16, uppercase: true) }

@Suite struct FocusOverlayTests {
    @Test func boxMarkEmitsFourEdgesWithOutlinesBeforeStrokesAndMinimumSize() {
        let view = CGSize(width: 2000, height: 1500)
        let image = CGRect(x: 200, y: 150, width: 1600, height: 1200)

        // Small box gets clamped to 12 pt minimum (24 px at 2x), no center ticks because < 36 pt (72 px).
        let small = FocusOverlayGeometry.rects(
            for: [FocusMark(center: CGPoint(x: 0.5, y: 0.5), size: CGSize(width: 0.002, height: 0.002))],
            imageRect: image, viewSize: view, backingScale: 2
        )
        #expect(small.count == 8)
        let outlines = small.filter { $0.role == .outline }
        let strokes = small.filter { $0.role == .stroke }
        #expect(outlines.count == 4 && strokes.count == 4)
        #expect(small.prefix(4).allSatisfy { $0.role == .outline })
        #expect(small.suffix(4).allSatisfy { $0.role == .stroke })
        // Top and bottom bars span the 24 px minimum width; left and right trim cleanly between them (24 - 2*4 = 16 px).
        #expect(strokes[0].rect.width == 24 && strokes[1].rect.width == 24)
        #expect(strokes[2].rect.height == 16 && strokes[3].rect.height == 16)
        for group in [outlines, strokes] {
            for (i, a) in group.enumerated() {
                for b in group[(i + 1)...] {
                    let hit = a.rect.intersection(b.rect)
                    #expect(hit.isNull || hit.width <= 0 || hit.height <= 0, "Overlapping box quads: \(a.rect) and \(b.rect)")
                }
            }
        }

        // Large box (>= 36 pt at 1x) includes 4 center ticks (8 bars total -> 16 rects).
        let large = FocusOverlayGeometry.rects(
            for: [FocusMark(center: CGPoint(x: 0.5, y: 0.5), size: CGSize(width: 0.1, height: 0.1))],
            imageRect: image, viewSize: view, backingScale: 1
        )
        #expect(large.count == 16)
        #expect(large.prefix(8).allSatisfy { $0.role == .outline })
        #expect(large.suffix(8).allSatisfy { $0.role == .stroke })
    }

    @Test func pointOnlyMarkDrawsOpenCrosshairLeavingCenterClear() {
        let view = CGSize(width: 1000, height: 800)
        let image = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let rects = FocusOverlayGeometry.rects(
            for: [FocusMark(center: CGPoint(x: 0.5, y: 0.5), size: nil)],
            imageRect: image, viewSize: view, backingScale: 2
        )
        #expect(rects.count == 8)
        let center = CGPoint(x: 500, y: 400)
        for item in rects {
            #expect(!item.rect.contains(center), "Crosshair rect \(item.rect) overlapped center")
        }
    }

    @Test func marksAreClippedToPhotoAndViewportBounds() {
        let view = CGSize(width: 500, height: 400)
        let image = CGRect(x: 100, y: 50, width: 500, height: 400) // Extends past right and bottom of view.
        let clip = image.intersection(CGRect(origin: .zero, size: view))

        let edgeRects = FocusOverlayGeometry.rects(
            for: [FocusMark(center: CGPoint(x: 0.8, y: 0.5), size: nil)],
            imageRect: image, viewSize: view, backingScale: 1
        )
        #expect(!edgeRects.isEmpty)
        for item in edgeRects {
            #expect(clip.contains(item.rect))
        }

        // Out-of-bounds [0, 1] centers are skipped cleanly.
        let invalid = FocusOverlayGeometry.rects(
            for: [FocusMark(center: CGPoint(x: 1.1, y: 0.5)), FocusMark(center: CGPoint(x: 0.5, y: -0.1))],
            imageRect: image, viewSize: view, backingScale: 1
        )
        #expect(invalid.isEmpty)
    }

    @Test func focusOverlayGPURendersBoxAndPointPixels() throws {
        let gpu = try #require(LoupeGPU.shared)
        let focusGPU = try #require(gpu.focusOverlay)
        let width = 200, height = 200
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try #require(gpu.device.makeTexture(descriptor: descriptor))
        let buffer = try #require(gpu.queue.makeCommandBuffer())

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
        pass.colorAttachments[0].storeAction = .store
        let encoder = try #require(buffer.makeRenderCommandEncoder(descriptor: pass))

        let imageRect = CGRect(x: 0, y: 0, width: width, height: height)
        let marks = [
            FocusMark(center: CGPoint(x: 0.25, y: 0.5), size: CGSize(width: 0.2, height: 0.2)), // box 40x40 centered at (50, 100)
            FocusMark(center: CGPoint(x: 0.75, y: 0.5), size: nil), // crosshair centered at (150, 100)
        ]
        let rects = FocusOverlayGeometry.rects(for: marks, imageRect: imageRect, viewSize: CGSize(width: width, height: height), backingScale: 1)
        focusGPU.draw(rects: rects, in: CGSize(width: width, height: height), encoder: encoder)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)

        func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
            let i = (y * width + x) * 4
            return (bytes[i + 2], bytes[i + 1], bytes[i])
        }
        func isGreen(_ x: Int, _ y: Int) -> Bool {
            let p = pixel(x, y)
            return p.g > 200 && p.r < 90 && p.b < 130
        }
        func isDark(_ x: Int, _ y: Int) -> Bool {
            let p = pixel(x, y)
            return p.g < 60 && p.r < 60 && p.b < 60
        }
        func isGray(_ x: Int, _ y: Int) -> Bool {
            let p = pixel(x, y)
            return abs(Int(p.r) - 128) <= 3 && abs(Int(p.g) - 128) <= 3 && abs(Int(p.b) - 128) <= 3
        }

        // Box around (50, 100) with size (40, 40): top bar sits at y = 80...81, x = 30...69, halo at y = 79.
        #expect(isGreen(50, 80))
        #expect(isDark(50, 79))
        #expect(isGray(50, 100))

        // Open crosshair around (150, 100): exact center remains background gray; left arm (x = 135, y = 100) is green, halo above it is dark.
        #expect(isGray(150, 100))
        #expect(isGreen(135, 100))
        #expect(isDark(135, 98))
    }

    @Test(arguments: [UInt64(0xF101), 0xF102, 0xF103, 0xF104])
    func focusOverlayGeometryInvariants(seed: UInt64) {
        var rng = SeededRNG(seed: seed)
        var nonEmptySteps = 0

        for step in 0..<250 {
            let viewSize = CGSize(width: rng.cgFloat(in: 200...3840), height: rng.cgFloat(in: 200...2160))
            let imageRect = CGRect(
                x: rng.cgFloat(in: -1000...1000),
                y: rng.cgFloat(in: -1000...1000),
                width: rng.cgFloat(in: 200...6000),
                height: rng.cgFloat(in: 200...6000)
            )
            let scale = rng.pick([CGFloat(1), 2, 3])
            let count = rng.int(in: 0...10)
            var marks: [FocusMark] = []
            for _ in 0..<count {
                let c = CGPoint(x: rng.cgFloat(in: 0...1), y: rng.cgFloat(in: 0...1))
                let s: CGSize? = rng.bool() ? CGSize(width: rng.cgFloat(in: 0.001...0.4), height: rng.cgFloat(in: 0.001...0.4)) : nil
                marks.append(FocusMark(center: c, size: s))
            }

            let rects = FocusOverlayGeometry.rects(for: marks, imageRect: imageRect, viewSize: viewSize, backingScale: scale)
            let clip = imageRect.intersection(CGRect(origin: .zero, size: viewSize))
            if !rects.isEmpty { nonEmptySteps += 1 }

            let safeMargin = 20 * scale
            if !clip.isNull && clip.width > safeMargin * 2 && clip.height > safeMargin * 2 {
                let inner = clip.insetBy(dx: safeMargin, dy: safeMargin)
                let hasVisibleMark = marks.contains { mark in
                    let p = CGPoint(x: imageRect.minX + mark.center.x * imageRect.width,
                                    y: imageRect.minY + mark.center.y * imageRect.height)
                    return inner.contains(p)
                }
                if hasVisibleMark {
                    #expect(!rects.isEmpty, "seed=\(hex(seed)) step=\(step): visible mark produced no rects")
                }
            }

            var seenStroke = false
            for item in rects {
                #expect(item.rect.width.isFinite && item.rect.height.isFinite && item.rect.width > 0 && item.rect.height > 0,
                        "seed=\(hex(seed)) step=\(step): invalid quad size \(item.rect)")
                #expect(clip.minX - 1e-6 <= item.rect.minX && item.rect.maxX <= clip.maxX + 1e-6 &&
                        clip.minY - 1e-6 <= item.rect.minY && item.rect.maxY <= clip.maxY + 1e-6,
                        "seed=\(hex(seed)) step=\(step): quad \(item.rect) escaped clip \(clip)")
                if item.role == .stroke { seenStroke = true }
                if item.role == .outline {
                    #expect(!seenStroke, "seed=\(hex(seed)) step=\(step): outline emitted after stroke")
                }
            }

            if count == 1 {
                let outlines = rects.filter { $0.role == .outline }
                let strokes = rects.filter { $0.role == .stroke }
                for group in [outlines, strokes] {
                    for (i, a) in group.enumerated() {
                        for b in group[(i + 1)...] {
                            let hit = a.rect.intersection(b.rect)
                            #expect(hit.isNull || hit.width <= 1e-6 || hit.height <= 1e-6,
                                    "seed=\(hex(seed)) step=\(step): overlapping quads \(a.rect) and \(b.rect)")
                        }
                    }
                }
            }

            if count == 1, let single = marks.first, single.size == nil {
                let cx = (imageRect.minX + single.center.x * imageRect.width).rounded()
                let cy = (imageRect.minY + single.center.y * imageRect.height).rounded()
                let pt = CGPoint(x: cx, y: cy)
                for item in rects {
                    #expect(!item.rect.contains(pt), "seed=\(hex(seed)) step=\(step): point crosshair obscured center \(pt)")
                }
            }
        }
        #expect(nonEmptySteps > 0, "seed=\(hex(seed)): no step produced any rects")
    }
}
