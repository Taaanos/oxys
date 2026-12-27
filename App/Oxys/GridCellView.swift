import AppKit
import Imaging
import Library

extension Photo {
    /// What VoiceOver says for a cell: "name, RAW and JPEG, burst 2 of 5, 3 stars, red label" (Grid and the film strip).
    var cellLabel: String { cellLabel(burst: nil) }

    func cellLabel(burst: BurstMember? = nil, videoDuration: VideoDuration? = nil, livePhoto: LivePhotoCellState? = nil, isOnLightTable: Bool = false) -> String {
        let livePhrase: String? = switch livePhoto {
        case .collapsed: "Live Photo"
        case .expandedStill: "Live Photo, expanded"
        case .expandedVideo: "Live Photo video"
        case nil: isLivePhoto ? "Live Photo" : nil
        }
        return [
            name,
            isVideo ? "video" : nil,
            isVideo ? videoDuration?.spokenSummary : nil,
            livePhrase,
            isPair ? "RAW and JPEG" : nil,
            burst?.spokenSummary,
            isOnLightTable ? "on Light Table" : nil,
            decision.isUndecided ? nil : decision.summary,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

final class GridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("grid-item")
    override func loadView() { view = GridCellView() }
}

/// One thumbnail: a gray tile, the image fitted inside it, and a small capsule of marks near the bottom (stars, label
/// letter, reject mark, "R+J") that never relies on color alone. The active photo's cell is a glass lens instead of a
/// tile (D-13), with the marks drawn into it, under the glass.
@MainActor
final class GridCellView: NSView {
    /// How the thumbnail is rendered: on a gray tile (optional image while loading) or inside the active glass lens
    /// (which always carries a composited bitmap and its corner radius).
    enum Surface {
        case tile(CGImage?)
        case glass(CGImage, corner: CGFloat = CellAppearance.cornerRadius)

        var image: CGImage? {
            switch self {
            case .tile(let image): image
            case .glass(let image, _): image
            }
        }

        var isGlass: Bool { if case .glass = self { true } else { false } }

        var corner: CGFloat {
            switch self {
            case .tile: CellAppearance.cornerRadius
            case .glass(_, let corner): corner
            }
        }
    }

    /// Either the preview failed ("No preview") or the cell shows the photo's decision and pair badges.
    enum Status {
        case normal(decision: Decision, isPair: Bool, isOnLightTable: Bool = false)
        case failed

        var isFailed: Bool { if case .failed = self { true } else { false } }
        var isReject: Bool { if case .normal(let decision, _, _) = self { decision.isReject } else { false } }
    }

    struct Content {
        let url: URL
        let surface: Surface
        let status: Status
        let isCurrent: Bool
        let isSelected: Bool
        let label: String
        var burst: BurstCellState? = nil
        var livePhoto: LivePhotoCellState? = nil
        var isVideo: Bool = false
        var videoDuration: VideoDuration? = nil
    }

    /// The tile behind a thumbnail, as a gray from 0 to 1.
    static let tileGray: Double = 0.2
    /// How much of the accent color a selected cell frame is tinted with.
    static let selectionTint: CGFloat = CGFloat(CellAppearance.selectionTint)
    /// Offset in points for the two stacked card edges behind a collapsed burst thumbnail.
    private static let stackInset: CGFloat = 7

    private let stackBackLayer = CALayer()
    private let stackMidLayer = CALayer()
    private let frontTileLayer = CALayer()
    private let imageLayer = CALayer()
    private let checkBadge = SelectionCheckmarkView()
    private let badges = GridBadgeView()
    private let stackBadge = BurstStackBadgeView()
    private let livePhotoBadge = LivePhotoBadgeView()
    private let videoBadge = VideoBadgeView()
    private(set) var url: URL?
    private var burstState: BurstCellState?
    private var livePhotoState: LivePhotoCellState?
    private var pointerTracker = GridPointerTracker()
    private var isCellSelected = false
    private var isGlassSurface = false
    private var onPointerAction: ((GridPointerTracker.Action, NSEvent, NSView) -> Bool)?
    private var onContextMenu: ((URL) -> NSMenu?)?
    private var onToggleBurst: ((Int) -> Void)?
    private var onToggleLivePhoto: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = nil
        layer?.cornerRadius = CellAppearance.cornerRadius
        layer?.masksToBounds = true

        stackBackLayer.backgroundColor = NSColor(white: 0.14, alpha: 1).cgColor
        stackBackLayer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        stackBackLayer.borderWidth = 0.5
        stackBackLayer.cornerRadius = CellAppearance.cornerRadius
        stackBackLayer.isHidden = true
        layer?.addSublayer(stackBackLayer)

        stackMidLayer.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        stackMidLayer.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        stackMidLayer.borderWidth = 0.5
        stackMidLayer.cornerRadius = CellAppearance.cornerRadius
        stackMidLayer.isHidden = true
        layer?.addSublayer(stackMidLayer)

        frontTileLayer.backgroundColor = CellAppearance.tileFill(gray: Self.tileGray, isSelected: false, appearance: nil).cgColor
        frontTileLayer.cornerRadius = CellAppearance.cornerRadius
        frontTileLayer.masksToBounds = true
        layer?.addSublayer(frontTileLayer)

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        frontTileLayer.addSublayer(imageLayer)

        addSubview(badges)
        stackBadge.isHidden = true
        stackBadge.onPress = { [weak self] in
            if let burstID = self?.burstState?.burstID { self?.onToggleBurst?(burstID) }
        }
        addSubview(stackBadge)
        livePhotoBadge.isHidden = true
        addSubview(livePhotoBadge)
        videoBadge.isHidden = true
        addSubview(videoBadge)
        checkBadge.isHidden = true
        addSubview(checkBadge)
        setAccessibilityRole(.cell)
        setAccessibilityElement(true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var frontCardFrame: NSRect {
        guard burstState?.isCollapsed == true else { return bounds }
        let inset = Self.stackInset
        return NSRect(x: 0, y: 0, width: max(bounds.width - inset, 1), height: max(bounds.height - inset, 1))
    }

    private func applyTileFill() {
        frontTileLayer.backgroundColor = isGlassSurface
            ? nil
            : CellAppearance.tileFill(gray: Self.tileGray, isSelected: isCellSelected, appearance: effectiveAppearance).cgColor
    }

    private func updateImageLayerFrame() {
        if isGlassSurface {
            imageLayer.frame = frontTileLayer.bounds
        } else {
            let inset = CellAppearance.imageInset
            let b = frontTileLayer.bounds
            imageLayer.frame = (b.width > inset * 2 && b.height > inset * 2) ? b.insetBy(dx: inset, dy: inset) : b
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyTileFill()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let front = frontCardFrame
        let collapsed = burstState?.isCollapsed == true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if collapsed {
            let inset = Self.stackInset
            let mid = inset / 2
            stackBackLayer.frame = NSRect(x: inset, y: inset, width: front.width, height: front.height)
            stackMidLayer.frame = NSRect(x: mid, y: mid, width: front.width, height: front.height)
        }
        frontTileLayer.frame = front
        updateImageLayerFrame()
        CATransaction.commit()
        checkBadge.frame = NSRect(
            x: front.maxX - CellAppearance.checkSize - CellAppearance.checkInset,
            y: front.maxY - CellAppearance.checkSize - CellAppearance.checkInset,
            width: CellAppearance.checkSize,
            height: CellAppearance.checkSize
        )
        badges.frame = NSRect(x: front.minX, y: front.minY + GridBadgeView.lift, width: front.width, height: GridBadgeView.height)
        let pad: CGFloat = CellAppearance.checkInset
        var topLeftX = front.minX + pad
        if !stackBadge.isHidden {
            let badgeSize = stackBadge.intrinsicContentSize
            stackBadge.frame = NSRect(x: topLeftX,
                                      y: front.maxY - badgeSize.height - pad,
                                      width: badgeSize.width, height: badgeSize.height)
            topLeftX = stackBadge.frame.maxX + 4
        }
        if !livePhotoBadge.isHidden {
            let badgeSize = livePhotoBadge.intrinsicContentSize
            livePhotoBadge.frame = NSRect(x: topLeftX,
                                          y: front.maxY - badgeSize.height - pad,
                                          width: badgeSize.width, height: badgeSize.height)
            topLeftX = livePhotoBadge.frame.maxX + 4
        }
        if !videoBadge.isHidden {
            let badgeSize = videoBadge.intrinsicContentSize
            videoBadge.frame = NSRect(x: topLeftX,
                                      y: front.maxY - badgeSize.height - pad,
                                      width: badgeSize.width, height: badgeSize.height)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func configure(_ content: Content,
                   onPointerAction: @escaping (GridPointerTracker.Action, NSEvent, NSView) -> Bool,
                   onContextMenu: ((URL) -> NSMenu?)? = nil,
                   onToggleBurst: ((Int) -> Void)? = nil,
                   onToggleLivePhoto: ((URL) -> Void)? = nil) {
        if url != content.url { pointerTracker.cancel() }
        self.onPointerAction = onPointerAction
        self.onContextMenu = onContextMenu
        self.onToggleBurst = onToggleBurst
        self.onToggleLivePhoto = onToggleLivePhoto
        url = content.url
        burstState = content.burst
        livePhotoState = content.livePhoto
        isCellSelected = content.isSelected
        let isGlass = content.surface.isGlass
        let isCollapsed = content.burst?.isCollapsed == true
        isGlassSurface = isGlass
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = content.surface.image
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        // A reject is dimmed; on the lens the bitmap carries the dimming with the marks.
        imageLayer.opacity = content.status.isReject && !isGlass ? 0.35 : 1
        layer?.backgroundColor = nil
        layer?.cornerRadius = isCollapsed ? 0 : content.surface.corner
        stackBackLayer.isHidden = !isCollapsed
        stackMidLayer.isHidden = !isCollapsed
        applyTileFill()
        updateImageLayerFrame()
        frontTileLayer.cornerRadius = content.surface.corner
        frontTileLayer.borderColor = isCollapsed ? NSColor.white.withAlphaComponent(0.3).cgColor : nil
        frontTileLayer.borderWidth = isCollapsed && !isGlass ? 0.5 : 0
        CATransaction.commit()
        checkBadge.isHidden = !content.isSelected
        switch content.burst {
        case .collapsed(_, let count, _):
            stackBadge.isHidden = false
            stackBadge.configure(count: count, collapsed: true)
        case .expanded(_, let count, true, _):
            stackBadge.isHidden = false
            stackBadge.configure(count: count, collapsed: false)
        default:
            stackBadge.isHidden = true
        }
        if let livePhoto = content.livePhoto {
            livePhotoBadge.isHidden = false
            if onToggleLivePhoto != nil && !isCollapsed {
                livePhotoBadge.onPress = { [weak self] in
                    if let stillURL = self?.livePhotoState?.stillURL {
                        self?.onToggleLivePhoto?(stillURL)
                    }
                }
            } else {
                livePhotoBadge.onPress = nil
            }
            livePhotoBadge.configure(state: livePhoto, compact: onToggleLivePhoto == nil)
        } else {
            livePhotoBadge.isHidden = true
            livePhotoBadge.onPress = nil
        }
        if content.isVideo {
            videoBadge.isHidden = false
            videoBadge.configure(duration: content.videoDuration)
        } else {
            videoBadge.isHidden = true
        }
        needsLayout = true
        switch content.status {
        case .failed:
            badges.isHidden = false
            badges.content = .failed
            setAccessibilityLabel("\(content.label), no preview")
        case .normal(let decision, let isPair, let isOnLightTable):
            badges.isHidden = isGlass
            badges.content = .badges(decision: decision, isPair: isPair, isOnLightTable: isOnLightTable)
            setAccessibilityLabel(content.label)
        }
        setAccessibilitySelected(content.isCurrent || content.isSelected)
    }

    override func mouseDown(with event: NSEvent) {
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        }
        guard let url else { return }
        var modifiers: GridPointerTracker.Modifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        let point = convert(event.locationInWindow, from: nil)
        let actions = pointerTracker.mouseDown(
            url: url,
            clickCount: event.clickCount,
            modifiers: modifiers,
            isSelected: isCellSelected,
            at: point
        )
        applyPointerActions(actions, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        applyPointerActions(pointerTracker.mouseDragged(to: point), event: event)
    }

    override func mouseUp(with event: NSEvent) {
        applyPointerActions(pointerTracker.mouseUp(), event: event)
    }

    private func applyPointerActions(_ actions: [GridPointerTracker.Action], event: NSEvent) {
        for action in actions {
            let handled = onPointerAction?(action, event, self) ?? false
            if case .beginDrag = action, !handled {
                pointerTracker.cancel()
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        pointerTracker.cancel()
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        }
        guard let url else { return nil }
        return onContextMenu?(url)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let url else { return false }
        _ = onPointerAction?(.open(url), NSApp.currentEvent ?? NSEvent(), self)
        return true
    }
}

/// Interactive top-left count pill on burst cells: clicking expands a collapsed stack or collapses an expanded burst.
@MainActor
private final class BurstStackBadgeView: NSView {
    private static let pillHeight: CGFloat = 17
    private static let horizontalPadding: CGFloat = 5
    private static let iconGap: CGFloat = 3

    private var count = 0
    private var collapsed = true
    private var hovered = false
    private var trackingArea: NSTrackingArea?
    var onPress: (() -> Void)?

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let label = attributedCount
        let textW = ceil(label.size().width)
        let iconW: CGFloat = 11
        return NSSize(width: Self.horizontalPadding * 2 + iconW + Self.iconGap + textW, height: Self.pillHeight)
    }

    func configure(count: Int, collapsed: Bool) {
        guard count != self.count || collapsed != self.collapsed else { return }
        self.count = count
        self.collapsed = collapsed
        toolTip = collapsed ? "Expand stack (\(count) photos)" : "Collapse stack (\(count) photos)"
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
        setAccessibilityLabel(collapsed ? "Expand stack of \(count) photos" : "Collapse stack of \(count) photos")
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    private var attributedCount: NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let color = NSColor.white.withAlphaComponent(hovered ? 0.95 : 0.85)
        return NSAttributedString(string: "\(count)", attributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.black.withAlphaComponent(hovered ? 0.65 : 0.5).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(hovered ? 0.35 : 0.2).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()

        let symbolName = collapsed ? "square.stack.fill" : "square.stack"
        let config = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .medium)
            .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(hovered ? 0.95 : 0.82)]))
        let iconSize: CGFloat = 10
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let iconRect = NSRect(x: Self.horizontalPadding, y: (bounds.height - iconSize) / 2,
                                  width: iconSize, height: iconSize)
            symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0,
                        respectFlipped: true, hints: nil)
        }

        let label = attributedCount
        let textSize = label.size()
        let textX = Self.horizontalPadding + iconSize + Self.iconGap
        let textY = (bounds.height - textSize.height) / 2
        label.draw(at: NSPoint(x: textX, y: textY))
    }
}
