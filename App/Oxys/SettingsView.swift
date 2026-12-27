import AppKit
import Canvas
import Commands
import Imaging
import Library
import UniformTypeIdentifiers
import Sidecar
import SwiftUI

/// The Settings window (`⌘,`, M-22). Values live in user defaults and apply at once; the keymap keeps its own file (M-05).
struct SettingsView: View {
    let store: AppStore

    var body: some View {
        TabView {
            GeneralPane(center: store.fallbackCommands).tabItem { Label("General", systemImage: "gearshape") }
            MediaPane(center: store.fallbackCommands).tabItem { Label("Media", systemImage: "photo.stack") }
            KeysPane(store: store).tabItem { Label("Keys", systemImage: "keyboard") }
            AnalysisPane(center: store.fallbackCommands).tabItem { Label("Analysis", systemImage: "scope") }
            MemoryPane(featurePrintCache: store.featurePrintCache, airDropCache: store.airDropCache).tabItem { Label("Memory", systemImage: "memorychip") }
            SharingPane().tabItem { Label("Sharing", systemImage: "square.and.arrow.up") }
            EditorsPane(store: store.editors, center: store.fallbackCommands).tabItem { Label("Editors", systemImage: "square.and.pencil") }
        }
        .frame(width: 540)
        .scenePadding()
        .background(SettingsWindowTag(store: store))
    }
}

/// Tells the app store and command center which window is Settings, so the key monitor leaves its keys alone (V-14).
private struct SettingsWindowTag: NSViewRepresentable {
    let store: AppStore

    final class TagView: NSView {
        weak var store: AppStore?
        override func viewDidMoveToWindow() {
            store?.settingsWindow = window
            store?.fallbackCommands.settingsWindow = window
        }
    }

    func makeNSView(context: Context) -> TagView {
        let view = TagView()
        view.store = store
        return view
    }

    func updateNSView(_ view: TagView, context: Context) { view.store = store }
}

private struct GeneralPane: View {
    let center: CommandCenter
    @AppStorage("autoAdvance") private var autoAdvance = false
    @AppStorage("reopenLastFolder") private var reopenLastFolder = true
    @AppStorage("sidecarNaming") private var naming = SidecarNaming.stem.rawValue

