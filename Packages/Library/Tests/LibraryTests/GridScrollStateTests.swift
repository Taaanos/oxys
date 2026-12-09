import CoreGraphics
import Testing
@testable import Library

@Test func savedScrollPreservedWhenActiveRowIsInMiddleOrAtViewportEdges() {
    // Viewport: 800 total height, 52 top inset, 0 bottom inset -> 748 visible height.
    // Content height: 3000, itemSize: 240, spacing: 6.
    let state = GridScrollState.capture(boundsOriginY: 948, topInset: 52)
    #expect(state == .saved(visibleTopY: 1000))

    // Middle row: [1254, 1494] is inside [1000, 1748].
    let midOrigin = state.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 1254,
        itemSize: 240,
        spacing: 6
    )
    #expect(midOrigin == 948)

    // Top visible edge: [1000, 1240] is inside [1000, 1748].
    let topEdgeOrigin = state.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 1000,
        itemSize: 240,
        spacing: 6
    )
    #expect(topEdgeOrigin == 948)

    // Bottom visible edge: [1508, 1748] is inside [1000, 1748].
    let bottomEdgeOrigin = state.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 1508,
        itemSize: 240,
        spacing: 6
    )
    #expect(bottomEdgeOrigin == 948)

    // With non-zero bottomInset (e.g. 24), visible height is 724 -> [1000, 1724].
    // Row [1484, 1724] still fits at bottom edge.
    let bottomInsetOrigin = state.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 24,
        currentRowOrigin: 1484,
        itemSize: 240,
        spacing: 6
    )
    #expect(bottomInsetOrigin == 948)
}

@Test func savedScrollMovesMinimallyWhenLoupeNavigatedOutsideViewport() {
    let state = GridScrollState.saved(visibleTopY: 1000)

    // Photo above saved viewport: rowOrigin 700 -> paddedTop 694 -> originY 694 - 52 = 642.
    let aboveOrigin = state.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 700,
        itemSize: 240,
        spacing: 6
    )
    #expect(aboveOrigin == 642)

    // Photo below saved viewport: rowOrigin 1800, paddedBottom 2046.
    // visibleHeight = 748 -> visibleTopY = 2046 - 748 = 1298 -> originY = 1298 - 52 = 1246.
    let belowOrigin = state.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 1800,
        itemSize: 240,
        spacing: 6
    )
    #expect(belowOrigin == 1246)
}

@Test func unsetAndBoundaryCasesBehaveCorrectly() {
    // .unset with photo near top stays at -topInset.
    let unsetTop = GridScrollState.unset.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 8,
        itemSize: 240,
        spacing: 6
    )
    #expect(unsetTop == -52)

    // .unset with deep photo scrolls minimally to reveal it.
    let unsetDeep = GridScrollState.unset.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: 1200,
        itemSize: 240,
        spacing: 6
    )
    // paddedBottom = 1446, visibleHeight = 748 -> visibleTopY = 698 -> originY = 646.
    #expect(unsetDeep == 646)

    // Content height shrunk after detach: savedTopY clamps to maxVisibleTopY.
    let clamped = GridScrollState.saved(visibleTopY: 2500).restoredOriginY(
        contentHeight: 1200,
        viewportHeight: 800,
        topInset: 52,
        bottomInset: 0,
        currentRowOrigin: nil,
        itemSize: 240,
        spacing: 6
    )
    // maxVisibleTopY = 1200 - 748 = 452 -> originY = 400.
    #expect(clamped == 400)

    // topInset changed between detach (52) and attach (0): document visibleTopY stays 1000.
    let captured = GridScrollState.capture(boundsOriginY: 948, topInset: 52)
    let insetChanged = captured.restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 800,
        topInset: 0,
        bottomInset: 0,
        currentRowOrigin: 1254,
        itemSize: 240,
        spacing: 6
    )
    #expect(insetChanged == 1000)

    // Tiny viewport (itemSize >= visibleHeight): aligns top of cell to top of viewport (no edge padding).
    let tinyViewport = GridScrollState.saved(visibleTopY: 100).restoredOriginY(
        contentHeight: 3000,
        viewportHeight: 200,
        topInset: 20,
        bottomInset: 0,
        currentRowOrigin: 600,
        itemSize: 240,
        spacing: 6
    )
    // visibleHeight = 180 <= itemSize = 240 -> edgePadding = 0 -> visibleTopY = 600 -> originY = 580.
    #expect(tinyViewport == 580)
}

@Test func scrollRestorationPropertiesHoldAcrossSeededInputs() {
    struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
            let unit = CGFloat(next() >> 11) / CGFloat(1 << 53)
            return range.lowerBound + unit * (range.upperBound - range.lowerBound)
        }
    }

    let seed: UInt64 = 0x5EED_601D_5C20_1101
    var rng = SplitMix64(state: seed)

    for iteration in 0..<500 {
        let itemSize = rng.nextCGFloat(in: 120...480)
        let spacing: CGFloat = 6
        let topInset = rng.nextCGFloat(in: 0...80)
        let bottomInset = rng.nextCGFloat(in: 0...40)
        let viewportHeight = rng.nextCGFloat(in: 100...1400)
        let visibleHeight = max(viewportHeight - topInset - bottomInset, 0)
        let contentHeight = rng.nextCGFloat(in: itemSize...(itemSize + 8000))
        let maxVisibleTopY = max(contentHeight - visibleHeight, 0)

        let useSaved = (rng.next() & 1) == 0
        let savedY = rng.nextCGFloat(in: -100...(contentHeight + 200))
        let state: GridScrollState = useSaved ? .saved(visibleTopY: savedY) : .unset

        let hasRow = (rng.next() % 5) != 0
        let rowOrigin: CGFloat? = hasRow ? rng.nextCGFloat(in: 0...(contentHeight - itemSize)) : nil

        let originY = state.restoredOriginY(
            contentHeight: contentHeight,
            viewportHeight: viewportHeight,
            topInset: topInset,
            bottomInset: bottomInset,
            currentRowOrigin: rowOrigin,
            itemSize: itemSize,
            spacing: spacing
        )

        let minOrigin = -topInset
        let maxOrigin = maxVisibleTopY - topInset
        #expect(
            originY >= minOrigin - 1e-9 && originY <= maxOrigin + 1e-9,
            "Seed \(seed) iteration \(iteration): originY \(originY) out of bounds [\(minOrigin), \(maxOrigin)]"
        )

        let resultingVisibleTopY = originY + topInset

        if case .saved(let y) = state, y >= 0, y <= maxVisibleTopY {
            if let rowOrigin, visibleHeight > 0 {
                if rowOrigin >= y && rowOrigin + itemSize <= y + visibleHeight {
                    #expect(
                        abs(originY - (y - topInset)) < 1e-9,
                        "Seed \(seed) iteration \(iteration): expected preserved origin \(y - topInset), got \(originY)"
                    )
                }
            } else {
                #expect(
                    abs(originY - (y - topInset)) < 1e-9,
                    "Seed \(seed) iteration \(iteration): expected preserved origin \(y - topInset), got \(originY)"
                )
            }
        }

        if let rowOrigin, visibleHeight >= itemSize {
            #expect(
                resultingVisibleTopY <= rowOrigin + 1e-9 &&
                resultingVisibleTopY + visibleHeight >= rowOrigin + itemSize - 1e-9,
                "Seed \(seed) iteration \(iteration): row [\(rowOrigin), \(rowOrigin + itemSize)] not visible in [\(resultingVisibleTopY), \(resultingVisibleTopY + visibleHeight)]"
            )
        }
    }
}
