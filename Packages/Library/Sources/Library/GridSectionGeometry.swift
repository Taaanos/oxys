import Foundation

/// Identifies a Grid section across folder-grouped and similarity-grouped views (`ADR-020`).
public enum GridSectionID: Hashable, Sendable {
    case folder(URL)
    case similarityGroup(Int)
}

/// Pure O(visible) Grid layout geometry supporting optional folder and similarity section headers.
public struct GridSectionGeometry: Sendable, Equatable {
    public struct SectionInput: Sendable, Equatable {
        public let id: GridSectionID
        public let title: String
        public let path: String
        public let itemRange: Range<Int>

        public init(id: GridSectionID, title: String, path: String, itemRange: Range<Int>) {
            self.id = id
            self.title = title
            self.path = path
            self.itemRange = itemRange
        }
    }

    public struct Section: Sendable, Equatable {
        public let id: GridSectionID
        public let title: String
        public let path: String
        public let itemRange: Range<Int>
        public let headerFrame: CGRect
        public let itemsTopY: CGFloat
        public let rowCount: Int
        public let bottomY: CGFloat
    }

    public static let headerHeight: CGFloat = 28
    public static let headerBottomGap: CGFloat = 6
    public static let sectionGap: CGFloat = 14

    public let base: GridGeometry
    public let sections: [Section]

    public init(base: GridGeometry, inputs: [SectionInput]) {
        self.base = base
        let nonEmpty = inputs.filter { !$0.itemRange.isEmpty }
        guard !nonEmpty.isEmpty else {
            self.sections = []
            return
        }

        let columns = base.columns
        let headerWidth = max(base.width - base.inset - base.trailingInset, 1)
        var built: [Section] = []
        built.reserveCapacity(nonEmpty.count)
        var cursorY = base.inset

        for (idx, input) in nonEmpty.enumerated() {
            if idx > 0 { cursorY += Self.sectionGap }
            let headerFrame = CGRect(x: base.inset, y: cursorY, width: headerWidth, height: Self.headerHeight)
            let itemsTopY = headerFrame.maxY + Self.headerBottomGap
            let count = input.itemRange.count
            let rowCount = (count + columns - 1) / columns
            let itemsHeight = CGFloat(rowCount) * base.rowPitch - base.spacing
            let bottomY = itemsTopY + itemsHeight
            built.append(Section(
                id: input.id,
                title: input.title,
                path: input.path,
                itemRange: input.itemRange,
                headerFrame: headerFrame,
                itemsTopY: itemsTopY,
                rowCount: rowCount,
                bottomY: bottomY
            ))
            cursorY = bottomY
        }
        self.sections = built
    }

    /// Groups contiguous folder runs from a folder-sorted photo array into section inputs.
    public static func buildInputs(photos: [Photo], folderLabels: [URL: String]) -> [SectionInput] {
        guard !photos.isEmpty else { return [] }
        var result: [SectionInput] = []
        var start = 0
        var currentFolder = photos[0].folderURL

        func appendSection(end: Int) {
            let label = folderLabels[currentFolder]
                ?? folderLabels[currentFolder.standardizedFileURL]
                ?? folderLabels[URL(fileURLWithPath: currentFolder.path, isDirectory: false)]
                ?? currentFolder.lastPathComponent
            result.append(SectionInput(
                id: .folder(currentFolder),
                title: label,
                path: currentFolder.path,
                itemRange: start..<end
            ))
        }

        for index in 1..<photos.count {
            let dir = photos[index].folderURL
            if dir != currentFolder {
                appendSection(end: index)
                start = index
                currentFolder = dir
            }
        }
        appendSection(end: photos.count)
        return result
    }

    /// Builds contiguous Grid section inputs for similarity groups.
    public static func buildSimilarityInputs(groups: [SimilarityGroup]) -> [SectionInput] {
        guard !groups.isEmpty else { return [] }
        var result: [SectionInput] = []
        result.reserveCapacity(groups.count)
        var cursor = 0
        for group in groups where !group.memberURLs.isEmpty {
            let count = group.memberURLs.count
            let minPct = Int((group.minSimilarity * 100).rounded())
            result.append(SectionInput(
                id: .similarityGroup(group.id),
                title: "Group \(result.count + 1)",
                path: "Minimum similarity \(minPct)%",
                itemRange: cursor..<(cursor + count)
            ))
            cursor += count
        }
        return result
    }

    public func section(containing itemIndex: Int) -> Section? {
        sectionAndIndex(for: itemIndex)?.1
    }

    public func contentHeight(count: Int) -> CGFloat {
        guard let last = sections.last else { return base.contentHeight(count: count) }
        return last.bottomY + base.inset
    }

    public func frame(of index: Int) -> CGRect {
        guard let (secIdx, section) = sectionAndIndex(for: index) else {
            return base.frame(of: index)
        }
        _ = secIdx
        let local = index - section.itemRange.lowerBound
        let cols = base.columns
        let col = local % cols
        let row = local / cols
        let x = base.inset + CGFloat(col) * (base.itemSize + base.columnGap)
        let y = section.itemsTopY + CGFloat(row) * base.rowPitch
        return CGRect(x: x, y: y, width: base.itemSize, height: base.itemSize)
    }

