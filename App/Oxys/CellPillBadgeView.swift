import AppKit
import Library

/// Shared top-left capsule pill badge for Grid, Film Strip, and Light Table cells.
@MainActor
final class CellPillBadgeView: NSView {
    /// Visual and accessibility configuration for a pill badge.
    @MainActor
    struct Style: Equatable {
        let text: String?
        let fontSize: CGFloat
        let fontWeight: NSFont.Weight
        let monospaced: Bool
        let symbolName: String?
        let symbolPointSize: CGFloat
        let symbolWeight: NSFont.Weight
        let iconSize: CGFloat
        let horizontalPadding: CGFloat
        let minWidth: CGFloat
        let pillHeight: CGFloat
        let iconGap: CGFloat
        let fillAlpha: CGFloat
        let hoverFillAlpha: CGFloat
        let strokeColor: NSColor
        let hoverStrokeColor: NSColor
        let strokeWidth: CGFloat
        let iconColor: NSColor
        let hoverIconColor: NSColor
        let textColor: NSColor
        let hoverTextColor: NSColor
        let toolTip: String?
        let accessibilityLabel: String?

        init(
            text: String?,
            fontSize: CGFloat,
            fontWeight: NSFont.Weight,
            monospaced: Bool,
            symbolName: String?,
            symbolPointSize: CGFloat,
            symbolWeight: NSFont.Weight,
            iconSize: CGFloat,
            horizontalPadding: CGFloat,
            minWidth: CGFloat,
            pillHeight: CGFloat = 17,
            iconGap: CGFloat = 3,
            fillAlpha: CGFloat,
            hoverFillAlpha: CGFloat,
            strokeColor: NSColor,
            hoverStrokeColor: NSColor,
            strokeWidth: CGFloat,
            iconColor: NSColor,
            hoverIconColor: NSColor,
            textColor: NSColor,
            hoverTextColor: NSColor,
            toolTip: String?,
            accessibilityLabel: String?
        ) {
            self.text = text
            self.fontSize = fontSize
            self.fontWeight = fontWeight
            self.monospaced = monospaced
            self.symbolName = symbolName
            self.symbolPointSize = symbolPointSize
            self.symbolWeight = symbolWeight
            self.iconSize = iconSize
            self.horizontalPadding = horizontalPadding
            self.minWidth = minWidth
            self.pillHeight = pillHeight
            self.iconGap = iconGap
            self.fillAlpha = fillAlpha
            self.hoverFillAlpha = hoverFillAlpha
            self.strokeColor = strokeColor
            self.hoverStrokeColor = hoverStrokeColor
            self.strokeWidth = strokeWidth
            self.iconColor = iconColor
            self.hoverIconColor = hoverIconColor
            self.textColor = textColor
            self.hoverTextColor = hoverTextColor
            self.toolTip = toolTip
            self.accessibilityLabel = accessibilityLabel
        }

        static func burst(count: Int, collapsed: Bool) -> Style {
            Style(
                text: "\(count)",
                fontSize: 10,
                fontWeight: .medium,
                monospaced: true,
                symbolName: collapsed ? "square.stack.fill" : "square.stack",
                symbolPointSize: 8.5,
                symbolWeight: .medium,
                iconSize: 10,
                horizontalPadding: 5,
                minWidth: 0,
                fillAlpha: 0.5,
                hoverFillAlpha: 0.65,
                strokeColor: .white.withAlphaComponent(0.2),
                hoverStrokeColor: .white.withAlphaComponent(0.35),
                strokeWidth: 0.5,
                iconColor: .white.withAlphaComponent(0.82),
                hoverIconColor: .white.withAlphaComponent(0.95),
                textColor: .white.withAlphaComponent(0.85),
                hoverTextColor: .white.withAlphaComponent(0.95),
                toolTip: collapsed ? "Expand stack (\(count) photos)" : "Collapse stack (\(count) photos)",
                accessibilityLabel: collapsed ? "Expand stack of \(count) photos" : "Collapse stack of \(count) photos"
            )
        }

        static func sequenceIndex(_ index: Int) -> Style {
            Style(
                text: "\(index)",
                fontSize: 10,
                fontWeight: .semibold,
                monospaced: true,
                symbolName: nil,
                symbolPointSize: 0,
                symbolWeight: .regular,
                iconSize: 0,
                horizontalPadding: 6,
                minWidth: 20,
                fillAlpha: 0.62,
                hoverFillAlpha: 0.62,
                strokeColor: .white.withAlphaComponent(0.22),
                hoverStrokeColor: .white.withAlphaComponent(0.22),
                strokeWidth: 0.5,
                iconColor: .white,
                hoverIconColor: .white,
                textColor: .white,
                hoverTextColor: .white,
                toolTip: nil,
                accessibilityLabel: nil
            )
        }

