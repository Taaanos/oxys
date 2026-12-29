import Metal
import Testing
@testable import Canvas

@Test func overlayPyramidReusesMatchingTextureAndCountsMemoryOnce() throws {
    let gpu = try #require(LoupeGPU.shared)
    let before = OverlayMemory.bytes
    do {
        let first = try #require(OverlayPyramidTexture.makeOrReuse(
            device: gpu.device,
            pixelFormat: .r8Unorm,
            width: 64,
            height: 48,
            reusing: nil
        ))
        let afterFirst = OverlayMemory.bytes
        #expect(afterFirst > before)
        #expect(first.levels == OverlayPyramidTexture.levelCount(width: 64, height: 48))
        #expect(first.levelViews.count == first.levels)

        // Matching size and format reuses the exact texture and allocation.
        let reused = try #require(OverlayPyramidTexture.makeOrReuse(
            device: gpu.device,
            pixelFormat: .r8Unorm,
            width: 64,
            height: 48,
            reusing: first
        ))
        #expect(reused.texture === first.texture)
        #expect(reused.allocation === first.allocation)
        #expect(OverlayMemory.bytes == afterFirst)

        // Mismatched pixel format allocates a new pyramid.
        let differentFormat = try #require(OverlayPyramidTexture.makeOrReuse(
            device: gpu.device,
            pixelFormat: .rg8Unorm,
            width: 64,
            height: 48,
            reusing: first
        ))
        #expect(differentFormat.texture !== first.texture)
        #expect(differentFormat.allocation !== first.allocation)

        // Mismatched dimensions allocate a new pyramid.
        let differentSize = try #require(OverlayPyramidTexture.makeOrReuse(
            device: gpu.device,
            pixelFormat: .r8Unorm,
            width: 80,
            height: 48,
            reusing: first
        ))
        #expect(differentSize.texture !== first.texture)
        #expect(differentSize.width == 80)
    }
}

@Test func overlayPyramidLevelCountHandlesBoundaries() {
    #expect(OverlayPyramidTexture.levelCount(width: 1, height: 1) == 1)
    #expect(OverlayPyramidTexture.levelCount(width: 2, height: 1) == 2)
    #expect(OverlayPyramidTexture.levelCount(width: 64, height: 32) == 7)
    #expect(OverlayPyramidTexture.levelCount(width: 8192, height: 8192) == OverlayPyramidTexture.maxLevels)
}
