import Metal

/// Shared `.private` mipmapped pyramid texture storage for GPU overlay masks (clipping and focus peaking).
// SAFETY: Holds immutable `MTLTexture` handles and a thread-safe `OverlayMemory.Allocation` counter.
struct OverlayPyramidTexture: @unchecked Sendable {
    static let maxLevels = 8

    let texture: any MTLTexture
    let levelViews: [any MTLTexture]
    let allocation: OverlayMemory.Allocation

    var width: Int { texture.width }
    var height: Int { texture.height }
    var levels: Int { texture.mipmapLevelCount }

    /// Levels for a picture of this size: down to 1x1, capped at ``maxLevels``.
    static func levelCount(width: Int, height: Int) -> Int {
        var levels = 1, edge = max(width, height)
        while edge > 1, levels < maxLevels { edge >>= 1; levels += 1 }
        return levels
    }

    /// Reuses `previous` when size, mip count, and pixel format match; otherwise allocates a fresh `.private` pyramid.
    static func makeOrReuse(
        device: any MTLDevice,
        pixelFormat: MTLPixelFormat,
        width: Int,
        height: Int,
        reusing previous: OverlayPyramidTexture?
    ) -> OverlayPyramidTexture? {
        let levels = levelCount(width: width, height: height)
        if let previous,
           previous.width == width,
           previous.height == height,
           previous.levels == levels,
           previous.texture.pixelFormat == pixelFormat {
            return previous
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: levels > 1
        )
        descriptor.mipmapLevelCount = levels
        descriptor.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var views: [any MTLTexture] = []
        views.reserveCapacity(levels)
        for level in 0..<levels {
            guard let view = texture.makeTextureView(
                pixelFormat: pixelFormat,
                textureType: .type2D,
                levels: level..<(level + 1),
                slices: 0..<1
            ) else { return nil }
            views.append(view)
        }
        return OverlayPyramidTexture(
            texture: texture,
            levelViews: views,
            allocation: OverlayMemory.Allocation(texture)
        )
    }

    /// Builds a standard overlay render pipeline pairing the shared Loupe vertex shader with an overlay fragment shader.
    static func makeOverlayPipeline(
        device: any MTLDevice,
        vertex: any MTLFunction,
        fragment: any MTLFunction,
        pixelFormat: MTLPixelFormat
    ) -> (any MTLRenderPipelineState)? {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// Shared Metal Shading Language helpers compiled alongside both clipping and peaking overlay shaders.
enum OverlayShaderCommon {
    static let header = """
    #include <metal_stdlib>
    using namespace metal;

    struct ReduceBounds {
        uint x0, y0, x1, y1;
    };

    // Up to 3 x 3 texels below (3 at an odd edge, so none is dropped).
    static inline ReduceBounds overlayReduceBounds(uint2 gid, uint2 srcSize, uint2 dstSize) {
        uint x0 = min(gid.x * 2, srcSize.x - 1), y0 = min(gid.y * 2, srcSize.y - 1);
        uint x1 = gid.x == dstSize.x - 1 ? srcSize.x - 1 : min(x0 + 1, srcSize.x - 1);
        uint y1 = gid.y == dstSize.y - 1 ? srcSize.y - 1 : min(y0 + 1, srcSize.y - 1);
        return ReduceBounds{x0, y0, x1, y1};
    }

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct FootprintSample {
        float2 maxRG;
        uint lod;
        float scale;
    };

    // Samples the pyramid level matching the screen-pixel footprint, taking 9 taps when zoomed out.
    static inline FootprintSample sampleOverlayFootprint(texture2d<float, access::read> mask, float2 uv, uint levels) {
        float2 base = float2(mask.get_width(), mask.get_height());
        float2 ext = (abs(dfdx(uv)) + abs(dfdy(uv))) * base;
        float footprint = max(ext.x, ext.y);
        uint lod = 0;
        float reach = 0;
        int taps = 0;
        if (footprint > 1.0001) {
            lod = min(uint(floor(log2(footprint))), levels - 1);
            reach = 0.5 * footprint * 0.99;
            taps = 1;
        }
        float2 size = float2(mask.get_width(lod), mask.get_height(lod));
        float scale = float(1u << lod);
        float2 found = float2(0);
        for (int dy = -taps; dy <= taps; dy++) {
            for (int dx = -taps; dx <= taps; dx++) {
                float2 texel = uv * base + float2(dx, dy) * reach;
                uint2 q = uint2(clamp(floor(texel / scale), float2(0), size - 1));
                found = max(found, mask.read(q, lod).rg);
            }
        }
        return FootprintSample{found, lod, scale};
    }

    """
}
