import Testing
@testable import Canvas

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[Int(next() % UInt64(items.count))]
    }
}

private func hex(_ seed: UInt64) -> String { "0x" + String(seed, radix: 16, uppercase: true) }

@Test func infoLevelRestorationOrderingCyclingAndLabels() {
    #expect(InfoLevel.fromStoredRawValue(nil) == .name)
    #expect(InfoLevel.fromStoredRawValue(0) == .off)
    #expect(InfoLevel.fromStoredRawValue(1) == .name)
    #expect(InfoLevel.fromStoredRawValue(2) == .exif)
    #expect(InfoLevel.fromStoredRawValue(-1) == .exif)
    #expect(InfoLevel.fromStoredRawValue(99) == .exif)

    #expect(InfoLevel.off < .name)
    #expect(InfoLevel.name < .exif)
    #expect(!(InfoLevel.exif < .off))

    #expect(InfoLevel.off.title == "Off")
    #expect(InfoLevel.name.title == "Filename")
    #expect(InfoLevel.exif.title == "EXIF")
    #expect(InfoLevel.off.spoken == "Info off")
    #expect(InfoLevel.name.spoken == "Filename and rating")
    #expect(InfoLevel.exif.spoken == "Filename, rating, and EXIF")

    var state = LoupeOverlayState()
    #expect(state.infoLevel == .name)
    #expect(state.showInfoStrip)
    #expect(!state.showExif)

    #expect(state.cycleInfo() == "Filename, rating, and EXIF")
    #expect(state.infoLevel == .exif)
    #expect(state.showInfoStrip)
    #expect(state.showExif)

    #expect(state.cycleInfo() == "Info off")
    #expect(state.infoLevel == .off)
    #expect(!state.showInfoStrip)
    #expect(!state.showExif)

    #expect(state.cycleInfo() == "Filename and rating")
    #expect(state.infoLevel == .name)

    #expect(state.setInfoLevel(.exif) == "Filename, rating, and EXIF")
    #expect(state.infoLevel == .exif)
}

@Test func overlayPixelSourceAndPeakingLabels() {
    #expect(OverlayPixelSource(showsRaw: false, isPair: false, developed: false) == .file)
    #expect(OverlayPixelSource(showsRaw: false, isPair: false, developed: true) == .file)
    #expect(OverlayPixelSource(showsRaw: false, isPair: true, developed: false) == .cameraJPEG)
    #expect(OverlayPixelSource(showsRaw: false, isPair: true, developed: true) == .cameraJPEG)
    #expect(OverlayPixelSource(showsRaw: true, isPair: false, developed: false) == .preview)
    #expect(OverlayPixelSource(showsRaw: true, isPair: true, developed: false) == .preview)
    #expect(OverlayPixelSource(showsRaw: true, isPair: false, developed: true) == .raw)
    #expect(OverlayPixelSource(showsRaw: true, isPair: true, developed: true) == .raw)

    var state = LoupeOverlayState()
    #expect(state.peakingLabel(for: .preview) == nil)
    #expect(state.peakingLabel(for: nil) == nil)

    state.togglePeaking()
    #expect(state.peakingLabel(for: nil) == nil)

    for mode in PeakingMode.allCases {
        state.setPeakingMode(mode)
        for source in OverlayPixelSource.allCases {
            let label = state.peakingLabel(for: source)
            #expect(label == PeakingLabel(mode: mode, source: source))
            #expect(label?.text == "Peaking: \(mode.title) · \(source.title)")
            #expect(label?.spoken == "Focus peaking, \(mode.title), on the \(source.title.lowercased())")
        }
    }
}

