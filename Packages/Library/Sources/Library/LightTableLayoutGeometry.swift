import CoreGraphics
import Foundation

/// Pure layout arithmetic for the Light Table grid across `1`, `2`, `3`, and `Auto` column modes.
/// Keeps fixed-column layouts centered and resizable with `-` / `=` while delegating `Auto` to `GridGeometry`.
public struct LightTableLayoutGeometry: Sendable, Equatable {
    private static let fixedTrackScales: [CGFloat] = [0.52, 0.64, 0.76, 0.88, 1.0]

    public var columnsMode: LightTableColumns
    public var step: Int
    public var width: CGFloat
    public var spacing: CGFloat
    public var inset: CGFloat
    public var trailingInset: CGFloat

    public init(
        columnsMode: LightTableColumns,
        step: Int = GridGeometry.defaultStep,
        width: CGFloat,
        spacing: CGFloat = 12,
        inset: CGFloat = 16,
        trailingInset: CGFloat = 24
    ) {
        self.columnsMode = columnsMode
        self.step = GridGeometry.clampedStep(step)
        self.width = max(width, 0)
        self.spacing = spacing
        self.inset = inset
        self.trailingInset = trailingInset
    }

    private var autoGeometry: GridGeometry {
        GridGeometry(
            itemSize: GridGeometry.itemSizes[step],
            width: width,
            spacing: 8,
            inset: 12,
            trailingInset: 20
        )
    }

    public var columns: Int {
        switch columnsMode {
        case .one: 1
        case .two: 2
        case .three: 3
        case .auto: autoGeometry.columns
        }
    }

    public var itemSize: CGFloat {
        switch columnsMode {
        case .auto:
            return autoGeometry.itemSize
        case .one, .two, .three:
            let colCount = columns
            let usable = max(width - inset - trailingInset, 120)
            let scale = Self.fixedTrackScales[step]
            let trackWidth = min(usable, max(CGFloat(colCount) * 80 + CGFloat(colCount - 1) * spacing, floor(usable * scale)))
            let raw = floor((trackWidth - CGFloat(colCount - 1) * spacing) / CGFloat(colCount))
            return max(80, raw)
        }
    }

    private var effectiveSpacing: CGFloat {
        switch columnsMode {
        case .auto: autoGeometry.columnGap
        case .one, .two, .three: spacing
        }
    }

    private var effectiveRowSpacing: CGFloat {
        switch columnsMode {
        case .auto: autoGeometry.spacing
        case .one, .two, .three: spacing
        }
    }

    private var effectiveInsetTop: CGFloat {
        switch columnsMode {
        case .auto: autoGeometry.inset
        case .one, .two, .three: inset
        }
    }

    private var originX: CGFloat {
        switch columnsMode {
        case .auto:
            return autoGeometry.inset
        case .one, .two, .three:
            let colCount = columns
            let usable = max(width - inset - trailingInset, itemSize)
            let trackWidth = CGFloat(colCount) * itemSize + CGFloat(colCount - 1) * spacing
            return inset + max(0, floor((usable - trackWidth) / 2))
        }
    }

    public var rowPitch: CGFloat { itemSize + effectiveRowSpacing }

    public func rows(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (count + columns - 1) / columns
    }

    public func rowOrigin(of index: Int) -> CGFloat {
        effectiveInsetTop + CGFloat(max(0, index) / columns) * rowPitch
    }

    public func frame(of index: Int) -> CGRect {
        let clamped = max(0, index)
        let col = clamped % columns
        let size = itemSize
        return CGRect(
            x: originX + CGFloat(col) * (size + effectiveSpacing),
            y: rowOrigin(of: clamped),
            width: size,
            height: size
        )
    }

    public func contentHeight(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return 2 * effectiveInsetTop + CGFloat(rows(count: count)) * rowPitch - effectiveRowSpacing
    }

    public func visibleRange(offset: CGFloat, height: CGFloat, count: Int) -> Range<Int> {
        guard count > 0, height > 0 else { return 0..<0 }
        let pitch = max(rowPitch, 1)
        let top = effectiveInsetTop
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
        let colCount = columns
        switch move {
        case .left:
            return max(clamped - 1, 0)
        case .right:
            return min(clamped + 1, count - 1)
        case .up:
            return clamped - colCount >= 0 ? clamped - colCount : clamped
        case .down:
            let below = clamped + colCount
            if below < count { return below }
            let lastRow = (count - 1) / colCount
            return clamped / colCount < lastRow ? count - 1 : clamped
        }
    }

    /// Maps a drop point in collection-view coordinates to an insertion slot index in `0...count`.
    public func dropIndex(at point: CGPoint, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let colCount = columns
        let pitch = max(rowPitch, 1)
        let rawRow = Int(((point.y - effectiveInsetTop) / pitch).rounded(.down))
        if rawRow < 0 { return 0 }
        let rowCount = rows(count: count)
        if rawRow >= rowCount { return count }

        if colCount == 1 {
            return point.y < frame(of: rawRow).midY ? rawRow : min(rawRow + 1, count)
        }

        let rowStart = rawRow * colCount
        let rowEnd = min(rowStart + colCount, count)
        let relativeX = point.x - originX

        if relativeX <= 0 { return rowStart }
        for index in rowStart..<rowEnd {
            let cellFrame = frame(of: index)
            if point.x < cellFrame.midX {
                return index
            }
        }
        // Dropping past the last cell in a row inserts after that cell (or right before the next row).
        return rowEnd
    }

    /// Frame of the drop-indicator bar for insertion slot `slot` in `0...count`.
    /// Uses a horizontal bar in 1-column mode and a vertical bar in multi-column modes.
    public func dropIndicatorFrame(for slot: Int, count: Int) -> CGRect {
        let clamped = min(max(slot, 0), count)
        let barThickness: CGFloat = 3
        let size = itemSize
        let gap = effectiveSpacing
        if columns == 1 {
            if count == 0 {
                return CGRect(x: originX, y: effectiveInsetTop, width: size, height: barThickness)
            }
            if clamped == 0 {
                let first = frame(of: 0)
                let y = max(2, first.minY - min(effectiveRowSpacing / 2, 6) - barThickness / 2)
                return CGRect(x: first.minX, y: y, width: size, height: barThickness)
            }
            if clamped == count {
                let last = frame(of: count - 1)
                let y = last.maxY + effectiveRowSpacing / 2 - barThickness / 2
                return CGRect(x: last.minX, y: y, width: size, height: barThickness)
            }
            let target = frame(of: clamped)
            let y = target.minY - effectiveRowSpacing / 2 - barThickness / 2
            return CGRect(x: target.minX, y: max(2, y), width: size, height: barThickness)
        }
        if count == 0 {
            return CGRect(x: originX, y: effectiveInsetTop, width: barThickness, height: size)
        }
        if clamped == count {
            let last = frame(of: count - 1)
            return CGRect(x: last.maxX + gap / 2 - barThickness / 2, y: last.minY, width: barThickness, height: size)
        }
        let target = frame(of: clamped)
        let col = clamped % columns
        let x = col == 0 ? target.minX - min(gap / 2, 6) - barThickness / 2 : target.minX - gap / 2 - barThickness / 2
        return CGRect(x: max(2, x), y: target.minY, width: barThickness, height: size)
    }
}
