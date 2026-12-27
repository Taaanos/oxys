import AppKit
import Imaging
import Library
import Synchronization

/// The folder panel behind `⇧⌘E` (V-21, V-30, V-39): the usual open panel for a folder, with format, compression,
/// live size estimation, and max-file-size cap controls. It refuses a folder that holds any of the photos: Oxys writes
/// nothing but sidecars into a photographer's folders.
@MainActor
final class ExportPanel: NSObject, NSOpenSavePanelDelegate, NSTextFieldDelegate {
    struct ExportSelection {
        let destination: URL
        let format: ExportFormat
        let sizing: ExportSizing
        let layout: ExportLayout
        let removePrivate: Bool
        let prefixWithSequenceNumber: Bool
    }

    private let sources: [URL]
    private let sessionFolders: [URL]
    private let formats: [ExportFormat]
    private let estimator: ExportSizeEstimator
    private let layoutLock: Mutex<ExportLayout>
    private let showsSequencePrefix: Bool
    private let hasRawSources: Bool

    private let menu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let caption = NSTextField(wrappingLabelWithString: "")

    private let sizingModeLabel = NSTextField(labelWithString: "Compression:")
    private let sizingModeControl = NSSegmentedControl(labels: ["Quality", "Max File Size"], trackingMode: .selectOne, target: nil, action: nil)

    /// V-30: per-format quality (0.50–1.00) persisted in UserDefaults for Developed JPEG and Developed HEIC.
    private let qualityLabel = NSTextField(labelWithString: "Quality:")
    private let qualitySlider = NSSlider(value: 92, minValue: 50, maxValue: 100, target: nil, action: nil)
    private let qualityReadout = NSTextField(labelWithString: "92%")

    /// V-39: live extrapolated estimate for Quality mode.
    private let estimateLabel = NSTextField(labelWithString: "Estimated size:")
    private let estimateSpinner = NSProgressIndicator()
    private let estimateReadout = NSTextField(labelWithString: "—")

    /// V-39: per-photo cap (decimal MB) + stepper for Max File Size mode.
    private let maxSizeLabel = NSTextField(labelWithString: "Max size:")
    private let maxSizeField = NSTextField(string: "")
    private let maxSizeStepper = NSStepper()
    private let maxSizeUnitLabel = NSTextField(labelWithString: "MB per photo")
    private let maxSizeHint = NSTextField(wrappingLabelWithString: "Automatically adjusts quality per photo to fit within the limit. Keeps full resolution.")

    /// V-22: off unless the user turned it on (and then it stays on, the next time).
    private let removePrivate = NSButton(checkboxWithTitle: "Remove location and serial numbers", target: nil, action: nil)

    /// B-50: shown when exporting from the Light Table.
    private let sequencePrefixCheckbox: NSButton

    /// B-29: shown when exporting from a merged view with 2 or more folders.
    private let layoutLabel = NSTextField(labelWithString: "Layout:")
    private let layoutControl = NSSegmentedControl(labels: ["Single folder", "Mirror source folders"], trackingMode: .selectOne, target: nil, action: nil)

    private var jpegQuality: Double
    private var heicQuality: Double
    private var sizingMode: ExportSizingMode
    private var maxFileSizeMB: Double

    private var formatRow: NSGridRow?
    private var sizingModeRow: NSGridRow?
    private var qualityRow: NSGridRow?
    private var estimateRow: NSGridRow?
    private var maxSizeRow: NSGridRow?
    private var maxSizeHintRow: NSGridRow?
    private var layoutRow: NSGridRow?
    private var sequencePrefixRow: NSGridRow?
    private var removePrivateRow: NSGridRow?

    private var estimateState: ExportEstimateState = .idle
    private var estimateTask: Task<Void, Never>?
    private var estimateGeneration = 0