@Test func peakingTransitionsSyncAndStyle() {
    var state = LoupeOverlayState(peaking: .off(mode: .edges))
    var styleCalls = 0
    #expect(state.peakingStyle { styleCalls += 1; return PeakingStyle(mode: .fineDetail) } == nil)
    #expect(styleCalls == 0)

    #expect(state.togglePeaking() == "Focus peaking on, Edges")
    #expect(state.peakingOn)
    #expect(state.peakingMode == .edges)
    let style = state.peakingStyle { styleCalls += 1; return PeakingStyle(mode: .fineDetail, sensitivity: 0.75) }
    #expect(styleCalls == 1)
    #expect(style == PeakingStyle(mode: .edges, sensitivity: 0.75))

    #expect(state.togglePeaking() == "Focus peaking off")
    #expect(!state.peakingOn)
    #expect(state.peakingMode == .edges)

    state.syncPeakingMode(.fineDetail)
    #expect(!state.peakingOn)
    #expect(state.peakingMode == .fineDetail)

    #expect(state.switchPeakingMode() == "Focus peaking on, Edges")
    #expect(state.peakingOn)
    #expect(state.peakingMode == .edges)

    state.syncPeakingMode(.fineDetail)
    #expect(state.peakingOn)
    #expect(state.peakingMode == .fineDetail)

    #expect(state.switchPeakingMode() == "Focus peaking on, Edges")
    #expect(state.peaking == .on(mode: .edges))
}

@Test func clippingTransitionsStylesAndLabels() {
    let stats = ClippingStats(highlightPixels: 120, shadowPixels: 5, totalPixels: 1000)
    let thresholds = ClippingThresholds(highlight: 96, shadow: 4)
    var state = LoupeOverlayState()

    #expect(!state.highlightsOn && !state.shadowsOn && !state.isClippingOn)
    #expect(state.clippingStyle(thresholds: thresholds, pattern: true) == nil)
    #expect(state.clippingLabel(for: .preview, stats: stats) == nil)

    state.toggleHighlights()
    #expect(state.highlightsAnnouncement(stats: nil) == "Highlight clipping on")
    #expect(state.highlightsAnnouncement(stats: stats) == "Highlight clipping on, 12% of the frame")
    #expect(state.highlightsOn && !state.shadowsOn && state.isClippingOn)
    #expect(state.clippingLabel(for: nil, stats: stats) == nil)
    #expect(state.clippingLabel(for: .preview, stats: nil) == nil)

    let highlightsOnly = state.clippingLabel(for: .preview, stats: stats)
    #expect(highlightsOnly == ClippingLabel(
        rows: [.init(title: "Highlights", value: "12%", symbol: "sun.max.fill")],
        source: .preview
    ))
    #expect(highlightsOnly?.spoken == "Clipping, Highlights 12%, on the preview")

    state.toggleShadows()
    #expect(state.shadowsAnnouncement(stats: stats) == "Shadow clipping on, 0.5% of the frame")
    #expect(state.highlightsOn && state.shadowsOn)
    #expect(state.clippingStyle(thresholds: thresholds, pattern: true) == ClippingStyle(marks: [.highlights, .shadows], thresholds: thresholds, pattern: true))

    let both = state.clippingLabel(for: .cameraJPEG, stats: stats)
    #expect(both == ClippingLabel(
        rows: [
            .init(title: "Highlights", value: "12%", symbol: "sun.max.fill"),
            .init(title: "Shadows", value: "0.5%", symbol: "moon.fill"),
        ],
        source: .cameraJPEG
    ))
    #expect(both?.spoken == "Clipping, Highlights 12%, Shadows 0.5%, on the camera jpeg")

    state.toggleHighlights()
    #expect(state.highlightsAnnouncement(stats: stats) == "Highlight clipping off")
    state.toggleHighlights()
    #expect(state.highlightsAnnouncement(stats: stats) == "Highlight clipping on, 12% of the frame")
    state.toggleHighlights()
    #expect(state.highlightsAnnouncement(stats: stats) == "Highlight clipping off")
    let shadowsOnly = state.clippingLabel(for: .raw, stats: stats)
    #expect(shadowsOnly == ClippingLabel(
        rows: [.init(title: "Shadows", value: "0.5%", symbol: "moon.fill")],
        source: .raw
    ))
    #expect(shadowsOnly?.spoken == "Clipping, Shadows 0.5%, on the raw")

    state.toggleShadows()
    #expect(state.shadowsAnnouncement(stats: stats) == "Shadow clipping off")
    state.toggleShadows()
    #expect(state.shadowsAnnouncement(stats: stats) == "Shadow clipping on, 0.5% of the frame")
    state.toggleShadows()
    #expect(state.shadowsAnnouncement(stats: stats) == "Shadow clipping off")
    #expect(!state.isClippingOn)
    #expect(state.clippingStyle(thresholds: thresholds, pattern: false) == nil)
    #expect(state.clippingLabel(for: .raw, stats: stats) == nil)
}

