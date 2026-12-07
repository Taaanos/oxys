import AppKit
import Library
import SwiftUI

/// The `⌥⌘A` floating glass palette (M-19, D-03): chooses rating and color-label criteria to select photos.
/// Choosing something updates the selection immediately; `Return`, `Esc`, `⌥⌘A`, or clicking outside closes it.
struct SelectByView: View {
    let model: SessionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let labels: [(SelectionCriteria.Label, ColorLabel?, String)] = [
        (.unlabeled, nil, "No label"), (.color(.red), .red, "Red"), (.color(.yellow), .yellow, "Yellow"),
        (.color(.green), .green, "Green"), (.color(.blue), .blue, "Blue"), (.color(.purple), .purple, "Purple"),
    ]

    var body: some View {
        let criteria = model.selectByCriteria
        let matchCount = model.folder.selection.count
        GlassEffectContainer {
            ZStack {
                Color.black.opacity(0.35)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeSelectBy() }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Select by Rating or Label")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)

                    VStack(spacing: 10) {
                        HStack(spacing: 14) {
                            item(isOn: criteria.rating == .rejected, label: "Rejected") {
                                Image(systemName: "xmark.circle")
                                    .symbolVariant(criteria.rating == .rejected ? .fill : .none)
                                    .foregroundStyle(criteria.rating == .rejected ? Color.red : .secondary)
                            } action: { choose(rating: .rejected) }

                            ForEach(1...5, id: \.self) { n in
                                let lit = starIsLit(n, criteria: criteria)
                                item(isOn: lit, label: n == 1 ? "1 star" : "\(n) stars") {
                                    Image(systemName: lit ? "star.fill" : "star")
                                        .foregroundStyle(lit ? Color.yellow : .secondary)
                                } action: { chooseStars(n, NSEvent.modifierFlags) }
                            }
                        }
                        .font(.system(size: 18))

                        HStack(spacing: 14) {
                            ForEach(Self.labels.indices, id: \.self) { i in
                                let (label, color, name) = Self.labels[i]
                                let on = criteria.label == label
                                item(isOn: on, label: "\(name) label") {
                                    Circle().strokeBorder(color.map(Self.swatch) ?? .secondary, lineWidth: 2)
                                        .background(Circle().fill(on ? (color.map(Self.swatch) ?? .secondary) : .clear))
                                        .frame(width: 18, height: 18)
                                } action: { choose(label: label) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    Text(statusText(criteria: criteria, matchCount: matchCount))
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text("1–5 (⇧ ≤, ⌥ ≥), 0, X, 6–9, −. Return or Esc closes.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(18)
                .frame(width: 340)
                .glassEffect(.regular, in: .rect(cornerRadius: 12))
                .glassEffectTransition(reduceMotion ? .identity : .materialize)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
        }
    }

    private func statusText(criteria: SelectionCriteria, matchCount: Int) -> String {
        guard !criteria.isEmpty else { return "Choose a rating or a label" }
        let lead = criteria.summary.prefix(1).uppercased() + criteria.summary.dropFirst()
        let countText = matchCount == 1 ? "1 photo" : "\(matchCount.formatted()) photos"
        return "\(lead) · \(countText)"
    }

    private func item<Content: View>(isOn: Bool, label: String, @ViewBuilder content: () -> Content,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) { content().frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(label)
    }

    private static func swatch(_ label: ColorLabel) -> Color {
        switch label {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }

    private func starIsLit(_ n: Int, criteria: SelectionCriteria) -> Bool {
        switch criteria.rating {
        case .exactly(let m): n == m
        case .atLeast(let m): n >= m
        case .atMost(let m): n <= m
        default: false
        }
    }

    private func chooseStars(_ n: Int, _ flags: NSEvent.ModifierFlags) {
        choose(rating: flags.contains(.shift) ? .atMost(n) : flags.contains(.option) ? .atLeast(n) : .exactly(n))
    }

    /// A second choice of the same value clears the row.
    private func choose(rating: SelectionCriteria.Rating) {
        model.updateSelectBy { $0.rating = $0.rating == rating ? nil : rating }
    }

    private func choose(label: SelectionCriteria.Label) {
        model.updateSelectBy { $0.label = $0.label == label ? nil : label }
    }
}
