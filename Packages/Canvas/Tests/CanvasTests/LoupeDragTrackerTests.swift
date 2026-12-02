import CoreGraphics
import Testing
@testable import Canvas

private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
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

@Test func loupeDragTrackerPansWhenZoomedAndDragsFileAtFit() {
    var tracker = LoupeDragTracker(dragThreshold: 4)

    // Zoomed in: pushes closed hand, pans on drag, pops cursor on end.
    #expect(tracker.mouseDown(isFit: false, canDragFile: true, spaceHeld: false, at: CGPoint(x: 10, y: 10))
            == [.pushClosedHand])
    #expect(tracker.mouseDragged(to: CGPoint(x: 20, y: 25), delta: CGPoint(x: 10, y: 15))
            == [.pan(CGPoint(x: 10, y: 15))])
    #expect(tracker.end() == [.popCursor])
    #expect(tracker.end().isEmpty)

    // At Fit: starts pending file drag, fires once past threshold, no cursor push/pop.
    #expect(tracker.mouseDown(isFit: true, canDragFile: true, spaceHeld: false, at: CGPoint(x: 50, y: 50)).isEmpty)
    #expect(tracker.mouseDragged(to: CGPoint(x: 52, y: 52), delta: CGPoint(x: 2, y: 2)).isEmpty)
    #expect(tracker.mouseDragged(to: CGPoint(x: 55, y: 50), delta: CGPoint(x: 3, y: -2)) == [.beginFileDrag])
    #expect(tracker.mouseDragged(to: CGPoint(x: 80, y: 80), delta: CGPoint(x: 25, y: 30)).isEmpty)
    #expect(tracker.end().isEmpty)
}

@Test func loupeDragTrackerSuppressesFileDragWithSpaceOrMissingHandler() {
    var tracker = LoupeDragTracker(dragThreshold: 4)

    #expect(tracker.mouseDown(isFit: true, canDragFile: true, spaceHeld: true, at: .zero).isEmpty)
    #expect(tracker.mouseDragged(to: CGPoint(x: 20, y: 0), delta: CGPoint(x: 20, y: 0)).isEmpty)
    #expect(tracker.end().isEmpty)

    #expect(tracker.mouseDown(isFit: true, canDragFile: false, spaceHeld: false, at: .zero).isEmpty)
    #expect(tracker.mouseDragged(to: CGPoint(x: 20, y: 0), delta: CGPoint(x: 20, y: 0)).isEmpty)
    #expect(tracker.end().isEmpty)
}

@Test func loupeDragTrackerSeededSimulationTest() {
    let seed: UInt64 = 0x100E_D4A6_5EED
    var rng = SeededRNG(seed: seed)
    var tracker = LoupeDragTracker(dragThreshold: 4)

    var cursorDepth = 0
    var activeIsFit = true
    var dragCountInGesture = 0

    for step in 0..<500 {
        switch rng.int(in: 0..<4) {
        case 0: // mouseDown
            activeIsFit = rng.bool()
            let canDrag = rng.bool()
            let spaceHeld = rng.bool()
            let point = CGPoint(x: rng.int(in: 0..<200), y: rng.int(in: 0..<200))
            let actions = tracker.mouseDown(isFit: activeIsFit, canDragFile: canDrag, spaceHeld: spaceHeld, at: point)
            dragCountInGesture = 0
            for action in actions {
                switch action {
                case .pushClosedHand: cursorDepth += 1
                case .popCursor: cursorDepth -= 1
                case .pan, .beginFileDrag:
                    Issue.record("seed=\(seed) step=\(step) unexpected action on mouseDown: \(action)")
                }
            }
            #expect(cursorDepth >= 0 && cursorDepth <= 1, "seed=\(seed) step=\(step) cursorDepth=\(cursorDepth)")
        case 1: // mouseDragged
            let point = CGPoint(x: rng.int(in: 0..<200), y: rng.int(in: 0..<200))
            let delta = CGPoint(x: rng.int(in: -20..<21), y: rng.int(in: -20..<21))
            let actions = tracker.mouseDragged(to: point, delta: delta)
            for action in actions {
                switch action {
                case .pan:
                    #expect(!activeIsFit, "seed=\(seed) step=\(step) panned while at Fit")
                case .beginFileDrag:
                    #expect(activeIsFit, "seed=\(seed) step=\(step) file drag started while zoomed")
                    dragCountInGesture += 1
                    #expect(dragCountInGesture == 1, "seed=\(seed) step=\(step) file drag fired multiple times")
                case .pushClosedHand, .popCursor:
                    Issue.record("seed=\(seed) step=\(step) cursor action during drag")
                }
            }
        case 2: // end
            for action in tracker.end() {
                if case .popCursor = action { cursorDepth -= 1 }
            }
            #expect(tracker.state == .idle, "seed=\(seed) step=\(step)")
            #expect(cursorDepth == 0, "seed=\(seed) step=\(step) unbalanced cursorDepth=\(cursorDepth)")
        default: // cancelFileDrag
            tracker.cancelFileDrag()
            #expect(cursorDepth >= 0 && cursorDepth <= 1, "seed=\(seed) step=\(step)")
        }
    }
    for action in tracker.end() {
        if case .popCursor = action { cursorDepth -= 1 }
    }
    #expect(cursorDepth == 0, "seed=\(seed) final cursorDepth=\(cursorDepth)")
}
