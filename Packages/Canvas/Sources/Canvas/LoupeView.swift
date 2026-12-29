import AppKit
import Diagnostics
import Metal
import os
import QuartzCore

public enum PanDirection: Sendable { case left, right, up, down }

/// One frame at Fit on a neutral dark gray, drawn by Metal. It draws only when something changes (a new image,
/// a resize, a change of display), never on a timer, so an idle window costs no CPU.
@MainActor
public final class LoupeView: NSView {
    /// Neutral gray, the same in light and dark appearance (M-03 open question 1). Tune by eye.
    public static let canvasGray = 0x30 / 255.0

    /// What the canvas holds: nothing, a stand-in (thumbnail or screen-size frame whose zoom geometry scales by
    /// `sizeFactor`, and on which overlays wait for the real frame), or a full frame.
    private enum DisplayedImage {
        case none
        case standIn(PreparedImage, sizeFactor: CGFloat)
        case full(PreparedImage)

        var prepared: PreparedImage? {
            switch self {
            case .none: nil
            case .standIn(let image, _), .full(let image): image
            }
        }

        var isStandIn: Bool {
            if case .standIn = self { return true }
            return false
        }

        var sizeFactor: CGFloat {
            switch self {
            case .standIn(_, let factor): factor
            case .none, .full: 1
            }
        }
    }

    /// Fit (optionally remembering a non-1:1 zoom that Z left so the next Z round-trips) or a zoomed scale with
    /// the image point (0...1) at the middle of the view.
    private enum CameraState {
        case fit(returnScale: CGFloat? = nil)
        case zoomed(scale: CGFloat, center: CGPoint)

        var zoom: ZoomLevel {
            switch self {
            case .fit: .fit
            case .zoomed(let scale, _): .scale(scale)
            }
        }

        var center: CGPoint {
            switch self {
            case .fit: CGPoint(x: 0.5, y: 0.5)
            case .zoomed(_, let center): center
            }
        }
    }

    /// Kept clipping mask and its completed statistics: stats can only exist for the current completed mask.
    private enum ClippingCache {
        case empty
        case computing(ClippingMask)
        case ready(ClippingMask, ClippingStats)

        var mask: ClippingMask? {
            switch self {
            case .empty: nil
            case .computing(let mask), .ready(let mask, _): mask
            }
        }
    }

    private enum OverlayPass<Mask, Params, GPU> {
        case none
        case deferred
        case ready(mask: Mask, params: Params, gpu: GPU)
    }

    private let gpu = LoupeGPU.shared
    private var displayed: DisplayedImage = .none
    private var image: PreparedImage? { displayed.prepared }
    private var pendingToken: Perf.Token?
    private var lastDrawableSize = CGSize.zero
    private var pendingTransactionPresents = 0
    private var cachedOneToOne: CGFloat?

