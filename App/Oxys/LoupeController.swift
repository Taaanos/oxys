import AppKit
import Canvas
import Commands
import CoreImage
import Diagnostics
import Imaging
import Library
import Metadata
import Observation
import os
import Synchronization

/// Drives Loupe: loads the current photo off the main thread, hands it to the canvas, and routes the
/// navigation commands (from the command table, M-05) through the image pipeline (M-04).
@MainActor @Observable
final class LoupeController {
    struct PixelSize: Equatable, Sendable {
        let width: Int
        let height: Int
        var longEdge: Int { max(width, height) }
    }

    /// What Loupe currently presents on screen. Updated atomically with the canvas frame so the info strip,
    /// truth badge, histogram, stand-in flags, failure state and lens correction can never disagree.
    enum PresentedContent {
        case empty
        /// Disk thumbnail standing in while the preview loads.
        case thumbnail(photo: Photo, developing: Bool = false)
        /// Screen-size frame (P-03) standing in while the full preview loads.
        case screenSize(photo: Photo, pixels: PixelSize, histogram: Histogram?, developing: Bool = false)
        /// Full embedded preview (or non-RAW original).
        case preview(photo: Photo, pixels: PixelSize, histogram: Histogram?, developing: Bool = false)
        /// Developed RAW (V-02) with its lens correction outcome (V-19).
        case raw(photo: Photo, pixels: PixelSize, histogram: Histogram?, lensCorrection: LensCorrection)
        /// Video clip shown poster-first with playback controls (B-33).
        case video(photo: Photo)
        /// Preview could not be loaded.
        case failed(photo: Photo, message: String)

        var photo: Photo? {
            switch self {
            case .empty: nil
            case .thumbnail(let p, _), .screenSize(let p, _, _, _), .preview(let p, _, _, _),
                 .raw(let p, _, _, _), .video(let p), .failed(let p, _): p
            }
        }

        var pixels: PixelSize? {
            switch self {
            case .empty, .thumbnail, .video, .failed: nil
            case .screenSize(_, let px, _, _), .preview(_, let px, _, _), .raw(_, let px, _, _): px
            }
        }

        var failure: String? {
            if case .failed(_, let message) = self { return message }
            return nil
        }

        var histogram: Histogram? {
            switch self {
            case .empty, .thumbnail, .video, .failed: nil
            case .screenSize(_, _, let h, _), .preview(_, _, let h, _), .raw(_, _, let h, _): h
            }
        }

        var developState: DevelopState {
            switch self {
            case .raw: .raw
            case .thumbnail(_, true), .screenSize(_, _, _, true), .preview(_, _, _, true): .developing
            case .empty, .thumbnail(_, false), .screenSize(_, _, _, false), .preview(_, _, _, false), .video, .failed: .preview
            }
        }

        var lensCorrection: LensCorrection? {
            if case .raw(_, _, _, let lc) = self { return lc }
            return nil
        }

        var isStandIn: Bool {
            switch self {
            case .thumbnail, .screenSize: true
            case .empty, .preview, .raw, .video, .failed: false
            }
        }

        var isScreenSize: Bool {
            if case .screenSize = self { return true }
            return false
        }

        var isVideo: Bool {
            if case .video = self { return true }
            return false
        }

        mutating func setDeveloping(_ developing: Bool) {
            switch self {
            case .thumbnail(let p, _): self = .thumbnail(photo: p, developing: developing)
            case .screenSize(let p, let px, let h, _): self = .screenSize(photo: p, pixels: px, histogram: h, developing: developing)
            case .preview(let p, let px, let h, _): self = .preview(photo: p, pixels: px, histogram: h, developing: developing)
            case .empty, .raw, .video, .failed: break
            }
        }
    }

    private(set) var presented: PresentedContent = .empty
    let video = LoupeVideoController()
    let livePhoto = LoupeLivePhotoController()
    static var livePhotoAutoplay: Bool { LivePhotoSettings.autoplayInLoupe }

    /// The photo on screen and the error (if any) that replaced its image. Updated together with the frame,
    /// so the info strip never describes a different photo than the one shown.
    var shown: Photo? { presented.photo }
    var shownPixels: PixelSize? { presented.pixels }
    var failure: String? { presented.failure }
    /// Zoom level of the frame on screen, for the info strip; nil when there is no frame.
    private(set) var zoomInfo: ZoomInfo?

    /// EXIF of the photo on screen (M-16), formatted; nil while it is being read and for a file without any.
    private(set) var exif: ExifInfo?
    @ObservationIgnored private var exifLoaded = false
    @ObservationIgnored var compareExifLoaded: () -> Bool = { false }
    /// How much sits on the image (M-18): `I` steps through the levels. The histogram is not a level; `⇧I` owns it. Remembered across launches.
    enum InfoLevel: Int, CaseIterable, Comparable {
        case off, name, exif
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        var next: Self { Self(rawValue: rawValue + 1) ?? .off }
        var title: String {
            switch self {
            case .off: "Off"
            case .name: "Filename"
            case .exif: "EXIF"
            }
        }
        var spoken: String {
            switch self {
            case .off: "Info off"
            case .name: "Filename and rating"
            case .exif: "Filename, rating, and EXIF"
            }
        }
    }
    private(set) var infoLevel = InfoLevel(rawValue: UserDefaults.standard.object(forKey: "infoLevel") as? Int ?? 1) ?? .exif {
        didSet { UserDefaults.standard.set(infoLevel.rawValue, forKey: "infoLevel") }
    }
    var showExif: Bool { infoLevel >= .exif }
    var showInfoStrip: Bool { infoLevel != .off }

    func cycleInfo() {
        infoLevel = infoLevel.next
        announce(infoLevel.spoken)
    }

    func setInfoLevel(_ level: InfoLevel) {
        infoLevel = level
        announce(level.spoken)
    }