    /// `remembered` is the raw value of the format used last time; `rememberedRemovePrivate` the switch's last state.
    init(sources: [URL], sessionFolders: [URL] = [], sidecars: [URL: URL] = [:], remembered: String?,
         rememberedRemovePrivate: Bool = false, rememberedLayout: String? = nil,
         showsSequencePrefix: Bool = false, rememberedSequencePrefix: Bool = true) {
        self.sources = sources
        self.sessionFolders = sessionFolders
        self.showsSequencePrefix = showsSequencePrefix
        self.hasRawSources = sources.contains { PhotoFormat(pathExtension: $0.pathExtension)?.isRaw == true }
        let samplePrefix = SequencePrefix.prefix(oneBasedIndex: 1, total: max(1, sources.count))
        let secondPrefix = SequencePrefix.prefix(oneBasedIndex: 2, total: max(1, sources.count))
        self.sequencePrefixCheckbox = NSButton(
            checkboxWithTitle: "Prefix filenames with sequence number (\(samplePrefix), \(secondPrefix), …)",
            target: nil,
            action: nil
        )
        self.estimator = ExportSizeEstimator(sources: sources, sidecars: sidecars)
        let initialLayout: ExportLayout = sessionFolders.count >= 2
            ? (rememberedLayout.flatMap(ExportLayout.init(rawValue:)) ?? .singleFolder)
            : .singleFolder
        self.layoutLock = Mutex(initialLayout)

        let defaults = UserDefaults.standard
        let savedJPEG = defaults.object(forKey: "exportJPEGQuality") as? Double ?? 0.92
        let savedHEIC = defaults.object(forKey: "exportHEICQuality") as? Double ?? 0.80
        self.jpegQuality = min(max(savedJPEG, 0.50), 1.0)
        self.heicQuality = min(max(savedHEIC, 0.50), 1.0)
        self.sizingMode = defaults.string(forKey: "exportSizingMode").flatMap(ExportSizingMode.init(rawValue:)) ?? .quality
        let savedMaxMB = defaults.object(forKey: "exportMaxFileSizeMB") as? Double ?? ExportSizing.defaultMaxFileSizeMB
        self.maxFileSizeMB = ExportSizing.clampMaxFileSizeMB(savedMaxMB)

        // A format the system cannot write is not offered.
        formats = ExportFormat.allCases.filter { format in
            format.developedFormat.map(DevelopedRenderer.isSupported) ?? true
        }
        super.init()

        menu.addItems(withTitles: formats.map(Self.title))
        menu.selectItem(at: formats.firstIndex { $0.rawValue == remembered } ?? 0)
        menu.setAccessibilityLabel("Export format")
        menu.target = self
        menu.action = #selector(formatChanged)

        sizingModeLabel.setAccessibilityElement(false)
        sizingModeControl.selectedSegment = sizingMode == .quality ? 0 : 1
        sizingModeControl.target = self
        sizingModeControl.action = #selector(sizingModeChanged)
        sizingModeControl.setAccessibilityLabel("Compression mode")

        qualityLabel.setAccessibilityElement(false)
        qualitySlider.isContinuous = true
        qualitySlider.target = self
        qualitySlider.action = #selector(qualityChanged)
        qualitySlider.setAccessibilityLabel("Export quality")
        qualityReadout.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        qualityReadout.textColor = .secondaryLabelColor
        qualityReadout.setAccessibilityElement(false)

        estimateLabel.setAccessibilityElement(false)
        estimateSpinner.style = .spinning
        estimateSpinner.controlSize = .small
        estimateSpinner.isDisplayedWhenStopped = false
        estimateSpinner.isHidden = true
        estimateSpinner.setAccessibilityElement(false)
        estimateReadout.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        estimateReadout.textColor = .secondaryLabelColor
        estimateReadout.setAccessibilityLabel(sources.count == 1 ? "Estimated file size" : "Estimated total file size")

        maxSizeLabel.setAccessibilityElement(false)
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimum = NSNumber(value: ExportSizing.minMaxFileSizeMB)
        formatter.maximum = NSNumber(value: ExportSizing.maxMaxFileSizeMB)
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 1
        formatter.usesGroupingSeparator = false
        maxSizeField.formatter = formatter
        maxSizeField.alignment = .right
        maxSizeField.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        maxSizeField.delegate = self
        maxSizeField.target = self
        maxSizeField.action = #selector(maxSizeFieldCommitted)
        maxSizeField.setAccessibilityLabel("Maximum file size in megabytes")

        maxSizeStepper.minValue = ExportSizing.minMaxFileSizeMB
        maxSizeStepper.maxValue = ExportSizing.maxMaxFileSizeMB
        maxSizeStepper.increment = 1
        maxSizeStepper.valueWraps = false
        maxSizeStepper.target = self
        maxSizeStepper.action = #selector(maxSizeStepperChanged)
        maxSizeStepper.setAccessibilityLabel("Step maximum file size")

        maxSizeUnitLabel.textColor = .secondaryLabelColor
        maxSizeUnitLabel.setAccessibilityElement(false)

        maxSizeHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        maxSizeHint.textColor = .secondaryLabelColor
        maxSizeHint.preferredMaxLayoutWidth = Self.captionWidth
        maxSizeHint.setAccessibilityElement(false)

        removePrivate.state = rememberedRemovePrivate ? .on : .off
        removePrivate.target = self
        removePrivate.action = #selector(removePrivateChanged)
        removePrivate.setAccessibilityHelp(Self.removePrivateHelp)

        sequencePrefixCheckbox.state = rememberedSequencePrefix ? .on : .off
        sequencePrefixCheckbox.setAccessibilityHelp("Adds zero-padded numbers in Light Table display order so files stay sorted in Finder. Scaling uses 3 or more digits at 100 or more items.")

        layoutLabel.setAccessibilityElement(false)
        layoutControl.selectedSegment = initialLayout == .mirrorSourceFolders ? 1 : 0
        layoutControl.target = self
        layoutControl.action = #selector(layoutChanged)
        layoutControl.setAccessibilityLabel("Export folder layout")

        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .secondaryLabelColor
        caption.preferredMaxLayoutWidth = Self.captionWidth
        caption.setAccessibilityElement(false)   // VoiceOver reads it as the menu's help instead

        syncMaxSizeControls(updateField: true)
        applyCurrentState(triggerEstimate: false)
    }

