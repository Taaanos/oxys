import CoreGraphics
import Metal

/// Per-instance GPU data for one AF overlay quad; matches `FocusQuad` in the shader.
struct FocusQuad {
    var rect: SIMD4<Float>
    var color: SIMD4<Float>
}

/// Renders instanced AF-point reticle and box quads in Metal over the displayed photo.
// SAFETY: Immutable `MTLDevice` and compiled Metal pipeline state, which are thread-safe.
final class FocusOverlayGPU: @unchecked Sendable {
    static let outlineColor = SIMD4<Float>(0, 0, 0, 0.80)
    static let strokeColor = SIMD4<Float>(0.22, 0.92, 0.42, 0.95)

    let device: any MTLDevice
    let pipeline: any MTLRenderPipelineState

    init?(device: any MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vertex = library.makeFunction(name: "focusOverlayVertex"),
              let fragment = library.makeFunction(name: "focusOverlayFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.pipeline = pipeline
    }

    func draw(rects: [FocusOverlayRect], in viewSize: CGSize, encoder: any MTLRenderCommandEncoder) {
        guard !rects.isEmpty, viewSize.width > 0, viewSize.height > 0 else { return }
        func clipX(_ x: CGFloat) -> Float { Float(x / viewSize.width * 2 - 1) }
        func clipY(_ y: CGFloat) -> Float { Float(1 - y / viewSize.height * 2) }

        let quads = rects.map { item in
            let r = item.rect
            let color = item.role == .outline ? Self.outlineColor : Self.strokeColor
            return FocusQuad(rect: SIMD4(clipX(r.minX), clipY(r.minY), clipX(r.maxX), clipY(r.maxY)), color: color)
        }
        let byteLength = quads.count * MemoryLayout<FocusQuad>.stride
        encoder.setRenderPipelineState(pipeline)
        if byteLength <= 4096 {
            quads.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                encoder.setVertexBytes(base, length: byteLength, index: 0)
            }
        } else {
            guard let buffer = quads.withUnsafeBytes({ bytes in
                bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: byteLength, options: .storageModeShared) }
            }) else {
                return
            }
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quads.count)
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct FocusQuad {
        float4 rect;
        float4 color;
    };

    struct VertexOut {
        float4 position [[position]];
        float4 color;
    };

    vertex VertexOut focusOverlayVertex(uint vid [[vertex_id]],
                                        uint iid [[instance_id]],
                                        constant FocusQuad *quads [[buffer(0)]]) {
        FocusQuad q = quads[iid];
        float x = (vid & 1) ? q.rect.z : q.rect.x;
        float y = (vid & 2) ? q.rect.w : q.rect.y;
        VertexOut out;
        out.position = float4(x, y, 0, 1);
        out.color = q.color;
        return out;
    }

    fragment float4 focusOverlayFragment(VertexOut in [[stage_in]]) {
        return in.color;
    }
    """
}