    /// Fit or a scale, and the image point (0...1) at the middle of the view while zoomed in.
    private var camera: CameraState = .fit()
    public var zoom: ZoomLevel { camera.zoom }
    private var lastInfo: ZoomInfo?
    /// Called when the zoom level the info strip shows changes.
    public var onZoomChange: ((ZoomInfo?) -> Void)?
    /// Called when a zoom or a pan moves the view (V-09): a key, a pinch, a scroll or a drag. Not called by
    /// ``apply(_:)``, so two linked canvases do not answer each other.
    /// Called on a click, before a drag starts. Compare uses it to make the clicked pane the active one.
    public var onClick: (@MainActor () -> Void)?
    /// Returns true when pressing and holding at Fit should trigger a Live Photo replay (B-35).
    public var acceptsLongPress: (@MainActor () -> Bool)?
    /// Called when a stationary press at Fit passes the hold threshold.
    public var onLongPressBegan: (@MainActor () -> Void)?
    /// Called when an active long press ends on mouse up, menu open, zoom, or focus loss.
    public var onLongPressEnded: (@MainActor () -> Void)?
    /// Called on a right-click to provide a context menu for the photo shown in this canvas (V-32).
    public var onContextMenu: (@MainActor () -> NSMenu?)?
    /// Called at Fit when a pointer drag passes the threshold to start a copy-only file drag.
    public var onBeginFileDrag: (@MainActor (NSEvent, NSView) -> Bool)?
    /// Called on a two-finger horizontal swipe at Fit (`-1` previous, `+1` next) (V-34).
    public var onSwipe: (@MainActor (Int) -> Void)?
    /// Called when pinching inward at Fit to return to Grid (V-34).
    public var onPinchToGrid: (@MainActor () -> Void)?
    public var onViewChange: (@MainActor (ViewState) -> Void)?
    /// Where the camera focused in the upright picture (0...1, top-left origin), for the photo on screen; nil when the
    /// file does not say. The zoom goes here when the pointer is not over the image.
    public var focusAnchor: CGPoint?
    /// Every AF point and box in the upright picture (0...1, top-left origin), for the AF-point overlay.
    /// Updated via ``setFocusMarks(_:redraw:)`` so a photo switch never renders stale marks against the wrong frame.
    public private(set) var focusMarks: [FocusMark] = []
    /// AF-point overlay state; set with ``setShowFocusPoints(_:token:)``.
    public private(set) var showFocusPoints = false
    /// Sticky zoom (M-15): a different photo keeps the zoom level and the spot. Off, it opens at Fit.
    public var stickyZoom = true
    private var spaceHeld = false {
        didSet { if spaceHeld != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    private var dragTracker = LoupeDragTracker()
    private var gestureRouter = TrackpadGestureRouter()
    /// Focus peaking (V-06); nil is off. Set with ``setPeaking(_:token:)``.
    public private(set) var peaking: PeakingStyle?
    /// Kept while the overlay is off (P-06), so the next toggle runs no analysis and allocates nothing. Dropped when the
    /// picture changes (``show(_:keyToFrame:sameZoom:zoomSizeFactor:keepView:isStandIn:)``) and under memory pressure
    /// (``releaseIdleMasks()``). A new mode or new thresholds make the next analysis reuse the same texture.
    private var peakingMask: PeakingMask?
    /// Clipping overlays (V-07); nil is off. Set with ``setClipping(_:token:)``.
    public private(set) var clipping: ClippingStyle?
    private var clippingCache: ClippingCache = .empty
    /// Told, on the main thread, how much of the frame is clipped, or nil when there is nothing to report (overlay
    /// off, a stand-in, no picture). Called once per analysis, not per frame.
    public var onClippingStats: (@MainActor (ClippingStats?) -> Void)?
    /// False for the contrast probe (D-01): the overlays are analyzed and report their numbers, so their labels show,
    /// but their marks are not painted, and every label sits on the bare test frame.
    public static var paintsOverlays = true

    private var metalLayer: CAMetalLayer {
        guard let metal = layer as? CAMetalLayer else {
            preconditionFailure("LoupeView backing layer must be CAMetalLayer")
        }
        return metal
    }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityRole(.image)
    }

    public required init?(coder: NSCoder) { fatalError("LoupeView is created in code") }

    public override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = LoupeGPU.shared?.device
        layer.pixelFormat = LoupeGPU.pixelFormat
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.backgroundColor = CGColor(gray: Self.canvasGray, alpha: 1)
        return layer
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    /// Shows `image`, or the empty canvas for nil. `keyToFrame` ends when the frame is on screen. The same
    /// photo's better frame (`sameZoom`) keeps the zoom and the spot, and so does any frame while sticky zoom
    /// is on; otherwise a photo opens at Fit. `zoomSizeFactor` and `isStandIn` are for a stand-in; focus peaking
    /// waits for the real frame.
    /// `keepView` is for the same photo at another resolution (the developed RAW over its preview, V-02): a zoomed-in
    /// view is rescaled so the same part of the picture stays under the same pixels of the screen.
    public func show(_ image: PreparedImage?, keyToFrame token: Perf.Token? = nil, sameZoom: Bool = false,
                     zoomSizeFactor: CGFloat = 1, keepView: Bool = false, isStandIn: Bool = false) {
        if let stale = pendingToken { Perf.end(stale) }
        pendingToken = token
        let nextDisplayed: DisplayedImage = if let image {
            isStandIn ? .standIn(image, sizeFactor: zoomSizeFactor) : .full(image)
        } else {
            .none
        }
        if keepView, let old = self.image, let image, case .zoomed(let s, let center) = camera {
            let oldWidth = zoomSize(of: old).width
            let newWidth = image.displaySize.width * nextDisplayed.sizeFactor
            camera = .zoomed(scale: ZoomGeometry.scale(s, keepingSizeFrom: oldWidth, to: newWidth), center: center)
        }
        let changed = image?.texture !== self.image?.texture
        displayed = nextDisplayed
        // A mask of the old picture is no use. One that an overlay still shows stays until the new analysis takes over
        // its texture (a burst allocates nothing); one of an overlay that is off goes now.
        if changed || image == nil {
            if peaking == nil || image == nil { peakingMask = nil }
            if clipping == nil || image == nil { clippingCache = .empty }
        }
        if clipping != nil { onClippingStats?(nil) }
        if !stickyZoom && !(sameZoom && image != nil) { resetZoom() }
        let kind = image == nil ? "none" : (isStandIn ? "standIn" : "full")
        OxysLog.canvas.debug("show kind=\(kind, privacy: .public) changed=\(changed, privacy: .public) sameZoom=\(sameZoom, privacy: .public) keepView=\(keepView, privacy: .public)")
        render(deferAnalysis: true)
    }

    /// Turns focus peaking on with `style`, off with nil, or changes its look. `token` (a `peaking` interval) ends when
    /// the result is presented. A change of color or sensitivity needs no new analysis; a change of mode does.
    public func setPeaking(_ style: PeakingStyle?, token: Perf.Token? = nil) {
        guard style != peaking else { if let token { Perf.end(token) }; return }
        peaking = style
        if image != nil, window != nil {
            if let token {
                if let stale = pendingToken { Perf.end(stale) }
                pendingToken = token
            }
            render()
        } else if let token {
            Perf.end(token)
        }
    }

    /// Turns the clipping overlays on with `style`, off with nil, or changes them. `token` (a `clipping` interval) ends
    /// when the result is presented. Which marks are drawn, the stripes and the colors need no new analysis; a change
    /// of thresholds does.
    public func setClipping(_ style: ClippingStyle?, token: Perf.Token? = nil) {
        guard style != clipping else { if let token { Perf.end(token) }; return }
        clipping = style
        if style == nil || style?.marks.isEmpty == true {
            onClippingStats?(nil)
        } else if case .ready(let mask, let stats) = clippingCache,
                  mask.thresholds == style?.thresholds, mask.source === image?.texture, !displayed.isStandIn {
            onClippingStats?(stats)  // the kept mask is current: no analysis follows, so say its numbers now
        }
        if image != nil, window != nil {
            if let token {
                if let stale = pendingToken { Perf.end(stale) }
                pendingToken = token
            }
            render()
        } else if let token {
            Perf.end(token)
        }
    }

    /// Drops the masks of overlays that are off (memory pressure, P-06). A mask that an overlay shows stays.
    public func releaseIdleMasks() {
        if peaking == nil { peakingMask = nil }
        if clipping == nil { clippingCache = .empty }
    }

    /// Updates `focusMarks`. Pass `redraw: false` right before ``show(_:keyToFrame:sameZoom:zoomSizeFactor:keepView:isStandIn:)``
    /// so the frame and marks commit in one render pass.
    public func setFocusMarks(_ marks: [FocusMark], redraw: Bool = true) {
        guard marks != focusMarks else { return }
        focusMarks = marks
        if redraw, showFocusPoints, image != nil, window != nil { render() }
    }

    /// Shows or hides the AF-point overlay. `token` (a `focus-points` interval) ends when the result is presented.
    public func setShowFocusPoints(_ show: Bool, token: Perf.Token? = nil) {
        guard show != showFocusPoints else { if let token { Perf.end(token) }; return }
        showFocusPoints = show
        if !focusMarks.isEmpty, image != nil, window != nil {
            if let token {
                if let stale = pendingToken { Perf.end(stale) }
                pendingToken = token
            }
            render()
        } else if let token {
            Perf.end(token)
        }
    }

    /// The mask and parameters for this frame, encoding the analysis into `buffer` when the picture or thresholds changed.
    private func clippingPass(for image: PreparedImage, gpu: LoupeGPU, buffer: any MTLCommandBuffer,
                              deferAnalysis: Bool) -> OverlayPass<ClippingMask, ClipParams, ClippingGPU> {
        guard let style = clipping, !style.marks.isEmpty, !displayed.isStandIn, let clippingGPU = gpu.clipping else { return .none }
        let mask: ClippingMask
        if let cached = clippingCache.mask, cached.source === image.texture, cached.thresholds == style.thresholds {
            mask = cached
        } else if deferAnalysis {
            return .deferred
        } else if let made = clippingGPU.makeMask(for: image, thresholds: style.thresholds, reusing: clippingCache.mask, in: buffer) {
            clippingCache = .computing(made)
            mask = made
            buffer.addCompletedHandler { [weak self] _ in
                let stats = made.stats()
                DispatchQueue.main.async {
                    guard let self, case .computing(let current) = self.clippingCache, current === made else { return }
                    self.clippingCache = .ready(made, stats)
                    if self.clipping != nil { self.onClippingStats?(stats) }
                }
            }
        } else {
            return .none
        }
        let flags: UInt32 = (style.marks.contains(.highlights) ? 1 : 0) | (style.marks.contains(.shadows) ? 2 : 0) | (style.pattern ? 4 : 0)
        return .ready(mask: mask,
                      params: ClipParams(highlightColor: ClippingGPU.highlightColor, shadowColor: ClippingGPU.shadowColor,
                                         levels: UInt32(mask.levels), flags: flags),
                      gpu: clippingGPU)
    }

    /// The mask and parameters for this frame, encoding the analysis into `buffer` when the picture or mode changed.
    private func peakingPass(for image: PreparedImage, gpu: LoupeGPU, buffer: any MTLCommandBuffer,
                             deferAnalysis: Bool) -> OverlayPass<PeakingMask, PeakParams, PeakingGPU> {
        guard let style = peaking, !displayed.isStandIn, let peakingGPU = gpu.peaking else { return .none }
        let threshold = PeakingThreshold.stored(sensitivity: style.sensitivity, mode: style.mode)
        let mask: PeakingMask
        if let cached = peakingMask, cached.source === image.texture, cached.mode == style.mode {
            peakingGPU.rebuildPyramid(of: cached, threshold: threshold, in: buffer)
            mask = cached
        } else if deferAnalysis {
            return .deferred
        } else if let made = peakingGPU.makeMask(for: image, mode: style.mode, threshold: threshold, reusing: peakingMask, in: buffer) {
            peakingMask = made
            mask = made
        } else {
            return .none
        }
        let params = PeakParams(color: SIMD4(style.color, 1),
                                threshold: threshold,
                                levels: UInt32(mask.levels))
        return .ready(mask: mask, params: params, gpu: peakingGPU)
    }

    /// Back to Fit, for a new folder.
    public func resetZoom() {
        camera = .fit()
        window?.invalidateCursorRects(for: self)
        render()
    }

    private func zoomSize(of image: PreparedImage) -> CGSize {
        let factor = displayed.sizeFactor
        return CGSize(width: image.displaySize.width * factor, height: image.displaySize.height * factor)
    }

    /// Drawable pixels per image pixel on screen now.
    private func currentScale(image: PreparedImage, size: CGSize) -> CGFloat {
        let imageSize = zoomSize(of: image)
        switch camera {
        case .fit: return ZoomGeometry.fitScale(imageSize: imageSize, viewSize: size)
        case .zoomed(let s, _): return s * oneToOneScale
        }
    }

    /// Switches to `level` at once, scaling the frame on screen. Zooming keeps the image point under the
    /// pointer there, or about the middle of the view when the pointer is not over the image. `token` (a `zoom`
    /// interval) ends when the result is presented.
    private enum LongPressState {
        case idle
        case pending(Task<Void, Never>)
        case active
    }
    private var longPressState: LongPressState = .idle

    private func endLongPress() {
        switch longPressState {
        case .idle:
            break
        case .pending(let task):
            task.cancel()
            longPressState = .idle
        case .active:
            longPressState = .idle
            onLongPressEnded?()
        }
    }

    public func setZoom(_ level: ZoomLevel, token: Perf.Token? = nil) {
        if level != .fit { endLongPress() }
        if let image, window != nil, level != zoom {
            if let stale = pendingToken { Perf.end(stale) }
            pendingToken = token
            change(to: level, image: image)
            render()
            onViewChange?(viewState)
        } else if let token {
            Perf.end(token)
        }
    }

    /// One stop of `=` or `−`.
    public func stepZoom(_ direction: ZoomDirection, token: Perf.Token? = nil) {
        guard let image, window != nil else { if let token { Perf.end(token) }; return }
        let size = drawableSize
        let fit = ZoomGeometry.fitScale(imageSize: zoomSize(of: image), viewSize: size) / oneToOneScale
        let current = currentScale(image: image, size: size) / oneToOneScale
        if let level = ZoomSteps.next(from: current, fit: fit, direction: direction) {
            setZoom(level, token: token)
        } else if let token {
            Perf.end(token)
        }
    }

    /// Z: Fit when zoomed, otherwise 1:1 (or the zoom Z last left, if that was not 1:1).
    public func toggleZoom(token: Perf.Token? = nil) {
        switch camera {
        case .zoomed(let s, _):
            setZoom(.fit, token: token)
            if s != 1, case .fit = camera { camera = .fit(returnScale: s) }
        case .fit(let back):
            setZoom(back.map(ZoomLevel.scale) ?? .actual, token: token)
        }
    }

    /// Changes the level, keeping the image point under the pointer. With the pointer off the image, a zoom from
    /// Fit goes to the camera's AF point (V-01); otherwise the middle of the view stays where it is.
    private func change(to level: ZoomLevel, image: PreparedImage) {
        let size = drawableSize
        let imageSize = zoomSize(of: image)
        let old = currentRect(image: image, size: size)
        func imagePoint(at point: CGPoint) -> CGPoint {
            old.width > 0 && old.height > 0
                ? CGPoint(x: (point.x - old.minX) / old.width, y: (point.y - old.minY) / old.height)
                : CGPoint(x: 0.5, y: 0.5)
        }
        let pointerSpot = pointerInPixels().flatMap { old.contains($0) ? ZoomAnchor.Spot(image: imagePoint(at: $0), view: $0) : nil }
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let leavingFit = zoom == .fit
        let spot = ZoomAnchor.resolve(pointer: pointerSpot, focus: focusAnchor, leavingFit: leavingFit, viewSize: size)
            ?? ZoomAnchor.Spot(image: imagePoint(at: middle), view: middle)
        switch level {
        case .fit:
            camera = .fit()
        case .scale(let s):
            let center = ZoomGeometry.center(keeping: spot.image, under: spot.view, imageSize: imageSize, viewSize: size,
                                             scale: s * oneToOneScale)
            camera = .zoomed(scale: s, center: center)
        }
        window?.invalidateCursorRects(for: self)
    }

    /// A continuous zoom (pinch, `⌥`-scroll) by `factor` about the pointer. At or under Fit it is Fit.
    public func zoom(by factor: CGFloat) {
        guard let image, window != nil, factor > 0, factor.isFinite else { return }
        let size = drawableSize
        let one = oneToOneScale
        let fit = ZoomGeometry.fitScale(imageSize: zoomSize(of: image), viewSize: size)
        let target = min(max(currentScale(image: image, size: size) * factor, fit), max(ZoomSteps.maxScale * one, fit))
        let level: ZoomLevel = target <= fit * 1.0001 ? .fit : .scale(target / one)
        guard level != zoom else { return }
        change(to: level, image: image)
        render()
        onViewChange?(viewState)
    }

    /// The zoom and the picture point at the middle of the view, as drawn: a center the edges clamped is reported
    /// where it really is.
    public var viewState: ViewState {
        guard let image, window != nil, case .zoomed(let s, let center) = camera else {
            return ViewState(level: camera.zoom, center: camera.center)
        }
        let size = drawableSize
        let rect = ZoomGeometry.rect(imageSize: zoomSize(of: image), viewSize: size, scale: s * oneToOneScale, center: center)
        return ViewState(level: .scale(s), center: ZoomGeometry.center(of: rect, viewSize: size))
    }

    /// Shows `state` (V-09), as a linked canvas follows the other one. The center is clamped by the edges when drawn.
    public func apply(_ state: ViewState) {
        guard state != viewState else { return }
        switch state.level {
        case .fit: camera = .fit()
        case .scale(let s): camera = .zoomed(scale: s, center: state.center)
        }
        window?.invalidateCursorRects(for: self)
        render()
    }

    /// Moves the picture by `delta` points (the way the content moves), stopping at the image edges.
    public func pan(byPoints delta: CGPoint) {
        let scale = window?.backingScaleFactor ?? 1
        pan(byPixels: CGPoint(x: delta.x * scale, y: delta.y * scale))
    }

    private func pan(byPixels delta: CGPoint) {
        guard let image, window != nil, case .zoomed(let s, let center) = camera else { return }
        let size = drawableSize
        let nextCenter = ZoomGeometry.panned(center: center, by: delta, imageSize: zoomSize(of: image), viewSize: size,
                                             scale: s * oneToOneScale)
        camera = .zoomed(scale: s, center: nextCenter)
        render()
        onViewChange?(viewState)
    }

    /// `⌥`-arrows: the view moves a quarter of its size over the photo, or a whole view with `page`.
    public func pan(_ direction: PanDirection, page: Bool = false) {
        let size = drawableSize
        let fraction: CGFloat = page ? 1 : 0.25
        // Looking left means the picture moves right.
        let (dx, dy): (CGFloat, CGFloat) = switch direction {
        case .left: (size.width * fraction, 0)
        case .right: (-size.width * fraction, 0)
        case .up: (0, size.height * fraction)
        case .down: (0, -size.height * fraction)
        }
        pan(byPixels: CGPoint(x: dx, y: dy))
    }

    /// Drawable pixels per image pixel at 1:1 on the display the window is on. The display-mode queries cost several
    /// milliseconds each and a zoom asks 3 to 5 times, so the answer is kept until the screen or its mode changes (P-05).
    private var oneToOneScale: CGFloat {
        if let cachedOneToOne { return cachedOneToOne }
        guard let screen = window?.screen ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let mode = CGDisplayCopyDisplayMode(number)
        else { return 1 }
        let scale = ZoomGeometry.oneToOneScale(modePixelWidth: mode.pixelWidth, nativePixelWidth: Self.nativePixelWidth(of: number) ?? mode.pixelWidth)
        cachedOneToOne = scale
        return scale
    }

    /// Forgets the kept 1:1 scale. Runs when the window changes screen and when the display configuration changes.
    @objc private func displayChanged(_ note: Notification) {
        cachedOneToOne = nil
        render()
    }

    /// The panel's own pixel width: the display's mode flagged native (`kDisplayModeNativeFlag`).
    private static func nativePixelWidth(of display: CGDirectDisplayID) -> Int? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
        return modes.first { $0.ioFlags & 0x0200_0000 != 0 }?.pixelWidth
    }

