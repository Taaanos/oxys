import Library
import SwiftUI

/// `⌥⌘E`: a small list of editors on a dimmed backdrop. `↑` `↓` move, `⏎` opens the selection in the highlighted one,
/// `1` to `9` pick one, `Esc` or a click outside closes it. Missing editors are listed, dimmed, and skipped.
/// Like the cheat sheet it is not a window; the owning model routes keys through `ModalKeyRules.choiceListAction`.
struct EditorChooserView: View {
    let editors: EditorStore
    let selectedIndex: Int
    let onSelect: (Int) -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let list = editors.editors
        GlassEffectContainer {
        ZStack {
            Color.black.opacity(0.35)
                .contentShape(Rectangle())
                .onTapGesture { onClose() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit In").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(Array(list.enumerated()), id: \.element.id) { index, editor in
                    let installed = editors.isInstalled(editor)
                    let isHighlighted = installed && index == selectedIndex
                    HStack {
                        Text(index < 9 ? "\(index + 1)" : "").foregroundStyle(.secondary).frame(width: 16)
                        Text(editor.name)
                        if editor.id == editors.defaultEditor?.id { Text("Default").foregroundStyle(.secondary) }
                        Spacer()
                        if !installed { Text("Not Installed").foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(isHighlighted ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .opacity(installed ? 1 : 0.5)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(index) }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(installed ? editor.name : "\(editor.name), not installed")
                    .accessibilityAddTraits(isHighlighted ? .isSelected : [])
                }
                Text("↑ ↓ and Return, or a number. Esc closes.").font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }
            .padding(16)
            .frame(width: 340)
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
            .glassEffectTransition(reduceMotion ? .identity : .materialize)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        }
    }
}
