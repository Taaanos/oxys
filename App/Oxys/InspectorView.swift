import Commands
import Imaging
import Library
import Metadata
import SwiftUI

/// The inspector sidebar (M-18, `⌥⌘I`): Histogram, RAW, EXIF and Sidecar for the active photo, in Grid and in Loupe.
/// A click on a row activates it (V-24: there is no key for that): `↑`/`↓` walk the rows, `⌘C`
/// copies the focused one, `Esc` hands the keyboard back to the image. The text can also be selected with the pointer.
struct InspectorView: View {
    let model: SessionModel

    /// Modification time of the sidecar file, read off the main thread when the photo or its decision changes.
    @State private var lastWrite: Date?
    @State private var exif: ExifInfo?
    /// The last histogram Loupe produced. It stays until the next photo's one arrives, so the section keeps its height while culling.
    @State private var lastHistogram: Histogram?

    private var photo: Photo? { model.folder.currentPhoto }

    private struct Key: Equatable {
        let url: URL?
        let decision: Decision?
        let file: URL?
        let unsaved: Bool
    }

    var body: some View {
        let folder = model.folder
        let photo = photo
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let photo {
                    Text(photo.name).font(.headline.monospaced()).textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                    if folder.folders.count >= 2 {
                        Label(folder.folderLabel(for: photo), systemImage: "folder")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(photo.folderURL.path)
                    }
                    if let companion = photo.companion {
                        Text("RAW+JPEG with \(companion.url.lastPathComponent)").font(.callout).foregroundStyle(.secondary)
                    }
                    if let liveVideo = photo.livePhotoVideo {
                        Text("Live Photo with \(liveVideo.url.lastPathComponent)").font(.callout).foregroundStyle(.secondary)
                    } else if let pair = folder.livePhotoPair(for: photo.url), photo.url == pair.video.url {
                        Text("Live Photo video for \(pair.still.name)").font(.callout).foregroundStyle(.secondary)
                    }
                    if let burst = folder.burstMember(for: photo.url) {
                        Text("Stack \(burst.position + 1) of \(burst.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if !photo.isVideo {
                        histogramSection(photo)
                    }
                    if !folderRows.isEmpty { section("Folder") { ForEach(folderRows) { row($0) } } }
                    if let lens = lensRow { section("RAW") { row(lens) } }
                    if photo.isVideo {
                        videoSection
                    } else {
                        exifSection
                    }
                    sidecarSection(photo, folder: folder)
                } else {
                    Text("No Photo Selected").foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.probeScope, "inspector")
        .simultaneousGesture(TapGesture().onEnded { model.releaseKeyboardFromFilterBar() })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector")
        .task(id: photo?.url) {
            // Keep the previous photo's rows until the new ones are ready: clearing first makes the column collapse and regrow on every step.
            guard let photo, !photo.isVideo else { exif = nil; return }
            let info = await model.loupe.exifInfo(for: photo.url)
            if !Task.isCancelled { exif = info }
        }
        .task(id: Key(url: photo?.url, decision: photo?.decision, file: photo?.sidecar.file, unsaved: photo?.sidecar.unsaved ?? false)) {
            lastWrite = nil
            guard let file = photo.flatMap({ folder.sidecarTarget(for: $0) }) else { return }
            lastWrite = await Task.detached { (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }.value
        }
        .onChange(of: rows) { model.inspectorRows = rows.map { ($0.id, $0.label, $0.value) } }
        .onAppear { model.inspectorRows = rows.map { ($0.id, $0.label, $0.value) } }
        .onDisappear { model.deactivateInspector(); model.inspectorRows = [] }
    }

    // MARK: rows

    private struct Row: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
        var warning = false
        var copyText: String { value }
    }

    /// The EXIF rows, then the AF rows from the maker note (V-01), which say "AF data not available" for a brand we do not read.
    private var exifRows: [Row] {
        guard let exif else { return [] }
        return (exif.fields + exif.afFields).map { Row(id: "exif.\($0.label)", label: $0.label, value: $0.value) }
    }

    private var sidecarRows: [Row] {
        guard let photo else { return [] }
        let folder = model.folder
        let side = photo.sidecar
        var rows: [Row] = []
        let target = folder.sidecarTarget(for: photo)
        rows.append(Row(id: "sidecar.file", label: "File", value: target?.path ?? "—"))
        let exists = side.file != nil ? "Yes"
            : side.isEmbedded ? "No (embedded in image)"
            : side.isRead ? "No" : "Not read yet"
        rows.append(Row(id: "sidecar.exists", label: "Exists", value: exists))
        let d = photo.decision
        rows.append(Row(id: "sidecar.rating", label: "Rating",
                        value: d.isReject ? "Rejected" : d.stars == 0 ? "None" : String(repeating: "★", count: d.stars) + String(repeating: "☆", count: 5 - d.stars) + " (\(d.stars))"))
        rows.append(Row(id: "sidecar.label", label: "Label", value: d.label.map { $0.name } ?? side.unknownLabel.map { "\($0) (Custom)" } ?? "None"))
        rows.append(Row(id: "sidecar.saved", label: "Saved", value: side.unsaved ? "No, kept in memory" : "Yes", warning: side.unsaved))
        rows.append(Row(id: "sidecar.lastWrite", label: "Last write", value: lastWrite.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "—"))
        if let problem = side.problem { rows.append(Row(id: "sidecar.problem", label: "Problem", value: "\(problem). The file won’t be overwritten.", warning: true)) }
        if side.unsaved, let failure = folder.lastWriteFailure { rows.append(Row(id: "sidecar.failure", label: "Last error", value: failure, warning: true)) }
        if let outside = side.overwrittenOutsideChange { rows.append(Row(id: "sidecar.outside", label: "Changed outside", value: outside, warning: true)) }
        if let also = side.alsoPresent { rows.append(Row(id: "sidecar.also", label: "Also present", value: "\(also.lastPathComponent), not used")) }
        if folder.unsavedCount > 0 {
            rows.append(Row(id: "sidecar.unsaved", label: "Unsaved in folder", value: "\(folder.unsavedCount)", warning: true))
        }
        return rows
    }

    /// V-19: what the decoder did about the lens for the picture on screen. A RAW (or a RAW+JPEG pair) only; until
    /// its RAW is developed and shown, the picture is the camera's preview.
    private var lensRow: Row? {
        guard let photo, photo.format.isRaw || photo.showsRaw else { return nil }
        return Row(id: "raw.lens", label: "Lens correction", value: developedLens(of: photo)?.title ?? "Camera preview")
    }

    private func developedLens(of photo: Photo) -> LensCorrection? {
        switch model.commands.mode {
        case .loupe:
            let loupe = model.loupe
            return loupe.shown?.url == photo.url && loupe.developState == .raw ? loupe.shownLensCorrection : nil
        case .compare:
            let panes = [model.compare.select, model.compare.candidate]
            return panes.first { $0.shown?.url == photo.url && $0.developState == .raw }?.lensCorrection
        case .grid:
            return nil
        }
    }

    private var folderRows: [Row] {
        guard let photo, model.folder.folders.count >= 2 else { return [] }
        return [
            Row(id: "folder.label", label: "Folder", value: model.folder.folderLabel(for: photo)),
            Row(id: "folder.path", label: "Path", value: photo.folderURL.path),
        ]
    }

    private var videoRows: [Row] {
        guard let photo, photo.isVideo else { return [] }
        if model.commands.mode == .loupe,
           model.loupe.shown?.url == photo.url,
           let duration = model.loupe.video.state.duration {
            return [Row(id: "video.duration", label: "Duration", value: duration.badgeText)]
        }
        return []
    }

    private var rows: [Row] { folderRows + (lensRow.map { [$0] } ?? []) + videoRows + exifRows + sidecarRows }

    // MARK: sections

    @ViewBuilder private func histogramSection(_ photo: Photo) -> some View {
        let loupe = model.loupe
        // No placeholder text: the section appears only when this photo's histogram exists (Grid and Compare have none).
        let current = loupe.shown?.url == photo.url ? loupe.histogram : nil
        let inLoupe = model.commands.mode == .loupe
        if let histogram = current ?? (inLoupe ? lastHistogram : nil) {
            section("Histogram") { HistogramView(histogram: histogram) }
                .onChange(of: current?.luminance) { if let current { lastHistogram = current } }
                .onAppear { if let current { lastHistogram = current } }
        }
    }

    @ViewBuilder private var videoSection: some View {
        if !videoRows.isEmpty {
            section("Video") { ForEach(videoRows) { row($0) } }
        }
    }

    @ViewBuilder private var exifSection: some View {
        section("EXIF") {
            if exifRows.isEmpty {
                Text(exif == nil ? "Reading…" : "No EXIF data").foregroundStyle(.secondary)
            } else {
                ForEach(exifRows) { row($0) }
            }
        }
    }

    @ViewBuilder private func sidecarSection(_ photo: Photo, folder: FolderModel) -> some View {
        section("Sidecar") { ForEach(sidecarRows) { row($0) } }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row(_ row: Row) -> some View {
        let focused = model.inspectorActive && model.inspectorFocusID == row.id
        return VStack(alignment: .leading, spacing: 0) {
            Text(row.label).font(.caption).foregroundStyle(.secondary)
            Text(row.value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(row.warning ? Color.orange : Color.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(focused ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .overlay { if focused { RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { model.activateInspector(at: row.id) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.label), \(row.value)")
        .accessibilityAddTraits(focused ? .isSelected : [])
    }
}