    /// The size of the picture area in pixels (not points): what a screen-size frame is decoded for (P-03).
    public var drawablePixelSize: CGSize { drawableSize }

    private var drawableSize: CGSize {
        let scale = window?.backingScaleFactor ?? 1
        return CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    }

    /// The pointer in drawable pixels, top-left origin; nil when it is outside the view.
    private func pointerInPixels() -> CGPoint? {
        guard let window else { return nil }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(p) else { return nil }
        let scale = window.backingScaleFactor
        return CGPoint(x: p.x * scale, y: (bounds.height - p.y) * scale)
    }

    private func currentRect(image: PreparedImage, size: CGSize) -> CGRect {
        let imageSize = zoomSize(of: image)
        return switch camera {
        case .fit: FitGeometry.fitRect(imageSize: imageSize, viewSize: size)
        case .zoomed(let s, let center):
            ZoomGeometry.rect(imageSize: imageSize, viewSize: size, scale: s * oneToOneScale, center: center)
        }
    }

    private func publishZoom(rect: CGRect?) {
        var info: ZoomInfo?
        if let image, let rect, image.displaySize.width > 0, displayed.sizeFactor > 0 {
            let percent = Int((rect.width / zoomSize(of: image).width / oneToOneScale * 100).rounded())
            info = ZoomInfo(level: zoom, percent: percent)
        }
        guard info != lastInfo else { return }
        lastInfo = info
        onZoomChange?(info)
    }

