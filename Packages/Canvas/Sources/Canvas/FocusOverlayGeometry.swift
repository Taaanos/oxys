import CoreGraphics

/// One autofocus mark in upright normalized image coordinates (0...1, top-left origin).
public struct FocusMark: Sendable, Equatable {
    public var center: CGPoint
    public var size: CGSize?

    public init(center: CGPoint, size: CGSize? = nil) {
        self.center = center
        self.size = size
    }
}

/// One axis-aligned quad to paint on the GPU for the AF-point overlay, in drawable pixels (top-left origin).
public struct FocusOverlayRect: Sendable, Equatable {
    public enum Role: Sendable, Equatable {
        case outline
        case stroke
    }

    public var rect: CGRect
    public var role: Role

    public init(rect: CGRect, role: Role) {
        self.rect = rect
        self.role = role
    }
}

/// Pure geometry for drawing camera AF points and boxes over an image rect in drawable pixels.
/// All `.outline` quads are emitted before all `.stroke` quads so dark halos never cut through bright strokes.
public enum FocusOverlayGeometry {
    public static func rects(
        for marks: [FocusMark],
        imageRect: CGRect,
        viewSize: CGSize,
        backingScale: CGFloat
    ) -> [FocusOverlayRect] {
        guard !marks.isEmpty,
              imageRect.width > 0, imageRect.height > 0,
              viewSize.width > 0, viewSize.height > 0 else { return [] }
        let scale = max(1, backingScale.isFinite ? backingScale : 1)
        let clipBounds = imageRect.intersection(CGRect(origin: .zero, size: viewSize))
        guard !clipBounds.isNull, !clipBounds.isEmpty else { return [] }

        let stroke = max(1, (2.0 * scale).rounded())
        let haloPad = max(1, (1.0 * scale).rounded())
        let halfStroke = (stroke / 2).rounded(.down)

        var outlines: [FocusOverlayRect] = []
        var strokes: [FocusOverlayRect] = []

        func addOutline(_ rect: CGRect) {
            let clipped = rect.intersection(clipBounds)
            if !clipped.isNull, clipped.width > 0, clipped.height > 0 {
                outlines.append(FocusOverlayRect(rect: clipped, role: .outline))
            }
        }

        func addStroke(_ rect: CGRect) {
            let clipped = rect.intersection(clipBounds)
            if !clipped.isNull, clipped.width > 0, clipped.height > 0 {
                strokes.append(FocusOverlayRect(rect: clipped, role: .stroke))
            }
        }

        func addBar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
            let r = CGRect(x: x, y: y, width: width, height: height)
            addOutline(r.insetBy(dx: -haloPad, dy: -haloPad))
            addStroke(r)
        }

        for mark in marks {
            guard mark.center.x.isFinite, mark.center.y.isFinite,
                  (0...1).contains(mark.center.x), (0...1).contains(mark.center.y) else { continue }
            let cx = (imageRect.minX + mark.center.x * imageRect.width).rounded()
            let cy = (imageRect.minY + mark.center.y * imageRect.height).rounded()

            if let size = mark.size, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
                let minSide = (12.0 * scale).rounded()
                let boxW = max(minSide, (size.width * imageRect.width).rounded())
                let boxH = max(minSide, (size.height * imageRect.height).rounded())
                let left = (cx - boxW / 2).rounded()
                let top = (cy - boxH / 2).rounded()
                let right = left + boxW
                let bottom = top + boxH

                // Trim side bars between top/bottom bars and miter outlines so alpha-blended corners never double-darken.
                let sideStrokeH = boxH - 2 * stroke
                addStroke(CGRect(x: left, y: top, width: boxW, height: stroke))
                addStroke(CGRect(x: left, y: bottom - stroke, width: boxW, height: stroke))
                if sideStrokeH > 0 {
                    addStroke(CGRect(x: left, y: top + stroke, width: stroke, height: sideStrokeH))
                    addStroke(CGRect(x: right - stroke, y: top + stroke, width: stroke, height: sideStrokeH))
                }

                let outlineBar = stroke + 2 * haloPad
                let sideOutlineH = boxH - 2 * outlineBar
                addOutline(CGRect(x: left - haloPad, y: top - haloPad, width: boxW + 2 * haloPad, height: outlineBar))
                addOutline(CGRect(x: left - haloPad, y: bottom - stroke - haloPad, width: boxW + 2 * haloPad, height: outlineBar))
                if sideOutlineH > 0 {
                    addOutline(CGRect(x: left - haloPad, y: top + stroke + haloPad, width: outlineBar, height: sideOutlineH))
                    addOutline(CGRect(x: right - stroke - haloPad, y: top + stroke + haloPad, width: outlineBar, height: sideOutlineH))
                }

                if min(boxW, boxH) >= (36.0 * scale).rounded() {
                    let gap = (4.0 * scale).rounded()
                    let tick = (5.0 * scale).rounded()
                    addBar(x: cx - gap - tick, y: cy - halfStroke, width: tick, height: stroke)
                    addBar(x: cx + gap, y: cy - halfStroke, width: tick, height: stroke)
                    addBar(x: cx - halfStroke, y: cy - gap - tick, width: stroke, height: tick)
                    addBar(x: cx - halfStroke, y: cy + gap, width: stroke, height: tick)
                }
            } else {
                let gap = (5.0 * scale).rounded()
                let arm = (11.0 * scale).rounded()
                addBar(x: cx - gap - arm, y: cy - halfStroke, width: arm, height: stroke)
                addBar(x: cx + gap, y: cy - halfStroke, width: arm, height: stroke)
                addBar(x: cx - halfStroke, y: cy - gap - arm, width: stroke, height: arm)
                addBar(x: cx - halfStroke, y: cy + gap, width: stroke, height: arm)
            }
        }

        return outlines + strokes
    }
}
