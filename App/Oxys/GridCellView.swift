import AppKit
import Imaging
import Library

final class GridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("grid-item")
    override func loadView() { view = GridCellView() }
}

/// One thumbnail: a gray tile, the image fitted inside it, and a small capsule of marks near the bottom (stars, label
/// letter, reject mark, "R+J") that never relies on color alone. The active photo's cell is a glass lens instead of a
/// tile (D-13), with the marks drawn into it, under the glass.
@MainActor
final class GridCellView: ThumbnailCellShell {
    typealias Surface = ThumbnailCellShell.Surface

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

    /// Offset in points for the two stacked card edges behind a collapsed burst thumbnail.
    private static let stackInset: CGFloat = 7

    private let stackBackLayer = CALayer()
    private let stackMidLayer = CALayer()
    private let stackBadge = CellPillBadgeView()
    private(set) var url: URL?
    private var burstState: BurstCellState?
    private var livePhotoState: LivePhotoCellState?
    private var onContextMenu: ((URL) -> NSMenu?)?
    private var onToggleBurst: ((Int) -> Void)?
    private var onToggleLivePhoto: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)

        stackBackLayer.backgroundColor = NSColor(white: 0.14, alpha: 1).cgColor
        stackBackLayer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        stackBackLayer.borderWidth = 0.5
        stackBackLayer.cornerRadius = CellAppearance.cornerRadius
        stackBackLayer.isHidden = true
        addBackgroundLayer(stackBackLayer)

        stackMidLayer.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        stackMidLayer.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        stackMidLayer.borderWidth = 0.5
        stackMidLayer.cornerRadius = CellAppearance.cornerRadius
        stackMidLayer.isHidden = true
        addBackgroundLayer(stackMidLayer)

        stackBadge.isHidden = true
        stackBadge.onPress = { [weak self] in
            if let burstID = self?.burstState?.burstID { self?.onToggleBurst?(burstID) }
        }
        addLeadingTopLeftPill(stackBadge)
    }

    override var frontCardFrame: NSRect {
        guard burstState?.isCollapsed == true else { return bounds }
        let inset = Self.stackInset
        return NSRect(x: 0, y: 0, width: max(bounds.width - inset, 1), height: max(bounds.height - inset, 1))
    }

    override func layoutBackgroundLayers(front: NSRect) {
        guard burstState?.isCollapsed == true else { return }
        let inset = Self.stackInset
        let mid = inset / 2
        stackBackLayer.frame = NSRect(x: inset, y: inset, width: front.width, height: front.height)
        stackMidLayer.frame = NSRect(x: mid, y: mid, width: front.width, height: front.height)
    }

    override func makeContextMenu() -> NSMenu? {
        guard let url else { return nil }
        return onContextMenu?(url)
    }

    func configure(_ content: Content,
                   onPointerAction: @escaping (GridPointerTracker.Action, NSEvent, NSView) -> Bool,
                   onContextMenu: ((URL) -> NSMenu?)? = nil,
                   onToggleBurst: ((Int) -> Void)? = nil,
                   onToggleLivePhoto: ((URL) -> Void)? = nil) {
        let identityChanged = url != content.url
        self.onContextMenu = onContextMenu
        self.onToggleBurst = onToggleBurst
        self.onToggleLivePhoto = onToggleLivePhoto
        url = content.url
        burstState = content.burst
        livePhotoState = content.livePhoto

        let isGlass = content.surface.isGlass
        let isCollapsed = content.burst?.isCollapsed == true
        let badgesHidden: Bool
        let badgeContent: GridBadgeView.Content
        let accessibilityLabel: String
        switch content.status {
        case .failed:
            badgesHidden = false
            badgeContent = .failed
            accessibilityLabel = "\(content.label), no preview"
        case .normal(let decision, let isPair, let isOnLightTable):
            badgesHidden = isGlass
            badgeContent = .badges(decision: decision, isPair: isPair, isOnLightTable: isOnLightTable)
            accessibilityLabel = content.label
        }

        applyShell(
            ShellPresentation(
                pointerURL: content.url,
                identityChanged: identityChanged,
                surface: content.surface,
                displayedImage: content.surface.image,
                isRejected: content.status.isReject,
                isSelected: content.isSelected,
                outerCornerRadius: isCollapsed ? 0 : content.surface.corner,
                badgesHidden: badgesHidden,
                badgeContent: badgeContent,
                accessibilityLabel: accessibilityLabel,
                accessibilitySelected: content.isCurrent || content.isSelected
            ),
            onPointerAction: onPointerAction
        ) {
            stackBackLayer.isHidden = !isCollapsed
            stackMidLayer.isHidden = !isCollapsed
            frontTileLayer.borderColor = isCollapsed ? NSColor.white.withAlphaComponent(0.3).cgColor : nil
            frontTileLayer.borderWidth = isCollapsed && !isGlass ? 0.5 : 0
        }

        switch content.burst {
        case .collapsed(_, let count, _):
            stackBadge.isHidden = false
            stackBadge.configure(.burst(count: count, collapsed: true))
        case .expanded(_, let count, true, _):
            stackBadge.isHidden = false
            stackBadge.configure(.burst(count: count, collapsed: false))
        default:
            stackBadge.isHidden = true
        }

        let livePhotoPress: (() -> Void)? = (onToggleLivePhoto != nil && !isCollapsed)
            ? { [weak self] in
                if let stillURL = self?.livePhotoState?.stillURL {
                    self?.onToggleLivePhoto?(stillURL)
                }
            }
            : nil
        configureLivePhotoBadge(
            state: content.livePhoto,
            compact: onToggleLivePhoto == nil,
            onPress: livePhotoPress
        )
        configureVideoBadge(isVideo: content.isVideo, duration: content.videoDuration)
    }
}
