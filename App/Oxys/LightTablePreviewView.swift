import AppKit
import Canvas
import CoreGraphics
import Imaging
import Library
import SwiftUI

/// Lightweight full-window Sequence Preview inside the Light Table (ADR-024):
/// fitted image view, video playback, cull keys, position counter, `←`/`→` stepping, and `Esc` return.
struct LightTablePreviewView: View {
    let model: LightTableModel
    @State private var previewImage: CGImage?
    @State private var loadFailure: String?
    @State private var loadedItemID: LightTableItemID?
    @State private var contextMenu: LightTableContextMenu?

    var body: some View {
        let item = model.currentPreviewItem
        let position = model.previewPosition

        ZStack {
            Color(white: LoupeView.canvasGray)

            if let item {
                if item.availability == .missing {
                    ErrorTile(name: item.fileName, message: "This file is missing or offline.")
                } else if item.isVideo {
                    LightTableVideoStage(item: item, video: model.video, model: model)
                } else if let previewImage, loadedItemID == item.id {
                    Image(decorative: previewImage, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(spokenLabel(for: item, position: position))
                } else if let loadFailure, loadedItemID == item.id {
                    ErrorTile(name: item.fileName, message: loadFailure)
                } else {
                    ProgressView()
                        .controlSize(.regular)
                }
            }

            if let item, !item.isVideo {
                LightTablePhotoGestureOverlay(
                    onContextMenu: {
                        let builder = contextMenu ?? LightTableContextMenu(model: model)
                        contextMenu = builder
                        return builder.menu(inPreview: true)
                    },
                    onSwipe: { delta in model.stepPreview(by: delta > 0 ? 1 : -1) },
                    onPinchToGrid: { model.closePreview() }
                )
            }
        }
        .overlay(alignment: .topLeading) {
            GlassEffectContainer {
                Button {
                    model.closePreview()
                } label: {
                    Label("Light Table", systemImage: "chevron.left")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassPlate()
                .help("Back to Light Table (Esc)")
                .accessibilityLabel("Back to Light Table")
            }
            .padding(12)
        }
        .overlay(alignment: .bottom) {
            if let item {
                VStack(spacing: 8) {
                    if item.isVideo, item.availability == .available, !model.video.state.isUnsupported {
                        VideoScrubBar(video: model.video)
                    }
                    GlassEffectContainer {
                        HStack(spacing: 12) {
                            DecisionGlyphs(decision: item.decision, pulse: model.cullPulse, showsEmptyStars: true)
                            Text(item.fileName)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let position {
                                Text(position.badgeText)
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(Plate.secondary)
                                    .fixedSize()
                            }
                            if item.isPair {
                                Text("RAW+JPEG")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Plate.secondary)
                            }
                            if item.isLivePhoto {
                                Text("LIVE")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Plate.secondary)
                            }
                            if item.isVideo, let duration = item.videoDuration ?? model.video.state.duration {
                                Text(duration.badgeText)
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(Plate.secondary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassPlate()
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(spokenLabel(for: item, position: position))
                    }
                }
                .padding(12)
            }
        }
        .task(id: item?.id) {
            await loadPreview(for: item)
        }
        .onChange(of: model.video.state.duration) { _, newDuration in
            guard let newDuration, let item = model.currentPreviewItem, item.isVideo, item.videoDuration == nil else { return }
            model.cacheVideoDuration(newDuration, for: item.id)
        }
        .onDisappear {
            model.video.clear()
        }
    }

    private func loadPreview(for item: LightTableItem?) async {
        model.video.clear()
        loadFailure = nil

        guard let item else {
            previewImage = nil
            loadedItemID = nil
            return
        }

        if item.availability == .missing {
            previewImage = nil
            loadedItemID = item.id
            return
        }

        if item.isVideo {
            previewImage = nil
            loadedItemID = item.id
            let scale = model.attachedWindow?.backingScaleFactor ?? 2
            let width = model.attachedWindow?.frame.width ?? 1020
            let height = model.attachedWindow?.frame.height ?? 700
            let screenEdge = Int(max(width, height) * scale)
            let photo = Photo(
                url: item.primaryURL,
                format: item.format,
                fileSize: 0,
                modificationDate: item.modificationDate
            )
            model.video.select(photo, screenEdge: max(1200, screenEdge))
            return
        }

        // Show an in-memory or disk thumbnail immediately while the full screen-size image decodes.
        var immediateThumb: CGImage?
        for tier in [GridThumbnailTier.large, .medium, .standard] {
            let memKey = model.thumbnailKey(for: item, edge: tier.longEdge)
            if let hit = model.photoLoader.image(for: memKey) {
                immediateThumb = hit
                break
            }
        }
        if let immediateThumb {
            previewImage = immediateThumb
            loadedItemID = item.id
        } else {
            let key = model.thumbnailKey(for: item, edge: FrameLoader.thumbnailEdge)
            if let cached = FrameLoader.sharedThumbnails.thumbnail(
                path: key.frame.url.path,
                size: key.frame.fileSize,
                modified: key.frame.modified,
                longEdge: FrameLoader.thumbnailEdge
            ) {
                previewImage = cached.image.upright(cached.orientation) ?? cached.image
                loadedItemID = item.id
            } else {
                previewImage = nil
                loadedItemID = nil
            }
        }

        let scale = model.attachedWindow?.backingScaleFactor ?? 2
        let maxEdge = Int(max(model.attachedWindow?.frame.width ?? 1200, model.attachedWindow?.frame.height ?? 900) * scale)
        let targetEdge = min(max(maxEdge, 1600), 3840)
        let url = item.shownURL
        let isRaw = item.format.isRaw && item.companionURL == nil

        let decoded = await Task.detached(priority: .userInitiated) { () -> Result<CGImage, Error> in
            do {
                let source = try PreviewSource.open(url, isRaw: isRaw)
                let frame = try source.decodeLoupe(maxPixelSize: targetEdge, deferred: false)
                let upright = frame.image.upright(frame.orientation) ?? frame.image
                return .success(upright)
            } catch {
                return .failure(error)
            }
        }.value

        guard !Task.isCancelled, model.currentPreviewItem?.id == item.id else { return }
        switch decoded {
        case .success(let image):
            previewImage = image
            loadedItemID = item.id
            loadFailure = nil
        case .failure:
            if previewImage == nil {
                loadFailure = "Couldn’t load preview for this file."
                loadedItemID = item.id
            }
        }
    }

    private func spokenLabel(for item: LightTableItem, position: PhotoPosition?) -> String {
        [
            position.map { "Position \($0.index) of \($0.total)" },
            item.fileName,
            item.availability == .missing ? "missing file" : nil,
            item.isVideo ? "video" : nil,
            item.isVideo ? (item.videoDuration ?? model.video.state.duration)?.spokenSummary : nil,
            item.isPair ? "RAW and JPEG" : nil,
            item.isLivePhoto ? "Live Photo" : nil,
            item.decision.isUndecided ? nil : item.decision.summary,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct LightTableVideoStage: View {
    let item: LightTableItem
    let video: LoupeVideoController
    let model: LightTableModel
    @State private var contextMenu: LightTableContextMenu?

    var body: some View {
        let photo = Photo(
            url: item.primaryURL,
            format: item.format,
            fileSize: 0,
            modificationDate: item.modificationDate
        )
        LoupeVideoStage(
            photo: photo,
            video: video,
            onContextMenu: {
                let builder = contextMenu ?? LightTableContextMenu(model: model)
                contextMenu = builder
                return builder.menu(inPreview: true)
            },
            onBeginFileDrag: { _, _ in false },
            onSwipe: { delta in model.stepPreview(by: delta > 0 ? 1 : -1) },
            onPinchToGrid: { model.closePreview() }
        )
    }
}

private struct LightTablePhotoGestureOverlay: NSViewRepresentable {
    let onContextMenu: @MainActor () -> NSMenu?
    let onSwipe: @MainActor (Int) -> Void
    let onPinchToGrid: @MainActor () -> Void

    func makeNSView(context: Context) -> GestureOverlayView {
        let view = GestureOverlayView()
        view.onContextMenu = onContextMenu
        view.onSwipe = onSwipe
        view.onPinchToGrid = onPinchToGrid
        return view
    }

    func updateNSView(_ view: GestureOverlayView, context: Context) {
        view.onContextMenu = onContextMenu
        view.onSwipe = onSwipe
        view.onPinchToGrid = onPinchToGrid
    }

    @MainActor
    final class GestureOverlayView: NSView {
        var onContextMenu: (@MainActor () -> NSMenu?)?
        var onSwipe: (@MainActor (Int) -> Void)?
        var onPinchToGrid: (@MainActor () -> Void)?
        private var swipeTracker = SwipeTracker()
        private var pinchTracker = PinchNavigationTracker()

        override func menu(for event: NSEvent) -> NSMenu? {
            onContextMenu?()
        }

        override func scrollWheel(with event: NSEvent) {
            guard event.hasPreciseScrollingDeltas, let onSwipe, let phase = gesturePhase(event.phase) else { return }
            if let step = swipeTracker.update(phase: phase, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                              isMomentum: event.momentumPhase != []) {
                onSwipe(step)
            }
        }

        override func magnify(with event: NSEvent) {
            guard let onPinchToGrid, let phase = gesturePhase(event.phase) else { return }
            if event.magnification <= 0 || phase != .changed {
                if pinchTracker.update(phase: phase, magnification: event.magnification) == -1 {
                    onPinchToGrid()
                }
            } else {
                pinchTracker.reset()
            }
        }

        private func gesturePhase(_ phase: NSEvent.Phase) -> SwipeTracker.Phase? {
            if phase.contains(.began) || phase.contains(.mayBegin) { return .began }
            if phase.contains(.changed) { return .changed }
            if phase.contains(.ended) { return .ended }
            if phase.contains(.cancelled) { return .cancelled }
            return nil
        }
    }
}
