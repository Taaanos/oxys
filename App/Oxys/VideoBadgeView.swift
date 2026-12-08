import AppKit
import Library

/// Compact top-left video badge showing a minimal play icon and optional formatted duration (`0:12`).
@MainActor
final class VideoBadgeView: NSView {
    private static let pillHeight: CGFloat = 17
    private static let horizontalPadding: CGFloat = 5
    private static let iconGap: CGFloat = 3
    private static let iconSize: CGFloat = 8.5

    private var duration: VideoDuration?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        if let label = attributedDuration {
            let textW = ceil(label.size().width)
            return NSSize(
                width: Self.horizontalPadding * 2 + Self.iconSize + Self.iconGap + textW,
                height: Self.pillHeight
            )
        }
        return NSSize(width: Self.horizontalPadding * 2 + Self.iconSize, height: Self.pillHeight)
    }

    func configure(duration: VideoDuration?) {
        guard duration != self.duration else { return }
        self.duration = duration
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private var attributedDuration: NSAttributedString? {
        guard let duration else { return nil }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let color = NSColor.white.withAlphaComponent(0.92)
        return NSAttributedString(string: duration.badgeText, attributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: bounds.height / 2,
            yRadius: bounds.height / 2
        )
        NSColor.black.withAlphaComponent(0.55).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()

        let config = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)
            .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(0.92)]))
        if let symbol = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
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

        if let label = attributedDuration {
            let textSize = label.size()
            let textX = Self.horizontalPadding + Self.iconSize + Self.iconGap
            let textY = (bounds.height - textSize.height) / 2
            label.draw(at: NSPoint(x: textX, y: textY))
        }
    }
}
