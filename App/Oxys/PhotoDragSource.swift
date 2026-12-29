import AppKit
import Library

extension NSPasteboard.PasteboardType {
    static let lightTableReorder = NSPasteboard.PasteboardType("com.thanosam.oxys.light-table-reorder")
}

/// Starts drags for main-window photos (copy-only) and Light Table items (internal `.move` reorder or external `.copy`).
/// Tracks `isInternalDragActive` across both windows so Light Table drags do not trigger external drop handling.
@MainActor
final class PhotoDragSource: NSObject, NSDraggingSource {
    enum WithinApplicationOperation {
        case copy
        case moveOrCopy

        var dragOperation: NSDragOperation {
            switch self {
            case .copy: .copy
            case .moveOrCopy: [.move, .copy]
            }
        }
    }

    static let lightTablePhotoType = NSPasteboard.PasteboardType("com.thanosam.oxys.light-table-photo")
    private(set) static var isInternalDragActive = false

    private static let previewLimit = 5
    private static let previewBoxEdge: CGFloat = 96

    private let withinApplication: WithinApplicationOperation

    init(withinApplication: WithinApplicationOperation = .copy) {
        self.withinApplication = withinApplication
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication: .copy
        case .withinApplication: withinApplication.dragOperation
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

        return startSession(items: items, itemCount: photoTargets.count, event: event, in: sourceView)
    }

    /// Starts a Light Table drag carrying ordered canonical IDs under `.lightTableReorder`, including missing placeholders.
    func beginLightTable(
        movingItems: [LightTableItem],
        fileURLs: [URL],
        event: NSEvent,
        in sourceView: NSView,
        thumbnailForItem: (LightTableItem) -> NSImage?
    ) -> Bool {
        guard !movingItems.isEmpty else { return false }
        let origin = sourceView.convert(event.locationInWindow, from: nil)
        let encodedIDs = try? JSONEncoder().encode(movingItems.map(\.id.canonicalPath))
        let emptyFrame = NSRect(
            x: origin.x - Self.previewBoxEdge / 2,
            y: origin.y - Self.previewBoxEdge / 2,
            width: Self.previewBoxEdge,
            height: Self.previewBoxEdge
        )

        var draggingItems: [NSDraggingItem] = []

        if !fileURLs.isEmpty {
            let previewURLs = Set(movingItems.prefix(Self.previewLimit).map(\.primaryURL))
            let itemsByPrimary = Dictionary(
                movingItems.map { ($0.primaryURL, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for (index, url) in fileURLs.enumerated() {
                let pbItem = NSPasteboardItem()
                pbItem.setString(url.absoluteString, forType: .fileURL)
                if index == 0, let encodedIDs {
                    pbItem.setData(encodedIDs, forType: .lightTableReorder)
                }
                let item = NSDraggingItem(pasteboardWriter: pbItem)
                if previewURLs.contains(url), let ltItem = itemsByPrimary[url] {
                    let image = thumbnailForItem(ltItem) ?? NSWorkspace.shared.icon(forFile: url.path)
                    let frame = Self.aspectFitRect(for: image.size, centeredAt: origin, maxEdge: Self.previewBoxEdge)
                    item.setDraggingFrame(frame, contents: image)
                } else {
                    item.draggingFrame = emptyFrame
                    item.imageComponentsProvider = { [] }
                }
                draggingItems.append(item)
            }
        } else {
            // Missing placeholders have no file URL on disk, so emit a reorder-only dragging item.
            let pbItem = NSPasteboardItem()
            if let encodedIDs {
                pbItem.setData(encodedIDs, forType: .lightTableReorder)
            } else {
                pbItem.setString(movingItems[0].id.canonicalPath, forType: .lightTableReorder)
            }
            let item = NSDraggingItem(pasteboardWriter: pbItem)
            let image = thumbnailForItem(movingItems[0])
                ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                ?? NSImage(size: NSSize(width: 48, height: 48))
            let frame = Self.aspectFitRect(for: image.size, centeredAt: origin, maxEdge: Self.previewBoxEdge)
            item.setDraggingFrame(frame, contents: image)
            draggingItems.append(item)
        }

        return startSession(items: draggingItems, itemCount: movingItems.count, event: event, in: sourceView)
    }

    private func startSession(items: [NSDraggingItem], itemCount: Int, event: NSEvent, in sourceView: NSView) -> Bool {
        Self.isInternalDragActive = true
        let session = sourceView.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = itemCount > 1 ? .pile : .none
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
