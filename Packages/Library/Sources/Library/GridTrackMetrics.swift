import CoreGraphics
import Foundation

/// Shared track arithmetic for Grid, Light Table, and sectioned Grid layouts.
public struct GridTrackMetrics: Sendable, Equatable {
    public let columns: Int
    public let itemSize: CGFloat
    public let columnSpacing: CGFloat
    public let rowSpacing: CGFloat
    public let originX: CGFloat
    public let topInset: CGFloat
    public let bottomInset: CGFloat

    public init(
        columns: Int,
        itemSize: CGFloat,
        columnSpacing: CGFloat,
        rowSpacing: CGFloat,
        originX: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat? = nil
    ) {
        self.columns = max(columns, 1)
        self.itemSize = itemSize
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        self.originX = originX
        self.topInset = topInset
        self.bottomInset = bottomInset ?? topInset
    }

    public var rowPitch: CGFloat { itemSize + rowSpacing }

    public func rows(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (count + columns - 1) / columns
    }

    public func rowOrigin(of index: Int, topY: CGFloat? = nil) -> CGFloat {
        (topY ?? topInset) + CGFloat(max(0, index) / columns) * rowPitch
    }

    public func frame(of index: Int, topY: CGFloat? = nil) -> CGRect {
        let clamped = max(0, index)
        let col = clamped % columns
        return CGRect(
            x: originX + CGFloat(col) * (itemSize + columnSpacing),
            y: rowOrigin(of: clamped, topY: topY),
            width: itemSize,
            height: itemSize
        )
    }

    public func contentHeight(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return topInset + bottomInset + CGFloat(rows(count: count)) * rowPitch - rowSpacing
    }

    public func visibleRange(offset: CGFloat, height: CGFloat, count: Int, topY: CGFloat? = nil) -> Range<Int> {
        guard count > 0, height > 0 else { return 0..<0 }
        let pitch = max(rowPitch, 1)
        let top = topY ?? topInset
        let firstRow = max(Int(((offset - top) / pitch).rounded(.down)), 0)
        let lastRow = max(Int(((offset + height - top) / pitch).rounded(.down)), 0)
        let lower = min(firstRow * columns, count)
        let upper = min((lastRow + 1) * columns, count)
        return lower..<max(upper, lower)
    }

    public func indices(in rect: CGRect, count: Int) -> Range<Int> {
        visibleRange(offset: rect.minY, height: rect.height, count: count)
    }

    public func moved(from index: Int, _ move: GridGeometry.Move, count: Int) -> Int {
        guard count > 0 else { return index }
        let clamped = min(max(index, 0), count - 1)
        switch move {
        case .left:
            return max(clamped - 1, 0)
        case .right:
            return min(clamped + 1, count - 1)
        case .up:
            return clamped - columns >= 0 ? clamped - columns : clamped
        case .down:
            // On a short last row, jump to its last item only when moving down from an earlier row.
            let below = clamped + columns
            if below < count { return below }
            let lastRow = (count - 1) / columns
            return clamped / columns < lastRow ? count - 1 : clamped
        }
    }
}
