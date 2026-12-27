import AppKit
import Library
import Observation
import Synchronization
import SwiftUI

/// The background job behind `⇧⌘E` (V-13, V-21): one run at a time, progress while it works, a summary when it ends.
/// It extracts the embedded JPEGs or develops the RAWs to JPEG or HEIC. It reads the originals and writes only into
/// the folder the user chose; nothing blocks a key.
@MainActor
@Observable
final class ExtractJob {
    enum ExportKind {
        case photos(ExportFormat)
        case lightTable(ExportFormat, hasRaw: Bool)

        var format: ExportFormat {
            switch self {
            case .photos(let format), .lightTable(let format, _): format
            }
        }
    }

    enum State {
        case idle
        case running(kind: ExportKind, done: Int, total: Int, folder: URL)
        case finished(kind: ExportKind, summary: ExportSummary)
    }

    private(set) var state = State.idle
    @ObservationIgnored private let cancelFlag = Flag()

    /// Set by the main actor, read between files by the worker.
    nonisolated private final class Flag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set(_ on: Bool) { value.withLock { $0 = on } }
    }

    var isRunning: Bool { if case .running = state { true } else { false } }
    var isShowing: Bool { if case .idle = state { false } else { true } }

    /// Starts the job on a background thread. Does nothing while another job runs. `finished` gets the spoken summary.
    func start(_ sources: [URL], into folder: URL, format: ExportFormat, exactBytes: Bool, sizing: ExportSizing?,
               layout: ExportLayout = .singleFolder, sessionFolders: [URL] = [],
               sidecars: [URL: URL], removePrivate: Bool = false, finished: @escaping @MainActor @Sendable (String) -> Void) {
        guard !isRunning, !sources.isEmpty else { return }
        cancelFlag.set(false)
        let kind: ExportKind = .photos(format)
        state = .running(kind: kind, done: 0, total: sources.count, folder: folder)
        let flag = cancelFlag
        Task.detached(priority: .utility) { [weak self] in
            let lastReport = Mutex(ContinuousClock.now)
            let progress: @Sendable (Int) -> Void = { done in
                // At most about 20 updates a second; the last one is the summary.
                let now = ContinuousClock.now
                let due = lastReport.withLock { last in
                    guard now - last >= .milliseconds(50) else { return false }
                    last = now
                    return true
                }
                if due { Task { @MainActor in self?.report(done) } }
            }
            let cancelled: @Sendable () -> Bool = { flag.isSet }
            let summary: ExportSummary
            if let developed = format.developedFormat {
                summary = DevelopedExporter.run(sources, into: folder, as: developed, sizing: sizing,
                                                layout: layout, sessionFolders: sessionFolders,
                                                sidecars: sidecars, removePrivate: removePrivate,
                                                progress: progress, isCancelled: cancelled)
            } else {
                summary = EmbeddedJPEGExtractor.run(sources, into: folder, exactBytes: exactBytes,
                                                    layout: layout, sessionFolders: sessionFolders,
                                                    sidecars: sidecars,
                                                    removePrivate: removePrivate, progress: progress, isCancelled: cancelled)
            }
            await MainActor.run {
                self?.state = .finished(kind: kind, summary: summary)
                finished(Self.spoken(summary, kind: kind))
            }
        }
    }

    /// Exports a Light Table sequence in display order with optional zero-padded prefixes (ADR-024).
    func startLightTable(
        _ items: [LightTableItem],
        into folder: URL,
        format: ExportFormat,
        exactBytes: Bool,
        sizing: ExportSizing?,
        sidecars: [URL: URL],
        removePrivate: Bool = false,
        prefixWithSequenceNumber: Bool = true,
        finished: @escaping @MainActor @Sendable (String) -> Void
    ) {
        guard !isRunning, !items.isEmpty else { return }
        cancelFlag.set(false)
        let kind: ExportKind = .lightTable(format, hasRaw: items.contains { $0.format.isRaw })
        state = .running(kind: kind, done: 0, total: items.count, folder: folder)
        let flag = cancelFlag
        Task.detached(priority: .utility) { [weak self] in
            let lastReport = Mutex(ContinuousClock.now)
            let progress: @Sendable (Int) -> Void = { done in
                let now = ContinuousClock.now
                let due = lastReport.withLock { last in
                    guard now - last >= .milliseconds(50) else { return false }
                    last = now
                    return true
                }
                if due { Task { @MainActor in self?.report(done) } }
            }
            let cancelled: @Sendable () -> Bool = { flag.isSet }
            let summary = LightTableExporter.run(
                items,
                into: folder,
                format: format,
                exactBytes: exactBytes,
                sizing: sizing,
                sidecars: sidecars,
                removePrivate: removePrivate,
                prefixWithSequenceNumber: prefixWithSequenceNumber,
                progress: progress,
                isCancelled: cancelled
            )
            await MainActor.run {
                self?.state = .finished(kind: kind, summary: summary)
                finished(Self.spoken(summary, kind: kind))
            }
        }
    }

    private func report(_ done: Int) {
        // A late update must not overwrite the summary.
        guard case .running(let kind, _, let total, let folder) = state else { return }
        state = .running(kind: kind, done: done, total: total, folder: folder)
    }

    /// `⌘.` and the Cancel button. The file being written ends whole; the next one is not started.
    func cancel() { cancelFlag.set(true) }

    func dismiss() {
        if case .finished = state { state = .idle }
    }

    static func noun(_ format: ExportFormat, plural: Bool) -> String {
        let name = format == .developedHEIC ? "HEIC" : "JPEG"
        return plural ? name + "s" : name
    }

    static func spoken(_ s: ExportSummary, kind: ExportKind) -> String {
        if case .lightTable(_, let hasRaw) = kind, !hasRaw {
            let itemWord = s.written == 1 ? "item" : "items"
            var parts = [s.cancelled ? "Export canceled. \(s.written.formatted()) of \(s.total.formatted()) items saved"
                         : "Exported \(s.written.formatted()) \(itemWord)"]
            if !s.failed.isEmpty { parts.append("\(s.failed.count.formatted()) failed") }
            return parts.joined(separator: ", ")
        }
        let format = kind.format
        var parts = [s.cancelled ? "Export canceled. \(s.written.formatted()) of \(s.total.formatted()) \(noun(format, plural: true)) saved"
                     : "Exported \(s.written.formatted()) \(noun(format, plural: s.written != 1))"]
        if !s.withoutEmbeddedJPEG.isEmpty { parts.append("\(s.withoutEmbeddedJPEG.count.formatted()) with no embedded JPEG") }
        if !s.couldNotDevelop.isEmpty { parts.append("\(s.couldNotDevelop.count.formatted()) couldn’t be developed") }
        if !s.notRaw.isEmpty { parts.append("\(s.notRaw.count.formatted()) skipped, not RAW") }
        if !s.failed.isEmpty { parts.append("\(s.failed.count.formatted()) failed") }
        if !s.exceededMaxFileSize.isEmpty { parts.append("\(s.exceededMaxFileSize.count.formatted()) saved above size limit at minimum quality") }
        return parts.joined(separator: ", ")
    }
}