        static func livePhoto(state: LivePhotoCellState, compact: Bool) -> Style {
            let isExpanded = state.isExpanded
            let iconColor = isExpanded
                ? NSColor.systemYellow.withAlphaComponent(0.95)
                : NSColor.white.withAlphaComponent(0.92)
            let label = isExpanded ? "Collapse Live Photo pair" : "Expand Live Photo pair"
            return Style(
                text: compact ? nil : "LIVE",
                fontSize: 9.5,
                fontWeight: .semibold,
                monospaced: false,
                symbolName: "livephoto",
                symbolPointSize: 9,
                symbolWeight: .semibold,
                iconSize: 9.5,
                horizontalPadding: 5,
                minWidth: 0,
                fillAlpha: isExpanded ? 0.64 : 0.52,
                hoverFillAlpha: 0.72,
                strokeColor: isExpanded ? .systemYellow.withAlphaComponent(0.55) : .white.withAlphaComponent(0.22),
                hoverStrokeColor: isExpanded ? .systemYellow.withAlphaComponent(0.75) : .white.withAlphaComponent(0.42),
                strokeWidth: isExpanded ? 0.75 : 0.5,
                iconColor: iconColor,
                hoverIconColor: iconColor,
                textColor: .white.withAlphaComponent(0.92),
                hoverTextColor: .white.withAlphaComponent(0.98),
                toolTip: label,
                accessibilityLabel: label
            )
        }

        static func video(duration: VideoDuration?) -> Style {
            Style(
                text: duration?.badgeText,
                fontSize: 10,
                fontWeight: .medium,
                monospaced: true,
                symbolName: "play.fill",
                symbolPointSize: 8.5,
                symbolWeight: .semibold,
                iconSize: 8.5,
                horizontalPadding: 5,
                minWidth: 0,
                fillAlpha: 0.55,
                hoverFillAlpha: 0.55,
                strokeColor: .white.withAlphaComponent(0.22),
                hoverStrokeColor: .white.withAlphaComponent(0.22),
                strokeWidth: 0.5,
                iconColor: .white.withAlphaComponent(0.92),
                hoverIconColor: .white.withAlphaComponent(0.92),
                textColor: .white.withAlphaComponent(0.92),
                hoverTextColor: .white.withAlphaComponent(0.92),
                toolTip: nil,
                accessibilityLabel: nil
            )
        }
    }

    private var style: Style?
    private var hovered = false
    private var trackingArea: NSTrackingArea?

    var onPress: (() -> Void)? {
        didSet {
            guard (oldValue != nil) != (onPress != nil) else { return }
            if onPress == nil { hovered = false }
            syncInteractiveState()
            updateTrackingAreas()
            needsDisplay = true
        }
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
        guard let style else { return .zero }
        let label = makeAttributedText(for: style)
        let textWidth = label.map { ceil($0.size().width) } ?? 0
        let contentWidth: CGFloat
        if style.symbolName != nil && label != nil {
            contentWidth = style.iconSize + style.iconGap + textWidth
        } else if style.symbolName != nil {
            contentWidth = style.iconSize
        } else if label != nil {
            contentWidth = textWidth
        } else {
            contentWidth = 0
        }
        return NSSize(
            width: max(style.minWidth, style.horizontalPadding * 2 + contentWidth),
            height: style.pillHeight
        )
    }

    func configure(_ style: Style) {
        guard style != self.style else { return }
        self.style = style
        syncInteractiveState()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func syncInteractiveState() {
        if onPress != nil {
            toolTip = style?.toolTip
            setAccessibilityRole(.button)
            setAccessibilityElement(true)
            setAccessibilityLabel(style?.accessibilityLabel)
        } else {
            toolTip = nil
            setAccessibilityElement(false)
        }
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

    private func makeAttributedText(for style: Style) -> NSAttributedString? {
        guard let text = style.text,
              let font = GridBadgeView.font(size: style.fontSize, weight: style.fontWeight, monospaced: style.monospaced)
        else { return nil }
        let color = hovered ? style.hoverTextColor : style.textColor
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let style else { return }
        let shape = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: bounds.height / 2,
            yRadius: bounds.height / 2
        )
        let fillAlpha = hovered ? style.hoverFillAlpha : style.fillAlpha
        NSColor.black.withAlphaComponent(fillAlpha).setFill()
        shape.fill()
        let strokeColor = hovered ? style.hoverStrokeColor : style.strokeColor
        strokeColor.setStroke()
        shape.lineWidth = style.strokeWidth
        shape.stroke()

        let label = makeAttributedText(for: style)
        if let symbolName = style.symbolName {
            let iconColor = hovered ? style.hoverIconColor : style.iconColor
            let config = NSImage.SymbolConfiguration(pointSize: style.symbolPointSize, weight: style.symbolWeight)
                .applying(.init(paletteColors: [iconColor]))
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let iconRect = NSRect(
                    x: style.horizontalPadding,
                    y: (bounds.height - style.iconSize) / 2,
                    width: style.iconSize,
                    height: style.iconSize
                )
                symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0,
                            respectFlipped: true, hints: nil)
            }

            if let label {
                let textSize = label.size()
                let textX = style.horizontalPadding + style.iconSize + style.iconGap
                let textY = (bounds.height - textSize.height) / 2
                label.draw(at: NSPoint(x: textX, y: textY))
            }
        } else if let label {
            let textSize = label.size()
            let textX = (bounds.width - textSize.width) / 2
            let textY = (bounds.height - textSize.height) / 2
            label.draw(at: NSPoint(x: textX, y: textY))
        }
    }
}