    public override func layout() {
        super.layout()
        renderIfResized()
    }

    /// SwiftUI lays the view out again after almost every state change, with the same size. A frame drawn then
    /// would only queue a second present of the same picture in front of the real frame (P-03): the next
    /// navigation's frame waited two refreshes behind them.
    private func renderIfResized() {
        let scale = window?.backingScaleFactor ?? 1
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size != lastDrawableSize || metalLayer.contentsScale != scale else { return }
        render()
    }

    /// Fullscreen transitions and window zooming resize the view without a live resize, and `layout()` can run
    /// before the final size is known; render at every size change so the last frame is never a stretched one.
    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        renderIfResized()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        render()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        cachedOneToOne = nil
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(displayChanged), name: NSWindow.didChangeScreenNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        } else {
            pendingTransactionPresents = 0
        }
        window?.makeFirstResponder(self)
        let attached = window != nil
        OxysLog.canvas.debug("viewDidMoveToWindow attached=\(attached, privacy: .public) hasImage=\(self.image != nil, privacy: .public)")
        render()
        // A view that SwiftUI adds while the screen changes (Compare's panes, the first time) can be drawn before its
        // layer is in the tree; that frame never reaches the screen and a later layout of the same size would not
        // draw again. One more frame after the attach covers it.
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil, image != nil else { return }
            render()
        }
    }

    // MARK: pointer and keys

    /// Two-finger scroll pans when zoomed in, or steps photos at Fit; with `⌥` it zooms about the pointer.
    public override func scrollWheel(with event: NSEvent) {
        let precise = event.hasPreciseScrollingDeltas
        let unit: CGFloat = precise ? 1 : 10
        if event.modifierFlags.contains(.option) {
            let dy = event.scrollingDeltaY * unit
            if dy != 0 { zoom(by: exp(dy * 0.01)) }
        } else if zoom != .fit {
            gestureRouter.resetSwipe()
            pan(byPoints: CGPoint(x: event.scrollingDeltaX * unit, y: event.scrollingDeltaY * unit))
        } else if let onSwipe, let step = gestureRouter.handleScrollWheel(event) {
            onSwipe(step)
        }
    }

    public override func magnify(with event: NSEvent) {
        if zoom == .fit, let onPinchToGrid {
            if gestureRouter.handlePinchIn(event) {
                onPinchToGrid()
                return
            }
        } else {
            gestureRouter.resetPinch()
        }
        zoom(by: 1 + event.magnification)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onClick?()
        endLongPress()
        if event.clickCount == 2 {
            endDrag()
            setZoom(zoom == .fit ? .actual : .fit, token: Perf.begin(.zoom))
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let actions = dragTracker.mouseDown(
            isFit: zoom == .fit,
            canDragFile: image != nil && onBeginFileDrag != nil,
            spaceHeld: spaceHeld,
            at: point
        )
        apply(actions)
        if event.clickCount == 1, zoom == .fit, !spaceHeld, acceptsLongPress?() == true {
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, case .pending = self.longPressState else { return }
                self.dragTracker.cancelFileDrag()
                self.longPressState = .active
                self.onLongPressBegan?()
            }
            longPressState = .pending(task)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        if case .active = longPressState { return }
        let point = convert(event.locationInWindow, from: nil)
        let actions = dragTracker.mouseDragged(to: point, delta: CGPoint(x: event.deltaX, y: event.deltaY))
        if !actions.isEmpty {
            endLongPress()
        }
        apply(actions, event: event)
    }

    public override func mouseUp(with event: NSEvent) {
        endLongPress()
        endDrag()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        endLongPress()
        endDrag()
        onClick?()
        return onContextMenu?()
    }

    private func endDrag() {
        apply(dragTracker.end())
    }

    private func apply(_ actions: [LoupeDragTracker.Action], event: NSEvent? = nil) {
        for action in actions {
            switch action {
            case .pushClosedHand:
                NSCursor.closedHand.push()
            case .popCursor:
                NSCursor.pop()
            case .pan(let delta):
                pan(byPoints: delta)
            case .beginFileDrag:
                guard let event, onBeginFileDrag?(event, self) == true else {
                    dragTracker.cancelFileDrag()
                    continue
                }
            }
        }
    }

    public override func resetCursorRects() {
        if zoom != .fit || spaceHeld { addCursorRect(bounds, cursor: .openHand) }
    }

    /// Holding Space shows the hand: Space and drag pans (a drag always does once zoomed in; Space says so).
    /// Every other key goes on to the responder chain as before.
    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { if !event.isARepeat { spaceHeld = true } } else { super.keyDown(with: event) }
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false } else { super.keyUp(with: event) }
    }

    public override func resignFirstResponder() -> Bool {
        spaceHeld = false
        endLongPress()
        endDrag()
        return super.resignFirstResponder()
    }

    // MARK: drawing

    private enum AnalysisState { case idle, running }
    private var analysisState: AnalysisState = .idle

    /// With `deferAnalysis`, a picture that has no mask yet is drawn bare, and the analysis runs in a command buffer
    /// of its own that redraws when it is done: the photo is on screen as fast as it is without overlays, and the
    /// overlay follows. Without it (turning an overlay on), the analysis shares the frame's buffer.
    private func render(deferAnalysis: Bool = false) {
        guard let gpu, window != nil else { return }
        let deferAnalysis = deferAnalysis || analysisState == .running
        let scale = window?.backingScaleFactor ?? 1
        let pixelSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard pixelSize.width >= 1, pixelSize.height >= 1 else { return }

        let layer = metalLayer
        layer.contentsScale = scale
        if layer.drawableSize != pixelSize { layer.drawableSize = pixelSize }
        layer.contentsGravity = .topLeft
        layer.colorspace = image?.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        // During a live resize the new frame must reach the screen in the same transaction as the layout.
        // The same goes for any resize (fullscreen, zoom): present with the layout, never a frame later.
        // Keep transaction presentation active until in-flight transaction drawables complete, so flipping
        // `presentsWithTransaction` back to false mid-transaction cannot wedge `CAMetalLayer`.
        let resized = layer.drawableSize != lastDrawableSize
        lastDrawableSize = layer.drawableSize
        let useTransaction = inLiveResize || resized || pendingTransactionPresents > 0
        layer.presentsWithTransaction = useTransaction

        guard let drawable = layer.nextDrawable() else {
            OxysLog.canvas.error("render failed: nextDrawable returned nil size=\(Int(pixelSize.width), privacy: .public)x\(Int(pixelSize.height), privacy: .public)")
            return
        }
        guard let buffer = gpu.queue.makeCommandBuffer() else {
            OxysLog.canvas.error("render failed: makeCommandBuffer returned nil")
            return
        }
        // The analysis is a compute pass, so it is encoded before the render pass and shares its command buffer:
        // turning peaking on costs no more than one frame.
        let peakingPass = image.map { self.peakingPass(for: $0, gpu: gpu, buffer: buffer, deferAnalysis: deferAnalysis) } ?? .none
        let clippingPass = image.map { self.clippingPass(for: $0, gpu: gpu, buffer: buffer, deferAnalysis: deferAnalysis) } ?? .none
        var needsDeferredAnalysis = false
        if case .deferred = peakingPass { needsDeferredAnalysis = true }
        if case .deferred = clippingPass { needsDeferredAnalysis = true }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Self.canvasGray, green: Self.canvasGray,
                                                            blue: Self.canvasGray, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            OxysLog.canvas.error("render failed: makeRenderCommandEncoder returned nil")
            return
        }
        if let image {
            let level = ZoomGeometry.normalized(zoom, imageSize: zoomSize(of: image), viewSize: pixelSize, oneToOne: oneToOneScale)
            if level != zoom {
                switch level {
                case .fit: camera = .fit()
                case .scale(let s): camera = .zoomed(scale: s, center: CGPoint(x: 0.5, y: 0.5))
                }
                window?.invalidateCursorRects(for: self)
            }
            let rect = currentRect(image: image, size: pixelSize)
            publishZoom(rect: rect)
            var quad = Quad(rect: rect, in: pixelSize, map: OrientationMap(image.orientation))
            encoder.setRenderPipelineState(gpu.pipeline)
            encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
            encoder.setFragmentTexture(image.texture, index: 0)
            let crisp = zoom != .fit && rect.width >= image.displaySize.width
            encoder.setFragmentSamplerState(crisp ? gpu.nearestSampler : gpu.sampler, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            if case .ready(let mask, var params, let passGPU) = peakingPass, Self.paintsOverlays {
                encoder.setRenderPipelineState(passGPU.overlay)
                encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
                encoder.setFragmentTexture(mask.texture, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<PeakParams>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if case .ready(let mask, var params, let passGPU) = clippingPass, Self.paintsOverlays {
                encoder.setRenderPipelineState(passGPU.overlay)
                encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
                encoder.setFragmentTexture(mask.texture, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<ClipParams>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if showFocusPoints, !focusMarks.isEmpty, Self.paintsOverlays, let focusGPU = gpu.focusOverlay {
                let rects = FocusOverlayGeometry.rects(for: focusMarks, imageRect: rect, viewSize: pixelSize, backingScale: scale)
                focusGPU.draw(rects: rects, in: pixelSize, encoder: encoder)
            }
        }
        encoder.endEncoding()
        if image == nil { publishZoom(rect: nil) }

        let token = pendingToken
        pendingToken = nil
        let hadImage = image != nil
        if useTransaction {
            pendingTransactionPresents += 1
        }
        OxysLog.canvas.debug("render size=\(Int(pixelSize.width), privacy: .public)x\(Int(pixelSize.height), privacy: .public) hasImage=\(hadImage, privacy: .public) resized=\(resized, privacy: .public) transaction=\(useTransaction, privacy: .public) deferred=\(needsDeferredAnalysis, privacy: .public)")
        // Presented handlers run off the main thread; the token is a value and Perf.end is thread-safe.
        drawable.addPresentedHandler { [weak self] _ in
            if let token { Perf.end(token) }
            OxysLog.canvas.debug("presentedHandler completed hasImage=\(hadImage, privacy: .public)")
            if useTransaction {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pendingTransactionPresents > 0 else { return }
                    self.pendingTransactionPresents -= 1
                }
            }
        }
        if useTransaction {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
        if needsDeferredAnalysis, let image, analysisState == .idle { analyzeThenRedraw(image, gpu: gpu) }
    }

    /// Runs the overlay analysis for `image` behind the frame already presented, then draws again.
    private func analyzeThenRedraw(_ image: PreparedImage, gpu: LoupeGPU) {
        guard let buffer = gpu.queue.makeCommandBuffer() else { return }
        analysisState = .running
        _ = peakingPass(for: image, gpu: gpu, buffer: buffer, deferAnalysis: false)
        _ = clippingPass(for: image, gpu: gpu, buffer: buffer, deferAnalysis: false)
        buffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.analysisState = .idle
                // If a newer picture arrived meanwhile, it was drawn bare and its analysis starts now.
                self.render(deferAnalysis: self.image?.texture !== image.texture)
            }
        }
        buffer.commit()
    }
}

/// Must match `Quad` in the shader: the image's rect in clip space and where each corner reads from.
struct Quad {
    var rect: SIMD4<Float>
    var uv0: SIMD2<Float>
    var uv1: SIMD2<Float>
    var uv2: SIMD2<Float>
    var uv3: SIMD2<Float>

    /// `rect` is in pixels with a top-left origin; `size` is the drawable's size in pixels.
    init(rect: CGRect, in size: CGSize, map: OrientationMap) {
        func clipX(_ x: CGFloat) -> Float { Float(x / size.width * 2 - 1) }
        func clipY(_ y: CGFloat) -> Float { Float(1 - y / size.height * 2) }
        self.rect = SIMD4(clipX(rect.minX), clipY(rect.minY), clipX(rect.maxX), clipY(rect.maxY))
        func uv(_ p: CGPoint) -> SIMD2<Float> { SIMD2(Float(p.x), Float(p.y)) }
        (uv0, uv1, uv2, uv3) = (uv(map.topLeft), uv(map.topRight), uv(map.bottomLeft), uv(map.bottomRight))
    }
}

public extension SwipeTracker.Phase {
    init?(eventPhase: NSEvent.Phase) {
        if eventPhase.contains(.began) || eventPhase.contains(.mayBegin) {
            self = .began
        } else if eventPhase.contains(.changed) {
            self = .changed
        } else if eventPhase.contains(.ended) {
            self = .ended
        } else if eventPhase.contains(.cancelled) {
            self = .cancelled
        } else {
            return nil
        }
    }
}

public extension TrackpadGestureRouter {
    mutating func handleScrollWheel(_ event: NSEvent) -> Int? {
        handleSwipe(
            phase: SwipeTracker.Phase(eventPhase: event.phase),
            dx: event.scrollingDeltaX,
            dy: event.scrollingDeltaY,
            isPrecise: event.hasPreciseScrollingDeltas,
            isMomentum: event.momentumPhase != []
        )
    }

    mutating func handlePinchIn(_ event: NSEvent) -> Bool {
        handlePinchIn(phase: SwipeTracker.Phase(eventPhase: event.phase), magnification: event.magnification)
    }

    mutating func handlePinchOut(_ event: NSEvent) -> Bool {
        handlePinchOut(phase: SwipeTracker.Phase(eventPhase: event.phase), magnification: event.magnification)
    }
}
