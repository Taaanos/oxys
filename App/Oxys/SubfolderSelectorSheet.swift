import AppKit
import Library
import SwiftUI

/// Native sheet for selecting photo-bearing subfolders before opening or adding a nested directory (B-28).
struct SubfolderSelectorSheet: View {
    private enum ScanPhase: Equatable {
        case scanning
        case loaded(FolderTreeScanResult)
        case failed(String)
    }

    let model: SessionModel
    let request: SessionModel.SubfolderSelectorRequest

    @State private var phase: ScanPhase = .scanning
    @State private var selector = FolderTreeSelectorState()

    var body: some View {
        let filteredNodes: [FolderTreeNode] = {
            guard case .loaded(let result) = phase else { return [] }
            return selector.filteredNodes(from: result.children)
        }()
        let selectedURLs = selector.selectedFolders(in: filteredNodes)
        let counts = selector.selectedCounts(in: filteredNodes)

        VStack(alignment: .leading, spacing: 12) {
            header(filteredNodes: filteredNodes)
            Divider()
            content(filteredNodes: filteredNodes)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer(selectedURLs: selectedURLs, counts: counts)
        }
        .padding(16)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 500)
        .task(id: request.id) {
            phase = .scanning
            do {
                let result = try await FolderTreeScanner.scan(roots: request.rootURLs)
                guard !Task.isCancelled else { return }
                phase = .loaded(result)
            } catch is CancellationError {
                return
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    @ViewBuilder
    private func header(filteredNodes: [FolderTreeNode]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                let heading = request.rootURLs.count == 1
                    ? "Select Subfolders in \(request.rootURL.lastPathComponent)"
                    : "Select Subfolders in \(request.rootURLs.count) Folders"
                let subheading = request.rootURLs.count == 1
                    ? request.rootURL.path
                    : request.rootURLs.map(\.lastPathComponent).joined(separator: ", ")
                Text(heading)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(subheading)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 10) {
                InlineSearchField(prompt: "Filter folders (e.g. a7c, -non-raw)", text: $selector.searchQuery)
                Toggle("RAW only", isOn: $selector.rawOnly)
                    .toggleStyle(.checkbox)
                Button("Select All") {
                    selector.selectAll(in: filteredNodes)
                }
                .disabled(filteredNodes.isEmpty)
                Button("Select None") {
                    selector.selectNone(in: filteredNodes)
                }
                .disabled(filteredNodes.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func content(filteredNodes: [FolderTreeNode]) -> some View {
        switch phase {
        case .scanning:
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                Text("Scanning subfolders…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let message):
            ContentUnavailableView {
                Label("Can’t Scan Subfolders", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loaded(let result):
            if result.isEmpty {
                ContentUnavailableView {
                    Label("No Photos in Subfolders", systemImage: "folder")
                } description: {
                    Text("No supported photo files were found under this folder.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredNodes.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Subfolders", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Adjust the folder filter or turn off RAW only.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    OutlineGroup(filteredNodes, children: \.children) { node in
                        SubfolderRow(
                            node: node,
                            state: selector.checkState(for: node),
                            rawOnly: selector.rawOnly,
                            onToggle: { selector.toggle(node) }
                        )
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    @ViewBuilder
    private func footer(selectedURLs: [URL], counts: (folders: Int, raw: Int, nonRaw: Int, video: Int)) -> some View {
        HStack(spacing: 10) {
            Text(Self.summaryText(folders: counts.folders, raw: counts.raw, nonRaw: counts.nonRaw, video: counts.video))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("Cancel", role: .cancel) {
                model.dismissSubfolderSelector()
            }
            .keyboardShortcut(.cancelAction)
            Button("Open as Tabs") {
                model.openSubfoldersAsTabs(selectedURLs, mode: request.mode)
            }
            .disabled(selectedURLs.isEmpty)
            Button("Open Merged") {
                model.openSubfoldersMerged(selectedURLs, mode: request.mode)
            }
            .disabled(selectedURLs.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
    }

    private static func summaryText(folders: Int, raw: Int, nonRaw: Int, video: Int) -> String {
        guard folders > 0 else { return "No folders selected" }
        let folderPart = folders == 1 ? "1 folder" : "\(folders.formatted()) folders"
        let countPart = countLabel(raw: raw, nonRaw: nonRaw, video: video)
        return countPart.isEmpty ? folderPart : "\(folderPart) · \(countPart)"
    }

    static func countLabel(raw: Int, nonRaw: Int, video: Int) -> String {
        var parts: [String] = []
        if raw > 0 {
            parts.append("\(raw.formatted()) RAW")
        }
        if nonRaw > 0 {
            parts.append("\(nonRaw.formatted()) non-RAW")
        }
        if video > 0 {
            parts.append(video == 1 ? "1 video" : "\(video.formatted()) videos")
        }
        return parts.joined(separator: " · ")
    }
}

private struct SubfolderRow: View {
    let node: FolderTreeNode
    let state: FolderCheckState
    let rawOnly: Bool
    let onToggle: () -> Void

    var body: some View {
        let hasDirect = node.directCount(rawOnly: rawOnly) > 0
        let rawCount = hasDirect ? node.directRawCount : node.totalRawCount
        let nonRawCount = rawOnly ? 0 : (hasDirect ? node.directNonRawCount : node.totalNonRawCount)
        let videoCount = rawOnly ? 0 : (hasDirect ? node.directVideoCount : node.totalVideoCount)
        let countsText = SubfolderSelectorSheet.countLabel(raw: rawCount, nonRaw: nonRawCount, video: videoCount)

        HStack(spacing: 8) {
            TriStateCheckbox(state: state, accessibilityLabel: node.name, onToggle: onToggle)
                .frame(width: 18, height: 18)
            Image(systemName: "folder")
                .foregroundStyle(hasDirect ? .primary : .secondary)
                .accessibilityHidden(true)
            Text(node.name)
                .foregroundStyle(hasDirect ? .primary : .secondary)
                .lineLimit(1)
            Spacer()
            if !countsText.isEmpty {
                Text(countsText)
                    .font(.caption)
                    .foregroundStyle(hasDirect ? .secondary : .tertiary)
                    .monospacedDigit()
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(node.name), \(stateLabel), \(countsText)")
        .accessibilityAction { onToggle() }
    }

    private var stateLabel: String {
        switch state {
        case .checked: "checked"
        case .mixed: "partially checked"
        case .unchecked: "unchecked"
        }
    }
}

private struct TriStateCheckbox: NSViewRepresentable {
    let state: FolderCheckState
    let accessibilityLabel: String
    let onToggle: () -> Void

    final class Coordinator: NSObject {
        var onToggle: () -> Void

        init(onToggle: @escaping () -> Void) {
            self.onToggle = onToggle
        }

        @objc func handleClick(_ sender: NSButton) {
            onToggle()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onToggle: onToggle)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.handleClick(_:)))
        button.allowsMixedState = true
        button.controlSize = .regular
        button.setAccessibilityLabel(accessibilityLabel)
        applyState(to: button)
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.onToggle = onToggle
        nsView.setAccessibilityLabel(accessibilityLabel)
        applyState(to: nsView)
    }

    private func applyState(to button: NSButton) {
        let target: NSControl.StateValue = switch state {
        case .unchecked: .off
        case .mixed: .mixed
        case .checked: .on
        }
        if button.state != target {
            button.state = target
        }
    }
}
