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
final class LightTableCellView: ThumbnailCellShell {
    struct Content {
        let item: LightTableItem
        let sequenceIndex: Int
        let totalCount: Int
        let surface: ThumbnailCellShell.Surface
        let isFailed: Bool
        let videoDuration: VideoDuration?
        let isActive: Bool
        let isSelected: Bool
    }

    private let indexPill = CellPillBadgeView()
    private let missingView = MissingPlaceholderView()

    private(set) var itemID: LightTableItemID?
    private var onContextMenu: ((LightTableItemID) -> NSMenu?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        missingView.isHidden = true
        addBackgroundSubview(missingView)
        addLeadingTopLeftPill(indexPill)
    }

    override func layoutExtraSubviews(front: NSRect) {
        missingView.frame = bounds
    }

    override func makeContextMenu() -> NSMenu? {
        guard let itemID else { return nil }
        return onContextMenu?(itemID)
    }

    func configure(
        _ content: Content,
        onPointerAction: @escaping (GridPointerTracker.Action, NSEvent, NSView) -> Bool,
        onContextMenu: @escaping (LightTableItemID) -> NSMenu?
    ) {
        let identityChanged = itemID != content.item.id
        itemID = content.item.id
        self.onContextMenu = onContextMenu

        let isMissing = content.item.availability == .missing
        let isGlass = content.surface.isGlass
        let badgesHidden: Bool
        let badgeContent: GridBadgeView.Content?
        if isMissing {
            badgesHidden = true
            badgeContent = nil
        } else if content.isFailed {
            badgesHidden = false
            badgeContent = .failed
        } else {
            badgesHidden = isGlass
            badgeContent = .badges(decision: content.item.decision, isPair: content.item.isPair, isOnLightTable: false)
        }

        applyShell(
            ShellPresentation(
                pointerURL: content.item.primaryURL,
                identityChanged: identityChanged,
                surface: content.surface,
                displayedImage: isMissing && !isGlass ? nil : content.surface.image,
                isRejected: content.item.decision.isReject,
                isSelected: content.isSelected,
                outerCornerRadius: content.surface.corner,
                badgesHidden: badgesHidden,
                badgeContent: badgeContent,
                accessibilityLabel: content.item.cellLabel(
                    sequenceIndex: content.sequenceIndex,
                    totalCount: content.totalCount,
                    videoDuration: content.videoDuration,
                    isFailed: content.isFailed
                ),
                accessibilitySelected: content.isActive || content.isSelected
            ),
            onPointerAction: onPointerAction
        )

        missingView.isHidden = !isMissing
        missingView.showsDashedBorder = !isGlass
        if isMissing {
            missingView.configure(fileName: content.item.fileName)
        }

        indexPill.configure(.sequenceIndex(content.sequenceIndex + 1))

        configureLivePhotoBadge(
            state: (content.item.isLivePhoto && !isMissing) ? .collapsed(stillURL: content.item.primaryURL) : nil,
            compact: true,
            onPress: nil
        )
        configureVideoBadge(isVideo: content.item.isVideo && !isMissing, duration: content.videoDuration)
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
