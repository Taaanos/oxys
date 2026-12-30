import AppKit
import Imaging
import Library

extension NSWindow {
    /// Clears transient focus from text field editors and controls so canvas interaction works immediately.
    @MainActor
    func resignTransientFocus() {
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            makeFirstResponder(nil)
        } else if firstResponder is NSControl {
            makeFirstResponder(nil)
        }
    }
}

extension NSView {
    /// Clears transient focus in the owning window from text field editors and controls.
    @MainActor
    func resignTransientFocus() {
        window?.resignTransientFocus()
    }
}

/// Shared AppKit cell shell for Grid, Film Strip, and Light Table thumbnail cells.
@MainActor
class ThumbnailCellShell: NSView {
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

    struct ShellPresentation {
        let pointerURL: URL
        let identityChanged: Bool
        let surface: Surface
        let displayedImage: CGImage?
        let isRejected: Bool
        let isSelected: Bool
        let outerCornerRadius: CGFloat
        let badgesHidden: Bool
        let badgeContent: GridBadgeView.Content?
        let accessibilityLabel: String
        let accessibilitySelected: Bool
    }

    /// The tile behind a thumbnail, as a gray from 0 to 1.
    static let tileGray: Double = 0.2
    /// How much of the accent color a selected cell frame is tinted with.
    static let selectionTint: CGFloat = CGFloat(CellAppearance.selectionTint)

    let frontTileLayer = CALayer()
    let imageLayer = CALayer()
    private let highlightLayer = CALayer()
    private let checkBadge = SelectionCheckmarkView()
    private let badges = GridBadgeView()
    private let livePhotoBadge = CellPillBadgeView()
    private let videoBadge = CellPillBadgeView()
    private var leadingTopLeftPills: [NSView] = []

