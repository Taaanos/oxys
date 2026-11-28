import AppKit
import Canvas
import Library

/// Official `NSCollectionView.backgroundView` that paints the neutral canvas background and subtle connecting bands
/// behind consecutive burst thumbnails.
///
/// Sized by AppKit to the visible clip rect rather than the full document, so even a 10,000-photo Grid keeps a
/// viewport-sized backing store. Converts `(0, 0)` from `collectionView` in `draw(_:)` so bands stay aligned
/// regardless of toolbar/filter-bar content insets or scroll offset.
@MainActor
final class BurstBandsBackgroundView: NSView {
    private static let activeFill = NSColor.white.withAlphaComponent(0.11)
    private static let activeStroke = NSColor.white.withAlphaComponent(0.22)
    private static let dimmedFill = NSColor.white.withAlphaComponent(0.045)
    private static let dimmedStroke = NSColor.white.withAlphaComponent(0.09)

    weak var collectionView: NSCollectionView?
    private var segments: [BurstBandSegment] = []
    private var scrollOrigin: CGPoint = .zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(segments: [BurstBandSegment], scrollOrigin: CGPoint) {
        guard segments != self.segments || scrollOrigin != self.scrollOrigin else { return }
        self.segments = segments
        self.scrollOrigin = scrollOrigin
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: LoupeView.canvasGray, alpha: 1).setFill()
        dirtyRect.fill()
        guard !segments.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }

        let docOrigin = collectionView.map { convert(.zero, from: $0) }
            ?? CGPoint(x: -scrollOrigin.x, y: -scrollOrigin.y)

        ctx.saveGState()
        ctx.translateBy(x: docOrigin.x, y: docOrigin.y)
        ctx.setLineWidth(1)

        for segment in segments {
            let path = Self.roundedRectPath(segment.rect, leading: segment.roundLeading ? segment.radius : 2,
                                            trailing: segment.roundTrailing ? segment.radius : 2)
            ctx.addPath(path)
            ctx.setFillColor((segment.dimmed ? Self.dimmedFill : Self.activeFill).cgColor)
            ctx.fillPath()
            // Inset stroke by 0.5 pt so the 1 pt hairline stays crisp and inside the band rect.
            let strokeRect = segment.rect.insetBy(dx: 0.5, dy: 0.5)
            let strokePath = Self.roundedRectPath(strokeRect, leading: segment.roundLeading ? max(segment.radius - 0.5, 1) : 1.5,
                                                  trailing: segment.roundTrailing ? max(segment.radius - 0.5, 1) : 1.5)
            ctx.addPath(strokePath)
            ctx.setStrokeColor((segment.dimmed ? Self.dimmedStroke : Self.activeStroke).cgColor)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func roundedRectPath(_ r: CGRect, leading: CGFloat, trailing: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let maxR = min(r.width, r.height) / 2
        let rl = min(leading, maxR)
        let rt = min(trailing, maxR)
        path.move(to: CGPoint(x: r.minX + rl, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - rt, y: r.minY))
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + rt), radius: rt)
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rt))
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - rt, y: r.maxY), radius: rt)
        path.addLine(to: CGPoint(x: r.minX + rl, y: r.maxY))
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - rl), radius: rl)
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + rl))
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + rl, y: r.minY), radius: rl)
        path.closeSubpath()
        return path
    }
}
