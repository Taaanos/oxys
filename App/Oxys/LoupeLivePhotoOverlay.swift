import AVFoundation
import AppKit
import SwiftUI

/// Non-interactive `AVPlayerLayer` overlay rendering silent Live Photo motion above Loupe's still canvas (B-35).
struct LoupeLivePhotoOverlay: NSViewRepresentable {
    let livePhoto: LoupeLivePhotoController

    func makeNSView(context: Context) -> LivePhotoLayerHostView {
        let view = LivePhotoLayerHostView()
        view.playerLayer.player = livePhoto.player
        return view
    }

    func updateNSView(_ view: LivePhotoLayerHostView, context: Context) {
        if view.playerLayer.player !== livePhoto.player {
            view.playerLayer.player = livePhoto.player
        }
    }
}

@MainActor
final class LivePhotoLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = nil
        layer?.addSublayer(playerLayer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

/// Top-left translucent Liquid Glass badge in Loupe that replays the Live Photo while pressed and held (B-35).
struct LoupeLivePhotoBadge: View {
    let isPlaying: Bool
    let onBeginHold: () -> Void
    let onEndHold: () -> Void
    let onCommandReplay: () -> Void

    @State private var isPressed = false

    var body: some View {
        Label("LIVE", systemImage: isPlaying ? "livephoto.play" : "livephoto")
            .font(.caption.weight(.semibold))
            .foregroundStyle(isPlaying ? Color.yellow : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassPlate()
            .scaleEffect(isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isPressed)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        onBeginHold()
                    }
                    .onEnded { _ in
                        guard isPressed else { return }
                        isPressed = false
                        onEndHold()
                    }
            )
            .help("Press and hold to replay Live Photo")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Live Photo")
            .accessibilityHint("Press and hold to replay")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onCommandReplay() }
    }
}
