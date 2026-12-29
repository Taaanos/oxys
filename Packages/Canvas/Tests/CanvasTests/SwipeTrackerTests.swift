import AppKit
import Testing
@testable import Canvas

private struct GestureRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    mutating func int(in range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
    mutating func bool() -> Bool { (next() & 1) == 0 }
}

@Test func swipeFiresOncePerGestureAndIgnoresMomentum() {
    var tracker = SwipeTracker(threshold: 40)
    #expect(tracker.update(phase: .began, dx: -10, dy: 0, isMomentum: false) == nil)
    #expect(tracker.update(phase: .changed, dx: -15, dy: 2, isMomentum: false) == nil)
    #expect(tracker.update(phase: .changed, dx: -20, dy: 2, isMomentum: false) == 1)
    // Further deltas and momentum events in the same gesture do not fire again.
    #expect(tracker.update(phase: .changed, dx: -50, dy: 0, isMomentum: false) == nil)
    #expect(tracker.update(phase: .ended, dx: 0, dy: 0, isMomentum: false) == nil)
    #expect(tracker.update(phase: .changed, dx: -80, dy: 0, isMomentum: true) == nil)
    // A new gesture to the right triggers previous (-1).
    #expect(tracker.update(phase: .began, dx: 5, dy: 0, isMomentum: false) == nil)
    #expect(tracker.update(phase: .changed, dx: 45, dy: 3, isMomentum: false) == -1)
}

@Test func verticalScrollDoesNotTriggerHorizontalSwipe() {
    var tracker = SwipeTracker(threshold: 40)
    #expect(tracker.update(phase: .began, dx: -5, dy: 30, isMomentum: false) == nil)
    #expect(tracker.update(phase: .changed, dx: -40, dy: 60, isMomentum: false) == nil)
    #expect(tracker.update(phase: .ended, dx: 0, dy: 0, isMomentum: false) == nil)
}

@Test func pinchTrackerFiresOncePerGesture() {
    var tracker = PinchNavigationTracker(threshold: 0.22)
    #expect(tracker.update(phase: .began, magnification: -0.05) == nil)
    #expect(tracker.update(phase: .changed, magnification: -0.10) == nil)
    #expect(tracker.update(phase: .changed, magnification: -0.10) == -1)
    #expect(tracker.update(phase: .changed, magnification: -0.20) == nil)
    #expect(tracker.update(phase: .ended, magnification: 0) == nil)
    #expect(tracker.update(phase: .began, magnification: 0.10) == nil)
    #expect(tracker.update(phase: .changed, magnification: 0.15) == 1)
}

@Test func swipePhaseMapsNSEventPhases() {
    #expect(SwipeTracker.Phase(eventPhase: .began) == .began)
    #expect(SwipeTracker.Phase(eventPhase: .mayBegin) == .began)
    #expect(SwipeTracker.Phase(eventPhase: .changed) == .changed)
    #expect(SwipeTracker.Phase(eventPhase: .ended) == .ended)
    #expect(SwipeTracker.Phase(eventPhase: .cancelled) == .cancelled)
    #expect(SwipeTracker.Phase(eventPhase: []) == nil)
    #expect(SwipeTracker.Phase(eventPhase: .stationary) == nil)
}

@Test func trackpadGestureRouterFiltersSwipeAndResetsPinchIn() {
    var router = TrackpadGestureRouter(swipeThreshold: 40, pinchThreshold: 0.22)
    #expect(router.handleSwipe(phase: .began, dx: -5, dy: 0, isPrecise: false, isMomentum: false) == nil)
    #expect(router.handleSwipe(phase: .changed, dx: -60, dy: 0, isPrecise: false, isMomentum: false) == nil)
    #expect(router.handleSwipe(phase: .began, dx: -10, dy: 0, isPrecise: true, isMomentum: false) == nil)
    #expect(router.handleSwipe(phase: .changed, dx: -50, dy: 0, isPrecise: true, isMomentum: true) == nil)
    #expect(router.handleSwipe(phase: .changed, dx: -35, dy: 0, isPrecise: true, isMomentum: false) == 1)
    #expect(router.handleSwipe(phase: .ended, dx: 0, dy: 0, isPrecise: true, isMomentum: false) == nil)

    // Positive magnification during .changed resets pinch-in accumulation.
    let p1 = router.handlePinchIn(phase: .began, magnification: -0.15)
    #expect(!p1)
    let p2 = router.handlePinchIn(phase: .changed, magnification: 0.05)
    #expect(!p2)
    let p3 = router.handlePinchIn(phase: .changed, magnification: -0.10)
    #expect(!p3)
    let p4 = router.handlePinchIn(phase: .changed, magnification: -0.15)
    #expect(p4)

    // Pinch-out triggers once past +threshold.
    router.reset()
    let o1 = router.handlePinchOut(phase: nil, magnification: 0.50)
    #expect(!o1)
    let o2 = router.handlePinchOut(phase: .began, magnification: 0.10)
    #expect(!o2)
    let o3 = router.handlePinchOut(phase: .changed, magnification: 0.15)
    #expect(o3)
    let o4 = router.handlePinchOut(phase: .changed, magnification: 0.30)
    #expect(!o4)
}

@Test func trackpadGestureRouterSeededSimulationTest() {
    let seed: UInt64 = 0x571E_6E57_0E01
    var rng = GestureRNG(seed: seed)
    var router = TrackpadGestureRouter(swipeThreshold: 40, pinchThreshold: 0.22)
    let phases: [SwipeTracker.Phase?] = [.began, .changed, .ended, .cancelled, nil]

    var swipeFiredInGesture = 0
    var pinchFiredInGesture = 0

    for step in 0..<500 {
        let phase = phases[rng.int(in: 0..<phases.count)]
        switch rng.int(in: 0..<3) {
        case 0:
            let dx = CGFloat(rng.int(in: -60..<61))
            let dy = CGFloat(rng.int(in: -40..<41))
            let isPrecise = rng.bool()
            let isMomentum = rng.bool()
            if phase == .began || phase == .ended || phase == .cancelled { swipeFiredInGesture = 0 }
            if let result = router.handleSwipe(phase: phase, dx: dx, dy: dy, isPrecise: isPrecise, isMomentum: isMomentum) {
                #expect(isPrecise && !isMomentum && phase == .changed, "seed=\(seed) step=\(step)")
                #expect(result == -1 || result == 1, "seed=\(seed) step=\(step)")
                swipeFiredInGesture += 1
                #expect(swipeFiredInGesture == 1, "seed=\(seed) step=\(step) swipe fired twice")
            }
        case 1:
            let mag = CGFloat(rng.int(in: -30..<31)) / 100.0
            if phase == .began || phase == .ended || phase == .cancelled { pinchFiredInGesture = 0 }
            if router.handlePinchIn(phase: phase, magnification: mag) {
                #expect(phase == .changed && mag <= 0, "seed=\(seed) step=\(step)")
                pinchFiredInGesture += 1
                #expect(pinchFiredInGesture == 1, "seed=\(seed) step=\(step) pinch-in fired twice")
            }
        default:
            let mag = CGFloat(rng.int(in: -30..<31)) / 100.0
            if phase == .began || phase == .ended || phase == .cancelled { pinchFiredInGesture = 0 }
            if router.handlePinchOut(phase: phase, magnification: mag) {
                #expect(phase == .changed, "seed=\(seed) step=\(step)")
                pinchFiredInGesture += 1
                #expect(pinchFiredInGesture == 1, "seed=\(seed) step=\(step) pinch-out fired twice")
            }
        }
    }
}
