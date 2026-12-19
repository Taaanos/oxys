import AppKit
import Library
import SwiftUI

/// Searchable folder picker popover shown in `FilterBar` when many folders are open in a merged view (B-54).
struct FolderFilterPopover: View {
    let model: SessionModel
    let close: () -> Void

    @State private var searchQuery = ""
    @State private var scope: FolderFilterScope = .all
    @State private var highlightedID: URL?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let filter = model.folder.filter
        let sources = model.folder.sources
        let labels = model.folder.folderLabels
        let allItems = FolderFilterControl.items(sources: sources, labels: labels, selectedFolders: filter.folders)
        let summary = FolderFilterControl.summary(sources: sources, selectedFolders: filter.folders, labels: { labels })
        let filteredItems = FolderFilterControl.filterItems(allItems, query: searchQuery, scope: scope)
        let highlightedItem = filteredItems.first { $0.id == highlightedID }
        let canRemove = sources.count >= 2

        VStack(alignment: .leading, spacing: 10) {
            header(allCount: allItems.count, summary: summary, filteredItems: filteredItems)
            Divider()
            listContent(filteredItems: filteredItems, highlightedItem: highlightedItem, canRemove: canRemove)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer(highlightedItem: highlightedItem, canRemove: canRemove)
        }
        .padding(12)
        .frame(width: 360, height: 360)
        .onAppear {
            searchFocused = true
            highlightedID = FolderFilterControl.reconciledHighlight(current: highlightedID, in: filteredItems)
        }
        .onChange(of: summary.selectedCount) {
            if summary.selectedCount == 0 && scope == .selected {
                scope = .all
            }
        }
        .onChange(of: filteredItems.map(\.id)) {
            highlightedID = FolderFilterControl.reconciledHighlight(current: highlightedID, in: filteredItems)
        }
        .onExitCommand(perform: close)
    }

    private func header(
        allCount: Int,
        summary: FolderFilterSelectionSummary,
        filteredItems: [FolderFilterItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Folders")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text(summary.popoverSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if summary.hasActiveFilter {
                    Button("Show All") {
                        clearFolders()
                    }
                    .help("Show photos from all open folders")
                }
            }

            InlineSearchField(
                prompt: "Search folders",
                text: $searchQuery,
                focused: $searchFocused,
                onSubmit: { toggleHighlightedOrFirst(in: filteredItems) }
            )
            .onKeyPress(.downArrow) {
                moveHighlight(by: 1, in: filteredItems)
                return .handled
            }

            if summary.selectedCount > 0 {
                Picker("Folder scope", selection: $scope) {
                    Text("All (\(allCount.formatted()))").tag(FolderFilterScope.all)
                    Text("Selected (\(summary.selectedCount.formatted()))").tag(FolderFilterScope.selected)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }

    @ViewBuilder
    private func listContent(
        filteredItems: [FolderFilterItem],
        highlightedItem: FolderFilterItem?,
        canRemove: Bool
    ) -> some View {
        if filteredItems.isEmpty {
            if !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView.search(text: searchQuery)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Selected Folders", systemImage: "folder")
                } description: {
                    Text("Select one or more folders to filter this view.")
                } actions: {
                    Button("Show All Folders") {
                        scope = .all
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            List(selection: $highlightedID) {
                ForEach(filteredItems) { item in
                    FolderFilterRow(
                        item: item,
                        canRemove: canRemove,
                        onToggle: { toggle(item) },
                        onReveal: { reveal(item) },
                        onRemove: { remove(item) }
                    )
                    .tag(item.id)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .onKeyPress(.space) {
                guard let highlightedItem else { return .ignored }
                toggle(highlightedItem)
                return .handled
            }
            .onKeyPress(.return) {
                guard let highlightedItem else { return .ignored }
                toggle(highlightedItem)
                return .handled
            }
        }
    }

    private func footer(highlightedItem: FolderFilterItem?, canRemove: Bool) -> some View {
        HStack(spacing: 8) {
            Button("Reveal in Finder") {
                if let highlightedItem {
                    reveal(highlightedItem)
                }
            }
            .disabled(highlightedItem == nil)

            Button("Remove from View") {
                if let highlightedItem {
                    remove(highlightedItem)
                }
            }
            .disabled(highlightedItem == nil || !canRemove)

            Spacer(minLength: 4)

            Button("Done") {
                close()
            }
        }
    }

    private func moveHighlight(by delta: Int, in items: [FolderFilterItem]) {
        guard !items.isEmpty else { return }
        guard let currentID = highlightedID,
              let currentIndex = items.firstIndex(where: { $0.id == currentID }) else {
            highlightedID = items.first?.id
            return
        }
        let nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        highlightedID = items[nextIndex].id
    }

    private func toggleHighlightedOrFirst(in items: [FolderFilterItem]) {
        if let currentID = highlightedID,
           let match = items.first(where: { $0.id == currentID }) {
            toggle(match)
        } else if let first = items.first {
            toggle(first)
        }
    }

    private func toggle(_ item: FolderFilterItem) {
        highlightedID = item.id
        model.setFilter { next in
            FolderFilterControl.toggle(url: item.url, canonicalURL: item.canonicalURL, in: &next.folders)
        }
    }

    private func clearFolders() {
        model.setFilter { $0.folders = [] }
    }

    private func remove(_ item: FolderFilterItem) {
        model.removeFolder(item.url)
    }

    private func reveal(_ item: FolderFilterItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }
}

private struct FolderFilterRow: View {
    let item: FolderFilterItem
    let canRemove: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { item.isSelected }, set: { _ in onToggle() })) {
                Text(item.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .toggleStyle(.checkbox)
            .help(item.path)

            Spacer(minLength: 4)

            Menu {
                Button("Reveal Folder in Finder") {
                    onReveal()
                }
                Button("Remove “\(item.label)” from View") {
                    onRemove()
                }
                .disabled(!canRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Actions for \(item.label)")
        }
        .contextMenu {
            Button("Remove “\(item.label)” from View") {
                onRemove()
            }
            .disabled(!canRemove)
            Button("Reveal Folder in Finder") {
                onReveal()
            }
        }
        .accessibilityAction(named: "Remove “\(item.label)” from View") {
            if canRemove {
                onRemove()
            }
        }
        .accessibilityAction(named: "Reveal Folder in Finder") {
            onReveal()
        }
    }
}