    /// The caption wraps at this width, so its height is the same whichever format is chosen.
    static let captionWidth: CGFloat = 440

    static func title(_ format: ExportFormat) -> String {
        switch format {
        case .embeddedJPEG: "Embedded JPEG (camera preview, fastest)"
        case .developedJPEG: "Developed JPEG (best compatibility)"
        case .developedHEIC: "Developed HEIC (best compression)"
        }
    }

    /// One short sentence about what the file is, then what it keeps. Shown under the menu.
    static func detail(_ format: ExportFormat) -> String {
        switch format {
        case .embeddedJPEG:
            "The camera’s own JPEG from inside the RAW, unchanged. The fastest choice. Keeps EXIF, GPS location, rating, file dates, and tags."
        case .developedJPEG:
            "Full size, developed by macOS. sRGB, 8-bit: opens the same everywhere. Keeps EXIF, GPS location, rating, file dates, and tags."
        case .developedHEIC:
            "Full size, developed by macOS. Display P3, 10-bit: more colors, smoother gradients. Keeps EXIF, GPS location, rating, file dates, and tags; no maker note."
        }
    }

    /// What the switch takes out, for the VoiceOver help and the summary.
    static let removePrivateHelp = "Takes out the GPS position, camera owner name, camera and lens serial numbers, maker note, and IPTC/XMP place and contact fields. The rating and label stay for a developed file, and not for an unchanged embedded JPEG."

    private var selectedFormat: ExportFormat {
        formats[max(0, menu.indexOfSelectedItem)]
    }

    private func currentQuality(for format: ExportFormat) -> Double {
        format == .developedHEIC ? heicQuality : jpegQuality
    }

    private var currentSizing: ExportSizing {
        switch sizingMode {
        case .quality:
            return .quality(currentQuality(for: selectedFormat))
        case .maxFileSize:
            return .maxFileSize(bytes: ExportSizing.bytes(fromMB: maxFileSizeMB))
        }
    }

    @objc private func formatChanged() {
        applyCurrentState(triggerEstimate: true, clearPreviousEstimate: true)
    }

    @objc private func sizingModeChanged() {
        sizingMode = sizingModeControl.selectedSegment == 1 ? .maxFileSize : .quality
        UserDefaults.standard.set(sizingMode.rawValue, forKey: "exportSizingMode")
        applyCurrentState(triggerEstimate: true)
    }

    @objc private func qualityChanged() {
        let format = selectedFormat
        let pct = Int(round(qualitySlider.doubleValue))
        let q = Double(pct) / 100.0
        qualityReadout.stringValue = "\(pct)%"
        if format == .developedHEIC {
            heicQuality = q
            UserDefaults.standard.set(q, forKey: "exportHEICQuality")
        } else if format == .developedJPEG {
            jpegQuality = q
            UserDefaults.standard.set(q, forKey: "exportJPEGQuality")
        }
        scheduleEstimate(immediate: false)
    }

