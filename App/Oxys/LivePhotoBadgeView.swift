import AppKit
import Library

/// Compact top-left Live Photo badge for Grid (interactive expand/collapse) and Film Strip (static indicator).
@MainActor
final class LivePhotoBadgeView: NSView {
    private static let pillHeight: CGFloat = 17
    private static let horizontalPadding: CGFloat = 5
    private static let iconGap: CGFloat = 3
    private static let iconSize: CGFloat = 9.5

    private var cellState: LivePhotoCellState?
    private var compact = false
    private var hovered = false
    private var trackingArea: NSTrackingArea?
    var onPress: (() -> Void)? {
        didSet { updateTrackingAreas(); needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard onPress != nil else { return nil }
        return super.hitTest(point)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        if compact {
            return NSSize(width: Self.horizontalPadding * 2 + Self.iconSize, height: Self.pillHeight)
        }
        let textW = ceil(attributedText.size().width)
        return NSSize(
            width: Self.horizontalPadding * 2 + Self.iconSize + Self.iconGap + textW,
            height: Self.pillHeight
        )
    }

    func configure(state: LivePhotoCellState?, compact: Bool = false) {
        guard state != self.cellState || compact != self.compact else { return }
        self.cellState = state
        self.compact = compact
        if let state, onPress != nil {
            let isExpanded = state.isExpanded
            toolTip = isExpanded ? "Collapse Live Photo pair" : "Expand Live Photo pair"
            setAccessibilityRole(.button)
            setAccessibilityElement(true)
            setAccessibilityLabel(isExpanded ? "Collapse Live Photo pair" : "Expand Live Photo pair")
        } else {
            toolTip = nil
            setAccessibilityElement(false)
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        trackingArea = nil
        guard onPress != nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard onPress != nil else { return }
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let onPress else {
            super.mouseDown(with: event)
            return
        }
        onPress()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    private var attributedText: NSAttributedString {
        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let color = NSColor.white.withAlphaComponent(hovered ? 0.98 : 0.92)
        return NSAttributedString(string: "LIVE", attributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let isExpanded = cellState?.isExpanded == true
        let shape = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: bounds.height / 2,
            yRadius: bounds.height / 2
        )
        let fillAlpha: CGFloat = hovered ? 0.72 : (isExpanded ? 0.64 : 0.52)
        NSColor.black.withAlphaComponent(fillAlpha).setFill()
        shape.fill()
        let strokeColor = isExpanded
            ? NSColor.systemYellow.withAlphaComponent(hovered ? 0.75 : 0.55)
            : NSColor.white.withAlphaComponent(hovered ? 0.42 : 0.22)
        strokeColor.setStroke()
        shape.lineWidth = isExpanded ? 0.75 : 0.5
        shape.stroke()

        let iconColor = isExpanded
            ? NSColor.systemYellow.withAlphaComponent(0.95)
            : NSColor.white.withAlphaComponent(0.92)
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(.init(paletteColors: [iconColor]))
        if let symbol = NSImage(systemSymbolName: "livephoto", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let iconRect = NSRect(
                x: Self.horizontalPadding,
                y: (bounds.height - Self.iconSize) / 2,
                width: Self.iconSize,
                height: Self.iconSize
            )
            symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0,
                        respectFlipped: true, hints: nil)
        }

        if !compact {
            let label = attributedText
            let textSize = label.size()
            let textX = Self.horizontalPadding + Self.iconSize + Self.iconGap
            let textY = (bounds.height - textSize.height) / 2
            label.draw(at: NSPoint(x: textX, y: textY))
        }
    }
}
