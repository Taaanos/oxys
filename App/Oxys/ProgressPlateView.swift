import SwiftUI
import Synchronization

/// Thread-safe cancellation flag written on the main actor and polled by background export/share workers.
nonisolated final class JobCancelFlag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set(_ on: Bool) { value.withLock { $0 = on } }
}

/// Rate-limits background progress callbacks so UI updates stay capped at roughly 20 Hz.
nonisolated final class ProgressThrottle: Sendable {
    private let lastReport = Mutex(ContinuousClock.now)
    private let interval: Duration

    init(interval: Duration = .milliseconds(50)) {
        self.interval = interval
    }

    func shouldReport() -> Bool {
        let now = ContinuousClock.now
        return lastReport.withLock { last in
            guard now - last >= interval else { return false }
            last = now
            return true
        }
    }
}

/// Shared 340 pt bottom-left glass container for non-modal background export and share plates.
struct JobPlateContainer<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        GlassEffectContainer {
            content
                .padding(12)
                .frame(width: 340, alignment: .leading)
                .glassPlate(in: .rect(cornerRadius: 10), transition: reduceMotion ? .identity : .materialize)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Shared progress layout for background export and direct-share preparation jobs.
struct ProgressPlateView: View {
    let heading: String
    let done: Int
    let total: Int
    let accessibilityLabel: String
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading)
                .font(.callout.weight(.semibold))
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .tint(.white)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue("\(done.formatted()) of \(total.formatted()) files")
            HStack {
                Text("\(done.formatted()) of \(total.formatted())")
                    .foregroundStyle(Plate.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Cancel", action: onCancel)
            }
            .font(.callout)
        }
    }
}
