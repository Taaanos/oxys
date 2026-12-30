import Canvas
import Commands
import Imaging
import Library
import Metadata
import SwiftUI

/// Loupe: the canvas, an info strip along the bottom, and an error tile for a file that cannot be previewed.
struct LoupeScreen: View {
    let model: SessionModel
    /// False while Grid is in front; the screen stays in the hierarchy so its canvas lives on.
    let active: Bool
    let keepsCanvasFrame: Bool

    var body: some View {
        let folder = model.folder
        let loupe = model.loupe
        LoupeCanvas(controller: loupe,
                    onContextMenu: { model.photoContextMenu() },
                    onBeginFileDrag: { event, view in
                        guard let url = folder.currentURL else { return false }
                        return model.beginPhotoDrag(targets: [url], event: event, in: view)
                    },
                    onSwipe: { delta in model.commands.perform(delta > 0 ? "nav.next" : "nav.previous") },
                    onPinchToGrid: { model.commands.perform("view.grid") },
                    acceptsLongPress: {
                        loupe.shown?.isLivePhoto == true && !loupe.presented.isVideo && loupe.failure == nil
                    },
                    onLongPressBegan: { loupe.livePhoto.beginHoldReplay() },
                    onLongPressEnded: { loupe.livePhoto.endHoldReplay() })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: LoupeView.canvasGray))
            .overlay { LoupeStageOverlay(model: model, active: active) }
            .overlay(alignment: .topLeading) { LoupeTopLeadingOverlay(model: model, active: active) }
            .overlay(alignment: .topTrailing) { LoupeHistogramOverlay(model: model) }
            .overlay(alignment: .bottom) { LoupeBottomOverlay(model: model, active: active) }
            .overlay { LoupeSlideshowOverlay(model: model, active: active) }
            .task(id: LoadKey(photo: folder.currentPhoto, active: active)) {
                loupe.setActive(active, keepCanvas: keepsCanvasFrame)
                if active { await loupe.load(folder.currentPhoto, in: folder) }
            }
            .onChange(of: folder.folder) { loupe.reset() }
            .onDisappear { loupe.setActive(false) }
    }
}

private struct LoupeStageOverlay: View {
    let model: SessionModel
    let active: Bool

    var body: some View {
        let folder = model.folder
        let loupe = model.loupe
        ZStack {
            if active, loupe.shown?.isLivePhoto == true, !loupe.presented.isVideo {
                LoupeLivePhotoOverlay(livePhoto: loupe.livePhoto)
                    .opacity(loupe.livePhoto.isOverlayVisible ? 1 : 0)
                    .allowsHitTesting(false)
            }
            if case .video(let videoPhoto) = loupe.presented {
                LoupeVideoStage(
                    photo: videoPhoto,
                    video: loupe.video,
                    onContextMenu: { model.photoContextMenu() },
                    onBeginFileDrag: { event, view in
                        guard let url = folder.currentURL else { return false }
                        return model.beginPhotoDrag(targets: [url], event: event, in: view)
                    },
                    onSwipe: { delta in model.commands.perform(delta > 0 ? "nav.next" : "nav.previous") },
                    onPinchToGrid: { model.commands.perform("view.grid") }
                )
            }
            if let failure = loupe.failure {
                ErrorTile(name: loupe.shown?.name ?? "", message: failure)
            }
        }
    }
}

private struct LoupeTopLeadingOverlay: View {
    let model: SessionModel
    let active: Bool

    var body: some View {
        let loupe = model.loupe
        if model.exifVisible, let exif = loupe.exif, loupe.failure == nil {
            ExifPanel(info: exif, focused: Bindable(loupe).focusedExifField)
        }
        if active, loupe.shown?.isLivePhoto == true, !loupe.presented.isVideo,
           loupe.failure == nil, !model.exifVisible, !model.focus.isOn, !model.slideshow.isActive {
            LoupeLivePhotoBadge(
                isPlaying: loupe.livePhoto.state.isPlaying,
                onBeginHold: { loupe.livePhoto.beginHoldReplay() },
                onEndHold: { loupe.livePhoto.endHoldReplay() },
                onCommandReplay: { loupe.replayLivePhoto() }
            )
            .padding(12)
        }
    }
}

private struct LoupeHistogramOverlay: View {
    let model: SessionModel

    var body: some View {
        let loupe = model.loupe
        // The inspector has its own Histogram section, so the corner one steps aside while it is open.
        if model.histogramVisible, !model.inspectorVisible, let histogram = loupe.histogram, loupe.failure == nil {
            HistogramView(histogram: histogram, onPhoto: true)
                .padding(12)
        }
    }
}

