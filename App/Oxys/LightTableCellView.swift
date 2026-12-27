import AppKit
import Imaging
import Library

final class LightTableGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("light-table-grid-item")
    override func loadView() { view = LightTableCellView() }
}

/// One tile in the Light Table grid: thumbnail, active glass lens (D-13), sequence index badge, optional
/// Live Photo and video duration badges, decision marks capsule, selection checkmark, and missing-file placeholder.
@MainActor
final class LightTableCellView: NSView {
    struct Content {
        let item: LightTableItem
        let sequenceIndex: Int
        let totalCount: Int
        let surface: GridCellView.Surface
        let isFailed: Bool
        let videoDuration: VideoDuration?
        let isActive: Bool
        let isSelected: Bool
    }

    private let tileLayer = CALayer()
    private let imageLayer = CALayer()
    private let checkBadge = SelectionCheckmarkView()
    private let indexPill = SequenceIndexPillView()
    private let livePhotoBadge = LivePhotoBadgeView()
    private let videoBadge = VideoBadgeView()
    private let badges = GridBadgeView()
    private let missingView = MissingPlaceholderView()

    private(set) var itemID: LightTableItemID?
    private var primaryURL: URL?
    private var pointerTracker = GridPointerTracker()
    private var isCellSelected = false
    private var isGlassSurface = false
    private var onPointerAction: ((GridPointerTracker.Action, NSEvent, NSView) -> Bool)?
    private var onContextMenu: ((LightTableItemID) -> NSMenu?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = CellAppearance.cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = nil

        tileLayer.cornerRadius = CellAppearance.cornerRadius
        tileLayer.masksToBounds = true
        tileLayer.backgroundColor = CellAppearance.tileFill(gray: GridCellView.tileGray, isSelected: false, appearance: nil).cgColor
        layer?.addSublayer(tileLayer)

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        tileLayer.addSublayer(imageLayer)

        missingView.isHidden = true
        addSubview(missingView)
        addSubview(indexPill)
        livePhotoBadge.isHidden = true
        livePhotoBadge.onPress = nil
        addSubview(livePhotoBadge)
        videoBadge.isHidden = true
        addSubview(videoBadge)
        addSubview(badges)
        checkBadge.isHidden = true
        addSubview(checkBadge)

        setAccessibilityRole(.cell)
        setAccessibilityElement(true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func applyTileFill() {
        tileLayer.backgroundColor = isGlassSurface
            ? nil
            : CellAppearance.tileFill(gray: GridCellView.tileGray, isSelected: isCellSelected, appearance: effectiveAppearance).cgColor
    }

    private func updateImageLayerFrame() {
        if isGlassSurface {
            imageLayer.frame = tileLayer.bounds
        } else {
            let inset = CellAppearance.imageInset
            let b = tileLayer.bounds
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tileLayer.frame = bounds
        updateImageLayerFrame()
        CATransaction.commit()

        checkBadge.frame = NSRect(
            x: bounds.maxX - CellAppearance.checkSize - CellAppearance.checkInset,
            y: bounds.maxY - CellAppearance.checkSize - CellAppearance.checkInset,
            width: CellAppearance.checkSize,
            height: CellAppearance.checkSize
        )
        missingView.frame = bounds
        badges.frame = NSRect(x: 0, y: GridBadgeView.lift, width: bounds.width, height: GridBadgeView.height)

        let pad: CGFloat = CellAppearance.checkInset
        let indexSize = indexPill.intrinsicContentSize
        indexPill.frame = NSRect(
            x: pad,
            y: bounds.maxY - indexSize.height - pad,
            width: indexSize.width,
            height: indexSize.height
        )
        var topLeftX = indexPill.frame.maxX + 4
        if !livePhotoBadge.isHidden {
            let liveSize = livePhotoBadge.intrinsicContentSize
            livePhotoBadge.frame = NSRect(
                x: topLeftX,
                y: bounds.maxY - liveSize.height - pad,
                width: liveSize.width,
                height: liveSize.height
            )
            topLeftX = livePhotoBadge.frame.maxX + 4
        }
        if !videoBadge.isHidden {
            let videoSize = videoBadge.intrinsicContentSize
            videoBadge.frame = NSRect(
                x: topLeftX,
                y: bounds.maxY - videoSize.height - pad,
                width: videoSize.width,
                height: videoSize.height
            )
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func configure(
        _ content: Content,
        onPointerAction: @escaping (GridPointerTracker.Action, NSEvent, NSView) -> Bool,
        onContextMenu: @escaping (LightTableItemID) -> NSMenu?
    ) {
        if itemID != content.item.id { pointerTracker.cancel() }
        self.itemID = content.item.id
        self.primaryURL = content.item.primaryURL
        self.isCellSelected = content.isSelected
        self.onPointerAction = onPointerAction
        self.onContextMenu = onContextMenu

        let isMissing = content.item.availability == .missing
        let isGlass = content.surface.isGlass
        isGlassSurface = isGlass
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = isMissing && !isGlass ? nil : content.surface.image
        // A reject is dimmed; on the lens the bitmap carries the dimming with the marks.
        imageLayer.opacity = (content.item.decision.isReject && !isGlass) ? 0.35 : 1.0
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        layer?.backgroundColor = nil
        layer?.cornerRadius = content.surface.corner
        applyTileFill()
        updateImageLayerFrame()
        tileLayer.cornerRadius = content.surface.corner
        CATransaction.commit()
        checkBadge.isHidden = !content.isSelected

        missingView.isHidden = !isMissing
        missingView.showsDashedBorder = !isGlass
        if isMissing {
            missingView.configure(fileName: content.item.fileName)
        }

        indexPill.configure(index: content.sequenceIndex + 1)

        if content.item.isLivePhoto && !isMissing {
            livePhotoBadge.isHidden = false
            livePhotoBadge.onPress = nil
            livePhotoBadge.configure(state: .collapsed(stillURL: content.item.primaryURL), compact: true)
        } else {
            livePhotoBadge.isHidden = true
            livePhotoBadge.onPress = nil
        }

        if content.item.isVideo && !isMissing {
            videoBadge.isHidden = false
            videoBadge.configure(duration: content.videoDuration)
        } else {
            videoBadge.isHidden = true
        }

        if isMissing {
            badges.isHidden = true
        } else if content.isFailed {
            badges.isHidden = false
            badges.content = .failed
        } else {
            badges.isHidden = isGlass
            badges.content = .badges(decision: content.item.decision, isPair: content.item.isPair, isOnLightTable: false)
        }

        let positionText = "Position \(content.sequenceIndex + 1) of \(content.totalCount)"
        let parts: [String] = [
            positionText,
            content.item.fileName,
            isMissing ? "missing file" : nil,
            !isMissing && content.isFailed ? "no preview" : nil,
            content.item.isVideo ? "video" : nil,
            content.item.isVideo ? content.videoDuration?.spokenSummary : nil,
            content.item.isPair ? "RAW and JPEG" : nil,
            content.item.isLivePhoto ? "Live Photo" : nil,
            content.item.decision.isUndecided ? nil : content.item.decision.summary,
        ].compactMap { $0 }
        setAccessibilityLabel(parts.joined(separator: ", "))
        setAccessibilitySelected(content.isActive || content.isSelected)
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
            window?.makeFirstResponder(nil)
        } else if window?.firstResponder is NSControl {
            window?.makeFirstResponder(nil)
        }
        guard let primaryURL else { return }
        var modifiers: GridPointerTracker.Modifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        let point = convert(event.locationInWindow, from: nil)
        let actions = pointerTracker.mouseDown(
            url: primaryURL,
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
        } else if window?.firstResponder is NSControl {
            window?.makeFirstResponder(nil)
        }
        guard let itemID else { return nil }
        return onContextMenu?(itemID)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let primaryURL else { return false }
        _ = onPointerAction?(.open(primaryURL), NSApp.currentEvent ?? NSEvent(), self)
        return true
    }
}

@MainActor
private final class SequenceIndexPillView: NSView {
    private static let height: CGFloat = 17
    private static let padding: CGFloat = 6
    private var numberText = "1"

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var intrinsicContentSize: NSSize {
        let size = attributedText.size()
        return NSSize(width: max(20, ceil(size.width) + Self.padding * 2), height: Self.height)
    }

    func configure(index: Int) {
        let next = "\(index)"
        guard next != numberText else { return }
        numberText = next
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private var attributedText: NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        return NSAttributedString(string: numberText, attributes: [.font: font, .foregroundColor: NSColor.white])
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.black.withAlphaComponent(0.62).setFill()
        pill.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        pill.lineWidth = 0.5
        pill.stroke()

        let text = attributedText
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

@MainActor
private final class MissingPlaceholderView: NSView {
    var showsDashedBorder = true {
        didSet { if showsDashedBorder != oldValue { needsDisplay = true } }
    }
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "Missing or offline")

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconView.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        iconView.contentTintColor = NSColor.systemOrange.withAlphaComponent(0.9)
        iconView.symbolConfiguration = .init(pointSize: 22, weight: .regular)

        nameLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        nameLabel.textColor = NSColor.white.withAlphaComponent(0.85)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle

        hintLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        hintLabel.textColor = NSColor.white.withAlphaComponent(0.55)
        hintLabel.alignment = .center

        let stack = NSStackView(views: [iconView, nameLabel, hintLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(fileName: String) {
        nameLabel.stringValue = fileName
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsDashedBorder else { return }
        let inset = bounds.insetBy(dx: 4, dy: 4)
        let border = NSBezierPath(roundedRect: inset, xRadius: 6, yRadius: 6)
        border.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.24).setStroke()
        border.lineWidth = 1
        border.stroke()
    }
}
