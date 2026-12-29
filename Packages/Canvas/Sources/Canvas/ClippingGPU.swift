import CoreGraphics
import Metal

/// The clipping map of one picture (V-07), in the stored (not rotated) image space.
///
/// Two channels: red is 1 where the pixel is a highlight, green 1 where it is a shadow. Level 0 is every source
/// pixel; each level above holds the largest value under its texel, so a screen pixel that covers many source pixels
/// is marked when any of them is clipped. (Unlike focus peaking, one clipped pixel is exactly what the photographer
/// wants to see, so there is no count.)
// SAFETY: Immutable Metal resources and value fields; `counts` is read only after GPU completion.
final class ClippingMask: @unchecked Sendable {
    let pyramid: OverlayPyramidTexture
    /// What it was made from. Held, so a new picture can never be taken for this one when memory is reused.
    let source: any MTLTexture
    let thresholds: ClippingThresholds
    /// The counts, filled by the GPU. Read after the command buffer completed.
    let counts: any MTLBuffer

    var texture: any MTLTexture { pyramid.texture }
    var levelViews: [any MTLTexture] { pyramid.levelViews }
    /// What the texture counts in ``OverlayMemory`` (P-06); shared with a mask that reuses the texture.
    var allocation: OverlayMemory.Allocation { pyramid.allocation }
    var levels: Int { pyramid.levels }
    var width: Int { pyramid.width }
    var height: Int { pyramid.height }

    init(pyramid: OverlayPyramidTexture, source: any MTLTexture, thresholds: ClippingThresholds, counts: any MTLBuffer) {
        self.pyramid = pyramid
        self.source = source
        self.thresholds = thresholds
        self.counts = counts
    }

    /// The counts after the buffer that made this mask has completed.
    func stats() -> ClippingStats {
        let values = counts.contents().assumingMemoryBound(to: UInt32.self)
        return ClippingStats(highlightPixels: Int(values[0]), shadowPixels: Int(values[1]), totalPixels: width * height)
    }
}

/// Parameters of the overlay pass; must match `ClipParams` in the shader.
struct ClipParams {
    var highlightColor: SIMD4<Float>
    var shadowColor: SIMD4<Float>
    var levels: UInt32
    /// Bit 0: draw highlights. Bit 1: draw shadows. Bit 2: stripes instead of solid.
    var flags: UInt32
}

/// The compute and render pipelines for the clipping overlays.
///
/// Pass 1 (compute) reads the picture, writes the two-channel map and counts the clipped pixels (per SIMD group, then
/// per threadgroup, then one atomic add per threadgroup). Pass 2 (compute, one dispatch per level) takes the maximum
/// of 2 x 2 texels. Pass 3 (the overlay) runs with the picture's quad. The map does not depend on which of `H` and `S`
/// is on, so switching either needs only the overlay draw.
// SAFETY: Immutable `MTLDevice` and compiled Metal pipeline states, which are thread-safe.
final class ClippingGPU: @unchecked Sendable {
    static let maxLevels = OverlayPyramidTexture.maxLevels

    /// Red for highlights and blue for shadows, in the picture's color space. Not on the screen as exact values: the
    /// stripes carry the difference too.
    static let highlightColor = SIMD4<Float>(1, 0.1, 0.1, 1)
    static let shadowColor = SIMD4<Float>(0.15, 0.4, 1, 1)

    let device: any MTLDevice
    private let classify: any MTLComputePipelineState
    private let reduce: any MTLComputePipelineState
    let overlay: any MTLRenderPipelineState

    init?(device: any MTLDevice, vertex: any MTLFunction, pixelFormat: MTLPixelFormat) {
        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let classifyFunction = library.makeFunction(name: "clipClassify"),
              let reduceFunction = library.makeFunction(name: "clipReduce"),
              let fragment = library.makeFunction(name: "clippingFragment"),
              let classify = try? device.makeComputePipelineState(function: classifyFunction),
              let reduce = try? device.makeComputePipelineState(function: reduceFunction),
              let overlay = OverlayPyramidTexture.makeOverlayPipeline(device: device, vertex: vertex, fragment: fragment, pixelFormat: pixelFormat)
        else { return nil }
        (self.device, self.classify, self.reduce, self.overlay) = (device, classify, reduce, overlay)
    }