    public func rowOrigin(of index: Int) -> CGFloat {
        guard let (_, section) = sectionAndIndex(for: index) else {
            return base.rowOrigin(of: index)
        }
        let local = index - section.itemRange.lowerBound
        let row = local / base.columns
        return section.itemsTopY + CGFloat(row) * base.rowPitch
    }

    public func indices(in rect: CGRect, count: Int) -> Range<Int> {
        visibleRange(offset: rect.minY, height: rect.height, count: count)
    }

    public func visibleRange(offset: CGFloat, height: CGFloat, count: Int) -> Range<Int> {
        guard !sections.isEmpty else {
            return base.visibleRange(offset: offset, height: height, count: count)
        }
        guard count > 0, height > 0 else { return 0..<0 }
        let minY = offset
        let maxY = offset + height

        // Binary search for the first section whose bottomY >= minY.
        var lo = 0
        var hi = sections.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sections[mid].bottomY < minY {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo < sections.count else { return 0..<0 }

        var lower = count
        var upper = 0
        let cols = base.columns
        for sec in sections[lo...] {
            if sec.headerFrame.minY > maxY { break }
            let secCount = sec.itemRange.count
            guard secCount > 0, sec.bottomY >= minY, sec.itemsTopY <= maxY else { continue }
            let firstRow = max(Int(((minY - sec.itemsTopY) / base.rowPitch).rounded(.down)), 0)
            let lastRow = min(max(Int(((maxY - sec.itemsTopY) / base.rowPitch).rounded(.down)), 0), sec.rowCount - 1)
            if firstRow <= lastRow {
                let secLower = sec.itemRange.lowerBound + min(firstRow * cols, secCount)
                let secUpper = sec.itemRange.lowerBound + min((lastRow + 1) * cols, secCount)
                lower = min(lower, secLower)
                upper = max(upper, secUpper)
            }
        }
        guard lower < upper else { return 0..<0 }
        return min(lower, count)..<min(upper, count)
    }

    public func headers(in rect: CGRect) -> [(index: Int, section: Section)] {
        guard !sections.isEmpty, rect.height > 0 else { return [] }
        let minY = rect.minY
        let maxY = rect.maxY

        var lo = 0
        var hi = sections.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sections[mid].headerFrame.maxY < minY {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var result: [(index: Int, section: Section)] = []
        for idx in lo..<sections.count {
            let sec = sections[idx]
            if sec.headerFrame.minY > maxY { break }
            if sec.headerFrame.intersects(rect) {
                result.append((idx, sec))
            }
        }
        return result
    }

    public func moved(from index: Int, _ move: GridGeometry.Move, count: Int) -> Int {
        guard !sections.isEmpty else {
            return base.moved(from: index, move, count: count)
        }
        guard count > 0 else { return index }
        let clamped = min(max(index, 0), count - 1)
        switch move {
        case .left:
            return max(clamped - 1, 0)
        case .right:
            return min(clamped + 1, count - 1)
        case .up:
            guard let (secIdx, section) = sectionAndIndex(for: clamped) else {
                return base.moved(from: clamped, .up, count: count)
            }
            let cols = base.columns
            let local = clamped - section.itemRange.lowerBound
            let row = local / cols
            let col = local % cols
            if row > 0 {
                return section.itemRange.lowerBound + (row - 1) * cols + col
            }
            guard secIdx > 0 else { return clamped }
            let prev = sections[secIdx - 1]
            let prevLastRowStart = (prev.rowCount - 1) * cols
            let targetLocal = min(prevLastRowStart + col, prev.itemRange.count - 1)
            return prev.itemRange.lowerBound + targetLocal
        case .down:
            guard let (secIdx, section) = sectionAndIndex(for: clamped) else {
                return base.moved(from: clamped, .down, count: count)
            }
            let cols = base.columns
            let local = clamped - section.itemRange.lowerBound
            let row = local / cols
            let col = local % cols
            let sameSectionBelow = clamped + cols
            if sameSectionBelow < section.itemRange.upperBound {
                return sameSectionBelow
            }
            if row < section.rowCount - 1 {
                return section.itemRange.upperBound - 1
            }
            guard secIdx + 1 < sections.count else { return clamped }
            let next = sections[secIdx + 1]
            let targetLocal = min(col, next.itemRange.count - 1)
            return next.itemRange.lowerBound + targetLocal
        }
    }

    private func sectionAndIndex(for itemIndex: Int) -> (Int, Section)? {
        guard !sections.isEmpty else { return nil }
        var lo = 0
        var hi = sections.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let range = sections[mid].itemRange
            if itemIndex < range.lowerBound {
                hi = mid - 1
            } else if itemIndex >= range.upperBound {
                lo = mid + 1
            } else {
                return (mid, sections[mid])
            }
        }
        return nil
    }
}
