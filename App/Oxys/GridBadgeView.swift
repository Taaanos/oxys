import AppKit
import Library

/// The marks of a decision: one small dark capsule near the bottom of the cell. Draws nothing for an undecided photo.
final class GridBadgeView: NSView {
    static let height: CGFloat = 22
    /// Space between the bottom of the cell and the bottom of the strip (22 pt, with the 20 pt capsule centered in it),
    /// so the capsule's bottom edge is 3 pt above the cell's bottom edge: one height on every cell, whatever the shape
    /// of its picture, and the same on the active cell, so nothing moves when a cell becomes the active one. On the lens
    /// the rim bends the capsule's lower edge; that is accepted (user decision, V-20).
    static let lift: CGFloat = 2

    /// The strip inside a cell of `cellWidth` × `height` points, in a flipped coordinate system (top-left origin).
    static func strip(cellWidth: CGFloat, height cellHeight: CGFloat) -> NSRect {
        NSRect(x: 0, y: cellHeight - Self.height - lift, width: cellWidth, height: Self.height)
    }

    enum Content: Equatable {
        case failed
        case badges(decision: Decision, isPair: Bool, isOnLightTable: Bool = false)
    }

    var content: Content = .badges(decision: .none, isPair: false) {
        didSet { if content != oldValue { needsDisplay = true } }
    }
    private var accessibilityObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, accessibilityObserver == nil {
            accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
        } else if window == nil, let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            accessibilityObserver = nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        switch content {
        case .failed:
            if let font = Self.font(size: 11) { Self.draw("No preview", at: NSPoint(x: 6, y: 4), color: .white, font: font) }
        case .badges(let decision, let isPair, let isOnLightTable):
            Self.drawBadges(decision: decision, isPair: isPair, isOnLightTable: isOnLightTable, in: bounds)
        }
    }

    /// All the marks in one dark capsule with a faint light edge, centered in `strip` (a rectangle in a flipped
    /// coordinate system, `height` tall; V-20, D-13). Also drawn into the lens bitmap of the active cell, so the glass
    /// bends them with the picture. When the marks do not fit in the strip the stars and chips shrink in two steps,
    /// so a rating always reads as a pattern of stars; only the stars of a rating with both chips left over turn into
    /// a star and a number.
    static func drawBadges(decision: Decision, isPair: Bool, isOnLightTable: Bool = false, in strip: NSRect) {
        guard !decision.isUndecided || isPair || isOnLightTable else { return }
        struct Level { let star: CGFloat, chip: CGFloat, gap: CGFloat, padding: CGFloat }
        let levels = [Level(star: 12, chip: 16, gap: 6, padding: 7), Level(star: 10.5, chip: 15, gap: 5, padding: 6),
                      Level(star: 9, chip: 14, gap: 4, padding: 5)]
        let height: CGFloat = 20, available = strip.width - 4
        func text(_ level: Level, numeric: Bool) -> NSAttributedString {
            let value = numeric && decision.stars > 1 ? "★\(decision.stars)" : String(repeating: "★", count: decision.stars)
            guard let font = font(size: level.star) else { return NSAttributedString() }
            return NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.systemYellow])
        }
        func setCountText(_ level: Level) -> NSAttributedString? {
            guard decision.sets.count > 1, let font = font(size: max(9, level.chip - 5), weight: .bold, monospaced: true) else { return nil }
            return NSAttributedString(string: "\(decision.sets.count)", attributes: [.font: font, .foregroundColor: NSColor.white])
        }
        func setChipWidth(_ level: Level) -> CGFloat {
            guard !decision.sets.isEmpty else { return 0 }
            let extra = setCountText(level).map { $0.size().width + 3 } ?? 0
            return level.chip + extra
        }
        func width(_ level: Level, numeric: Bool) -> CGFloat {
            var items: [CGFloat] = []
            if decision.isReject { items.append(level.chip) }
            else if decision.stars > 0 { items.append(text(level, numeric: numeric).size().width) }
            if isPair { items.append(level.chip * 2) }
            if decision.label != nil { items.append(level.chip) }
            if !decision.sets.isEmpty { items.append(setChipWidth(level)) }
            if isOnLightTable { items.append(level.chip) }
            return items.reduce(0, +) + level.gap * CGFloat(max(items.count - 1, 0)) + 2 * level.padding
        }
        let fitting = levels.first { width($0, numeric: false) <= available }
        let numeric = fitting == nil
        let level = fitting ?? levels[levels.count - 1]
        let total = width(level, numeric: numeric)
        let pill = NSRect(x: strip.midX - total / 2, y: strip.midY - height / 2, width: total, height: height)
        let shape = NSBezierPath(roundedRect: pill, xRadius: height / 2, yRadius: height / 2)
        NSColor.black.withAlphaComponent(0.5).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.2).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        let chip = level.chip
        let letterSize = chip - 5
        var x = pill.minX + level.padding
        let markY = pill.midY - chip / 2
        if decision.isReject {
            let mark = NSRect(x: x, y: markY, width: chip, height: chip)
            NSColor(srgbRed: 0.78, green: 0.06, blue: 0.12, alpha: 1).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 4, yRadius: 4).fill()
            draw("✕", in: mark, color: .white, font: font(size: letterSize, weight: .bold))
            x += chip + level.gap
        } else if decision.stars > 0 {
            let stars = text(level, numeric: numeric)
            let size = stars.size()
            stars.draw(at: NSPoint(x: x, y: pill.midY - size.height / 2))
            x += size.width + level.gap
        }
        if isPair {
            let rect = NSRect(x: x, y: markY, width: chip * 2, height: chip)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            draw("R+J", in: rect, color: .black, font: font(size: letterSize - 1, weight: .bold, monospaced: true))
            x += chip * 2 + level.gap
        }
        if let label = decision.label {
            if NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor {
                let rect = NSRect(x: x, y: markY, width: chip, height: chip)
                label.nsColor.setFill()
                NSBezierPath(ovalIn: rect).fill()
                draw(String(label.letter), in: rect, color: .black, font: font(size: letterSize, weight: .bold, monospaced: true))
            } else {
                let dotSize = min(chip, max(10, round(chip * 0.78)))
                let dotRect = NSRect(x: x + (chip - dotSize) / 2, y: markY + (chip - dotSize) / 2, width: dotSize, height: dotSize)
                label.nsColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            x += chip + level.gap
        }
        if !decision.sets.isEmpty {
            let chipW = setChipWidth(level)
            let rect = NSRect(x: x, y: markY, width: chipW, height: chip)
            NSColor(srgbRed: 0.08, green: 0.48, blue: 0.56, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let countText = setCountText(level)
            let iconCenterX = countText == nil ? rect.midX : rect.minX + chip / 2
            let iconW = chip * 0.46
            let iconH = chip * 0.62
            let left = iconCenterX - iconW / 2
            let right = iconCenterX + iconW / 2
            let top = rect.midY - iconH / 2
            let bottom = rect.midY + iconH / 2
            let notch = bottom - iconH * 0.28
            let ribbon = NSBezierPath()
            ribbon.move(to: NSPoint(x: left, y: top))
            ribbon.line(to: NSPoint(x: right, y: top))
            ribbon.line(to: NSPoint(x: right, y: bottom))
            ribbon.line(to: NSPoint(x: iconCenterX, y: notch))
            ribbon.line(to: NSPoint(x: left, y: bottom))
            ribbon.close()
            NSColor.white.setFill()
            ribbon.fill()
            if let countText {
                let size = countText.size()
                countText.draw(at: NSPoint(x: rect.maxX - size.width - 3, y: rect.midY - size.height / 2))
            }
            x += chipW + level.gap
        }
        if isOnLightTable {
            let rect = NSRect(x: x, y: markY, width: chip, height: chip)
            NSColor(srgbRed: 0.78, green: 0.52, blue: 0.12, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let inset = max(2.5, chip * 0.2)
            let innerGap: CGFloat = 1.5
            let cell = max(2, (chip - inset * 2 - innerGap) / 2)
            NSColor.white.setFill()
            for row in 0..<2 {
                for col in 0..<2 {
                    let tile = NSRect(
                        x: rect.minX + inset + CGFloat(col) * (cell + innerGap),
                        y: rect.minY + inset + CGFloat(row) * (cell + innerGap),
                        width: cell,
                        height: cell
                    )
                    NSBezierPath(roundedRect: tile, xRadius: 0.8, yRadius: 0.8).fill()
                }
            }
        }
    }

    /// The badge fonts, made once per size. They are made through the failable `NSFont(descriptor:size:)`, because
    /// `systemFont` and `monospacedSystemFont` are imported as non-optional: once one of them gave nil while a newly
    /// opened folder loaded its thumbnails. Swift did not check the nil, and CoreText aborted the app when it copied
    /// the attributes ("attempt to insert nil object", 4 Oct 2026). Nil here: the mark is not drawn, and the next draw
    /// tries again. Same typefaces and metrics as those two calls.
    private static var fonts: [String: NSFont] = [:]

    static func font(size: CGFloat, weight: NSFont.Weight = .regular, monospaced: Bool = false) -> NSFont? {
        let key = "\(size) \(weight.rawValue) \(monospaced)"
        if let font = fonts[key] { return font }
        var descriptor: NSFontDescriptor? = NSFontDescriptor.preferredFontDescriptor(forTextStyle: .body)
        if monospaced { descriptor = descriptor?.withDesign(.monospaced) }
        guard let descriptor = descriptor?.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]]),
              let font = NSFont(descriptor: descriptor, size: size) else { return nil }
        fonts[key] = font
        return font
    }

    @discardableResult
    private static func draw(_ text: String, at point: NSPoint, color: NSColor, font: NSFont) -> CGFloat {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        string.draw(at: point)
        return string.size().width
    }

    private static func draw(_ text: String, in rect: NSRect, color: NSColor, font: NSFont?) {
        guard let font else { return }
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        string.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

private extension ColorLabel {
    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        }
    }
}