@Test(arguments: [UInt64(0xE101), 0xE102, 0xE103, 0xE104])
func overlayStateInvariantsUnderRandomTransitions(seed: UInt64) {
    var rng = SeededRNG(seed: seed)
    var state = LoupeOverlayState(
        infoLevel: rng.pick(InfoLevel.allCases),
        peaking: rng.int(in: 0...1) == 0 ? .off(mode: rng.pick(PeakingMode.allCases)) : .on(mode: rng.pick(PeakingMode.allCases))
    )
    let stats = ClippingStats(highlightPixels: 30, shadowPixels: 15, totalPixels: 1000)

    for step in 0..<200 {
        switch rng.int(in: 0...7) {
        case 0: _ = state.cycleInfo()
        case 1: _ = state.setInfoLevel(rng.pick(InfoLevel.allCases))
        case 2: _ = state.togglePeaking()
        case 3: _ = state.switchPeakingMode()
        case 4: _ = state.setPeakingMode(rng.pick(PeakingMode.allCases))
        case 5: state.syncPeakingMode(rng.pick(PeakingMode.allCases))
        case 6: state.toggleHighlights()
        default: state.toggleShadows()
        }

        let context = "seed=\(hex(seed)) step=\(step)"
        #expect(state.showInfoStrip == (state.infoLevel != .off), "\(context): showInfoStrip mismatch")
        #expect(state.showExif == (state.infoLevel == .exif), "\(context): showExif mismatch")

        let source = rng.int(in: 0...4) == 0 ? nil : rng.pick(OverlayPixelSource.allCases)
        let peakingLabel = state.peakingLabel(for: source)
        let peakingStyle = state.peakingStyle { PeakingStyle(mode: state.peakingMode.other) }
        if state.peakingOn {
            #expect(peakingStyle?.mode == state.peakingMode, "\(context): peakingStyle mode mismatch")
            #expect((peakingLabel != nil) == (source != nil), "\(context): peakingLabel presence mismatch")
        } else {
            #expect(peakingStyle == nil, "\(context): peakingStyle must be nil when off")
            #expect(peakingLabel == nil, "\(context): peakingLabel must be nil when off")
        }

        let activeStats: ClippingStats? = rng.int(in: 0...2) == 0 ? nil : stats
        let expectedRows = (state.highlightsOn ? 1 : 0) + (state.shadowsOn ? 1 : 0)
        #expect(state.isClippingOn == (expectedRows > 0), "\(context): isClippingOn mismatch")
        let clippingStyle = state.clippingStyle(thresholds: ClippingThresholds(), pattern: false)
        let clippingLabel = state.clippingLabel(for: source, stats: activeStats)
        if state.isClippingOn {
            #expect(clippingStyle?.marks == state.clippingMarks, "\(context): clippingStyle marks mismatch")
            if let source, activeStats != nil {
                #expect(clippingLabel?.rows.count == expectedRows, "\(context): clippingLabel row count mismatch")
                #expect(clippingLabel?.source == source, "\(context): clippingLabel source mismatch")
            } else {
                #expect(clippingLabel == nil, "\(context): clippingLabel must be nil without source or stats")
            }
        } else {
            #expect(clippingStyle == nil, "\(context): clippingStyle must be nil when off")
            #expect(clippingLabel == nil, "\(context): clippingLabel must be nil when off")
        }
    }
}
