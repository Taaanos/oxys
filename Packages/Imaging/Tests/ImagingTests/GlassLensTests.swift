import CoreGraphics
import Testing
@testable import Imaging

private func solid(_ width: Int, _ height: Int, gray: CGFloat) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: gray, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    var bytes = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
}

@Test func lensIsTheRequestedSquare() throws {
    let lens = try #require(GlassLens.apply(to: solid(160, 120, gray: 0.5), edge: 96, background: 0.2))
    #expect(lens.width == 96 && lens.height == 96)
}

@Test func lensLeavesTheMiddleFlatAndTheCornersClear() throws {
    let lens = try #require(GlassLens.apply(to: solid(160, 160, gray: 0.5), edge: 160, background: 0.2))
    let middle = pixel(lens, 80, 80)
    let flat = pixel(lens, 40, 80)               // inside the rim, on the same flat picture
    #expect(middle.r == flat.r && middle.a == 255)
    #expect(pixel(lens, 0, 0).a == 0)            // outside the rounded corner
    #expect(pixel(lens, 159, 159).a == 0)
    #expect(pixel(lens, 80, 1).a > 0)            // the straight edge is inside the shape
}

@Test func rimIsLitOnTheTopLeftAndShadedOnTheBottomRight() throws {
    let lens = try #require(GlassLens.apply(to: solid(160, 160, gray: 0.5), edge: 160, background: 0.5))
    let flat = pixel(lens, 80, 80).r
    let lit = pixel(lens, 40, 8), shaded = pixel(lens, 120, 151)
    #expect(lit.r > flat + 5)
    #expect(shaded.r < flat - 5)
}

@Test func tooSmallAnEdgeIsRefused() {
    #expect(GlassLens.apply(to: solid(10, 10, gray: 0.5), edge: 4, background: 0.2) == nil)
}

@Test func overlayIsDrawnUnderTheGlass() throws {
    // A red square in the middle: the lens keeps the middle flat, so the mark shows there unchanged.
    let lens = try #require(GlassLens.apply(to: solid(160, 160, gray: 0.5), edge: 160, background: 0.2) { ctx in
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 60, y: 60, width: 40, height: 40))
    })
    let mark = pixel(lens, 80, 80)
    #expect(mark.r > 200 && mark.g < 40)
    #expect(pixel(lens, 40, 80).g > 100)    // beside the mark the picture is untouched
}

@Test func overlayNearTheEdgeIsBentByTheRim() throws {
    let marked = try #require(GlassLens.apply(to: solid(160, 160, gray: 0.5), edge: 160, background: 0.2) { ctx in
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 16, width: 160, height: 10))   // a stripe 16 to 26 px from the bottom edge, rows 134 to 143
    })
    let inside = pixel(marked, 80, 138)
    #expect(inside.r > 180 && inside.g < 30)
    // On a flat picture row 152 is gray background outside the stripe. The rim samples from further in (~row 143),
    // bending the red stripe outward to row 152.
    let bent = pixel(marked, 80, 152)
    #expect(bent.r > 160 && bent.g < 30)
    let control = pixel(marked, 80, 100)
    #expect(control.g > 100)
}

@Test func lensWithoutAPictureIsTheBackgroundUnderGlass() throws {
    // A cell whose thumbnail has not loaded still shows its lens (D-13): flat background, clear corners, lit rim.
    let lens = try #require(GlassLens.apply(to: nil, edge: 160, background: 0.5))
    let flat = pixel(lens, 80, 80)
    #expect(flat.r == pixel(lens, 40, 80).r && flat.a == 255)
    #expect(pixel(lens, 0, 0).a == 0)
    #expect(pixel(lens, 40, 8).r > flat.r + 5)
}

@Test func theSameSizeGivesTheSameLensEveryTime() throws {
    // The second call uses the kept plan; it must not differ from the first.
    var style = GlassLens.Style(); style.rimWidth = 0.1
    let picture = solid(300, 200, gray: 0.4)
    let first = try #require(GlassLens.apply(to: picture, edge: 200, background: 0.2, style: style))
    let second = try #require(GlassLens.apply(to: picture, edge: 200, background: 0.2, style: style))
    for (x, y) in [(5, 100), (100, 4), (195, 100), (100, 196), (12, 12), (100, 100)] {
        #expect(pixel(first, x, y) == pixel(second, x, y))
    }
}