/// Progress, then the summary, as a plate at the bottom left. Not modal and never takes focus: `⌘.` cancels or closes it.
struct ExtractPlate: View {
    let job: ExtractJob
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer {
        Group {
            switch job.state {
            case .idle:
                EmptyView()
            case .running(let kind, let done, let total, let folder):
                let heading: String = switch kind {
                case .photos(let format):
                    "\(format.isDeveloped ? "Developing" : "Extracting") \(ExtractJob.noun(format, plural: true)) to \(folder.lastPathComponent)"
                case .lightTable:
                    "Exporting Light Table to \(folder.lastPathComponent)"
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(heading)
                        .font(.callout.weight(.semibold))
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .tint(.white)
                        .accessibilityLabel("Export progress")
                        .accessibilityValue("\(done.formatted()) of \(total.formatted()) files")
                    HStack {
                        Text("\(done.formatted()) of \(total.formatted())").foregroundStyle(Plate.secondary).monospacedDigit()
                        Spacer()
                        Button("Cancel") { job.cancel() }
                    }
                    .font(.callout)
                }
            case .finished(let kind, let summary):
                SummaryView(format: kind.format, summary: summary, job: job)
            }
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .glassPlate(in: .rect(cornerRadius: 10), transition: reduceMotion ? .identity : .materialize)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct SummaryView: View {
    let format: ExportFormat
    let summary: ExportSummary
    let job: ExtractJob
    /// Height of the lists, so the scroll area is no taller than they are.
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(summary.cancelled ? "Export Canceled" : "Export Complete").font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(headline).font(.callout).foregroundStyle(Plate.secondary)
            if summary.exifAdded > 0 {
                Text(note).font(.caption).foregroundStyle(Plate.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if summary.hasProblems || !summary.renamed.isEmpty || !summary.exceededMaxFileSize.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if let cap = summary.maxFileSizeBytes, !summary.exceededMaxFileSize.isEmpty {
                            let capText = ExportSizeFormatter.formatTarget(bytes: cap)
                            list("Saved above \(capText) limit",
                                 summary.exceededMaxFileSize.map { "\($0.name) (\($0.detail))" },
                                 icon: "info.circle",
                                 tint: Plate.secondary,
                                 note: "Even at lowest quality, these files couldn’t fit under \(capText) at full resolution. Saved at the smallest possible size.")
                        }
                        list("No embedded JPEG", summary.withoutEmbeddedJPEG, icon: "exclamationmark.triangle.fill")
                        list("Couldn’t be developed", summary.couldNotDevelop.map { "\($0.name): \($0.detail)" }, icon: "xmark.octagon.fill")
                        list("XMP not copied (the packet couldn’t be read)", summary.xmpSkipped, icon: "exclamationmark.triangle.fill")
                        list("Maker note not copied", summary.makerNoteSkipped, icon: "info.circle", tint: Plate.secondary,
                             note: "It couldn’t be moved into the new file. Most apps don’t read maker notes.")
                        list("File attributes not fully copied", summary.attributeWarnings.map { "\($0.name): \($0.detail)" }, icon: "exclamationmark.triangle.fill")
                        list("Skipped (Not a RAW File)", summary.notRaw, icon: "minus.circle")
                        list("Failed", summary.failed.map { "\($0.name): \($0.detail)" }, icon: "xmark.octagon.fill")
                        list("Renamed (Name Already Exists)", summary.renamed.map { "\($0.name) → \($0.detail)" }, icon: "arrow.right.circle", tint: Plate.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                // A scroll view takes all the height it may; this one is only as tall as its lists, up to 160 pt.
                .frame(height: listHeight > 0 ? min(listHeight, 160) : 160)
            }
            HStack {
                if let folder = summary.destination, summary.written > 0 {
                    Button("Show in Finder") { NSWorkspace.shared.open(folder) }
                }
                Spacer()
                Button("Close") { job.dismiss() }
            }
            .font(.callout)
        }
    }

    /// What the written files carry, in one paragraph.
    private var note: String {
        let what = summary.removedPrivate
            ? ["EXIF"] + (summary.xmpAdded > 0 ? ["XMP (rating and label)"] : [])
            : ["EXIF"] + (format.isDeveloped ? ["GPS"] : []) + (summary.xmpAdded > 0 ? ["XMP (rating and label)"] : [])
        let list = what.formatted(.list(type: .and, width: .standard))
        let destination = summary.exifAdded == summary.written
            ? (summary.written == 1 ? "the file" : "all \(summary.written.formatted()) files")
            : "\(summary.exifAdded.formatted()) of \(summary.written.formatted()) files"
        var text = "Copied the RAW’s \(list) to \(destination). File dates, permissions, and extended attributes were copied."
        if summary.removedPrivate { text += " Location, owner name, serial numbers, and the maker note were removed." }
        switch format {
        case .embeddedJPEG: text += " The image data is unchanged."
        case .developedJPEG: text += " Developed at the decoder’s defaults, as sRGB."
        case .developedHEIC: text += " Developed at the decoder’s defaults, as 10-bit Display P3. HEIC files don’t store maker notes."
        }
        if format.isDeveloped, let cap = summary.maxFileSizeBytes {
            text += " Capped at \(ExportSizeFormatter.formatTarget(bytes: cap)) per file."
        }
        return text
    }

    private var headline: String {
        let saved = "\(summary.written.formatted()) of \(summary.total.formatted()) saved to \(summary.destination?.lastPathComponent ?? "the folder")."
        return saved
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [String], icon: String, tint: Color = Plate.warning, note: String? = nil) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                PlateLabel(text: "\(title) (\(items.count.formatted()))", systemImage: icon, tint: tint).font(.callout)
                if let note { Text(note).font(.caption).foregroundStyle(Plate.secondary).fixedSize(horizontal: false, vertical: true) }
                ForEach(items.prefix(50), id: \.self) { Text($0).font(.caption).lineLimit(1).truncationMode(.middle) }
                if items.count > 50 { Text("and \((items.count - 50).formatted()) more").font(.caption).foregroundStyle(Plate.secondary) }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
