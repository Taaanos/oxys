import CoreGraphics

/// Saved vertical scroll position of Grid across view teardowns (such as Loupe or Compare).
public enum GridScrollState: Sendable, Equatable {
    case unset
    case saved(visibleTopY: CGFloat)

    /// Captures the top of the unobscured viewport in document coordinates.
    public static func capture(boundsOriginY: CGFloat, topInset: CGFloat) -> GridScrollState {
        .saved(visibleTopY: boundsOriginY + topInset)
    }

    /// Computes the clip bounds `origin.y` to restore on re-attach.
    /// Keeps the saved viewport when the active row is already visible, or scrolls minimally to reveal it.
    public func restoredOriginY(
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        currentRowOrigin: CGFloat?,
        itemSize: CGFloat,
        spacing: CGFloat
    ) -> CGFloat {
        let visibleHeight = max(viewportHeight - topInset - bottomInset, 0)
        let maxVisibleTopY = max(contentHeight - visibleHeight, 0)

        var visibleTopY: CGFloat = switch self {
        case .unset:
            0
        case .saved(let savedTopY):
            min(max(savedTopY, 0), maxVisibleTopY)
        }

        if let rowOrigin = currentRowOrigin, visibleHeight > 0 {
            let cellTop = rowOrigin
            let cellBottom = rowOrigin + itemSize
            let visibleBottomY = visibleTopY + visibleHeight

            if cellTop < visibleTopY || cellBottom > visibleBottomY {
                let edgePadding = min(spacing, max(visibleHeight - itemSize, 0))
                let paddedTop = rowOrigin - edgePadding
                let paddedBottom = rowOrigin + itemSize + edgePadding
                if itemSize >= visibleHeight || cellTop < visibleTopY {
                    visibleTopY = paddedTop
                } else {
                    visibleTopY = paddedBottom - visibleHeight
                }
                visibleTopY = min(max(visibleTopY, 0), maxVisibleTopY)
            }
        }

        return visibleTopY - topInset
    }
}

/// Lifecycle state for applying the initial scroll position when Grid's NSScrollView attaches.
public enum GridAttachScrollPlan: Sendable, Equatable {
    case pending(GridScrollState)
    case settled
}
