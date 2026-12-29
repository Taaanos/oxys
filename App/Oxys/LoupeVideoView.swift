import AVFoundation
import AppKit
import Canvas
import Library
import SwiftUI

/// Renders the video poster frame, `AVPlayerLayer` playback surface, or unsupported-codec fallback in Loupe.
struct LoupeVideoStage: View {
    let photo: Photo
    let video: LoupeVideoController
    let onContextMenu: @MainActor () -> NSMenu?
    let onBeginFileDrag: @MainActor (NSEvent, NSView) -> Bool
    let onSwipe: @MainActor (Int) -> Void
    let onPinchToGrid: @MainActor () -> Void

    var body: some View {
        ZStack {
            Color(white: LoupeView.canvasGray)

            if let reason = video.state.unsupportedReason {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                    Text(photo.name)
                        .font(.title3.monospaced())
                    Text(reason)
                    Text("You can still rate, label, reject, or move to another item.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(photo.name). \(reason)")
            } else {
                if let poster = video.posterImage {
                    Image(decorative: poster, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(video.player != nil)
                }

                AVPlayerLayerView(
                    player: video.player,
                    onContextMenu: onContextMenu,
                    onBeginFileDrag: onBeginFileDrag,
                    onSwipe: onSwipe,
                    onPinchToGrid: onPinchToGrid
                )
                .opacity(video.player == nil ? 0 : 1)
                .accessibilityLabel(spokenLabel)
            }
        }
    }

    private var spokenLabel: String {
        if let duration = video.state.duration {
            return "\(photo.name), video, \(duration.spokenSummary)"
        }
        return "\(photo.name), video"
    }
}

/// Floating dark Liquid Glass scrub bar for video playback in Loupe.
struct VideoScrubBar: View {
    let video: LoupeVideoController
    @State private var isDragging = false

    private var currentTime: PlaybackTime {
        video.state.timeline?.position ?? .zero
    }

    private var duration: VideoDuration? {
        video.state.duration
    }

    private var progress: Double {
        video.state.timeline?.progress ?? 0
    }

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                Button {
                    video.togglePlayPause()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                } label: {
                    Image(systemName: video.state.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(video.state.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(video.state.isPlaying ? "Pause" : "Play")

                Text(currentTime.formatted)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Plate.secondary)
                    .frame(minWidth: 36, alignment: .trailing)

                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.24))
                            .frame(height: 4)
                        Capsule()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: max(0, width * progress), height: 4)
                        Circle()
                            .fill(Color.white)
                            .frame(width: isDragging ? 12 : 10, height: isDragging ? 12 : 10)
                            .offset(x: min(max(0, width * progress - 5), max(0, width - 10)))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let fraction = min(max(value.location.x / width, 0), 1)
                                if !isDragging {
                                    isDragging = true
                                    video.beginScrub(fraction: fraction)
                                } else {
                                    video.updateScrub(fraction: fraction)
                                }
                            }
                            .onEnded { value in
                                let fraction = min(max(value.location.x / width, 0), 1)
                                isDragging = false
                                video.endScrub(fraction: fraction)
                                NSApp.keyWindow?.makeFirstResponder(nil)
                            }
                    )
                }
                .frame(width: 240, height: 20)
                .accessibilityElement()
                .accessibilityLabel("Playback position")
                .accessibilityValue(duration.map { "\(currentTime.formatted) of \($0.badgeText)" } ?? currentTime.formatted)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment:
                        video.seek(by: VideoPlaybackState.seekStepSeconds)
                    case .decrement:
                        video.seek(by: -VideoPlaybackState.seekStepSeconds)
                    @unknown default:
                        break
                    }
                }

                Text(duration?.badgeText ?? "—:—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Plate.secondary)
                    .frame(minWidth: 36, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassPlate()
        }
        .padding(.bottom, 6)
    }
}

private struct AVPlayerLayerView: NSViewRepresentable {
    let player: AVPlayer?
    let onContextMenu: @MainActor () -> NSMenu?
    let onBeginFileDrag: @MainActor (NSEvent, NSView) -> Bool
    let onSwipe: @MainActor (Int) -> Void
    let onPinchToGrid: @MainActor () -> Void

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.playerLayer.player = player
        view.onContextMenu = onContextMenu
        view.onBeginFileDrag = onBeginFileDrag
        view.onSwipe = onSwipe
        view.onPinchToGrid = onPinchToGrid
        return view
    }

    func updateNSView(_ view: PlayerHostView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
        view.onContextMenu = onContextMenu
        view.onBeginFileDrag = onBeginFileDrag
        view.onSwipe = onSwipe
        view.onPinchToGrid = onPinchToGrid
    }
}

@MainActor
private final class PlayerHostView: NSView {
    let playerLayer = AVPlayerLayer()
    var onContextMenu: (@MainActor () -> NSMenu?)?
    var onBeginFileDrag: (@MainActor (NSEvent, NSView) -> Bool)?
    var onSwipe: (@MainActor (Int) -> Void)?
    var onPinchToGrid: (@MainActor () -> Void)?

    private var gestureRouter = TrackpadGestureRouter()
    private var dragTracker = LoupeDragTracker()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = nil
        layer?.addSublayer(playerLayer)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        _ = dragTracker.end()
        return onContextMenu?()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        _ = dragTracker.mouseDown(isFit: true, canDragFile: onBeginFileDrag != nil, spaceHeld: false, at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let actions = dragTracker.mouseDragged(to: point, delta: CGPoint(x: event.deltaX, y: event.deltaY))
        for action in actions {
            if case .beginFileDrag = action {
                _ = onBeginFileDrag?(event, self)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        _ = dragTracker.end()
    }

    override func scrollWheel(with event: NSEvent) {
        guard let onSwipe, let step = gestureRouter.handleScrollWheel(event) else { return }
        onSwipe(step)
    }

    override func magnify(with event: NSEvent) {
        guard let onPinchToGrid, gestureRouter.handlePinchIn(event) else { return }
        onPinchToGrid()
    }
}
