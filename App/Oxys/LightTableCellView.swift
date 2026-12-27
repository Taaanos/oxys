import AppKit
import Library

final class LightTableGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("light-table-grid-item")
    override func loadView() { view = LightTableCellView() }
}

/// One tile in the Light Table grid: thumbnail, sequence index badge, optional video duration badge,
/// decision marks capsule, active ring, selection checkmark, and missing-file placeholder.
@MainActor
final class LightTableCellView: NSView {
    struct Content {
        let item: LightTableItem
        let sequenceIndex: Int
        let totalCount: Int
        let image: CGImage?
        let videoDuration: VideoDuration?
        let isActive: Bool
        let isSelected: Bool
    }

    private let tileLayer = CALayer()
    private let imageLayer = CALayer()
    private let tintLayer = CALayer()
    private let checkLayer = CATextLayer()
    private let indexPill = SequenceIndexPillView()
    private let videoBadge = VideoBadgeView()
    private let badges = GridBadgeView()
    private let missingView = MissingPlaceholderView()

    private(set) var itemID: LightTableItemID?
    private var isCellSelected = false
    private var onClick: ((LightTableItemID, FolderModel.ClickMode) -> Void)?
    private var onDoubleClick: ((LightTableItemID) -> Void)?
    private var onContextMenu: ((LightTableItemID) -> NSMenu?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: GridCellView.tileGray, alpha: 1).cgColor

        tileLayer.cornerRadius = 6
        tileLayer.masksToBounds = true
        tileLayer.backgroundColor = NSColor(white: GridCellView.tileGray, alpha: 1).cgColor
        layer?.addSublayer(tileLayer)

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        tileLayer.addSublayer(imageLayer)

        tintLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(GridCellView.selectionTint).cgColor
        tintLayer.isHidden = true
        tileLayer.addSublayer(tintLayer)

        checkLayer.string = "✓"
        checkLayer.fontSize = 13
        checkLayer.alignmentMode = .center
        checkLayer.foregroundColor = NSColor.white.cgColor
        checkLayer.backgroundColor = NSColor.controlAccentColor.cgColor
        checkLayer.cornerRadius = 9
        checkLayer.isHidden = true
        layer?.addSublayer(checkLayer)

        missingView.isHidden = true
        addSubview(missingView)
        addSubview(indexPill)
        videoBadge.isHidden = true
        addSubview(videoBadge)
        addSubview(badges)

        setAccessibilityRole(.cell)
        setAccessibilityElement(true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tileLayer.frame = bounds
        imageLayer.frame = tileLayer.bounds
        tintLayer.frame = tileLayer.bounds
        checkLayer.frame = NSRect(x: bounds.maxX - 24, y: bounds.maxY - 24, width: 18, height: 18)
        checkLayer.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()

        missingView.frame = bounds
        badges.frame = NSRect(x: 0, y: GridBadgeView.lift, width: bounds.width, height: GridBadgeView.height)

        let pad: CGFloat = 6
        let indexSize = indexPill.intrinsicContentSize
        indexPill.frame = NSRect(
            x: pad,
            y: bounds.maxY - indexSize.height - pad,
            width: indexSize.width,
            height: indexSize.height
        )
        if !videoBadge.isHidden {
            let videoSize = videoBadge.intrinsicContentSize
            videoBadge.frame = NSRect(
                x: indexPill.frame.maxX + 4,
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
        onClick: @escaping (LightTableItemID, FolderModel.ClickMode) -> Void,
        onDoubleClick: @escaping (LightTableItemID) -> Void,
        onContextMenu: @escaping (LightTableItemID) -> NSMenu?
    ) {
        self.itemID = content.item.id
        self.isCellSelected = content.isSelected
        self.onClick = onClick
        self.onDoubleClick = onDoubleClick
        self.onContextMenu = onContextMenu

        let isMissing = content.item.availability == .missing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = isMissing ? nil : content.image
        imageLayer.opacity = content.item.decision.isReject ? 0.35 : 1.0
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        tintLayer.isHidden = !content.isSelected
        checkLayer.isHidden = !content.isSelected
        layer?.borderColor = content.isActive ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        layer?.borderWidth = content.isActive ? 2.5 : 0
        CATransaction.commit()

        missingView.isHidden = !isMissing
        if isMissing {
            missingView.configure(fileName: content.item.fileName)
        }

        indexPill.configure(index: content.sequenceIndex + 1)

        if content.item.isVideo && !isMissing {
            videoBadge.isHidden = false
            videoBadge.configure(duration: content.videoDuration)
        } else {
            videoBadge.isHidden = true
        }

        if isMissing {
            badges.isHidden = true
        } else {
            badges.isHidden = false
            badges.content = .badges(decision: content.item.decision, isPair: content.item.isPair, isOnLightTable: false)
        }

        let positionText = "Position \(content.sequenceIndex + 1) of \(content.totalCount)"
        let parts: [String] = [
            positionText,
            content.item.fileName,
            isMissing ? "missing file" : nil,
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
        // Keep NSCollectionView drag-and-drop functional by calling super for drags, while handling clicks cleanly.
        super.mouseDown(with: event)
        guard let itemID else { return }
        if event.clickCount == 2 {
            onDoubleClick?(itemID)
            return
        }
        if event.modifierFlags.contains(.command) {
            onClick?(itemID, .toggle)
        } else if event.modifierFlags.contains(.shift) {
            onClick?(itemID, .range)
        } else {
            onClick?(itemID, .replace)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let itemID else { return nil }
        return onContextMenu?(itemID)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let itemID else { return false }
        onDoubleClick?(itemID)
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
        let inset = bounds.insetBy(dx: 4, dy: 4)
        let border = NSBezierPath(roundedRect: inset, xRadius: 5, yRadius: 5)
        border.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.24).setStroke()
        border.lineWidth = 1
        border.stroke()
    }
}
