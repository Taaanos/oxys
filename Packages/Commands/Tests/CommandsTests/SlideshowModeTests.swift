import Commands
import Testing

@Suite struct SlideshowModeTests {
    @Test func startsInactiveAndIgnoresClicks() {
        var slideshow = SlideshowMode()
        #expect(!slideshow.isActive)
        #expect(slideshow.command(for: .left, side: .left) == nil)
        #expect(slideshow.command(for: .left, side: .right) == nil)
        #expect(slideshow.command(for: .right, side: .left) == nil)

        slideshow.stop()
        #expect(!slideshow.isActive)
    }

    @Test func mapsClicksByFlowDirectionAndCanvasHalf() {
        var slideshow = SlideshowMode()
        slideshow.start()
        #expect(slideshow.isActive)
        #expect(slideshow.command(for: .left, side: .left) == "nav.previous")
        #expect(slideshow.command(for: .left, side: .right) == "nav.next")
        #expect(slideshow.command(for: .right, side: .left) == "nav.next")
        #expect(slideshow.command(for: .right, side: .right) == "nav.next")

        slideshow.toggle()
        #expect(!slideshow.isActive)
        #expect(slideshow.command(for: .left, side: .right) == nil)
    }

    @Test func resolvesCanvasSideFromHorizontalPosition() {
        #expect(SlideshowMode.side(forX: 0, width: 1000) == .left)
        #expect(SlideshowMode.side(forX: 499.9, width: 1000) == .left)
        #expect(SlideshowMode.side(forX: 500, width: 1000) == .right)
        #expect(SlideshowMode.side(forX: 1000, width: 1000) == .right)
        #expect(SlideshowMode.side(forX: 0, width: 0) == .right)
    }

    @Test func startAndStopAreIdempotent() {
        var slideshow = SlideshowMode()
        slideshow.start()
        slideshow.start()
        #expect(slideshow.state == .active)

        slideshow.stop()
        slideshow.stop()
        #expect(slideshow.state == .inactive)
    }
}
