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

    private var swipeTracker = SwipeTracker()
    private var pinchTracker = PinchNavigationTracker()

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
        guard event.hasPreciseScrollingDeltas, let phase = Self.gesturePhase(event.phase) else { return }
        if let step = swipeTracker.update(phase: phase, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                          isMomentum: event.momentumPhase != []) {
            onSwipe?(step)
        }
    }

    override func magnify(with event: NSEvent) {
        guard let phase = Self.gesturePhase(event.phase),
              event.magnification <= 0 || phase != .changed else {
            pinchTracker.reset()
            return
        }
        if pinchTracker.update(phase: phase, magnification: event.magnification) == -1 {
            onPinchToExit?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    private static func gesturePhase(_ phase: NSEvent.Phase) -> SwipeTracker.Phase? {
        if phase.contains(.began) || phase.contains(.mayBegin) { return .began }
        if phase.contains(.changed) { return .changed }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.cancelled) { return .cancelled }
        return nil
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
