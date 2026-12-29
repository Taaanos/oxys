import AppKit
import Canvas
import Commands
import Library
import SwiftUI

/// Full-frame click and gesture target used during cut-only slideshow mode.
/// Intercepts left/right clicks, horizontal trackpad swipes, and pinch-to-exit before the underlying canvas runs.
struct SlideshowClickOverlay: NSViewRepresentable {
    let onClick: @MainActor (SlideshowClick, SlideshowSide) -> Void
    let onSwipe: @MainActor (Int) -> Void
    let onPinchToExit: @MainActor () -> Void

    func makeNSView(context: Context) -> SlideshowClickView {
        let view = SlideshowClickView()
        view.onClick = onClick
        view.onSwipe = onSwipe
        view.onPinchToExit = onPinchToExit
        return view
    }

    func updateNSView(_ view: SlideshowClickView, context: Context) {
        view.onClick = onClick
        view.onSwipe = onSwipe
        view.onPinchToExit = onPinchToExit
    }
}

final class SlideshowClickView: NSView {
    var onClick: (@MainActor (SlideshowClick, SlideshowSide) -> Void)?
    var onSwipe: (@MainActor (Int) -> Void)?
    var onPinchToExit: (@MainActor () -> Void)?

    private var gestureRouter = TrackpadGestureRouter()

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let side = SlideshowMode.side(forX: point.x, width: bounds.width)
        onClick?(.left, side)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let side = SlideshowMode.side(forX: point.x, width: bounds.width)
        onClick?(.right, side)
    }

    override func scrollWheel(with event: NSEvent) {
        if let step = gestureRouter.handleScrollWheel(event) {
            onSwipe?(step)
        }
    }

    override func magnify(with event: NSEvent) {
        if gestureRouter.handlePinchIn(event) {
            onPinchToExit?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
}

extension SessionModel {
    func toggleSlideshow() {
        if slideshow.isActive {
            exitSlideshow()
        } else {
            enterSlideshow()
        }
    }

    func enterSlideshow() {
        guard folder.content == .photos else { return }
        if commands.mode != .loupe {
            commands.mode = .loupe
        }
        resetModeTransition(to: .loupe)
        if showFilterBar { (attachedWindow ?? NSApp.keyWindow)?.makeFirstResponder(nil) }
        deactivateInspector()
        slideshow.start()
        HUD.shared.show("Slideshow — click sides, swipe, or pinch/Esc to exit")
        announce("Slideshow started. Click left side for previous, right side or right click for next, swipe to navigate, pinch or press Escape to exit.")
    }

    func exitSlideshow() {
        guard slideshow.isActive else { return }
        slideshow.stop()
        announce("Slideshow ended.")
    }

    func handleSlideshowClick(_ click: SlideshowClick, side: SlideshowSide) {
        guard let command = slideshow.command(for: click, side: side) else { return }
        commands.perform(command)
    }

    func handleSlideshowSwipe(_ delta: Int) {
        guard slideshow.isActive else { return }
        commands.perform(delta > 0 ? "nav.next" : "nav.previous")
    }
}
