import AppKit

/// Starts copy-only drags for selected or active photo originals (including pairs and `.xmp` sidecars).
/// Exposes canonical photo targets under `lightTablePhotoType` for drops into the Light Table window,
/// while keeping `.fileURL` items intact for Finder.
@MainActor
final class PhotoDragSource: NSObject, NSDraggingSource {
    static let lightTablePhotoType = NSPasteboard.PasteboardType("com.thanosam.oxys.light-table-photo")
    private(set) static var isInternalDragActive = false

    private static let previewLimit = 5
    private static let previewBoxEdge: CGFloat = 96

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication: .copy
        case .withinApplication: .copy
        @unknown default: .copy
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        Self.isInternalDragActive = false
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func begin(
        photoTargets: [URL],
        fileURLs: [URL],
        event: NSEvent,
        in sourceView: NSView,
        thumbnailForPhoto: (URL) -> NSImage?
    ) -> Bool {
        guard !fileURLs.isEmpty else { return false }
        let origin = sourceView.convert(event.locationInWindow, from: nil)
        let previewURLs = Set(photoTargets.prefix(Self.previewLimit))
        let targetPathsData = try? JSONEncoder().encode(photoTargets.map(\.path))
        let emptyFrame = NSRect(
            x: origin.x - Self.previewBoxEdge / 2,
            y: origin.y - Self.previewBoxEdge / 2,
            width: Self.previewBoxEdge,
            height: Self.previewBoxEdge
        )

        let items: [NSDraggingItem] = fileURLs.enumerated().map { index, url in
            let pbItem = NSPasteboardItem()
            pbItem.setString(url.absoluteString, forType: .fileURL)
            if index == 0, let targetPathsData {
                pbItem.setData(targetPathsData, forType: Self.lightTablePhotoType)
            }
            let item = NSDraggingItem(pasteboardWriter: pbItem)
            if previewURLs.contains(url) {
                let image = thumbnailForPhoto(url) ?? NSWorkspace.shared.icon(forFile: url.path)
                let frame = Self.aspectFitRect(for: image.size, centeredAt: origin, maxEdge: Self.previewBoxEdge)
                item.setDraggingFrame(frame, contents: image)
            } else {
                item.draggingFrame = emptyFrame
                item.imageComponentsProvider = { [] }
            }
            return item
        }

        Self.isInternalDragActive = true
        let session = sourceView.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = photoTargets.count > 1 ? .pile : .none
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }

    private static func aspectFitRect(for size: NSSize, centeredAt origin: NSPoint, maxEdge: CGFloat) -> NSRect {
        guard size.width > 0, size.height > 0 else {
            return NSRect(x: origin.x - maxEdge / 2, y: origin.y - maxEdge / 2, width: maxEdge, height: maxEdge)
        }
        let scale = min(maxEdge / size.width, maxEdge / size.height)
        let width = max(24, (size.width * scale).rounded())
        let height = max(24, (size.height * scale).rounded())
        return NSRect(x: origin.x - width / 2, y: origin.y - height / 2, width: width, height: height)
    }
}
