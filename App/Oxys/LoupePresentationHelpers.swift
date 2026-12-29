import AppKit
import Canvas
import Diagnostics
import Imaging
import Metadata
import QuartzCore

/// A one-shot display link: ends a signpost interval on its first tick, then stops itself.
@MainActor
final class FrameTicker: NSObject {
    var link: CADisplayLink?
    private var token: Perf.Token?
    private var keepAlive: FrameTicker?

    init(_ token: Perf.Token) {
        self.token = token
        super.init()
        keepAlive = self
    }

    @objc func tick(_ link: CADisplayLink) {
        if let token { Perf.end(token) }
        token = nil
        link.invalidate()
        self.link = nil
        keepAlive = nil
    }

    /// Ends the interval on the first display-link tick after the state change, or immediately if `view` has no window.
    static func endAtNextDisplayFrame(_ token: Perf.Token, on view: NSView?) {
        guard let view, view.window != nil else {
            Perf.end(token)
            return
        }
        let ticker = FrameTicker(token)
        ticker.link = view.displayLink(target: ticker, selector: #selector(FrameTicker.tick(_:)))
        ticker.link?.add(to: .main, forMode: .common)
    }
}

extension Optional where Wrapped == Perf.Token {
    /// Hands the token to the first caller; later callers get nil.
    mutating func take() -> Perf.Token? {
        defer { self = nil }
        return self
    }

    /// Ends and clears the pending token, if any.
    mutating func finish() {
        if let token = take() {
            Perf.end(token)
        }
    }

    /// Ends any existing pending token and stores `next`.
    mutating func replace(with next: Perf.Token?) {
        finish()
        self = next
    }
}

extension LoupeView {
    /// Keeps the canvas's AF anchor and AF marks in step with EXIF metadata.
    func applyFocusMetadata(_ info: ExifInfo?, redraw: Bool) {
        focusAnchor = info?.maker?.focusAnchor.map { CGPoint(x: $0.x, y: $0.y) }
        setFocusMarks(LoupeController.focusMarks(from: info), redraw: redraw)
    }
}

extension TruthBadge {
    static func make(source: Source, zoom: ZoomInfo, longEdge: Int, exif: ExifInfo?) -> TruthBadge {
        make(
            source: source,
            percent: zoom.percent,
            isFit: zoom.level.isFit,
            longEdge: longEdge,
            sensorLongEdge: RawPolicy.longEdge(ofDimensions: exif?.dimensions)
        )
    }
}

extension RawFrameCache where Frame == LoupeFrame {
    /// Develops a RAW frame using the shared `FrameLoader` minimum edge rule and normalizes thrown errors to `Result`.
    func developFrame(for key: FrameKey, previewLongEdge: Int, lensCorrection: Bool) async -> Result<LoupeFrame?, any Error> {
        let minLongEdge = max(512, previewLongEdge)
        do {
            return .success(try await develop(key) {
                try FrameLoader.develop($0, minLongEdge: minLongEdge, lensCorrection: lensCorrection)
            })
        } catch {
            return .failure(error)
        }
    }
}