private struct LoupeBottomOverlay: View {
    let model: SessionModel
    let active: Bool

    var body: some View {
        let folder = model.folder
        let loupe = model.loupe
        // The labels sit above the strip in one column, so they follow its height.
        if !model.slideshow.isActive {
            VStack(spacing: 0) {
                PhotoLabels {
                    if let clipping = loupe.clippingLabel { ClippingReadout(label: clipping) }
                    if let peaking = loupe.peakingLabel { PeakingBadgeView(label: peaking) }
                    if !model.infoVisible, loupe.showDecision, let photo = loupe.shown {
                        RatingCorner(decision: folder.decision(for: photo.url) ?? Decision(),
                                     pulse: loupe.cullPulse, undoPulse: loupe.undoPulse)
                        if model.store.lightTable.contains(photo: photo) {
                            LightTableCornerBadge()
                        }
                    }
                } right: {
                    if let badge = loupe.truthBadge, !model.infoVisible, loupe.showTruthBadge { TruthBadgeView(badge: badge) }
                    if model.autoAdvance { AutoAdvanceBadge() }
                }
                // Anchor for the `⌥H` popover: the corner where the readout sits.
                .background(alignment: .bottomLeading) {
                    Color.clear.frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .popover(isPresented: Bindable(loupe).showClippingPopover, arrowEdge: .trailing) {
                            ClippingThresholdsPopover { loupe.showClippingPopover = false }
                        }
                }
                if active, loupe.presented.isVideo, !loupe.video.state.isUnsupported, !model.focus.isOn {
                    VideoScrubBar(video: loupe.video)
                }
                if active, model.showBurstStrip, !model.filmStripVisible {
                    let burstPhotos = folder.currentBurstPhotos
                    if !burstPhotos.isEmpty {
                        BurstMiniFilmstrip(photos: burstPhotos, currentURL: folder.currentURL, model: model)
                    }
                }
                if model.infoVisible {
                    let multi = folder.folders.count >= 2
                    InfoStrip(photo: loupe.shown, decision: loupe.shown.flatMap { folder.decision(for: $0.url) }, zoom: loupe.zoomInfo,
                              videoDuration: loupe.presented.isVideo ? loupe.video.state.duration : nil,
                              truth: loupe.showTruthBadge ? loupe.truthBadge : nil,
                              position: loupe.shown.flatMap { folder.visiblePosition(for: $0.url) },
                              burst: loupe.shown.flatMap { folder.burstMember(for: $0.url) },
                              folderLabel: multi ? loupe.shown.map { folder.folderLabel(for: $0) } : nil,
                              folderPath: multi ? loupe.shown?.folderURL.path : nil,
                              isOnLightTable: loupe.shown.map { model.store.lightTable.contains(photo: $0) } ?? false,
                              showsDecision: loupe.showDecision, pulse: loupe.cullPulse, undoPulse: loupe.undoPulse)
                }
            }
        }
    }
}

private struct LoupeSlideshowOverlay: View {
    let model: SessionModel
    let active: Bool