    /// `⇧I`, independent of the level: `I` never shows or hides it.
    func toggleHistogram() { showHistogram.toggle() }
    /// Label of the focused value, set by `↑`/`↓` or a click; `⌘C` copies it.
    var focusedExifField: String?
    /// Histogram of the frame on screen (M-17); nil while a stand-in or no frame is shown.
    var histogram: Histogram? { presented.histogram }
    /// Whether the histogram is on the image; remembered across launches. The inspector reuses the same view.
    var showHistogram = UserDefaults.standard.object(forKey: "showHistogram") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showHistogram, forKey: "showHistogram") }
    }
    @ObservationIgnored private let exifCache = ExifCache()

    /// Sticky zoom (M-15): zoom and spot carry over to the next photo. On by default; `⌥Z` toggles it.
    var stickyZoom = UserDefaults.standard.object(forKey: "stickyZoom") as? Bool ?? true {
        didSet {
            canvas?.stickyZoom = stickyZoom
            UserDefaults.standard.set(stickyZoom, forKey: "stickyZoom")
        }
    }
    /// Longer side of the last full preview, to size a thumbnail stand-in's zoom (see `LoupeView.show`).
    @ObservationIgnored private var lastPreviewLongSide: CGFloat?

    /// What the canvas shows of the photo on screen (V-02): its embedded preview, a decode of the RAW under way
    /// (the preview stays up), or the developed RAW.
    enum DevelopState: Equatable { case preview, developing, raw }

    /// The truth badge (V-05) for the photo on screen; nil until a picture and its zoom are known.
    var truthBadge: TruthBadge? {
        guard let zoom = zoomInfo else { return nil }
        let (pixels, source): (PixelSize, TruthBadge.Source)
        switch presented {
        case .empty, .thumbnail, .video, .failed:
            return nil
        case .screenSize(_, let px, _, _):
            (pixels, source) = (px, .loadingFullSize)
        case .preview(let p, let px, _, let developing):
            let s: TruthBadge.Source = !p.showsRaw ? (p.isPair ? .cameraJPEG : .file) : developing ? .developing : .preview
            (pixels, source) = (px, s)
        case .raw(_, let px, _, _):
            (pixels, source) = (px, .raw)
        }
        return TruthBadge.make(source: source, percent: zoom.percent, isFit: zoom.level.isFit, longEdge: pixels.longEdge,
                               sensorLongEdge: RawPolicy.longEdge(ofDimensions: exif?.dimensions))
    }
    var developState: DevelopState { presented.developState }
    /// V-19: what the decoder did about the lens for the RAW on screen; non-nil only when `presented` is `.raw`.
    var shownLensCorrection: LensCorrection? { presented.lensCorrection }

    // MARK: focus peaking (V-06)

    /// The overlay is on. Not remembered across launches; the mode, color and sensitivity are (Settings → Peaking).
    private(set) var peakingOn = false
    private(set) var peakingMode = PeakingSettings.mode
    /// A thumbnail or screen-size frame stands in for the preview: peaking waits for the real frame.
    var showingStandIn: Bool { presented.isStandIn }
    /// The stand-in is a screen-size frame of the photo (P-03), not a disk thumbnail.
    var showingScreenSize: Bool { presented.isScreenSize }

    /// What the label over the canvas says: the mode, and which pixels were analyzed. Nil when nothing is painted.
    struct PeakingLabel: Equatable {
        let mode: PeakingMode
        let source: String
        var text: String { "Peaking: \(mode.title) · \(source)" }
        var spoken: String { "Focus peaking, \(mode.title), on the \(source.lowercased())" }
    }
    var peakingLabel: PeakingLabel? {
        guard !showingStandIn, !presented.isVideo, failure == nil, let photo = shown else { return nil }
        return peakingLabel(for: photo, developed: developState == .raw)
    }

    /// The label for any photo on screen; Compare's panes call it with their own state (V-09).
    func peakingLabel(for photo: Photo, developed: Bool) -> PeakingLabel? {
        guard peakingOn else { return nil }
        return PeakingLabel(mode: peakingMode, source: sourceName(of: photo, developed: developed))
    }

    private func sourceName(of photo: Photo, developed: Bool) -> String {
        !photo.showsRaw ? (photo.isPair ? "Camera JPEG" : "File") : developed ? "RAW" : "Preview"
    }

    /// `F`: the overlay on or off. A held `F` calls this again on release.
    func togglePeaking() {
        guard canPeak else { return }
        let token = Perf.begin(.peaking)
        peakingOn.toggle()
        if peakingOn { livePhoto.cancelPlayback() }
        paint(token: token) { $0.setPeaking(peakingOn ? PeakingSettings.style : nil, token: $1) }
        announce(peakingOn ? "Focus peaking on, \(peakingMode.title)" : "Focus peaking off")
    }

    /// `⇧F`: Edges and Fine detail, and the overlay on if it was off, so the change is visible.
    func switchPeakingMode() {
        setPeakingMode(peakingMode.other)
    }

    /// Selects a peaking mode explicitly (View > Peaking Mode submenu) and turns peaking on if off.
    func setPeakingMode(_ mode: PeakingMode) {
        guard canPeak else { return }
        let token = Perf.begin(.peaking)
        peakingMode = mode
        PeakingSettings.setMode(mode)
        peakingOn = true
        livePhoto.cancelPlayback()
        paint(token: token) { $0.setPeaking(PeakingSettings.style, token: $1) }
        announce("Focus peaking on, \(mode.title)")
    }

    private var canPeak: Bool { inCompare || (isActive && canvas?.window != nil && shown != nil && !presented.isVideo && failure == nil) }

    // MARK: AF points

    /// Whether the on-canvas AF-point overlay is on. Session-only, like peaking and clipping.
    private(set) var focusPointsOn = false

    static func focusMarks(from exif: ExifInfo?) -> [FocusMark] {
        (exif?.maker?.uprightAFPoints ?? []).map { point in
            FocusMark(center: CGPoint(x: point.x, y: point.y),
                      size: point.area.map { CGSize(width: $0.width, height: $0.height) })
        }
    }

    /// `P`: AF points on or off. A held `P` calls this again on release.
    func toggleFocusPoints(isReleaseHold: Bool = false) {
        guard canPeak else { return }
        let token = Perf.begin(.focusPoints)
        focusPointsOn.toggle()
        if focusPointsOn { livePhoto.cancelPlayback() }
        paint(token: token) { $0.setShowFocusPoints(focusPointsOn, token: $1) }
        let compare = compareCanvases()
        let hasMarks = compare.isEmpty ? !(canvas?.focusMarks.isEmpty ?? true) : compare.contains { !$0.focusMarks.isEmpty }
        if focusPointsOn {
            let exifReady = compare.isEmpty ? exifLoaded : compareExifLoaded()
            if !isReleaseHold, exifReady, !hasMarks {
                HUD.shared.show("No AF data")
                announce("AF points on, no AF data for this photo")
            } else {
                announce("AF points on")
            }
        } else {
            announce("AF points off")
        }
    }

    // MARK: Compare's panes (V-09)

    /// The canvases of Compare's two panes while Compare is up; empty otherwise. Overlays are painted on these
    /// instead of Loupe's canvas, so `F`, `H` and `S` apply to both panes.
    @ObservationIgnored var compareCanvases: () -> [LoupeView] = { [] }
    private var inCompare: Bool { compareCanvases().contains { $0.window != nil } }

    /// Runs `body` on every canvas the overlays show on. The signpost token ends with the first one's frame.
    private func paint(token: Perf.Token? = nil, _ body: (LoupeView, Perf.Token?) -> Void) {
        var token = token
        let compare = compareCanvases()
        for view in compare.isEmpty ? (canvas.map { [$0] } ?? []) : compare {
            body(view, token)
            token = nil
        }
        if let token { Perf.end(token) }
    }

    /// Puts the overlays that are on onto a canvas that was just made or changed.
    func applyOverlays(to canvas: LoupeView) {
        canvas.setPeaking(peakingOn ? PeakingSettings.style : nil)
        canvas.setClipping(clippingStyle)
        canvas.setShowFocusPoints(focusPointsOn)
    }

    /// Settings changed (color, sensitivity, or the mode in the Peaking pane): the canvas redraws with them.
    private func applyPeakingSettings() {
        let mode = PeakingSettings.mode
        if mode != peakingMode { peakingMode = mode }
        paint { view, _ in view.setPeaking(peakingOn ? PeakingSettings.style : nil) }
    }
    // MARK: clipping (V-07)

    /// `H` and `S`. Not remembered across launches; the thresholds are (`ClippingSettings`).
    private(set) var highlightsOn = false
    private(set) var shadowsOn = false
    /// The `⌥H` popover is open.
    var showClippingPopover = false
    /// The clipped share of the whole frame, for the picture on screen; nil until the analysis is back.
    private(set) var clippingStats: ClippingStats?

    struct ClippingLabel: Equatable {
        struct Row: Equatable { let title: String, value: String, symbol: String }
        let rows: [Row]
        let source: String
        var spoken: String {
            "Clipping, " + rows.map { "\($0.title) \($0.value)" }.joined(separator: ", ") + ", on the \(source.lowercased())"
        }
    }
    /// The readout: one row per overlay that is on. Nil when nothing is painted or the numbers are not back yet.
    var clippingLabel: ClippingLabel? {
        guard !showingStandIn, !presented.isVideo, failure == nil, let photo = shown else { return nil }
        return clippingLabel(for: photo, developed: developState == .raw, stats: clippingStats)
    }

    /// The readout for any photo on screen; Compare's panes call it with their own state and numbers (V-09).
    func clippingLabel(for photo: Photo, developed: Bool, stats: ClippingStats?) -> ClippingLabel? {
        guard highlightsOn || shadowsOn, let stats else { return nil }
        let source = sourceName(of: photo, developed: developed)
        var rows: [ClippingLabel.Row] = []
        if highlightsOn { rows.append(.init(title: "Highlights", value: stats.highlightText, symbol: "sun.max.fill")) }
        if shadowsOn { rows.append(.init(title: "Shadows", value: stats.shadowText, symbol: "moon.fill")) }
        return ClippingLabel(rows: rows, source: source)
    }

    /// `H`: highlight clipping on or off. A held `H` calls this again on release.
    func toggleHighlights() {
        guard canClip else { return }
        let token = Perf.begin(.clipping)
        highlightsOn.toggle()
        if highlightsOn { livePhoto.cancelPlayback() }
        applyClipping(token: token)
        announce(clippingPhrase("Highlight clipping", on: highlightsOn, stats: clippingStats?.highlightText))
    }

    /// `S`: shadow clipping on or off. A held `S` calls this again on release.
    func toggleShadows() {
        guard canClip else { return }
        let token = Perf.begin(.clipping)
        shadowsOn.toggle()
        if shadowsOn { livePhoto.cancelPlayback() }
        applyClipping(token: token)
        announce(clippingPhrase("Shadow clipping", on: shadowsOn, stats: clippingStats?.shadowText))
    }

    func toggleClippingPopover() {
        guard isActive || inCompare else { return }
        showClippingPopover.toggle()
    }

    private func clippingPhrase(_ name: String, on: Bool, stats: String?) -> String {
        on ? "\(name) on" + (stats.map { ", \($0) of the frame" } ?? "") : "\(name) off"
    }

    private var canClip: Bool { inCompare || (isActive && canvas?.window != nil && shown != nil && !presented.isVideo && failure == nil) }

    private var clippingStyle: ClippingStyle? {
        var marks: ClippingMarks = []
        if highlightsOn { marks.insert(.highlights) }
        if shadowsOn { marks.insert(.shadows) }
        return marks.isEmpty ? nil : ClippingStyle(marks: marks, thresholds: ClippingSettings.thresholds, pattern: ClippingSettings.pattern)
    }

    private func applyClipping(token: Perf.Token? = nil) {
        if clippingStyle == nil { clippingStats = nil }
        paint(token: token) { $0.setClipping(clippingStyle, token: $1) }
    }

    /// Settings changed (thresholds, stripes): the canvas redraws, and the numbers come back for the new thresholds.
    private func applyClippingSettings() {
        guard highlightsOn || shadowsOn else { return }
        paint { view, _ in view.setClipping(clippingStyle) }
    }

    private struct InflightDevelop {
        let url: URL
        let task: Task<Void, Never>
    }

    /// Photos the user switched to RAW with `R`. A photo comes back as RAW while its decode is still in the
    /// cache (V-02/Q1); one that was evicted comes back as the preview.
    @ObservationIgnored private var rawWanted: Set<URL> = []
    @ObservationIgnored private var inflightDevelop: InflightDevelop?
    /// The neighbors developing in the background (V-03, Always mode). Runs only once the photo on screen is done.
    @ObservationIgnored private var neighborTask: Task<Void, Never>?
    @ObservationIgnored private var rawNeighbors: [Photo] = []
    /// `⇧R` (V-03): this session develops every RAW. Not saved; a new launch returns to the setting.
    private(set) var sessionAlways = false
    /// In Always mode, photos the user sent back to the preview with `R`; they stay there until `R` again.
    @ObservationIgnored private var previewHeld: Set<URL> = []
    /// The General setting (V-03) and the mode in force, which `⇧R` can lift to Always.
    var rawSetting: RawMode {
        UserDefaults.standard.string(forKey: "rawMode").flatMap(RawMode.init(rawValue:)) ?? .default
    }
    var rawMode: RawMode { RawPolicy.effective(setting: rawSetting, sessionAlways: sessionAlways) }
    private var autoRawAtActual: Bool { UserDefaults.standard.object(forKey: "rawAutoActual") as? Bool ?? true }
    /// Settings → RAW (V-19): the decoder corrects the lens where it can. Off by default. Read when a develop is asked
    /// for, and handed to the loader, so one develop never sees two values.
    static var lensCorrection: Bool { UserDefaults.standard.bool(forKey: "rawLensCorrection") }
    /// The value the cached RAWs were developed with; a change drops them (`applyLensCorrection`).
    @ObservationIgnored private var lensCorrectionInUse = LoupeController.lensCorrection
    /// Set by the app: Compare develops its panes again when the setting changes.
    @ObservationIgnored var onLensCorrectionChange: () -> Void = {}
    /// Developed RAWs, preview frames, and overlays share one app-wide byte budget (P-04, B-26).
    @ObservationIgnored private let cache: SharedImageCache
    var memory: MemoryBudget { cache.memory }
    var rawCache: RawFrameCache<LoupeFrame> { cache.rawCache }
    var pipeline: FramePipeline<LoupeFrame> { cache.pipeline }
    private var screenRequest: ScreenFrameRequest { cache.screenRequest }
    private var thumbnails: DiskThumbnailCache { cache.thumbnails }

    /// Counts the cull keys that took effect. The rating glyphs bounce when it changes, so the cue sits where the
    /// rating is already drawn and nothing covers the photo.
    private(set) var cullPulse = 0
    /// `⌥I`: show the decision (stars, label, reject): in the info strip, or in the bottom-left corner when the strip is off or hidden by focus mode (V-24). On at first launch.
    private(set) var showDecision = UserDefaults.standard.object(forKey: "showDecision") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showDecision, forKey: "showDecision") }
    }
    /// `⌥P`: show the RAW (truth) badge, in the strip's trailing capsule or in the bottom-right corner. On at first launch.
    private(set) var showTruthBadge = UserDefaults.standard.object(forKey: "showTruthBadge") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showTruthBadge, forKey: "showTruthBadge") }
    }

    func toggleDecision() {
        showDecision.toggle()
        announce(showDecision ? "Decision shown" : "Decision hidden")
    }

    func toggleTruthBadge() {
        showTruthBadge.toggle()
        announce(showTruthBadge ? "RAW badge shown" : "RAW badge hidden")
    }

    /// Loupe's screen builds a new canvas each time it is entered from Grid, and its load task can run before
    /// that (the load then drew on the old canvas or none). Whenever the canvas changes, load the last
    /// request again so the new one is never blank; the frame is usually cached, so this is instant.
    @ObservationIgnored weak var canvas: LoupeView? {
        didSet {
            canvas?.onZoomChange = { [weak self] info in
                self?.zoomInfo = info
                self?.sayZoom(info)
                self?.livePhoto.zoomChanged(isFit: info?.level.isFit ?? true)
                if self?.showingScreenSize == true, info?.level.isFit == false { self?.wantsFullSizeNow = true }
                self?.developAtActualSizeIfNeeded()
            }
            canvas?.stickyZoom = stickyZoom
            canvas?.setPeaking(peakingOn ? PeakingSettings.style : nil)
            canvas?.onClippingStats = { [weak self] in self?.clippingStats = $0 }
            canvas?.setClipping(clippingStyle)
            canvas?.setFocusMarks(Self.focusMarks(from: exif), redraw: false)
            canvas?.setShowFocusPoints(focusPointsOn)
            guard let canvas, canvas !== oldValue, let last = lastRequest else { return }
            Task { await load(last.photo, in: last.folder) }
        }
    }
    @ObservationIgnored private var lastRequest: (photo: Photo, folder: FolderModel)?
    /// Grid's view, which hosts the announcements and the frame tick while Loupe's canvas is not on screen.
    @ObservationIgnored weak var fallbackHost: NSView?
    /// Loupe's screen stays alive behind Grid (a fresh Metal layer on every entry sometimes never reached the
    /// screen), so "has a window" no longer means "is showing". Set by the screen.
    @ObservationIgnored private(set) var isActive = false
    private var host: NSView? {
        if isActive, let canvas, canvas.window != nil { canvas } else { fallbackHost }
    }

    @ObservationIgnored private(set) var isDecodingAllowed = true
    @ObservationIgnored private var restoreTask: Task<Void, Never>?

    /// Loupe came to the front or went behind Grid. Going behind blanks the canvas unless `keepCanvas` holds
    /// the frame for a dissolve back to Grid.
    func setActive(_ active: Bool, keepCanvas: Bool = false) {
        guard active != isActive else { return }
        isActive = active
        OxysLog.loupe.info("setActive active=\(active, privacy: .public)")
        if !active {
            restoreTask?.cancel()
            restoreTask = nil
            stopDeveloping()
            video.clear()
            livePhoto.clear()
            presented = .empty
            setExif(nil, loaded: false, redrawMarks: false)
            if !keepCanvas { canvas?.show(nil) }
        }
    }

    func clearCanvasIfInactive() {
        guard !isActive else { return }
        canvas?.show(nil)
    }

    /// Pre-seeds Loupe with a cached RAW frame or Grid thumbnail and starts the screen-size decode before
    /// SwiftUI's `.task` runs, so the dissolve from Grid never flashes a blank canvas.
    func seedFromGrid(thumbnail: CGImage?, for photo: Photo, in folder: FolderModel) {
        guard !photo.isVideo, isDecodingAllowed, let canvas else { return }
        if !isActive {
            isActive = true
            OxysLog.loupe.info("setActive active=true")
        }
        let target = FrameLoader.key(for: photo)
        let wantsRaw = rawWanted.contains(photo.url) || (rawMode == .always && photo.showsRaw && !previewHeld.contains(photo.url))
        if wantsRaw, rawSetting != .never, let developed = rawCache.cached(target) {
            earlyQuick?.task.cancel()
            presented = .raw(photo: photo,
                             pixels: PixelSize(width: developed.width, height: developed.height),
                             histogram: developed.histogram,
                             lensCorrection: developed.lensCorrection ?? .off)
            updateExif(for: photo, redrawMarks: false)
            canvas.show(developed.image, sameZoom: false)
            lastPreviewLongSide = CGFloat(max(developed.width, developed.height))
            canvas.setAccessibilityLabel("\(photo.name), RAW, \(developed.width) by \(developed.height) pixels")
            return
        }
        _ = quickFrame(for: photo, key: target)
        if let thumbnail, let gpu = LoupeGPU.shared, let prepared = gpu.prepare(thumbnail, orientation: .up) {
            let long = max(prepared.displaySize.width, prepared.displaySize.height)
            let factor = lastPreviewLongSide.map { long > 0 ? $0 / long : 1 } ?? 1
            presented = .thumbnail(photo: photo, developing: isDeveloping(photo))
            updateExif(for: photo, redrawMarks: false)
            canvas.setAccessibilityLabel(photo.name)
            canvas.show(prepared, sameZoom: false, zoomSizeFactor: factor, isStandIn: true)
        }
    }

    func shedDecodedBuffers() {
        OxysLog.loupe.info("shedDecodedBuffers")
        isDecodingAllowed = false
        restoreTask?.cancel()
        restoreTask = nil
        earlyQuick?.task.cancel()
        earlyQuick = nil
        stopDeveloping()
        video.clear()
        livePhoto.clear()
        presented = .empty
        canvas?.show(nil)
        canvas?.releaseIdleMasks()
    }

    func restoreIfNeeded(folder: FolderModel) {
        isDecodingAllowed = true
        OxysLog.loupe.info("restoreIfNeeded active=\(self.isActive, privacy: .public)")
        guard isActive, canvas != nil, let photo = lastRequest?.photo ?? folder.currentPhoto else { return }
        let targetFolder = lastRequest?.folder ?? folder
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            await self?.load(photo, in: targetFolder)
        }
    }

    func releaseIdleMasks() {
        canvas?.releaseIdleMasks()
    }
    @ObservationIgnored private var pendingFrameToken: Perf.Token?

    // MARK: loading

    /// Default memory budget for decoded frames: 2 GB, or a quarter of the RAM on a smaller Mac (G-3). The
    /// `prefetchBudgetMB` default overrides it.
    static var memoryBudget: Int {
        if let mb = UserDefaults.standard.object(forKey: "prefetchBudgetMB") as? Int, mb > 0 { return mb << 20 }
        return automaticBudget
    }

    /// How many developed RAWs stay in memory when Settings is on Automatic.
    static let automaticRawCount = 5

    /// The `rawCacheCount` default when it is above 0, else `automaticRawCount`. The frame budget limits it further.
    static var rawCacheCount: Int {
        if let n = UserDefaults.standard.object(forKey: "rawCacheCount") as? Int, n > 0 { return n }
        return automaticRawCount
    }

    /// What "automatic" means: 2 GB, or a quarter of the RAM when that is less. Settings shows it (M-22).
    static var automaticBudget: Int { min(2 << 30, Int(ProcessInfo.processInfo.physicalMemory / 4)) }

    /// P-03: how long the cursor must stay on a photo with only its screen-size frame up before the full-size frame
    /// loads. A held key moves on before that, so it never pays for a full decode it would throw away.
    static let dwellBeforeFullSize = Duration.milliseconds(100)
    /// Set by a zoom past Fit while a screen-size frame is up: the full-size frame loads at once.
    @ObservationIgnored private var wantsFullSizeNow = false
    @ObservationIgnored private let plan = PrefetchPlan()
    @ObservationIgnored private var lastIndex: Int?
    @ObservationIgnored private var settingsObserver: Any?
    /// P-04: a held key repeats every 33 ms or so, and the prefetch window waits until no key has come for this long.
    static let prefetchHold = Duration.milliseconds(120)
    /// P-04: idle this long after a scrub, the allocator gives its free pages back.
    static let reliefAfter = Duration.milliseconds(500)

    init(cache: SharedImageCache) {
        self.cache = cache
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyRawSetting()
                self?.applyLensCorrection()
                self?.applyPeakingSettings()
                self?.applyClippingSettings()
            }
        }
    }

    /// The setting went to Never (V-03): the session leaves Always and the photo on screen goes back to its preview.
    private func applyRawSetting() {
        guard rawSetting == .never, sessionAlways || developState != .preview || !rawWanted.isEmpty else { return }
        sessionAlways = false
        rawWanted = []
        stopDeveloping()
        switch presented {
        case .raw(let photo, _, _, _):
            if let canvas { showPreviewAgain(of: photo, canvas: canvas) }
        case .thumbnail(_, true), .screenSize(_, _, _, true), .preview(_, _, _, true):
            presented.setDeveloping(false)
        case .empty, .thumbnail(_, false), .screenSize(_, _, _, false), .preview(_, _, _, false), .video, .failed:
            break
        }
    }

    /// The lens correction setting changed (V-19): no developed RAW stays in the cache, and a develop in flight is
    /// dropped. The RAW on screen goes back to its preview and develops again with the new setting; neighbors develop
    /// again on demand. Silent: the inspector row is where the state shows.
    private func applyLensCorrection() {
        let now = Self.lensCorrection
        guard now != lensCorrectionInUse else { return }
        lensCorrectionInUse = now
        let wasRaw = developState == .raw
        let redevelop = isActive && developState != .preview ? shown : nil
        stopDeveloping()
        rawCache.removeAll()
        onLensCorrectionChange()
        guard let photo = redevelop, let canvas, failure == nil else {
            presented.setDeveloping(false)
            return
        }
        if wasRaw {
            showPreviewAgain(of: photo, canvas: canvas, quiet: true) { [weak self] in self?.develop(photo, quiet: true) }
        } else {
            develop(photo, quiet: true)
        }
    }

    /// A new folder: drop per-session Loupe state without clearing shared cache frames for other tabs.
    func reset() {
        lastIndex = nil
        lastPreviewLongSide = nil
        lastRequest = nil
        restoreTask?.cancel()
        restoreTask = nil
        earlyQuick?.task.cancel()
        earlyQuick = nil
        stopDeveloping()
        video.clear()
        livePhoto.clear()
        rawWanted = []
        previewHeld = []
        rawNeighbors = []
        presented.setDeveloping(false)
        canvas?.resetZoom()
    }

    /// P-03: the screen-size frame of `photo`, started once per photo. A key press starts it before SwiftUI has
    /// updated the window (`navigate`), so the decode runs beside that work on the main thread; `load` finds it here.
    /// Nil when the photo is cached or has no screen-size form.
    private func quickFrame(for photo: Photo, key: FrameKey) -> Task<LoupeFrame?, Never> {
        if let early = earlyQuick, early.key == key { return early.task }
        if let canvas {
            let drawable = canvas.drawablePixelSize
            screenRequest.edge = Int(max(drawable.width, drawable.height))
            screenRequest.histogram = showHistogram
        }
        let pipeline = pipeline
        LoupeGPU.shared?.wake()
        let task = Task.detached(priority: .high) { await pipeline.quickFrame(for: key) }
        earlyQuick = (key, task)
        return task
    }
    @ObservationIgnored private var earlyQuick: (key: FrameKey, task: Task<LoupeFrame?, Never>)?

    /// Clears the frame on screen when no photo is selected (for example when a filter matches nothing).
    private func clearPresented() {
        lastRequest = nil
        lastIndex = nil
        rawNeighbors = []
        restoreTask?.cancel()
        restoreTask = nil
        earlyQuick?.task.cancel()
        earlyQuick = nil
        stopDeveloping()
        video.clear()
        livePhoto.clear()
        presented = .empty
        zoomInfo = nil
        clippingStats = nil
        setExif(nil, loaded: false, redrawMarks: false)
        canvas?.show(nil)
        if let token = takeToken() { Perf.end(token) }
    }

    /// Shows `photo`'s preview. A newer call cancels an older one (and the pipeline cancels the old request's
    /// read and decode); the previous frame stays up until something for `photo` is ready, and `shown`
    /// changes with it. While the full preview loads, its disk thumbnail stands in if there is one.
    func load(_ photo: Photo?, in folder: FolderModel) async {
        guard isActive else { return }
        guard let photo else {
            clearPresented()
            return
        }
        lastRequest = (photo, folder)
        guard isDecodingAllowed, let canvas else { return }
        OxysLog.loupe.debug("load start file=\(photo.name) isVideo=\(photo.isVideo, privacy: .public)")
        if inflightDevelop?.url != photo.url { stopDeveloping() }
        let index = folder.currentIndex
        let direction: PrefetchPlan.Direction = if let index, let last = lastIndex, index < last { .backward } else { .forward }
        lastIndex = index
        rawNeighbors = index.map { i in
            RawPolicy.neighbors(of: i, count: folder.visible.count, forward: direction == .forward)
                .map { folder.visible[$0] }.filter { $0.showsRaw }
        } ?? []
        let slow = await pipeline.isSlow
        let neighborIndices = index.map {
            plan.indices(current: $0, count: folder.visible.count, direction: direction, slow: slow)
        } ?? []
        let photoNeighbors = neighborIndices.map { folder.visible[$0] }.filter { !$0.isVideo }
        let neighbors = photoNeighbors.map(FrameLoader.key(for:))
        warmExif((photo.isVideo ? [] : [photo.url]) + photoNeighbors.map(\.url))

        if photo.isVideo {
            earlyQuick?.task.cancel()
            earlyQuick = nil
            livePhoto.clear()
            canvas.show(nil)
            presented = .video(photo: photo)
            zoomInfo = nil
            setExif(nil, loaded: true, redrawMarks: false)
            let drawable = canvas.drawablePixelSize
            let screenEdge = Int(max(drawable.width, drawable.height))
            video.select(photo, screenEdge: screenEdge) { [weak self] in
                if let token = self?.takeToken() { Perf.end(token) }
            }
            FrameLog.record(cursor: folder.currentURL, displayed: photo.url, kind: "video")
            return
        }

        video.clear()
        let target = FrameLoader.key(for: photo)
        let quickLoad = quickFrame(for: photo, key: target)

        // A RAW that is wanted and already developed goes straight to the screen: no JPEG shows first.
        let wantsRaw = rawWanted.contains(photo.url) || (rawMode == .always && photo.showsRaw && !previewHeld.contains(photo.url))
        if wantsRaw, rawSetting != .never, let developed = rawCache.cached(target) {
            earlyQuick?.task.cancel()
            let same = shown?.url == photo.url && failure == nil
            presented = .raw(photo: photo,
                             pixels: PixelSize(width: developed.width, height: developed.height),
                             histogram: developed.histogram,
                             lensCorrection: developed.lensCorrection ?? .off)
            updateExif(for: photo, redrawMarks: false)
            canvas.show(developed.image, keyToFrame: takeToken(), sameZoom: same)
            OxysLog.loupe.debug("load raw-cache-hit file=\(photo.name) size=\(developed.width, privacy: .public)x\(developed.height, privacy: .public)")
            folder.setPreview(PreviewInfo(pixelWidth: developed.width, pixelHeight: developed.height), for: photo.url)
            lastPreviewLongSide = CGFloat(max(developed.width, developed.height))
            canvas.setAccessibilityLabel("\(photo.name), RAW, \(developed.width) by \(developed.height) pixels")
            FrameLog.record(cursor: folder.currentURL, displayed: photo.url, kind: "raw")
            livePhoto.select(photo: photo, autoplay: Self.livePhotoAutoplay, isFit: zoomInfo?.level.isFit ?? true)
            developNeighbors(after: photo)
            return
        }

        let pipeline = pipeline, thumbnails = thumbnails

        // P-03: a cold photo shows its screen-size frame first, and the full-size frame follows when the cursor stays.
        var quickShown = false
        if !(await pipeline.isCached(target)) {
            if let quick = await quickLoad.value, isCurrent(photo, in: folder) {
                quickShown = true
                let same = shown?.url == photo.url
                let token = takeToken()
                canvas.setFocusMarks(Self.focusMarks(from: exifCache.cached(photo.url)?.info), redraw: false)
                canvas.show(quick.image, keyToFrame: token, sameZoom: same, zoomSizeFactor: quick.sizeFactor, isStandIn: true)
                OxysLog.loupe.debug("load stand-in-screen file=\(photo.name) size=\(quick.width, privacy: .public)x\(quick.height, privacy: .public)")
                FrameLog.record(cursor: folder.currentURL, displayed: photo.url, kind: "screen")
                // The frame goes to the screen first; SwiftUI's update for the new photo waits one turn of the run
                // loop, so it cannot hold up the frame's commit.
                try? await Task.sleep(for: .milliseconds(2))
                guard isCurrent(photo, in: folder) else { return }
                presented = .screenSize(photo: photo,
                                        pixels: PixelSize(width: quick.width, height: quick.height),
                                        histogram: quick.histogram,
                                        developing: isDeveloping(photo))
                updateExif(for: photo, redrawMarks: true)
                folder.setPreview(PreviewInfo(pixelWidth: quick.width, pixelHeight: quick.height), for: photo.url)
                lastPreviewLongSide = CGFloat(max(quick.width, quick.height))
                wantsFullSizeNow = false
                canvas.setAccessibilityLabel("\(photo.name), \(quick.width) by \(quick.height) pixels")
                livePhoto.select(photo: photo, autoplay: Self.livePhotoAutoplay, isFit: zoomInfo?.level.isFit ?? true)
                // Wait for the cursor to stay, or for a zoom that needs the real pixels.
                var waited = Duration.zero
                while waited < Self.dwellBeforeFullSize, !wantsFullSizeNow, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(10))
                    waited += .milliseconds(10)
                }
                guard isCurrent(photo, in: folder) else { return }
            }
        }

        let finished = Mutex(false)
        let full = Task { () -> Result<LoupeFrame?, any Error> in
            defer { finished.withLock { $0 = true } }
            do { return .success(try await pipeline.frame(for: target, prefetch: neighbors)) } catch { return .failure(error) }
        }
        let alreadySeeded = if case .thumbnail(let shownPhoto, _) = presented, shownPhoto.url == photo.url { true } else { false }
        if !quickShown, !alreadySeeded, !(await pipeline.isCached(target)) {
            let stand = await Task.detached(priority: .userInitiated) {
                FrameLoader.placeholder(for: target, thumbnails: thumbnails)
            }.value
            if let stand, !finished.withLock({ $0 }), isCurrent(photo, in: folder) {
                let same = shown?.url == photo.url
                presented = .thumbnail(photo: photo, developing: isDeveloping(photo))
                updateExif(for: photo, redrawMarks: false)
                canvas.setAccessibilityLabel(photo.name)
                let long = max(stand.displaySize.width, stand.displaySize.height)
                let factor = lastPreviewLongSide.map { long > 0 ? $0 / long : 1 } ?? 1
                canvas.show(stand, sameZoom: same, zoomSizeFactor: factor, isStandIn: true)
                OxysLog.loupe.debug("load stand-in-thumbnail file=\(photo.name)")
                FrameLog.record(cursor: folder.currentURL, displayed: photo.url, kind: "thumbnail")
            }
        }
        let result = await full.value
        guard isCurrent(photo, in: folder) else {
            OxysLog.loupe.debug("load cancelled file=\(photo.name)")
            return
        }
        let frame: LoupeFrame
        switch result {
        case .failure(let error):
            showFailure(error, photo: photo, canvas: canvas)
            return
        case .success(nil):
            OxysLog.loupe.debug("load superseded file=\(photo.name)")
            return   // superseded inside the pipeline
        case .success(let loaded?):
            frame = loaded
        }
        let token = takeToken()
        let same = shown?.url == photo.url && failure == nil
        presented = .preview(photo: photo,
                             pixels: PixelSize(width: frame.width, height: frame.height),
                             histogram: frame.histogram,
                             developing: isDeveloping(photo))
        updateExif(for: photo, redrawMarks: false)
        folder.setPreview(PreviewInfo(pixelWidth: frame.width, pixelHeight: frame.height), for: photo.url)
        lastPreviewLongSide = CGFloat(max(frame.width, frame.height))
        canvas.setAccessibilityLabel("\(photo.name), \(frame.width) by \(frame.height) pixels")
        // The full-size frame replaces the screen-size one in place: same picture, more pixels, the view stays put.
        canvas.show(frame.image, keyToFrame: token, sameZoom: same, keepView: quickShown)
        OxysLog.loupe.debug("load full-preview file=\(photo.name) size=\(frame.width, privacy: .public)x\(frame.height, privacy: .public)")
        FrameLog.record(cursor: folder.currentURL, displayed: photo.url, kind: "preview")
        livePhoto.select(photo: photo, autoplay: Self.livePhotoAutoplay, isFit: zoomInfo?.level.isFit ?? true)
        // Back on a photo that was in RAW mode: its decode is still cached, or the mode lapses (V-02/Q1).
        // In Always mode every RAW is wanted, unless sent back to the preview with `R` (V-03).
        let always = rawMode == .always && photo.showsRaw && !previewHeld.contains(photo.url)
        if rawWanted.contains(photo.url) || always {
            if let developed = rawCache.cached(target) {
                present(developed, of: photo, canvas: canvas)
                developNeighbors(after: photo)
            } else if always {
                rawWanted.insert(photo.url)
                develop(photo)
            } else {
                rawWanted.remove(photo.url)
            }
        }
    }

    // MARK: develop (V-02)

    /// True when this photo's RAW is currently being developed in the background.
    private func isDeveloping(_ photo: Photo) -> Bool {
        inflightDevelop?.url == photo.url
    }

    /// `R`: the RAW over the preview, and back. Pressed while it decodes, it cancels.
    func toggleRaw() {
        guard isActive, let canvas, canvas.window != nil, let photo = shown, !photo.isVideo, failure == nil else { return }
        guard RawPolicy.allowsDevelop(rawSetting) else { return }
        guard photo.showsRaw else {
            announce("\(photo.name) isn’t a RAW file")
            return
        }
        switch developState {
        case .preview:
            rawWanted.insert(photo.url)
            previewHeld.remove(photo.url)
            develop(photo)
        case .developing:
            rawWanted.remove(photo.url)
            previewHeld.insert(photo.url)
            stopDeveloping()
            presented.setDeveloping(false)
            announce("RAW canceled, showing preview")
        case .raw:
            rawWanted.remove(photo.url)
            previewHeld.insert(photo.url)
            neighborTask?.cancel()
            showPreviewAgain(of: photo, canvas: canvas)
        }
    }

    /// Whether `R` and `⇧R` work: not in Never mode (V-03/Q1). The menu says why when they do not.
    var canDevelop: Bool { RawPolicy.allowsDevelop(rawSetting) }

    /// `⇧R`: every RAW develops this session, and back to On demand.
    func toggleAlwaysRaw() {
        guard isActive, !presented.isVideo, let toggled = RawPolicy.toggledSession(setting: rawSetting, sessionAlways: sessionAlways) else { return }
        sessionAlways = toggled
        previewHeld = []
        if toggled {
            announce("Always develop RAW")
            guard let photo = shown, photo.showsRaw, failure == nil else { return }
            switch developState {
            case .preview:
                rawWanted.insert(photo.url)
                develop(photo)
            case .raw: developNeighbors(after: photo)
            case .developing: break
            }
        } else {
            neighborTask?.cancel()
            announce("RAW on demand")
        }
    }

    /// 1:1 with a preview that has fewer pixels than the sensor develops the RAW (V-03). Runs on each zoom change.
    private func developAtActualSizeIfNeeded() {
        guard developState == .preview, let zoom = zoomInfo, let photo = shown, failure == nil, !previewHeld.contains(photo.url),
              RawPolicy.developsAtActualSize(
                mode: rawMode, automatic: autoRawAtActual, isRaw: photo.showsRaw, isFit: zoom.level.isFit,
                percent: zoom.percent, previewLongEdge: shownPixels?.longEdge,
                sensorLongEdge: RawPolicy.longEdge(ofDimensions: exif?.dimensions)) else { return }
        rawWanted.insert(photo.url)
        develop(photo)
    }

    /// Always mode: one neighbor ahead and one behind develop while the photo on screen is idle. Only one
    /// decode runs at a time, and moving on cancels this (V-03/Q2).
    private func developNeighbors(after photo: Photo) {
        neighborTask?.cancel()
        neighborTask = nil
        guard rawMode == .always, !rawNeighbors.isEmpty else { return }
        let keys = rawNeighbors.map(FrameLoader.key(for:))
        let minLongEdge = max(512, shownPixels?.longEdge ?? 0)
        let cache = rawCache, lens = Self.lensCorrection
        neighborTask = Task { [weak self] in
            for key in keys where !cache.contains(key) {
                guard !Task.isCancelled, let self, shown?.url == photo.url, rawMode == .always else { return }
                _ = try? await cache.develop(key) { try FrameLoader.develop($0, minLongEdge: minLongEdge, lensCorrection: lens) }
            }
        }
    }

    /// `quiet`: no announcements, for a develop the user did not ask for (the lens setting changed, V-19).
    private func develop(_ photo: Photo, quiet: Bool = false) {
        guard let canvas else { return }
        stopDeveloping()
        presented.setDeveloping(true)
        if !quiet { announce("Developing") }
        let key = FrameLoader.key(for: photo)
        let minLongEdge = max(512, shownPixels?.longEdge ?? 0)
        let cache = rawCache, lens = Self.lensCorrection
        let task = Task { [weak self] in
            let result: Result<LoupeFrame?, any Error>
            do {
                result = .success(try await cache.develop(key) { try FrameLoader.develop($0, minLongEdge: minLongEdge, lensCorrection: lens) })
            } catch { result = .failure(error) }
            guard let self, !Task.isCancelled, inflightDevelop?.url == photo.url, shown?.url == photo.url else { return }
            inflightDevelop = nil
            switch result {
            case .success(let frame?):
                present(frame, of: photo, canvas: canvas, quiet: quiet)
                developNeighbors(after: photo)
            case .success(nil):
                presented.setDeveloping(false)
            case .failure:
                rawWanted.remove(photo.url)
                presented.setDeveloping(false)
                announce("This RAW can’t be developed. Showing the preview")
            }
        }
        inflightDevelop = InflightDevelop(url: photo.url, task: task)
    }

    /// Cancels the decode in flight, if any. Its result is dropped when it lands.
    private func stopDeveloping() {
        inflightDevelop?.task.cancel()
        inflightDevelop = nil
        neighborTask?.cancel()
        neighborTask = nil
        rawCache.cancelInflight()
    }

    private func present(_ frame: LoupeFrame, of photo: Photo, canvas: LoupeView, quiet: Bool = false) {
        presented = .raw(photo: photo,
                         pixels: PixelSize(width: frame.width, height: frame.height),
                         histogram: frame.histogram,
                         lensCorrection: frame.lensCorrection ?? .off)
        canvas.setAccessibilityLabel("\(photo.name), RAW, \(frame.width) by \(frame.height) pixels")
        // Same photo, more pixels: the view keeps its place on screen.
        canvas.show(frame.image, sameZoom: true, keepView: true)
        if !quiet { announce("RAW") }
    }

    /// `then` runs once the preview is up (or could not be loaded), while `photo` is still on screen in preview state.
    private func showPreviewAgain(of photo: Photo, canvas: LoupeView, quiet: Bool = false,
                                  then: (@MainActor () -> Void)? = nil) {
        let key = FrameLoader.key(for: photo)
        let pipeline = pipeline
        if case .raw(_, let pixels, let histogram, _) = presented {
            presented = .preview(photo: photo, pixels: pixels, histogram: histogram)
        }
        Task { [weak self] in
            // The preview is normally still cached; if the budget pushed it out, load it again.
            var cached = await pipeline.cachedFrame(key)
            if cached == nil { cached = try? await pipeline.frame(for: key, prefetch: []) }
            guard let self, shown?.url == photo.url, developState == .preview else { return }
            if let frame = cached {
                presented = .preview(photo: photo,
                                     pixels: PixelSize(width: frame.width, height: frame.height),
                                     histogram: frame.histogram)
                canvas.setAccessibilityLabel("\(photo.name), \(frame.width) by \(frame.height) pixels")
                canvas.show(frame.image, sameZoom: true, keepView: true)
                if !quiet { announce("Preview") }
            }
            then?()
        }
    }

    /// Whether `photo` is still the one the cursor is on and this request has not been superseded. Checked
    /// right before anything is shown, with no suspension in between, so a stale frame can never reach the canvas.
    private func isCurrent(_ photo: Photo, in folder: FolderModel) -> Bool {
        !Task.isCancelled && isDecodingAllowed && folder.currentURL == photo.url
    }

    func replayLivePhoto() {
        guard isActive, let photo = shown, photo.isLivePhoto, !presented.isVideo, failure == nil else { return }
        if zoomInfo?.level.isFit == false {
            canvas?.setZoom(.fit, token: Perf.begin(.zoom))
        }
        livePhoto.triggerCommandReplay()
    }

    private func showFailure(_ error: any Error, photo: Photo, canvas: LoupeView) {
        let token = takeToken()
        let message = (error as? PreviewError)?.localizedDescription ?? error.localizedDescription
        OxysLog.loupe.error("load failed file=\(photo.name): \(message, privacy: .public)")
        livePhoto.clear()
        presented = .failed(photo: photo, message: message)
        updateExif(for: photo, redrawMarks: false)
        canvas.setAccessibilityLabel("\(photo.name). \(message)")
        canvas.show(nil, keyToFrame: token)
        FrameLog.record(cursor: photo.url, displayed: photo.url, kind: "error")
    }

    private func takeToken() -> Perf.Token? {
        defer { pendingFrameToken = nil }
        return pendingFrameToken
    }

    // MARK: EXIF

    /// Shows `photo`'s EXIF: at once when the cache has it (it was read with the prefetch), otherwise after a
    /// background read. A read that finishes after the photo changed is dropped.
    private func updateExif(for photo: Photo, redrawMarks: Bool = true) {
        if let hit = exifCache.cached(photo.url) {
            setExif(hit.info, loaded: true, redrawMarks: redrawMarks)
            return
        }
        setExif(nil, loaded: false, redrawMarks: redrawMarks)
        let cache = exifCache, url = photo.url
        Task { [weak self] in
            let info = await Task.detached(priority: .userInitiated) { cache.info(for: url) }.value
            guard let self, shown?.url == url else { return }
            setExif(info, loaded: true, redrawMarks: true)
        }
    }

    /// Keeps the canvas's AF anchor (V-01) and AF marks in step with the EXIF on screen, so `Z` goes to the point the camera focused on.
    private func setExif(_ info: ExifInfo?, loaded: Bool = true, redrawMarks: Bool = true) {
        exif = info
        exifLoaded = loaded
        canvas?.focusAnchor = info?.maker?.focusAnchor.map { CGPoint(x: $0.x, y: $0.y) }
        canvas?.setFocusMarks(Self.focusMarks(from: info), redraw: redrawMarks)
    }

    /// EXIF of any photo, for the inspector when Grid is in front (M-18). Shares the cache with the Loupe panel.
    func exifInfo(for url: URL) async -> ExifInfo? {
        if let hit = exifCache.cached(url) { return hit.info }
        let cache = exifCache
        return await Task.detached(priority: .userInitiated) { cache.info(for: url) }.value
    }

    /// Reads the EXIF of the photos the prefetch is about to load, so stepping to them has the values ready.
    private func warmExif(_ urls: [URL]) {
        let cache = exifCache
        exifWarming += 1
        Task.detached(priority: .utility) {
            for url in urls { _ = cache.info(for: url) }
            await MainActor.run { self.exifWarming -= 1 }
        }
    }
    @ObservationIgnored private var exifWarming = 0

    /// P-09: nothing is loading, developing or reading EXIF, so a still window should cost no CPU.
    var isPipelineIdle: Bool {
        get async {
            guard exifWarming == 0, developState != .developing, !rawCache.isDeveloping else { return false }
            return await pipeline.isIdle
        }
    }

    /// `↑` and `↓` through the values; the first press lands on the first or last one.
    func moveExifFocus(_ step: Int) {
        let labels = (exif?.fields ?? []).map(\.label)
        guard !labels.isEmpty else { return }
        let current = focusedExifField.flatMap { labels.firstIndex(of: $0) }
        let next = current.map { min(max($0 + step, 0), labels.count - 1) } ?? (step > 0 ? 0 : labels.count - 1)
        focusedExifField = labels[next]
        announce("\(labels[next]), \(exif?.fields[next].value ?? "")")
    }

    /// The focused value, or every value as "Label: value" lines when none is focused.
    func copyExif() {
        guard let fields = exif?.fields, !fields.isEmpty else { return }
        let text: String
        if let label = focusedExifField, let field = fields.first(where: { $0.label == label }) {
            text = field.value
        } else {
            text = fields.map { "\($0.label): \($0.value)" }.joined(separator: "\n")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        announce("Copied")
        HUD.shared.show("Copied")
    }

    func showInMaps() {
        if let url = exif?.gps?.mapsURL { NSWorkspace.shared.open(url) }
    }

    // MARK: navigation

    /// The menu items and the keys both come here. The key-to-frame interval starts now and ends when the
    /// canvas has presented the frame; a move that changes nothing (at either end) ends it at once.
    func navigate(_ step: FolderModel.Step, folder: FolderModel) {
        // From Grid (⇧ with a cull key) there is no canvas to present a frame, so no interval to time.
        guard isActive, canvas?.window != nil else {
            folder.move(step)
            return
        }
        let token = Perf.begin(.keyToFrame)
        if folder.move(step) {
            if let stale = pendingFrameToken { Perf.end(stale) }
            pendingFrameToken = token
            if let photo = folder.currentPhoto, !photo.isVideo { _ = quickFrame(for: photo, key: FrameLoader.key(for: photo)) }
        } else {
            Perf.end(token)
        }
    }

    /// Jumps to the next (`direction > 0`) or previous (`direction < 0`) burst run or similarity group, timing the frame presentation.
    func navigateBurst(direction: Int, folder: FolderModel) {
        let move = { folder.isSimilarityActive ? folder.moveSimilarityGroup(direction: direction) : folder.moveBurst(direction: direction) }
        guard isActive, canvas?.window != nil else {
            _ = move()
            return
        }
        let token = Perf.begin(.keyToFrame)
        if move() {
            if let stale = pendingFrameToken { Perf.end(stale) }
            pendingFrameToken = token
            if let photo = folder.currentPhoto, !photo.isVideo { _ = quickFrame(for: photo, key: FrameLoader.key(for: photo)) }
        } else {
            Perf.end(token)
        }
    }

    // MARK: zoom

    /// Zoom commands act on the frame on screen; the `zoom` interval ends when the scaled frame is presented.
    func setZoom(_ level: ZoomLevel) {
        guard isActive, let canvas, canvas.window != nil, !presented.isVideo else { return }
        expectZoomPhrase()
        canvas.setZoom(level, token: Perf.begin(.zoom))
    }

    func stepZoom(_ direction: ZoomDirection) {
        guard isActive, let canvas, canvas.window != nil, !presented.isVideo else { return }
        expectZoomPhrase()
        canvas.stepZoom(direction, token: Perf.begin(.zoom))
    }

    /// A zoom command with the info strip off changes the picture but says nothing (D-12). The command marks a short
    /// window; the zoom change that arrives inside it is spoken and shown. A pinch or a scroll never opens the window.
    @ObservationIgnored private var zoomPhraseUntil = ContinuousClock.Instant.now
    private func expectZoomPhrase() {
        guard !showInfoStrip else { return }
        zoomPhraseUntil = .now + .milliseconds(400)
    }

    private func sayZoom(_ info: ZoomInfo?) {
        guard let info, ContinuousClock.Instant.now < zoomPhraseUntil else { return }
        zoomPhraseUntil = .now
        let phrase = info.level.isFit ? "Zoom fit" : "Zoom \(info.percent) percent"
        announce(phrase)
        HUD.shared.show(info.level.isFit ? "Fit" : "\(info.percent)%")
    }

    func pan(_ direction: PanDirection, page: Bool) {
        guard isActive, let canvas, canvas.window != nil, !presented.isVideo else { return }
        canvas.pan(direction, page: page)
    }

    func toggleZoom() {
        guard isActive, let canvas, canvas.window != nil, !presented.isVideo else { return }
        expectZoomPhrase()
        canvas.toggleZoom(token: Perf.begin(.zoom))
    }

    // MARK: cull

    /// Applies a cull key (Loupe acts on the active photo only; Grid passes its selection, G-5), confirms it with
    /// a pulse on the rating glyphs and a VoiceOver phrase, and with `⇧` moves to the next frame. The in-memory decision is
    /// the only effect until M-08 saves it.
    func cull(_ action: CullAction, advance: Bool, folder: FolderModel, targets: [URL]? = nil) {
        let token = Perf.begin(.cullFeedback)
        let urls = targets ?? folder.currentURL.map { [$0] } ?? []
        guard let photo = folder.currentPhoto, let decision = folder.apply(action, toAll: urls) else {
            Perf.end(token)
            return
        }
        if urls.count > 1 {
            confirm(phrase: "\(urls.count.formatted()) photos, \(decision.summary)", token: token)
        } else {
            confirm(phrase: advance ? "\(photo.name), \(decision.summary)" : decision.summary, token: token)
        }
        if advance { navigate(.next, folder: folder) }
    }

    /// ⌘Z and ⇧⌘Z. The restored decision is saved like any other; the photo it belongs to is shown, so the
    /// photographer sees what changed (M-09/Q2).
    func undo(folder: FolderModel) {
        guard let name = folder.undoName else { return }
        restored("Undid \(name)", url: folder.undo(), folder: folder)
    }

    func redo(folder: FolderModel) {
        guard let name = folder.redoName else { return }
        restored("Redid \(name)", url: folder.redo(), folder: folder)
    }

    private func restored(_ verb: String, url: URL?, folder: FolderModel) {
        guard let url, let photo = folder.photos.first(where: { $0.url == url }) else { return }
        let token = Perf.begin(.cullFeedback)
        // The current photo changed under the canvas; the view's load task follows `currentURL`.
        confirm(phrase: "\(verb). \(photo.name), \(photo.decision.summary)", token: token)
    }

    private func confirm(phrase: String, token: Perf.Token) {
        cullPulse += 1
        endAtNextDisplayFrame(token)
        announce(phrase)
    }

    private func announce(_ phrase: String) {
        NSAccessibility.post(element: host.map { $0 as Any } ?? NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Ends the interval on the first display-link tick after the state change, i.e. the next display frame.
    private func endAtNextDisplayFrame(_ token: Perf.Token) {
        guard let host, host.window != nil else { Perf.end(token); return }
        let ticker = FrameTicker(token)
        ticker.link = host.displayLink(target: ticker, selector: #selector(FrameTicker.tick(_:)))
        ticker.link?.add(to: .main, forMode: .common)
    }
}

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
}
