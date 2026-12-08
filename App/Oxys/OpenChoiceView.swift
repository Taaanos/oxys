import Library
import SwiftUI

/// Compact 4-action choice overlay when dropping a folder onto an open window or opening one from Finder.
struct OpenChoiceView: View {
    let model: SessionModel
    let target: OpenTarget
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let choices = FolderOpenChoice.allCases
        let currentFolders = model.folder.folders
        GlassEffectContainer {
            ZStack {
                Color.black.opacity(0.35)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeOpenChoice() }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    let title = target.folders.count == 1
                        ? target.folder.lastPathComponent
                        : "\(target.folders.count) Folders"
                    let subtitle = target.folders.count == 1
                        ? target.folder.path
                        : target.folders.map(\.lastPathComponent).joined(separator: ", ")
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.bottom, 4)

                    ForEach(Array(choices.enumerated()), id: \.element) { index, choice in
                        let enabled = choice.isEnabled(for: target, currentFolders: currentFolders)
                        let selected = index == model.openChoiceIndex
                        HStack(spacing: 8) {
                            Text("\(index + 1)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 14)
                            Label(choice.title, systemImage: choice.symbol)
                            Spacer()
                            if !enabled {
                                Text("Already Open")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .opacity(enabled ? 1 : 0.45)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if enabled { model.performOpenChoice(choice, target: target) }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(enabled ? "\(choice.title), \(index + 1)" : "\(choice.title), already open")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }

                    Text("↑ ↓ and Return, or 1–4. Esc cancels.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                .padding(16)
                .frame(width: 380)
                .glassEffect(.regular, in: .rect(cornerRadius: 12))
                .glassEffectTransition(reduceMotion ? .identity : .materialize)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
        }
    }
}
