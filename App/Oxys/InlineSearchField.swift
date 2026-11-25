import SwiftUI

/// Inline search field with magnifying glass and inline clear button, preserving `@FocusState`,
/// `.onSubmit`, `.onKeyPress`, and AppKit field-editor responder routing.
struct InlineSearchField: View {
    let prompt: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding? = nil
    var onSubmit: (() -> Void)? = nil
    var onBackslash: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            field
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary, lineWidth: 1))
    }

    @ViewBuilder private var field: some View {
        let base = TextField(prompt, text: $text)
            .accessibilityLabel(prompt)
        if let focused, let onSubmit, let onBackslash {
            base
                .focused(focused)
                .onSubmit(onSubmit)
                .onKeyPress(characters: CharacterSet(charactersIn: "\\"), phases: .down) { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    onBackslash()
                    return .handled
                }
        } else if let focused, let onSubmit {
            base.focused(focused).onSubmit(onSubmit)
        } else if let focused {
            base.focused(focused)
        } else {
            base
        }
    }
}