    @objc private func maxSizeStepperChanged() {
        maxFileSizeMB = ExportSizing.clampMaxFileSizeMB(maxSizeStepper.doubleValue)
        UserDefaults.standard.set(maxFileSizeMB, forKey: "exportMaxFileSizeMB")
        syncMaxSizeControls(updateField: true)
    }

    @objc private func maxSizeFieldCommitted() {
        commitMaxSizeField()
    }

    @objc private func removePrivateChanged() {
        if selectedFormat.isDeveloped && sizingMode == .quality {
            if !copyOnlyLightTable {
            scheduleEstimate(immediate: true)
        }
        }
    }

    @objc private func layoutChanged() {
        let layout: ExportLayout = layoutControl.selectedSegment == 1 ? .mirrorSourceFolders : .singleFolder
        layoutLock.withLock { $0 = layout }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === maxSizeField else { return }
        if let parsed = parseMaxSizeMB(maxSizeField.stringValue) {
            maxFileSizeMB = ExportSizing.clampMaxFileSizeMB(parsed)
            UserDefaults.standard.set(maxFileSizeMB, forKey: "exportMaxFileSizeMB")
            syncMaxSizeControls(updateField: false)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === maxSizeField else { return }
        commitMaxSizeField()
    }

    private func commitMaxSizeField() {
        if let parsed = parseMaxSizeMB(maxSizeField.stringValue) {
            maxFileSizeMB = ExportSizing.clampMaxFileSizeMB(parsed)
        }
        UserDefaults.standard.set(maxFileSizeMB, forKey: "exportMaxFileSizeMB")
        syncMaxSizeControls(updateField: true)
    }

    private func parseMaxSizeMB(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let formatter = maxSizeField.formatter as? NumberFormatter,
           let number = formatter.number(from: trimmed) {
            return number.doubleValue
        }
        return Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }

    private static func formatMBInput(_ mb: Double) -> String {
        let rounded = mb.rounded()
        if abs(mb - rounded) < 0.05 {
            return String(Int(rounded))
        }
        return String(format: "%.1f", mb)
    }

    private func syncMaxSizeControls(updateField: Bool) {
        maxSizeStepper.doubleValue = maxFileSizeMB
        if updateField {
            maxSizeField.stringValue = Self.formatMBInput(maxFileSizeMB)
        }
    }

    private var copyOnlyLightTable: Bool {
        showsSequencePrefix && !hasRawSources
    }

    private func applyCurrentState(triggerEstimate: Bool, clearPreviousEstimate: Bool = false) {
        let format = selectedFormat
        if copyOnlyLightTable {
            caption.stringValue = "Non-RAW photos and videos are copied directly without re-encoding."
            menu.setAccessibilityHelp(caption.stringValue)
            formatRow?.isHidden = true
            sizingModeRow?.isHidden = true
            qualityRow?.isHidden = true
            estimateRow?.isHidden = true
            maxSizeRow?.isHidden = true
            maxSizeHintRow?.isHidden = true
            layoutRow?.isHidden = true
            sequencePrefixRow?.isHidden = false
            removePrivateRow?.isHidden = true
            if triggerEstimate { cancelEstimate() }
            return
        }

        caption.stringValue = Self.detail(format)
        menu.setAccessibilityHelp(Self.detail(format))

        let showDeveloped = format.isDeveloped
        let showQuality = showDeveloped && sizingMode == .quality
        let showMaxSize = showDeveloped && sizingMode == .maxFileSize

        formatRow?.isHidden = false
        sizingModeRow?.isHidden = !showDeveloped
        qualityRow?.isHidden = !showQuality
        estimateRow?.isHidden = !showQuality
        maxSizeRow?.isHidden = !showMaxSize
        maxSizeHintRow?.isHidden = !showMaxSize
        layoutRow?.isHidden = sessionFolders.count < 2
        sequencePrefixRow?.isHidden = !showsSequencePrefix
        removePrivateRow?.isHidden = false

        if format == .developedHEIC {
            let pct = Int(round(heicQuality * 100))
            qualitySlider.doubleValue = Double(pct)
            qualityReadout.stringValue = "\(pct)%"
        } else if format == .developedJPEG {
            let pct = Int(round(jpegQuality * 100))
            qualitySlider.doubleValue = Double(pct)
            qualityReadout.stringValue = "\(pct)%"
        }

        if triggerEstimate {
            if showQuality {
                scheduleEstimate(immediate: true, clearPrevious: clearPreviousEstimate)
            } else {
                cancelEstimate()
            }
        }
    }

    private func cancelEstimate() {
        estimateGeneration += 1
        estimateTask?.cancel()
        estimateTask = nil
        updateEstimateUI(.idle)
    }

    private func scheduleEstimate(immediate: Bool, clearPrevious: Bool = false) {
        guard let developed = selectedFormat.developedFormat, sizingMode == .quality else {
            cancelEstimate()
            return
        }
        let quality = currentQuality(for: selectedFormat)
        let privateOff = removePrivate.state == .on

        estimateGeneration += 1
        let generation = estimateGeneration
        estimateTask?.cancel()

        let previous: ExportSizeEstimate? = if clearPrevious {
            nil
        } else {
            switch estimateState {
            case .estimated(let est): est
            case .estimating(let prev): prev
            default: nil
            }
        }
        updateEstimateUI(.estimating(previous: previous))

        let estimator = self.estimator
        estimateTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(120))
            }
            guard !Task.isCancelled, let self, self.estimateGeneration == generation else { return }
            do {
                let outcome = try await estimator.estimateOutcome(format: developed, quality: quality, removePrivate: privateOff)
                guard !Task.isCancelled, self.estimateGeneration == generation else { return }
                switch outcome {
                case .estimated(let estimate):
                    self.updateEstimateUI(.estimated(estimate))
                case .noRawFiles:
                    self.updateEstimateUI(.noRawFiles)
                case .unavailable:
                    self.updateEstimateUI(.unavailable)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.estimateGeneration == generation else { return }
                self.updateEstimateUI(.unavailable)
            }
        }
    }

    private func updateEstimateUI(_ state: ExportEstimateState) {
        estimateState = state
        switch state {
        case .idle:
            estimateSpinner.stopAnimation(nil)
            estimateSpinner.isHidden = true
            estimateReadout.stringValue = "—"
        case .estimating(let previous):
            estimateSpinner.isHidden = false
            estimateSpinner.startAnimation(nil)
            estimateReadout.stringValue = previous.map(ExportSizeFormatter.formatEstimate) ?? "Estimating…"
        case .estimated(let estimate):
            estimateSpinner.stopAnimation(nil)
            estimateSpinner.isHidden = true
            estimateReadout.stringValue = ExportSizeFormatter.formatEstimate(estimate)
        case .noRawFiles:
            estimateSpinner.stopAnimation(nil)
            estimateSpinner.isHidden = true
            estimateReadout.stringValue = "No RAW files selected"
        case .unavailable:
            estimateSpinner.stopAnimation(nil)
            estimateSpinner.isHidden = true
            estimateReadout.stringValue = "Unavailable"
        }
    }

    /// Shows the panel. Nil when the user cancels.
    func run(lastFolder: String?) -> ExportSelection? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export"
        if showsSequencePrefix {
            panel.message = sources.count == 1
                ? "Choose a folder for 1 Light Table item"
                : "Choose a folder for \(sources.count.formatted()) Light Table items"
        } else {
            panel.message = sources.count == 1 ? "Choose a folder for the exported photo" : "Choose a folder for \(sources.count.formatted()) exported photos"
        }
        if let lastFolder { panel.directoryURL = URL(fileURLWithPath: lastFolder, isDirectory: true) }
        panel.delegate = self

        // A label column and a field column, as in the Save panel: labels right-aligned, controls left-aligned under
        // each other. The grid is pinned 20 pt from the left, the edge of the panel's own controls.
        let label = NSTextField(labelWithString: "Format:")
        label.setAccessibilityElement(false)
        menu.translatesAutoresizingMaskIntoConstraints = false
        menu.widthAnchor.constraint(equalToConstant: 310).isActive = true   // fits all three format labels without truncation

        sizingModeControl.translatesAutoresizingMaskIntoConstraints = false

        qualitySlider.translatesAutoresizingMaskIntoConstraints = false
        qualitySlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        qualityReadout.translatesAutoresizingMaskIntoConstraints = false
        qualityReadout.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let qualityStack = NSStackView(views: [qualitySlider, qualityReadout])
        qualityStack.orientation = .horizontal
        qualityStack.spacing = 8
        qualityStack.alignment = .centerY

        estimateSpinner.translatesAutoresizingMaskIntoConstraints = false
        estimateReadout.translatesAutoresizingMaskIntoConstraints = false
        let estimateStack = NSStackView(views: [estimateSpinner, estimateReadout])
        estimateStack.orientation = .horizontal
        estimateStack.spacing = 6
        estimateStack.alignment = .centerY

        maxSizeField.translatesAutoresizingMaskIntoConstraints = false
        maxSizeField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        maxSizeStepper.translatesAutoresizingMaskIntoConstraints = false
        maxSizeUnitLabel.translatesAutoresizingMaskIntoConstraints = false
        let maxSizeStack = NSStackView(views: [maxSizeField, maxSizeStepper, maxSizeUnitLabel])
        maxSizeStack.orientation = .horizontal
        maxSizeStack.spacing = 6
        maxSizeStack.alignment = .centerY

        removePrivate.translatesAutoresizingMaskIntoConstraints = false
        sequencePrefixCheckbox.translatesAutoresizingMaskIntoConstraints = false
        layoutControl.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSGridView(views: [
            [label, menu],
            [NSGridCell.emptyContentView, caption],
            [sizingModeLabel, sizingModeControl],
            [qualityLabel, qualityStack],
            [estimateLabel, estimateStack],
            [maxSizeLabel, maxSizeStack],
            [NSGridCell.emptyContentView, maxSizeHint],
            [layoutLabel, layoutControl],
            [NSGridCell.emptyContentView, sequencePrefixCheckbox],
            [NSGridCell.emptyContentView, removePrivate],
        ])
        grid.columnSpacing = 8
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.row(at: 0).yPlacement = .center
        grid.row(at: 2).yPlacement = .center
        grid.row(at: 3).yPlacement = .center
        grid.row(at: 4).yPlacement = .center
        grid.row(at: 5).yPlacement = .center
        grid.row(at: 7).yPlacement = .center
        formatRow = grid.row(at: 0)
        sizingModeRow = grid.row(at: 2)
        qualityRow = grid.row(at: 3)
        estimateRow = grid.row(at: 4)
        maxSizeRow = grid.row(at: 5)
        maxSizeHintRow = grid.row(at: 6)
        layoutRow = grid.row(at: 7)
        sequencePrefixRow = grid.row(at: 8)
        removePrivateRow = grid.row(at: 9)
        grid.translatesAutoresizingMaskIntoConstraints = false

        // Measure the tallest state across all (format, compression mode) pairs so switching never resizes or clips.
        let chosenFormatIndex = menu.indexOfSelectedItem
        let chosenMode = sizingMode
        var height: CGFloat = 0
        for (i, format) in formats.enumerated() {
            menu.selectItem(at: i)
            if format.isDeveloped {
                for mode in ExportSizingMode.allCases {
                    sizingMode = mode
                    applyCurrentState(triggerEstimate: false)
                    height = max(height, grid.fittingSize.height)
                }
            } else {
                applyCurrentState(triggerEstimate: false)
                height = max(height, grid.fittingSize.height)
            }
        }
        menu.selectItem(at: chosenFormatIndex)
        sizingMode = chosenMode
        sizingModeControl.selectedSegment = sizingMode == .quality ? 0 : 1
        applyCurrentState(triggerEstimate: false)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: height + 16))
        container.autoresizingMask = [.width]
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
        ])
        panel.accessoryView = container

        if !copyOnlyLightTable {
            scheduleEstimate(immediate: true)
        }
        defer {
            cancelEstimate()
            let estimator = self.estimator
            Task { await estimator.reset() }
        }

        guard panel.runModal() == .OK, let destination = panel.url else { return nil }
        commitMaxSizeField()
        return ExportSelection(
            destination: destination,
            format: selectedFormat,
            sizing: currentSizing,
            layout: layoutLock.withLock { $0 },
            removePrivate: removePrivate.state == .on,
            prefixWithSequenceNumber: showsSequencePrefix && sequencePrefixCheckbox.state == .on
        )
    }

    // MARK: NSOpenSavePanelDelegate

    nonisolated func panel(_ sender: Any, validate url: URL) throws {
        let layout = layoutLock.withLock { $0 }
        if ExportDestinationPlanner.conflictsWithSourceFolder(
            chosenRoot: url,
            sources: sources,
            layout: layout,
            sessionFolders: sessionFolders
        ) {
            throw NSError(domain: "com.thanosam.oxys.export", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Choose Another Folder",
                NSLocalizedRecoverySuggestionErrorKey: "This folder holds the photos. Oxys writes only sidecars into a photo folder.",
            ])
        }
    }
}
