import Commands
import Library
import SwiftUI

/// Native macOS popover (`⌘B`) for switching, creating, and filtering named selection sets (ADR-021).
struct SelectionSetPopover: View {
    let model: SessionModel
    let onDismiss: () -> Void

    @State private var newSetName = ""
    @State private var errorHint: String?
    @FocusState private var nameFieldFocused: Bool

    var body: some View {
        let available = model.folder.availableSelectionSets(
            activeTarget: model.activeSelectionSet,
            knownSets: model.recentSelectionSets
        )
        let counts = model.folder.selectionSetCounts()
        let toggleKey = model.commands.keyText("cull.toggleSet")
        let keyLabel = toggleKey.isEmpty ? "B" : toggleKey

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Target Set")
                    .font(.headline)
                Spacer()
                Button("Done") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(available, id: \.self) { set in
                        let isActive = set.name.lowercased() == model.activeSelectionSet.name.lowercased()
                        let isFiltered = model.folder.filter.sets.contains(set)
                        let count = counts[set] ?? 0
                        HStack(spacing: 6) {
                            Button {
                                model.selectTargetSet(set)
                                onDismiss()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isActive ? Color.accentColor : .secondary)
                                    Text(set.name)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    Text(count.formatted())
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(set.name), \(count) photos")
                            .accessibilityAddTraits(isActive ? .isSelected : [])

                            Button {
                                model.setFilter { filter in
                                    if !filter.sets.insert(set).inserted {
                                        filter.sets.remove(set)
                                    }
                                }
                            } label: {
                                Image(systemName: isFiltered
                                      ? "line.3.horizontal.decrease.circle.fill"
                                      : "line.3.horizontal.decrease.circle")
                                    .foregroundStyle(isFiltered ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(isFiltered ? "Stop filtering by “\(set.name)”" : "Filter by “\(set.name)”")
                            .accessibilityLabel(isFiltered ? "Remove \(set.name) from filter" : "Filter by \(set.name)")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            isActive ? Color.accentColor.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
                }
            }
            .frame(maxHeight: 200)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    TextField("New set…", text: $newSetName)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFieldFocused)
                        .onSubmit { createSet(existing: available) }
                        .onChange(of: newSetName) { _, _ in
                            if errorHint != nil { errorHint = nil }
                        }
                        .accessibilityLabel("New selection set name")
                    Button("Add") { createSet(existing: available) }
                        .disabled(newSetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let errorHint {
                    Text(errorHint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Text("Press \(keyLabel) to toggle, ⇧\(keyLabel) to toggle and advance.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 268)
        .onExitCommand { onDismiss() }
    }

    private func createSet(existing: [SelectionSet]) {
        let trimmed = newSetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let resolved = SelectionSetRules.resolveName(trimmed, existing: existing) else {
            if trimmed.contains("|") || trimmed.contains("/") {
                errorHint = "Names can’t contain | or /"
            } else {
                errorHint = "Enter a valid set name (up to \(SelectionSet.maxLength) characters)"
            }
            return
        }
        errorHint = nil
        newSetName = ""
        model.createAndSelectTargetSet(resolved)
        onDismiss()
    }
}
