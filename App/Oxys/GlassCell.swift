import AppKit
import Diagnostics
import Imaging
import Library

/// Shared geometry and sRGB color math for Grid, Film Strip, and Light Table thumbnail cells.
/// Keeps active glass cells and inactive tile cells visually identical in corner radius, inset, and selection tint.
enum CellAppearance {
    nonisolated static let cornerRadius: CGFloat = 10
    nonisolated static let imageInset: CGFloat = 5
    nonisolated static let selectionTint: Double = 0.28
    nonisolated static let checkSize: CGFloat = 18
    nonisolated static let checkInset: CGFloat = 7

    @MainActor
    static func tileFill(gray: Double, isSelected: Bool, appearance: NSAppearance?) -> GlassLens.FillColor {
        let base = GlassLens.FillColor(gray: gray)
        guard isSelected else { return base }
        return base.blended(with: resolvedAccent(appearance: appearance), alpha: selectionTint)
    }

    @MainActor
    static func resolvedAccent(appearance: NSAppearance?) -> GlassLens.FillColor {
        var result = GlassLens.FillColor(red: 0, green: 0.478, blue: 1)
        let resolve = {
            if let srgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                result = GlassLens.FillColor(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent)
            }
        }
        if let target = appearance ?? NSApp?.effectiveAppearance {
            target.performAsCurrentDrawingAppearance(resolve)
        } else {
            resolve()
        }
        return result
    }
}

/// Optically centered selection checkmark rendered with an SF Symbol instead of a `CATextLayer`.
@MainActor
final class SelectionCheckmarkView: NSImageView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            .applying(.init(paletteColors: [.white, .controlAccentColor]))
        image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The glass lens on the active cell of a thumbnail view: Grid (D-13) and the film strip (V-20). The cell's
/// thumbnail is drawn through `GlassLens` with the decision marks under the glass, and the bitmap is kept until
/// the photo, its decision or the size changes. One cell is active at a time, so one bitmap is kept.
@MainActor
final class GlassCellLens {
    /// The shape of the glass in points. It stays the same in points on every cell size, like the bevel of a real
    /// pane of glass, so a big cell has a wider flat middle and not a wider rim.
    struct Look: Equatable {
        /// Width of the bending rim.
        var rim: CGFloat
        /// How far the picture is pulled in at the very edge.
        var pull: CGFloat
        var corner: CGFloat
        var imageInset: CGFloat
        var edgeLine: Double

        /// Softened bevel matching `CellAppearance.cornerRadius` and keeping the photo inset inside the frame
        /// so detailed edges do not smear heavily along the rim.
        static let bevel = Look(
            rim: 8,
            pull: 2.5,
            corner: CellAppearance.cornerRadius,
            imageInset: CellAppearance.imageInset,
            edgeLine: 0.12
        )
    }

    private struct Key: Equatable {
        let image: GridThumbnailLoader.Key?
        let decision: Decision
        let isPair: Bool
        let isOnLightTable: Bool
        let background: GlassLens.FillColor
        let edge: Int
        let look: Look
    }
    private var kept: (key: Key, image: CGImage)?

    /// The lens for a cell of `points` × `points` on a display of `scale`: about 0.2 to 2 ms, and nothing at all
    /// while the key is the same. `plain` is the thumbnail (nil while it loads: the glass is then drawn over the
    /// tile), `imageKey` says which one it is. Falls back to `plain` if the bitmap cannot be made.
    func image(plain: CGImage?, imageKey: GridThumbnailLoader.Key?, decision: Decision, isPair: Bool, isOnLightTable: Bool = false, isSelected: Bool = false,
               points: CGFloat, scale: CGFloat, tile: Double, look: Look, appearance: NSAppearance? = nil, signpost: PerfInterval? = nil) -> CGImage? {
        let edge = Int((points * scale).rounded())
        let background = CellAppearance.tileFill(gray: tile, isSelected: isSelected, appearance: appearance)
        let key = Key(image: plain == nil ? nil : imageKey, decision: decision, isPair: isPair, isOnLightTable: isOnLightTable, background: background,
                  edge: edge, look: look)
        if let kept, kept.key == key { return kept.image }
        let token = signpost.map { Perf.begin($0) }
        defer { token.map { Perf.end($0) } }
        var style = GlassLens.Style()
        style.rimWidth = Double(look.rim / points)
        style.strength = Double(look.pull / points)
        style.cornerRadius = Double(look.corner / points)
        style.edgeLine = look.edgeLine
        let made = GlassLens.apply(
            to: plain,
            edge: edge,
            background: background,
            imageInset: Double(look.imageInset / points),
            imageAlpha: decision.isReject ? 0.35 : 1,
            style: style
        ) { ctx in
            Self.drawDecision(decision, isPair: isPair, isOnLightTable: isOnLightTable, points: points, into: ctx, edge: edge)
        }
        kept = made.map { (key, $0) }
        return made ?? plain
    }

    /// Decision marks drawn into the lens bitmap in cell points (top-left origin, like the cell's own badge view).
    /// Reject dimming and selection frame tint are applied via `imageAlpha` and `background` on `GlassLens.apply`.
    private static func drawDecision(_ decision: Decision, isPair: Bool, isOnLightTable: Bool, points: CGFloat, into ctx: CGContext, edge: Int) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: 0, y: CGFloat(edge))
        ctx.scaleBy(x: CGFloat(edge) / points, y: -CGFloat(edge) / points)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        GridBadgeView.drawBadges(decision: decision, isPair: isPair, isOnLightTable: isOnLightTable, in: GridBadgeView.strip(cellWidth: points, height: points))
    }
}