@Test func theBevelKeepsItsWidthInPointsWhenTheShareIsScaled() throws {
    // D-13: a 480 pt cell has the same 12 pt bevel as an 80 pt one, so the shares are worked out from points.
    // Rim 12 pt at 2x is 24 px: 6 px in is inside the rim and lit, 40 px in is flat, on both sizes.
    for points in [80.0, 480.0] {
        let edge = Int(points * 2)
        var style = GlassLens.Style()
        style.rimWidth = 12 / points; style.strength = 7.2 / points; style.cornerRadius = 12.8 / points
        let lens = try #require(GlassLens.apply(to: solid(edge, edge, gray: 0.5), edge: edge, background: 0.5, style: style))
        let flat = pixel(lens, edge / 2, edge / 2).r
        #expect(pixel(lens, edge / 2, 6).r > flat + 5)
        #expect(pixel(lens, edge / 2, 40).r == flat)
    }
}

@Test func aLargeLensIsMadeAcrossSeveralChunks() throws {
    // 960 px has more rim pixels than one chunk of work; the join of the chunks must show no seam.
    var style = GlassLens.Style()
    style.rimWidth = 0.05; style.strength = 0.03; style.cornerRadius = 0.05
    let lens = try #require(GlassLens.apply(to: solid(960, 960, gray: 0.5), edge: 960, background: 0.5, style: style))
    #expect(lens.width == 960 && lens.height == 960)
    // A column down the lit left rim is lit all the way, with no row left as it was copied.
    let flat = pixel(lens, 480, 480).r
    for y in stride(from: 120, to: 840, by: 60) { #expect(pixel(lens, 10, y).r > flat) }
}

@Test func fillColorBlendsAndClampsInSRGB() {
    let clamped = GlassLens.FillColor(red: -0.5, green: 0.4, blue: 1.8)
    #expect(clamped.red == 0)
    #expect(clamped.green == 0.4)
    #expect(clamped.blue == 1)

    let base = GlassLens.FillColor(gray: 0.2)
    let accent = GlassLens.FillColor(red: 0.0, green: 0.5, blue: 1.0)
    let blended = base.blended(with: accent, alpha: 0.25)
    #expect(abs(blended.red - 0.15) < 0.0001)
    #expect(abs(blended.green - 0.275) < 0.0001)
    #expect(abs(blended.blue - 0.40) < 0.0001)

    let over = base.blended(with: accent, alpha: 2.0)
    #expect(over == accent)
    let under = base.blended(with: accent, alpha: -1.0)
    #expect(under == base)
}

@Test func insetKeepsImageInsideFrameAndPreservesColoredBackground() throws {
    let bg = GlassLens.FillColor(red: 0.1, green: 0.3, blue: 0.8)
    let style = GlassLens.Style(rimWidth: 0.02, strength: 0, cornerRadius: 0.02, edgeLine: 0)
    let photo = solid(100, 100, gray: 0.5)
    let expectedCenter = pixel(photo, 50, 50)
    let lens = try #require(GlassLens.apply(
        to: photo,
        edge: 200,
        background: bg,
        imageInset: 0.1,
        style: style
    ))
    // Center stays untinted gray from the photo.
    let center = pixel(lens, 100, 100)
    #expect(center == expectedCenter)
    // Outer inset band (just inside the 2% rim, within the 10% inset) preserves the colored background.
    let frame = pixel(lens, 10, 100)
    #expect(frame.b > frame.r + 120)
    #expect(frame.g > frame.r + 30)
}

@Test func imageAlphaDimsPhotoWithoutDimmingBackgroundFrame() throws {
    let bg = GlassLens.FillColor(red: 0.1, green: 0.3, blue: 0.8)
    let styleNoLine = GlassLens.Style(rimWidth: 0.02, strength: 0, cornerRadius: 0.02, edgeLine: 0)
    let lens = try #require(GlassLens.apply(
        to: solid(100, 100, gray: 1.0),
        edge: 200,
        background: bg,
        imageInset: 0.1,
        imageAlpha: 0.35,
        style: styleNoLine
    ))
    let center = pixel(lens, 100, 100)
    let frame = pixel(lens, 10, 100)
    // Dimmed white photo blends down toward the background, while frame keeps full background color.
    #expect(center.r < 140 && center.r > 90)
    #expect(frame.b > 190 && frame.r < 40)

    let styleWithLine = GlassLens.Style(rimWidth: 0.02, strength: 0, cornerRadius: 0.02, edgeLine: 0.4)
    let noLineLens = try #require(GlassLens.apply(to: solid(200, 200, gray: 0.2), edge: 200, background: GlassLens.FillColor(gray: 0.2), style: styleNoLine))
    let brightLineLens = try #require(GlassLens.apply(to: solid(200, 200, gray: 0.2), edge: 200, background: GlassLens.FillColor(gray: 0.2), style: styleWithLine))
    #expect(pixel(brightLineLens, 100, 0).r > pixel(noLineLens, 100, 0).r + 20)
}