    var body: some View {
        Form {
            Section("Workflow") {
                Toggle(isOn: $reopenLastFolder) {
                    Text("Reopen the last folder at launch")
                    Text("Each folder remembers its photo, sort, and selection, and any decision that couldn’t be saved.")
                }
                Toggle(isOn: $autoAdvance) {
                    Text("Advance after rating, label, or reject")
                    Text("Hold ⇧ with a key to apply it and stay on the photo. To switch this on and off, use \(center.keyPhrase("cull.autoAdvance", menu: "Auto-Advance After Rating in the Photo menu")).")
                }
                StackingControls(
                    label: "Stacking",
                    subtitle: "Groups photos by capture time. Use \(center.keyPhrase("cull.rejectBurstRest", menu: "Reject Rest of Stack in the Photo menu")) to reject unstarred frames in a stack."
                )
            }
            Section {
                Picker("Sidecar name", selection: $naming) {
                    Text("name.xmp  (Lightroom, FastRawViewer)").tag(SidecarNaming.stem.rawValue)
                    Text("name.ext.xmp  (darktable style)").tag(SidecarNaming.fullName.rawValue)
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("Sidecars")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    footerNote("Set RawTherapee’s “XMP sidecar style” to match: Adobe for name.xmp, darktable for name.ext.xmp.")
                    footerNote("Sidecars that already exist aren’t renamed. New ones use this style, and a photo that only has the other style keeps using that file; the inspector shows which one.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .scrollDisabled(true)
    }
}

private struct MediaPane: View {
    let center: CommandCenter
    @AppStorage("rawMode") private var rawMode = RawMode.default.rawValue
    @AppStorage("rawAutoActual") private var rawAutoActual = true
    @AppStorage("rawLensCorrection") private var lensCorrection = false
    @AppStorage("pairRawJpeg") private var pairRawJpeg = true
    @AppStorage(LivePhotoSettings.defaultExpansionModeKey) private var livePhotoGridMode = LivePhotoExpansionState.DefaultMode.collapsed.rawValue
    @AppStorage(LivePhotoSettings.autoplayInLoupeKey) private var livePhotoAutoplay = true
    @AppStorage(LivePhotoSettings.deletePreferenceKey) private var livePhotoDeletePreference = LivePhotoDeletePreference.ask.rawValue

    var body: some View {
        Form {
            Section {
                Picker("RAW development", selection: $rawMode) {
                    ForEach(RawMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                Toggle(isOn: $rawAutoActual) {
                    Text("Automatic RAW at 1:1")
                    Text("In On Demand mode, 1:1 decodes the RAW when the preview has fewer pixels than the sensor.")
                }
                .disabled(rawMode == RawMode.never.rawValue)
                Toggle(isOn: $lensCorrection) {
                    Text("Lens correction for RAW")
                    Text("Applies only to cameras that the system decoder supports. Other cameras aren’t changed. Use \(center.keyPhrase("zoom.lensCorrection", menu: "Lens Correction in the View menu")).")
                }
                .disabled(rawMode == RawMode.never.rawValue)
            } header: {
                Text("RAW Development")
            } footer: {
                footerNote("Never shows previews only. On Demand decodes when you use \(center.keyPhrase("zoom.raw", menu: "Develop RAW in the View menu")). Always decodes every RAW. To switch to Always until you quit, use \(center.keyPhrase("zoom.rawAlways", menu: "Always Develop RAW in the View menu")).")
            }
            Section("RAW+JPEG") {
                Toggle(isOn: $pairRawJpeg) {
                    Text("Show a RAW and its JPEG as one photo")
                    Text("A rating goes to both files. Switching this changes the open folder at once.")
                }
            }
            Section("Live Photos") {
                Picker("In Grid", selection: $livePhotoGridMode) {
                    ForEach(LivePhotoExpansionState.DefaultMode.allCases, id: \.rawValue) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                Toggle(isOn: $livePhotoAutoplay) {
                    Text("Autoplay in Loupe")
                    Text("Play the Live Photo video once silently when opened in Loupe. Press and hold to replay.")
                }
                Picker("When Deleting", selection: $livePhotoDeletePreference) {
                    ForEach(LivePhotoDeletePreference.allCases, id: \.rawValue) { pref in
                        Text(pref.title).tag(pref.rawValue)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .scrollDisabled(true)
    }
}

private struct SharingPane: View {
    @AppStorage(AirDropSettings.formatKey) private var airDropFormat = AirDropSettings.defaultFormat.rawValue
    @AppStorage(AirDropSettings.removePrivateKey) private var removePrivate = false

    var body: some View {
        Form {
            Section {
                Picker("RAW format", selection: $airDropFormat) {
                    ForEach(AirDropSettings.availableFormats, id: \.rawValue) { format in
                        Text(AirDropSettings.settingsTitle(for: format)).tag(format.rawValue)
                    }
                }
                Toggle("Remove location and serial numbers", isOn: $removePrivate)
            } header: {
                Text("Direct Sharing")
            } footer: {
                footerNote("RAW files (including RAW+JPEG pairs) develop to this format and stay cached for the session. Non-RAW photos and videos send unchanged. These settings apply to AirDrop and LocalSend when installed. The privacy switch shares its setting with Export.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .scrollDisabled(true)
    }
}

/// Settings → Analysis (V-06, V-07): focus peaking and clipping overlays in one pane.
private struct AnalysisPane: View {
    let center: CommandCenter
    @AppStorage(PeakingSettings.modeKey) private var mode = PeakingMode.edges.rawValue
    @AppStorage(PeakingSettings.redKey) private var red = Double(PeakingStyle.defaultColor.x)
    @AppStorage(PeakingSettings.greenKey) private var green = Double(PeakingStyle.defaultColor.y)
    @AppStorage(PeakingSettings.blueKey) private var blue = Double(PeakingStyle.defaultColor.z)
    @AppStorage(PeakingSettings.sensitivityKey) private var sensitivity = PeakingStyle.defaultSensitivity
    @AppStorage(ClippingSettings.highlightKey) private var highlight = ClippingThresholds.defaultHighlight
    @AppStorage(ClippingSettings.shadowKey) private var shadow = ClippingThresholds.defaultShadow
    @AppStorage(ClippingSettings.patternKey) private var pattern = false

    private var color: Binding<Color> {
        Binding(get: { Color(.sRGB, red: red, green: green, blue: blue) },
                set: { new in
                    guard let converted = NSColor(new).usingColorSpace(.sRGB) else { return }
                    (red, green, blue) = (Double(converted.redComponent), Double(converted.greenComponent), Double(converted.blueComponent))
                })
    }

    var body: some View {
        Form {
            Section {
                Picker("Mode", selection: $mode) {
                    ForEach(PeakingMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.radioGroup)
                ColorPicker("Color", selection: color, supportsOpacity: false)
                LabeledContent("Sensitivity") {
                    Slider(value: $sensitivity, in: 0...1) {
                        Text("Sensitivity")
                    } minimumValueLabel: {
                        Text("Strict")
                    } maximumValueLabel: {
                        Text("Loose")
                    }
                    .accessibilityValue("\(Int((sensitivity * 100).rounded())) percent")
                }
                Button("Reset Peaking to Defaults") { PeakingSettings.reset() }
            } header: {
                Text("Focus Peaking")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    footerNote("Edges marks the outlines of what is sharp. Fine Detail marks small detail and texture, and shows more noise. To switch between them in Loupe, use \(center.keyPhrase("overlay.peakingMode", menu: "Peaking Mode in the View menu")).")
                    footerNote("Strict marks only the strongest edges. Loose marks faint ones too. Magenta is rare in photos, so it stands out.")
                }
            }

            Section {
                Stepper(value: $highlight, in: ClippingThresholds.highlightRange) {
                    LabeledContent("Highlights from", value: "\(highlight)%")
                }
                Stepper(value: $shadow, in: ClippingThresholds.shadowRange) {
                    LabeledContent("Shadows up to", value: "\(shadow)%")
                }
                Toggle("Stripes instead of solid color", isOn: $pattern)
                Button("Reset Clipping to Defaults") { ClippingSettings.reset() }
            } header: {
                Text("Highlight and Shadow Clipping")
            } footer: {
                footerNote("\(center.keyPhrase("overlay.highlights", menu: "Highlight Clipping in the View menu").sentenceCased) marks highlights in red and \(center.keyPhrase("overlay.shadows", menu: "Shadow Clipping in the View menu")) marks shadows in blue. A highlight has any channel at or above its threshold; a shadow has all channels at or below. To open the same values in Loupe, use \(center.keyPhrase("overlay.clippingThresholds", menu: "Clipping Thresholds in the View menu")).")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .scrollDisabled(true)
    }
}

/// Settings → Memory: the two cache limits. Each stores 0 for Automatic.
private struct MemoryPane: View {
    let featurePrintCache: FeaturePrintCache
    let airDropCache: AirDropShareCache
    @AppStorage("prefetchBudgetMB") private var budgetMB = 0
    @AppStorage("rawCacheCount") private var rawCount = 0
    /// What the slider shows while Automatic is on, and what returns when Custom is chosen.
    @State private var manualMB = 2048
    @State private var manualRawCount = LoupeController.automaticRawCount
    /// Bytes in the thumbnail cache; nil until the first measurement (V-23).
    @State private var thumbnailBytes: Int?
    /// Bytes in the feature-print cache; nil until the first measurement (B-62).
    @State private var featurePrintBytes: Int?
    /// Bytes in the AirDrop session cache; nil until the first measurement (ADR-022).
    @State private var airDropBytes: Int?
    @State private var cacheClearNote: String?

    private static let step = 256
    private static let physicalMemoryBytes = ProcessInfo.processInfo.physicalMemory
    private static let automaticMB = FrameCacheBudgetGuidance.automaticBudgetBytes(physicalMemoryBytes: physicalMemoryBytes) >> 20
    private static let maxMB = max(1024, Int(physicalMemoryBytes >> 20))
    private static let maxRawCount = 1000

    private var budgetGuidance: FrameCacheBudgetGuidance {
        FrameCacheBudgetGuidance.classify(configuredMB: budgetMB, physicalMemoryBytes: Self.physicalMemoryBytes)
    }

    private var isBudgetAutomatic: Binding<Bool> {
        Binding(get: { budgetMB == 0 }, set: { budgetMB = $0 ? 0 : manualMB })
    }

    private var megabytes: Binding<Int> {
        Binding(get: { budgetMB == 0 ? Self.automaticMB : budgetMB },
                set: { value in
                    let clamped = min(max(value, Self.step), Self.maxMB)
                    manualMB = clamped
                    if budgetMB != 0 { budgetMB = clamped }
                })
    }

    private var gigabytes: Binding<Double> {
        Binding(get: { Double(megabytes.wrappedValue) / 1024 },
                set: { megabytes.wrappedValue = Int(($0 * 1024).rounded()) })
    }

    private var isCountAutomatic: Binding<Bool> {
        Binding(get: { rawCount == 0 }, set: { rawCount = $0 ? 0 : manualRawCount })
    }

    private var count: Binding<Int> {
        Binding(get: { rawCount == 0 ? LoupeController.automaticRawCount : rawCount },
                set: { value in
                    let clamped = min(max(value, 1), Self.maxRawCount)
                    manualRawCount = clamped
                    if rawCount != 0 { rawCount = clamped }
                })
    }

    var body: some View {
        Form {
            Section {
                Picker("Limit", selection: isBudgetAutomatic) {
                    Text("Automatic").tag(true)
                    Text("Custom").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Frame cache size mode")
                if budgetMB == 0 {
                    LabeledContent("Size", value: Self.gigabytesText(Self.automaticMB))
                } else {
                    LabeledContent("Size") {
                        HStack {
                            Slider(value: Binding(get: { Double(megabytes.wrappedValue) },
                                                  set: { megabytes.wrappedValue = Int($0 / Double(Self.step)) * Self.step }),
                                   in: Double(Self.step)...Double(Self.maxMB))
                                .frame(minWidth: 140)
                                .accessibilityLabel("Frame cache size")
                                .accessibilityValue("\(megabytes.wrappedValue) megabytes")
                            TextField("GB", value: gigabytes, format: .number.precision(.fractionLength(0...2)))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 56)
                                .accessibilityLabel("Frame cache size in gigabytes")
                            Text("GB").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Frame Cache")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    footerNote("Oxys caches decoded Loupe frames up to this limit. Automatic uses 2 GB, or a quarter of RAM when less. Linear culling rarely benefits above 2–4 GB because prefetch holds only nearby frames.")
                    switch budgetGuidance {
                    case .automatic, .withinTypicalRange:
                        EmptyView()
                    case .aboveTypicalCullingBenefit:
                        footerNote("Limits above 4 GB keep older Loupe frames in memory without speeding up linear culling.")
                    case .exceedsHalfPhysicalMemory:
                        Label("Limits above half of system memory can cause memory pressure or swap.", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section {
                Picker("Limit", selection: isCountAutomatic) {
                    Text("Automatic").tag(true)
                    Text("Custom").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Cached RAW frames mode")
                if rawCount == 0 {
                    LabeledContent("Maximum", value: "\(LoupeController.automaticRawCount) frames")
                } else {
                    LabeledContent("Maximum") {
                        HStack {
                            // Exponential: the slider position is the logarithm of the count, so 1 to 20 keep room.
                            Slider(value: Binding(get: { log(Double(count.wrappedValue)) / log(Double(Self.maxRawCount)) },
                                                  set: { count.wrappedValue = Int(pow(Double(Self.maxRawCount), $0).rounded()) }),
                                   in: 0...1)
                                .frame(minWidth: 140)
                                .accessibilityLabel("Cached RAW frames")
                                .accessibilityValue("\(count.wrappedValue) frames")
                            TextField("Frames", value: count, format: .number.grouping(.never))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 56)
                                .accessibilityLabel("Cached RAW frames, number")
                            Text("frames").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Cached RAW Frames")
            } footer: {
                footerNote("Limited by the frame cache size above. If cached RAW frames exceed that limit, the oldest ones are evicted first.")
            }

            Section {
                LabeledContent("Thumbnails") {
                    HStack {
                        Text(thumbnailBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…")
                            .monospacedDigit()
                            .accessibilityLabel("Thumbnail cache size")
                        Button("Clear Thumbnail Cache") { clearThumbnails() }
                            .disabled((thumbnailBytes ?? 0) == 0)
                    }
                }
                LabeledContent("Feature prints") {
                    HStack {
                        Text(featurePrintBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…")
                            .monospacedDigit()
                            .accessibilityLabel("Feature-print cache size")
                        Button("Clear Feature-Print Cache") { clearFeaturePrints() }
                            .disabled((featurePrintBytes ?? 0) == 0)
                    }
                }
                LabeledContent("Share cache") {
                    HStack {
                        Text(airDropBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…")
                            .monospacedDigit()
                            .accessibilityLabel("Share cache size")
                        Button("Clear Share Cache") { clearAirDropCache() }
                            .disabled((airDropBytes ?? 0) == 0)
                    }
                }
                if let cacheClearNote {
                    Text(cacheClearNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Disk Caches")
            } footer: {
                footerNote("Thumbnails are cached (up to 2 GB) so Grid opens quickly. Feature prints are cached (up to 256 MB) so Similar Photos reopens quickly. Direct share files are cached for the session (up to 512 MB) so repeat shares send immediately. Clearing removes only cached data, which is recreated as needed. Your photos, decisions, and recent folders aren’t affected.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .scrollDisabled(true)
        .onAppear {
            if budgetMB > 0 { manualMB = budgetMB }
            if rawCount > 0 { manualRawCount = rawCount }
            refreshDiskCacheBytes()
        }
    }

    private func refreshDiskCacheBytes() {
        let fpCache = featurePrintCache
        let shareCache = airDropCache
        Task.detached {
            let thumbs = FrameLoader.sharedThumbnails.totalBytes
            let prints = fpCache.totalBytes
            let airDrop = shareCache.totalBytes
            await MainActor.run {
                thumbnailBytes = thumbs
                featurePrintBytes = prints
                airDropBytes = airDrop
            }
        }
    }

    private func clearThumbnails() {
        Task.detached {
            let freed = FrameLoader.sharedThumbnails.clear()
            let remaining = FrameLoader.sharedThumbnails.totalBytes
            await MainActor.run {
                thumbnailBytes = remaining
                let phrase = freed > 0
                    ? "Cleared \(freed.formatted(.byteCount(style: .file))) from thumbnail cache."
                    : "Thumbnail cache cleared."
                cacheClearNote = phrase
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    private func clearFeaturePrints() {
        let fpCache = featurePrintCache
        Task.detached {
            let freed = fpCache.clear()
            let remaining = fpCache.totalBytes
            await MainActor.run {
                featurePrintBytes = remaining
                let phrase = freed > 0
                    ? "Cleared \(freed.formatted(.byteCount(style: .file))) from feature-print cache."
                    : "Feature-print cache cleared."
                cacheClearNote = phrase
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    private func clearAirDropCache() {
        let shareCache = airDropCache
        Task.detached {
            let freed = shareCache.clear()
            let remaining = shareCache.totalBytes
            await MainActor.run {
                airDropBytes = remaining
                let phrase = freed > 0
                    ? "Cleared \(freed.formatted(.byteCount(style: .file))) from share cache."
                    : "Share cache cleared."
                cacheClearNote = phrase
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: phrase, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    private static func gigabytesText(_ mb: Int) -> String {
        (Double(mb) / 1024).formatted(.number.precision(.fractionLength(0...2))) + " GB"
    }
}

private func footerNote(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
}

/// Settings → Editors (V-12): the apps `⌘E` can open photos in. Missing ones stay listed and cannot be the default.
private struct EditorsPane: View {
    let store: EditorStore
    let center: CommandCenter

    var body: some View {
        let installedEditors = store.editors.filter { store.isInstalled($0) }
        Form {
            Section {
                if installedEditors.isEmpty {
                    Picker("Default editor", selection: .constant("")) {
                        Text("None installed").tag("")
                    }
                    .disabled(true)
                } else {
                    Picker("Default editor", selection: Binding(
                        get: { store.defaultEditor?.id ?? "" },
                        set: { store.setDefault($0.isEmpty ? nil : $0) })) {
                        ForEach(installedEditors) { editor in
                            Text(editor.name).tag(editor.id)
                        }
                    }
                }
            }

            Section {
                ForEach(store.editors) { editor in
                    let appURL = store.appURL(for: editor)
                    let installed = appURL != nil
                    HStack(spacing: 8) {
                        if let appURL {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                                .resizable()
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "app.dashed")
                                .frame(width: 18, height: 18)
                                .foregroundStyle(.secondary)
                        }
                        Text(editor.name)
                        Spacer()
                        if !installed {
                            Text("Not Installed")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        if !editor.isPreset {
                            Button("Remove") { store.remove(editor.id) }
                                .accessibilityLabel("Remove \(editor.name)")
                        }
                    }
                    .opacity(installed ? 1 : 0.6)
                }
                Button("Add Editor…") { addEditor() }
            } header: {
                Text("Configured Editors")
            } footer: {
                footerNote("\(center.keyPhrase("file.edit", menu: "Edit in External Editor in the Photo menu").sentenceCased) opens the selected photos in the default editor. \(center.keyPhrase("file.editIn", menu: "Edit In in the Photo menu").sentenceCased) asks which one. A RAW with its JPEG opens as the RAW. Oxys writes the newest ratings to the sidecars first. Lightroom Classic may only start, or ask to import, instead of opening the files.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .scrollDisabled(true)
    }

    private func addEditor() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        if panel.runModal() == .OK, let url = panel.url { store.add(appAt: url) }
    }
}