    var body: some View {
        if active, model.slideshow.isActive {
            SlideshowClickOverlay(
                onClick: { click, side in model.handleSlideshowClick(click, side: side) },
                onSwipe: { delta in model.handleSlideshowSwipe(delta) },
                onPinchToExit: { model.exitSlideshow() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct LoadKey: Equatable {
    let url: URL?
    let shownURL: URL?
    let shownFileSize: Int?
    let shownModificationDate: Date?
    let livePhotoVideoURL: URL?
    let active: Bool

    init(photo: Photo?, active: Bool) {
        self.url = photo?.url
        self.shownURL = photo?.shownURL
        self.shownFileSize = photo?.shownFileSize
        self.shownModificationDate = photo?.shownModificationDate
        self.livePhotoVideoURL = photo?.livePhotoVideo?.url
        self.active = active
    }
}

private struct LoupeCanvas: NSViewRepresentable {
    let controller: LoupeController
    let onContextMenu: @MainActor () -> NSMenu?
    let onBeginFileDrag: @MainActor (NSEvent, NSView) -> Bool
    let onSwipe: @MainActor (Int) -> Void
    let onPinchToGrid: @MainActor () -> Void
    let acceptsLongPress: @MainActor () -> Bool
    let onLongPressBegan: @MainActor () -> Void
    let onLongPressEnded: @MainActor () -> Void

    func makeNSView(context: Context) -> LoupeView {
        let view = LoupeView()
        controller.canvas = view
        view.onContextMenu = onContextMenu
        view.onBeginFileDrag = onBeginFileDrag
        view.onSwipe = onSwipe
        view.onPinchToGrid = onPinchToGrid
        view.acceptsLongPress = acceptsLongPress
        view.onLongPressBegan = onLongPressBegan
        view.onLongPressEnded = onLongPressEnded
        return view
    }

    func updateNSView(_ view: LoupeView, context: Context) {
        view.onContextMenu = onContextMenu
        view.onBeginFileDrag = onBeginFileDrag
        view.onSwipe = onSwipe
        view.onPinchToGrid = onPinchToGrid
        view.acceptsLongPress = acceptsLongPress
        view.onLongPressBegan = onLongPressBegan
        view.onLongPressEnded = onLongPressEnded
    }
}

/// The EXIF values at the top left on a backing plate. A click or `↑`/`↓` focuses a value; `⌘C` copies it.
private struct ExifPanel: View {
    let info: ExifInfo
    @Binding var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(info.fields) { field in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(field.label).foregroundStyle(Plate.secondary).frame(width: 110, alignment: .leading)
                    Text(field.value).textSelection(.enabled)
                }
                .font(.callout.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(focused == field.label ? Color.accentColor.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .onTapGesture { focused = focused == field.label ? nil : field.label }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(field.label), \(field.value)")
                .accessibilityAddTraits(focused == field.label ? .isSelected : [])
            }
        }
        .probeContent()
        .padding(10)
        .glassPlate(in: .rect(cornerRadius: 12))
        .contrastProbe("exif-panel", .glass, shape: .rounded(12), uses: [.text(.white), .text(.secondary)])
        .padding(12)
    }
}

/// The decision (stars, label, reject), the filename and the size of the preview shown, on glass (D-11).
struct InfoStrip: View {
    let photo: Photo?
    let decision: Decision?
    let zoom: ZoomInfo?
    var videoDuration: VideoDuration? = nil
    let truth: TruthBadge?
    /// One-based position in the visible list (B-44), shown in Loupe's info strip only.
    var position: PhotoPosition? = nil
    /// The photo's place in its burst, when burst grouping is on and the burst has at least two frames.
    var burst: BurstMember? = nil
    /// Source folder label and full path when two or more folders are open in a merged view.
    var folderLabel: String? = nil
    var folderPath: String? = nil
    /// Whether the photo is currently on the Light Table (B-50).
    var isOnLightTable: Bool = false
    /// Compare (V-08, V-09): shutter, aperture, ISO and focal length, short enough for half a window, and any other
    /// setting that differs from the other pane's photo. A differing value is marked.
    var exifFields: [CompareField] = []
    /// False while `⌥I` has the decision off: the strip keeps the filename and the zoom.
    var showsDecision = true
    /// Changes when a cull key took effect; the rating glyphs bounce.
    var pulse = 0
    /// Changes when undo/redo restores a decision on this photo (B-42).
    var undoPulse = 0

    private var exifSpoken: String? {
        exifFields.isEmpty ? nil : exifFields.map { $0.differs ? "\($0.label) \($0.value), differs" : $0.value }.joined(separator: ", ")
    }

    private var zoomSpoken: String {
        guard let zoom else { return "" }
        return (zoom.level.isFit ? ", fit, \(zoom.percent) percent" : zoom.isActualSize ? ", actual size" : ", zoom \(zoom.percent) percent")
            + (truth.map { ", " + $0.spoken } ?? "")
    }

    @ViewBuilder private func state(_ photo: Photo) -> some View {
        Text(photo.name).font(.callout.monospaced())
        if let position {
            Text(position.badgeText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(Plate.secondary)
                .lineLimit(1)
        }
        if let folderLabel {
            Label(folderLabel, systemImage: "folder")
                .font(.callout)
                .foregroundStyle(Plate.secondary)
                .lineLimit(1)
                .help(folderPath ?? folderLabel)
        }
        if let companion = photo.companion {
            Text("RAW+JPEG").font(.caption.weight(.semibold)).foregroundStyle(Plate.secondary)
                .help("\(photo.name) and \(companion.url.lastPathComponent) are one frame; the decision goes to both")
        }
        if let liveVideo = photo.livePhotoVideo {
            Text("LIVE").font(.caption.weight(.semibold)).foregroundStyle(Plate.secondary)
                .help("\(photo.name) and \(liveVideo.url.lastPathComponent) are a Live Photo pair; the sidecar goes next to \(photo.name)")
        }
        if isOnLightTable {
            PlateLabel(text: "Light Table", systemImage: "rectangle.3.group", tint: Plate.lightTableTint)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .help("On the Light Table")
        }
        if let burst {
            Text(burst.badgeText).font(.callout.monospacedDigit()).foregroundStyle(Plate.secondary).lineLimit(1)
        }
        if let note = photo.sidecar.notes.first {
            PlateLabel(text: note, systemImage: photo.sidecar.problem == nil ? "info.circle" : "exclamationmark.triangle.fill",
                       tint: photo.sidecar.problem == nil ? Plate.secondary : Plate.warning)
                .lineLimit(1)
                .help(photo.sidecar.notes.joined(separator: "\n"))
        }
        if !exifFields.isEmpty { CompareExifLine(fields: exifFields) }
        if let zoom {
            Text(zoom.level.isFit ? "Fit \(zoom.percent)%" : zoom.isActualSize ? "1:1" : "\(zoom.percent)%").foregroundStyle(Plate.secondary)
                .monospacedDigit()
        } else if let videoDuration {
            Text(videoDuration.badgeText).foregroundStyle(Plate.secondary)
                .monospacedDigit()
        }
    }

    private var uses: [ContrastProbe.Use] {
        // Compare's EXIF line draws a differing value as text in the warning tint; Loupe uses that tint only for icons.
        [.text(.white), .text(.secondary), .mark(.star), .mark(.reject), exifFields.isEmpty ? .mark(.warning) : .text(.warningText)]
    }

    private func spoken(_ photo: Photo) -> String {
        ([photo.name, position?.spokenSummary, folderLabel, isOnLightTable ? "on Light Table" : nil, photo.isPair ? "RAW and JPEG" : nil, photo.isLivePhoto ? "Live Photo" : nil, burst?.spokenSummary, showsDecision ? decision?.summary : nil].compactMap { $0 } + photo.sidecar.notes).joined(separator: ", ") + (exifSpoken.map { ", " + $0 } ?? "") + zoomSpoken + (videoDuration.map { ", \($0.spokenSummary)" } ?? "")
    }

    /// Two glass capsules (D-11): the photo's state at the leading edge and the truth badge at the trailing edge, so only
    /// their inner edges move while `→` is held and the photo shows between them.
    var body: some View {
        if let photo {
            GlassEffectContainer {
                HStack(alignment: .bottom, spacing: 12) {
                    // The decision leads the capsule, with empty stars drawn and a slot as wide as five stars, so the filename keeps its place from frame to frame.
                    HStack(spacing: 12) {
                        if showsDecision {
                            ZStack(alignment: .leading) {
                                DecisionGlyphs(decision: Decision(rating: 5), showsEmptyStars: true).hidden()
                                DecisionGlyphs(decision: decision ?? Decision(), pulse: pulse, undoPulse: undoPulse, showsEmptyStars: true)
                            }
                        }
                        state(photo)
                    }
                    .probeContent()
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassPlate()
                    .contrastProbe("info-strip", .glass, shape: .capsule, uses: uses)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(spoken(photo))
                    Spacer(minLength: 0)
                    if let truth {
                        TruthText(badge: truth)
                            .probeContent()
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .glassPlate()
                            .contrastProbe("info-strip-truth", .glass, shape: .capsule, uses: [.text(.secondary), .mark(.warning)])
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(12)
        }
    }
}

/// The truth badge's words inside the info strip: the warning triangle stays, so a warning never rests on color.
private struct TruthText: View {
    let badge: TruthBadge

    var body: some View {
        if badge.isWarning {
            PlateLabel(text: badge.text, systemImage: "exclamationmark.triangle.fill", tint: Plate.warning).lineLimit(1)
        } else {
            Text(badge.text).foregroundStyle(Plate.secondary).lineLimit(1)
        }
    }
}

/// Stars, reject mark and label as shapes with a letter or a count, never color alone. When `pulse` changes (a cull
/// key took effect) the stars and the reject mark bounce and the label chip scales in, changes color or fades out: a cue at the edge of the frame,
/// where a change is noticed without reading. Reduce Motion turns the motion off.
struct DecisionGlyphs: View {
    let decision: Decision
    var pulse = 0
    /// Changes when undo/redo restores a decision, giving a subtle pulse even when clearing to empty (B-42).
    var undoPulse = 0
    /// Draw empty stars for an unrated photo, so the corner readout keeps its place.
    var showsEmptyStars = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trigger = reduceMotion ? 0 : pulse
        let undoTrigger = reduceMotion ? 0 : undoPulse
        HStack(spacing: 0) {
            if decision.isReject {
                PlateLabel(text: "Rejected", systemImage: "xmark.circle.fill", tint: Plate.reject)
                    .symbolEffect(.bounce, options: .nonRepeating, value: trigger)
            } else if decision.stars > 0 || showsEmptyStars {
                HStack(spacing: 1) {
                    ForEach(1...5, id: \.self) { star in
                        StarGlyph(index: star, filled: star <= decision.stars, isLast: star == decision.stars, pulse: trigger)
                    }
                }
            }
            LabelSlot(label: decision.label, pulse: trigger)
            if !decision.sets.isEmpty {
                let sorted = decision.sets.sorted()
                let text = sorted.count == 1 ? sorted[0].name : "\(sorted[0].name) +\(sorted.count - 1)"
                PlateLabel(text: text, systemImage: "bookmark.fill", tint: Plate.setTint)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .padding(.leading, 8)
            }
        }
        .font(.callout)
        .phaseAnimator([0.0, 1.0, 0.0], trigger: undoTrigger) { view, phase in
            view.scaleEffect(1 + 0.06 * phase).brightness(0.24 * phase)
        } animation: { phase in
            phase > 0 ? .easeOut(duration: 0.14) : .easeOut(duration: 0.24)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(decision.summary)
    }
}

/// One star. When a cull key lands (`pulse` changes), the new stars fill one after another, 30 ms apart: each
/// morphs from outline to filled (Magic Replace) and flashes, so the motion counts the stars. Only the last
/// filled star bounces, once, so the cue is one pulse and not one per star. Stars that did not change stay
/// still, and so does a key that did not touch the rating (a color label), and a change with no key behind it, such as moving to another photo. `pulse` stays 0 under
/// Reduce Motion, which makes every change instant.
private struct StarGlyph: View {
    let index: Int
    let filled: Bool
    let isLast: Bool
    let pulse: Int
    @State private var shown: Bool
    @State private var flash = 0
    /// The delayed fill; a newer change cancels it so a fast `5` then `1` cannot fill a star late.
    @State private var pending: Task<Void, Never>?

    init(index: Int, filled: Bool, isLast: Bool, pulse: Int) {
        self.index = index
        self.filled = filled
        self.isLast = isLast
        self.pulse = pulse
        _shown = State(initialValue: filled)
    }

    private struct Key: Equatable { let filled: Bool; let isLast: Bool; let pulse: Int }

    /// The filament state: how much of the filled star shows over the outline, how far its glow reaches, and how hot it
    /// runs (0 is deep orange, 1 is yellow).
    private struct Filament { var fill = 1.0; var glow = 0.0; var heat = 1.0 }

    var body: some View {
        // The outline stays under the filled star the whole time, so the star never goes dark: it warms up from what it was.
        Image(systemName: "star")
            .foregroundStyle(Plate.secondary)
            .overlay {
                if shown {
                    Image(systemName: "star.fill")
                        .keyframeAnimator(initialValue: Filament(), trigger: flash) { star, f in
                            star
                                .foregroundStyle(Color(hue: 0.07 + 0.07 * f.heat, saturation: 0.95, brightness: 1))
                                .opacity(f.fill)
                                .shadow(color: .orange.opacity(f.glow), radius: 14 * f.glow)
                                .shadow(color: .yellow.opacity(f.glow * 0.7), radius: 5 * f.glow)
                        } keyframes: { _ in
                            // A filament warming: no flicker. The fill rises slowly from nothing, the colour moves from orange to
                            // yellow, and the glow swells after the star is lit, then fades.
                            KeyframeTrack(\.fill) {
                                LinearKeyframe(0.0, duration: 0.001)
                                CubicKeyframe(1.0, duration: 0.55)
                            }
                            KeyframeTrack(\.heat) {
                                LinearKeyframe(0.0, duration: 0.001)
                                CubicKeyframe(1.0, duration: 0.7)
                            }
                            KeyframeTrack(\.glow) {
                                LinearKeyframe(0.0, duration: 0.001)
                                CubicKeyframe(1.0, duration: 0.5)
                                CubicKeyframe(0.0, duration: 0.8)
                            }
                        }
                }
            }
            .onChange(of: Key(filled: filled, isLast: isLast, pulse: pulse)) { old, new in
                pending?.cancel()
                // A key that left this star as it was (a label, say) must not animate it.
                guard new.pulse != old.pulse, new.filled, old.filled != new.filled || old.isLast != new.isLast else {
                    shown = new.filled
                    return
                }
                pending = Task {
                    try? await Task.sleep(for: .milliseconds(30 * (index - 1)))
                    guard !Task.isCancelled else { return }
                    if !shown {
                        shown = true
                        flash += 1
                    }
                }
            }
    }
}

/// The label chip. When a cull key changes the label (`pulse` changes with it) the chip scales in, cross-fades to the
/// new color with a short flash, or fades out. A key that left the label as it was (a rating) does nothing, and neither
/// does a change with no key behind it, such as moving to another photo. `pulse` stays 0 under Reduce Motion.
private struct LabelSlot: View {
    let label: ColorLabel?
    let pulse: Int
    @State private var shown: ColorLabel?
    @State private var flash = 0

    init(label: ColorLabel?, pulse: Int) {
        self.label = label
        self.pulse = pulse
        _shown = State(initialValue: label)
    }

    private struct Key: Equatable { let label: ColorLabel?; let pulse: Int }

    var body: some View {
        ZStack {
            if let shown {
                LabelChip(label: shown)
                    .padding(.leading, 8)
                    .phaseAnimator([0.0, 0.3, 0.0], trigger: flash) { chip, glow in chip.brightness(glow) } animation: { glow in
                        glow == 0 ? .easeOut(duration: 0.15) : .easeOut(duration: 0.06)
                    }
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .onChange(of: Key(label: label, pulse: pulse)) { old, new in
            guard new.pulse != old.pulse, new.label != old.label else {
                shown = new.label
                return
            }
            withAnimation(.spring(duration: 0.25, bounce: 0.3)) { shown = new.label }
            if new.label != nil { flash += 1 }
        }
    }
}

/// A colored circle by default (V-33), showing the label's letter when Differentiate Without Color is enabled.
/// Black on all five colors is at least 5:1; white fails on green and red.
private struct LabelChip: View {
    let label: ColorLabel
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        if differentiateWithoutColor {
            Text(String(label.letter))
                .font(.caption.bold().monospaced())
                .foregroundStyle(.black)
                .frame(width: 18, height: 18)
                .background(label.swiftUIColor, in: Circle())
        } else {
            Circle()
                .fill(label.swiftUIColor)
                .frame(width: 14, height: 14)
        }
    }
}

/// `⌥I`: the photo's rating at the bottom-left, for when the info strip is off. It is the strip's rating mark
/// alone on a glass capsule (`glassPlate`), so culling with a bare window still shows what a key did; VoiceOver hears
/// the controller's announcement.
struct RatingCorner: View {
    let decision: Decision
    let pulse: Int
    var undoPulse = 0

    var body: some View {
        DecisionGlyphs(decision: decision, pulse: pulse, undoPulse: undoPulse, showsEmptyStars: true)
            .probeContent()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassPlate()
            .contrastProbe("rating-corner", .glass, shape: .capsule, uses: [.text(.secondary), .mark(.star), .mark(.reject)])
    }
}

/// Subtle corner badge indicating the active photo is on the Light Table when the info strip is hidden.
struct LightTableCornerBadge: View {
    var body: some View {
        PlateLabel(text: "Light Table", systemImage: "rectangle.3.group", tint: Plate.lightTableTint)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassPlate()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("On Light Table")
    }
}

/// What a file that cannot be previewed shows: its name and why, never a crash or a blank frame.
struct ErrorTile: View {
    let name: String
    let message: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
            Text(name).font(.title3.monospaced())
            Text(message)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .foregroundStyle(.white.opacity(0.75))
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(detail.map { "\(name). \(message) \($0)" } ?? "\(name). \(message)")
    }
}

/// The EXIF values of one Compare pane. A value that differs from the other photo's is bold, underlined and
/// named, and in the warning tint: it never rests on color alone.
private struct CompareExifLine: View {
    let fields: [CompareField]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(fields) { field in
                if field.differs {
                    Text(field.value.hasPrefix(field.label) ? field.value : "\(field.label) \(field.value)").bold().underline().foregroundStyle(Plate.warningText)
                } else {
                    Text(field.value).foregroundStyle(Plate.secondary)
                }
            }
        }
        .lineLimit(1)
    }
}