    private var pointerURL: URL?
    private var pointerTracker = GridPointerTracker()
    private var isCellSelected = false
    private var isGlassSurface = false
    private var onPointerAction: ((GridPointerTracker.Action, NSEvent, NSView) -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = nil
        layer?.cornerRadius = CellAppearance.cornerRadius
        layer?.masksToBounds = true

        frontTileLayer.backgroundColor = CellAppearance.tileFill(gray: Self.tileGray, isSelected: false, appearance: nil).cgColor
        frontTileLayer.cornerRadius = CellAppearance.cornerRadius
        frontTileLayer.masksToBounds = true
        layer?.addSublayer(frontTileLayer)

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        frontTileLayer.addSublayer(imageLayer)

        highlightLayer.borderWidth = 2.5
        highlightLayer.cornerRadius = CellAppearance.cornerRadius
        highlightLayer.opacity = 0
        highlightLayer.isHidden = false
        layer?.addSublayer(highlightLayer)

        addSubview(badges)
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

    // MARK: - Subclass hooks

    var frontCardFrame: NSRect { bounds }

    func addBackgroundLayer(_ sublayer: CALayer) {
        layer?.insertSublayer(sublayer, below: frontTileLayer)
    }

    func addBackgroundSubview(_ subview: NSView) {
        addSubview(subview, positioned: .below, relativeTo: badges)
    }

    func addLeadingTopLeftPill(_ pill: NSView) {
        addSubview(pill, positioned: .below, relativeTo: livePhotoBadge)
        leadingTopLeftPills.append(pill)
    }

    func layoutBackgroundLayers(front: NSRect) {}

    func layoutExtraSubviews(front: NSRect) {}

    func makeContextMenu() -> NSMenu? { nil }

    // MARK: - Shared configuration

    func applyShell(
        _ presentation: ShellPresentation,
        onPointerAction: @escaping (GridPointerTracker.Action, NSEvent, NSView) -> Bool,
        updateTileLayers: () -> Void = {}
    ) {
        if presentation.identityChanged {
            pointerTracker.cancel()
            highlightLayer.removeAnimation(forKey: "undoFlash")
        }
        pointerURL = presentation.pointerURL
        isCellSelected = presentation.isSelected
        let isGlass = presentation.surface.isGlass
        isGlassSurface = isGlass
        self.onPointerAction = onPointerAction

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = presentation.displayedImage
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        // A reject is dimmed; on the lens the bitmap carries the dimming with the marks.
        imageLayer.opacity = presentation.isRejected && !isGlass ? 0.35 : 1
        layer?.backgroundColor = nil
        layer?.cornerRadius = presentation.outerCornerRadius
        applyTileFill()
        updateImageLayerFrame()
        frontTileLayer.cornerRadius = presentation.surface.corner
        updateTileLayers()
        CATransaction.commit()

        checkBadge.isHidden = !presentation.isSelected
        badges.isHidden = presentation.badgesHidden
        if let badgeContent = presentation.badgeContent {
            badges.content = badgeContent
        }
        setAccessibilityLabel(presentation.accessibilityLabel)
        setAccessibilitySelected(presentation.accessibilitySelected)
        needsLayout = true
    }

    func configureLivePhotoBadge(state: LivePhotoCellState?, compact: Bool, onPress: (() -> Void)?) {
        if let state {
            livePhotoBadge.isHidden = false
            livePhotoBadge.onPress = onPress
            livePhotoBadge.configure(.livePhoto(state: state, compact: compact))
        } else {
            livePhotoBadge.isHidden = true
            livePhotoBadge.onPress = nil
        }
    }

    func configureVideoBadge(isVideo: Bool, duration: VideoDuration?) {
        if isVideo {
            videoBadge.isHidden = false
            videoBadge.configure(.video(duration: duration))
        } else {
            videoBadge.isHidden = true
        }
    }

    // MARK: - Appearance & layout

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

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func layout() {
        super.layout()
        let front = frontCardFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutBackgroundLayers(front: front)
        frontTileLayer.frame = front
        highlightLayer.frame = front
        highlightLayer.cornerRadius = frontTileLayer.cornerRadius
        updateImageLayerFrame()
        CATransaction.commit()

        layoutExtraSubviews(front: front)
        checkBadge.frame = NSRect(
            x: front.maxX - CellAppearance.checkSize - CellAppearance.checkInset,
            y: front.maxY - CellAppearance.checkSize - CellAppearance.checkInset,
            width: CellAppearance.checkSize,
            height: CellAppearance.checkSize
        )
        badges.frame = NSRect(x: front.minX, y: front.minY + GridBadgeView.lift, width: front.width, height: GridBadgeView.height)

        let pad: CGFloat = CellAppearance.checkInset
        var topLeftX = front.minX + pad
        for pill in leadingTopLeftPills + [livePhotoBadge, videoBadge] where !pill.isHidden {
            let badgeSize = pill.intrinsicContentSize
            pill.frame = NSRect(
                x: topLeftX,
                y: front.maxY - badgeSize.height - pad,
                width: badgeSize.width,
                height: badgeSize.height
            )
            topLeftX = pill.frame.maxX + 4
        }
    }

    /// Brief accent highlight cue when undo or redo restores this cell (B-42). Model layer stays at opacity 0 so idle CPU stays zero (P-09).
    func flashHighlight() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let accent = NSColor.controlAccentColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.borderColor = accent.cgColor
        highlightLayer.backgroundColor = accent.withAlphaComponent(0.14).cgColor
        highlightLayer.cornerRadius = frontTileLayer.cornerRadius
        highlightLayer.frame = frontTileLayer.frame
        CATransaction.commit()
        highlightLayer.removeAnimation(forKey: "undoFlash")
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = Float(1.0)
        animation.toValue = Float(0.0)
        animation.duration = 0.42
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.isRemovedOnCompletion = true
        highlightLayer.add(animation, forKey: "undoFlash")
    }

    // MARK: - Pointer, menu, and accessibility

    override func mouseDown(with event: NSEvent) {
        resignTransientFocus()
        guard let pointerURL else { return }
        var modifiers: GridPointerTracker.Modifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        let point = convert(event.locationInWindow, from: nil)
        let actions = pointerTracker.mouseDown(
            url: pointerURL,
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
        resignTransientFocus()
        return makeContextMenu()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let pointerURL else { return false }
        _ = onPointerAction?(.open(pointerURL), NSApp.currentEvent ?? NSEvent(), self)
        return true
    }
}
