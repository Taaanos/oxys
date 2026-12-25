import AppKit
import Commands
import Library
import SwiftUI

/// The filter and sort bar (M-20), shown with `\`. Everything on it is also a command in the Filter menu with a
/// key, so the bar is for the pointer and for seeing the state; `⌘F` puts the keyboard in the search field and
/// `Esc` takes it back to the image.
struct FilterBar: View {
    let model: SessionModel
    @FocusState private var searchFocused: Bool
    /// The last `⌘F` this bar acted on, so showing the bar later does not count as a new request.
    @State private var handledFind = 0
    @State private var showFolderPicker = false

    private static let swatches: [ColorLabel: Color] = [
        .red: .red, .yellow: .yellow, .green: .green, .blue: .blue, .purple: .purple,
    ]

    var body: some View {
        let filter = model.folder.filter
        let folderDisplayMode = FolderFilterDisplayMode.resolve(folderCount: model.folder.sources.count)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle("Filter", isOn: Binding(get: { filter.isOn }, set: { _ in model.commands.perform("filter.enabled") }))
                    .toggleStyle(.switch).controlSize(.mini)
                    .help("Filtering on or off\(model.commands.hint("filter.enabled"))")
                mediaType(filter)
                stars(filter)
                labels(filter)
                Picker("Rejects", selection: Binding(
                    get: { filter.rejects }, set: { new in model.setFilter { $0.rejects = new } })) {
                    ForEach(RejectFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                .help("Rejected photos\(model.commands.keyText("filter.rejects.cycle").isEmpty ? "" : " (\(model.commands.keyText("filter.rejects.cycle")) cycles)")")
                .accessibilityLabel("Rejected photos")
                Button("Reset") { model.commands.perform("filter.clear") }
                    .disabled(!filter.hasCriteria)
                    .help("Clear all filter criteria\(model.commands.hint("filter.clear"))")
                Spacer(minLength: 8)
                sort(filter)
                InlineSearchField(
                    prompt: "Find by filename",
                    text: Binding(
                        get: { filter.search },
                        set: { new in model.folder.updateFilter { $0.search = new; $0.isOn = true } }),
                    focused: $searchFocused,
                    onSubmit: { NSApp.keyWindow?.makeFirstResponder(nil) },
                    onBackslash: { model.commands.perform("filter.bar") }
                )
                .frame(minWidth: 140, maxWidth: 180)
            }
            if folderDisplayMode != .hidden {
                foldersRow(filter, mode: folderDisplayMode)
            }
            setsRow(filter)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .opacity(filter.isOn ? 1 : 0.6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter and sort")
        .onChange(of: model.findRequest) { handledFind = model.findRequest; searchFocused = true }
        .onChange(of: model.folder.sources.count) {
            if FolderFilterDisplayMode.resolve(folderCount: model.folder.sources.count) != .compactPopover {
                showFolderPicker = false
            }
        }
        .onChange(of: showFolderPicker) {
            if !showFolderPicker {
                model.releaseKeyboardFromFilterBar()
            }
        }
        .onAppear {
            if model.findRequest != handledFind {
                handledFind = model.findRequest
                searchFocused = true
            } else {
                // AppKit hands a new bar's first text field the keyboard; the keys belong to the photo unless ⌘F asked.
                DispatchQueue.main.async { searchFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) }
            }
        }
    }

    private func mediaType(_ filter: PhotoFilter) -> some View {
        Picker("Media Type", selection: Binding(
            get: { filter.mediaType },
            set: { new in model.setFilter { $0.mediaType = new } }
        )) {
            ForEach(MediaTypeFilter.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Media type (All, Photos, or Videos)")
        .accessibilityLabel("Media type")
    }

    private func stars(_ filter: PhotoFilter) -> some View {
        HStack(spacing: 2) {
            let noStars = filter.stars.contains(0)
            Button {
                let flags = NSEvent.modifierFlags
                model.setFilter { $0.clickStar(0, extend: flags.contains(.shift), toggle: flags.contains(.command)) }
            } label: {
                Image(systemName: "star.slash").foregroundStyle(noStars ? Color.yellow : .secondary)
            }
            .buttonStyle(.borderless)
            .help("No stars. ⌘-click to add to other ratings.\(model.commands.hint("filter.stars.unrated"))")
            .accessibilityLabel("No stars")
            .accessibilityAddTraits(noStars ? .isSelected : [])
            ForEach(1...5, id: \.self) { n in
                let lit = filter.stars.contains(n)
                Button {
                    // A click is that star alone; ⌘-click adds or removes one (1 and 3); ⇧-click makes a range (2, then ⇧5, is 2 to 5); ⌥-click is "or more".
                    let flags = NSEvent.modifierFlags
                    model.setFilter { $0.clickStar(n, extend: flags.contains(.shift), toggle: flags.contains(.command),
                                                   orMore: flags.contains(.option)) }
                } label: {
                    Image(systemName: lit ? "star.fill" : "star").foregroundStyle(lit ? Color.yellow : .secondary)
                }
                .buttonStyle(.borderless)
                .help("\(n == 1 ? "1 star" : "\(n) stars"). ⌘-click to add another, ⇧-click for a range, or ⌥-click for \(n) or more.\(model.commands.hint(CommandID(rawValue: "filter.stars.\(n)")))")
                .accessibilityLabel(n == 1 ? "1 star" : "\(n) stars")
                .accessibilityAddTraits(lit ? .isSelected : [])
            }
        }
    }

    private func labels(_ filter: PhotoFilter) -> some View {
        HStack(spacing: 6) {
            ForEach(ColorLabel.allCases, id: \.self) { label in
                let on = filter.labels.contains(label)
                let color = Self.swatches[label] ?? .gray
                Button {
                    model.setFilter { if !$0.labels.insert(label).inserted { $0.labels.remove(label) } }
                } label: {
                    Circle().strokeBorder(color, lineWidth: 2)
                        .background(Circle().fill(on ? color : .clear))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.borderless)
                .help("\(label.name) label")
                .accessibilityLabel("\(label.name) label")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            // Gray is "no label", as in the select-by popover.
            Button {
                model.setFilter { $0.noLabel.toggle() }
            } label: {
                Circle().strokeBorder(Color.gray, lineWidth: 2)
                    .background(Circle().fill(filter.noLabel ? Color.gray : .clear))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.borderless)
            .help("No label\(model.commands.hint("filter.label.none"))")
            .accessibilityLabel("No label")
            .accessibilityAddTraits(filter.noLabel ? .isSelected : [])
        }
    }

    @ViewBuilder private func foldersRow(_ filter: PhotoFilter, mode: FolderFilterDisplayMode) -> some View {
        switch mode {
        case .hidden:
            EmptyView()
        case .inlinePills:
            let items = FolderFilterControl.items(
                sources: model.folder.sources,
                labels: model.folder.folderLabels,
                selectedFolders: filter.folders
            )
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Folders")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    folderPill(title: "All", isSelected: filter.folders.isEmpty, help: "Show photos from all open folders") {
                        model.setFilter { $0.folders = [] }
                    }
                    .accessibilityLabel("All folders")
                    ForEach(items) { item in
                        folderPill(title: item.label, isSelected: item.isSelected, help: item.path) {
                            model.setFilter { next in
                                FolderFilterControl.toggle(url: item.url, canonicalURL: item.canonicalURL, in: &next.folders)
                            }
                        }
                        .contextMenu {
                            Button("Remove “\(item.label)” from View") {
                                model.removeFolder(item.url)
                            }
                            Button("Reveal Folder in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                            }
                        }
                        .accessibilityAction(named: "Remove “\(item.label)” from View") {
                            model.removeFolder(item.url)
                        }
                        .accessibilityAction(named: "Reveal Folder in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        }
                    }
                }
            }
        case .compactPopover:
            let summary = FolderFilterControl.summary(
                sources: model.folder.sources,
                selectedFolders: filter.folders,
                labels: { model.folder.folderLabels }
            )
            HStack(spacing: 8) {
                Button {
                    showFolderPicker.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .accessibilityHidden(true)
                        Text(summary.buttonTitle)
                            .monospacedDigit()
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .help(summary.helpText)
                .accessibilityLabel("Folder filter")
                .accessibilityValue(summary.accessibilityValue)
                .popover(isPresented: $showFolderPicker, arrowEdge: .bottom) {
                    FolderFilterPopover(model: model) {
                        showFolderPicker = false
                    }
                }

                if summary.hasActiveFilter {
                    Button("Show All") {
                        model.setFilter { $0.folders = [] }
                    }
                    .help("Show photos from all open folders")
                    .accessibilityLabel("Show all folders")
                }

                Text(summary.inlineCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private func setsRow(_ filter: PhotoFilter) -> some View {
        let counts = model.folder.selectionSetCounts()
        let sets = Set(counts.keys).union(filter.sets).sorted()
        if !sets.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Sets")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    folderPill(title: "All", isSelected: filter.sets.isEmpty, help: "Show photos in any set") {
                        model.setFilter { $0.sets = [] }
                    }
                    .accessibilityLabel("All sets")
                    ForEach(sets, id: \.self) { set in
                        let count = counts[set] ?? 0
                        let isSelected = filter.sets.contains(set)
                        folderPill(
                            title: "\(set.name) (\(count))",
                            isSelected: isSelected,
                            help: isSelected ? "Stop filtering by “\(set.name)”" : "Show photos in “\(set.name)”"
                        ) {
                            model.setFilter { next in
                                if !next.sets.insert(set).inserted {
                                    next.sets.remove(set)
                                }
                            }
                        }
                        .accessibilityLabel("\(set.name), \(count) photos")
                    }
                }
            }
        }
    }

    private func folderPill(title: String, isSelected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.caption.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isSelected ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.08),
                        in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Color.accentColor.opacity(0.8) : .clear, lineWidth: 1))
            .help(help)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sort(_ filter: PhotoFilter) -> some View {
        HStack(spacing: 4) {
            Picker("Sort", selection: Binding(
                get: { filter.sortKey }, set: { new in model.setFilter { $0.sortKey = new } })) {
                ForEach(SortKey.cases(multiFolder: model.folder.folders.count > 1,
                                      videosOnly: filter.mediaType == .videos), id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize()
            .accessibilityLabel("Sort by")
            Button(filter.ascending ? "Ascending" : "Descending",
                   systemImage: filter.ascending ? "arrow.up" : "arrow.down") {
                model.setFilter { $0.ascending.toggle() }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help("Sort order")
        }
    }
}