    /// A mask for `image`, made in `buffer` before whatever the buffer draws. `previous` donates its texture when the
    /// size matches (a burst). Nil when a texture could not be made.
    func makeMask(for image: PreparedImage, thresholds: ClippingThresholds, reusing previous: ClippingMask?, in buffer: any MTLCommandBuffer) -> ClippingMask? {
        let source = image.texture
        let width = source.width, height = source.height
        guard let pyramid = OverlayPyramidTexture.makeOrReuse(
            device: device,
            pixelFormat: .rg8Unorm,
            width: width,
            height: height,
            reusing: previous?.pyramid
        ) else { return nil }
        let levels = pyramid.levels
        // A buffer of its own per mask: the previous picture's counts may still be read on another thread.
        guard let counts = device.makeBuffer(length: 8, options: .storageModeShared), let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.fill(buffer: counts, range: 0..<8, value: 0)
        blit.endEncoding()
        let mask = ClippingMask(pyramid: pyramid, source: source, thresholds: thresholds, counts: counts)

        guard let encoder = buffer.makeComputeCommandEncoder() else { return nil }
        encoder.label = "Clipping mask"
        encoder.setComputePipelineState(classify)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(pyramid.levelViews[0], index: 1)
        // Half a level below the cut, so an 8-bit value and a 16-bit float both land on the same side.
        var cuts = SIMD2<Float>((Float(thresholds.highlightByte) - 0.5) / 255, (Float(thresholds.shadowByte) + 0.5) / 255)
        encoder.setBytes(&cuts, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        encoder.setBuffer(counts, offset: 0, index: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.setComputePipelineState(reduce)
        for level in 1..<max(levels, 1) {
            encoder.memoryBarrier(scope: .textures)
            encoder.setTexture(pyramid.levelViews[level - 1], index: 0)
            encoder.setTexture(pyramid.levelViews[level], index: 1)
            encoder.dispatchThreads(MTLSize(width: max(1, width >> level), height: max(1, height >> level), depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        encoder.endEncoding()
        return mask
    }

    static let shaderSource = OverlayShaderCommon.header + """
    // Highlight: any channel at or above the cut. Shadow: all channels at or below it. cuts.x is half a level below
    // the first highlight value, cuts.y half a level above the last shadow value.
    kernel void clipClassify(texture2d<float, access::read> img [[texture(0)]],
                             texture2d<float, access::write> out [[texture(1)]],
                             constant float2 &cuts [[buffer(0)]],
                             device atomic_uint *counts [[buffer(1)]],
                             uint2 gid [[thread_position_in_grid]],
                             uint lane [[thread_index_in_simdgroup]],
                             uint tid [[thread_index_in_threadgroup]]) {
        threadgroup atomic_uint groupCounts[2];
        if (tid == 0) { atomic_store_explicit(&groupCounts[0], 0, memory_order_relaxed); atomic_store_explicit(&groupCounts[1], 0, memory_order_relaxed); }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint hi = 0, lo = 0;
        if (gid.x < out.get_width() && gid.y < out.get_height()) {
            float3 c = img.read(gid).rgb;
            hi = any(c >= cuts.x) ? 1 : 0;
            lo = all(c <= cuts.y) ? 1 : 0;
            out.write(float4(float(hi), float(lo), 0, 0), gid);
        }
        uint hiSum = simd_sum(hi), loSum = simd_sum(lo);
        if (lane == 0) {
            atomic_fetch_add_explicit(&groupCounts[0], hiSum, memory_order_relaxed);
            atomic_fetch_add_explicit(&groupCounts[1], loSum, memory_order_relaxed);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (tid == 0) {
            atomic_fetch_add_explicit(&counts[0], atomic_load_explicit(&groupCounts[0], memory_order_relaxed), memory_order_relaxed);
            atomic_fetch_add_explicit(&counts[1], atomic_load_explicit(&groupCounts[1], memory_order_relaxed), memory_order_relaxed);
        }
    }

    // The largest of up to 3 x 3 texels below (3 at an odd edge, so none is dropped).
    kernel void clipReduce(texture2d<float, access::read> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
        uint2 dstSize = uint2(dst.get_width(), dst.get_height());
        if (gid.x >= dstSize.x || gid.y >= dstSize.y) return;
        ReduceBounds b = overlayReduceBounds(gid, uint2(src.get_width(), src.get_height()), dstSize);
        float2 best = float2(0);
        for (uint y = b.y0; y <= b.y1; y++) {
            for (uint x = b.x0; x <= b.x1; x++) best = max(best, src.read(uint2(x, y)).rg);
        }
        dst.write(float4(best, 0, 0), gid);
    }

    struct ClipParams {
        float4 highlightColor;
        float4 shadowColor;
        uint levels;
        uint flags;
    };

    // Paints where the picture is clipped under this screen pixel: the level that matches the footprint, at 9 points
    // across it when zoomed out. Solid, or stripes: highlights slant one way, shadows the other, 6 px period.
    fragment float4 clippingFragment(VertexOut in [[stage_in]], texture2d<float, access::read> mask [[texture(0)]],
                                     constant ClipParams &p [[buffer(0)]]) {
        FootprintSample sample = sampleOverlayFootprint(mask, in.uv, p.levels);
        float2 found = sample.maxRG;
        bool hi = (p.flags & 1u) != 0 && found.x > 0.5;
        bool lo = (p.flags & 2u) != 0 && found.y > 0.5;
        if (!hi && !lo) discard_fragment();
        bool stripes = (p.flags & 4u) != 0;
        float2 px = in.position.xy;
        // Both at once is possible when zoomed out: highlights win the tie.
        bool useHighlight = hi;
        if (stripes) {
            float phase = useHighlight ? px.x + px.y : px.x - px.y;
            if (fmod(phase + 1024.0, 6.0) >= 3.0) discard_fragment();
        }
        return useHighlight ? float4(p.highlightColor.rgb, 1.0) : float4(p.shadowColor.rgb, 1.0);
    }
    """
}

extension LoupeGPU {
    /// The clipped counts of `image` for `thresholds`, from the same compute pass as the overlay. What the tests check
    /// against an independent count, and what a later tool can use to rank frames.
    public func clippingStats(of image: PreparedImage, thresholds: ClippingThresholds) -> ClippingStats? {
        guard let clipping, let buffer = queue.makeCommandBuffer(),
              let mask = clipping.makeMask(for: image, thresholds: thresholds, reusing: nil, in: buffer) else { return nil }
        buffer.commit()
        buffer.waitUntilCompleted()
        return mask.stats()
    }
}
