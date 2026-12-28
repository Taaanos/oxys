import AppKit
import Commands
import Library
import SwiftUI

/// Controls for visual similarity grouping shown below `FilterBar` across Grid, Loupe, and Compare (`ADR-020`, `BUG-06`).
struct SimilarityBar: View {
    let model: SessionModel

    private static let sliderRange: ClosedRange<Double> = 0.72...0.96
    private static var thresholdHelpText: String {
        let loose = Int((sliderRange.lowerBound * 100).rounded())
        let tight = Int((sliderRange.upperBound * 100).rounded())
        return "Adjust visual similarity threshold from Loose (\(loose)%) to Tight (\(tight)%)"
    }

    var body: some View {
        HStack(spacing: 10) {
            switch model.similarity.state {
            case .inactive:
                EmptyView()
            case .indexing(let progress):
                indexingContent(progress)
            case .ready(let snapshot):
                readyContent(snapshot)
            case .failed(let message):
                failedContent(message)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Similar photos")
    }

    @ViewBuilder
    private func indexingContent(_ progress: IndexingProgress) -> some View {
        switch progress.phase {
        case .scanningCache, .matching:
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
        case .extracting:
            ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                .frame(width: 140)
                .accessibilityLabel("Indexing progress")
                .accessibilityValue("\(progress.completed) of \(progress.total)")
        }

        Text(progressText(progress))
            .font(.callout)
            .monospacedDigit()
            .lineLimit(1)

        if progress.skippedVideoCount > 0 {
            skippedVideosLabel(progress.skippedVideoCount)
        }

        Spacer(minLength: 8)

        Button("Cancel") {
            model.cancelSimilarPhotos()
        }
        .help("Cancel similarity indexing")
    }

    @ViewBuilder
    private func readyContent(_ snapshot: SimilaritySnapshot) -> some View {
        let groupCount = model.similarity.visibleGroupCount
        let photoCount = model.similarity.visiblePhotoCount

        Text(groupSummary(groups: groupCount, photos: photoCount))
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityLabel(groupSummary(groups: groupCount, photos: photoCount))

        if snapshot.skippedVideoCount > 0 {
            skippedVideosLabel(snapshot.skippedVideoCount)
        }

        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("Loose")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(snapshot.threshold.rawValue) },
                        set: { value in model.similarity.setThreshold(SimilarityThreshold(Float(value))) }
                    ),
                    in: Self.sliderRange,
                    step: 0.01,
                    onEditingChanged: { editing in
                        if !editing {
                            model.releaseControlFocus()
                        }
                    }
                )
                .frame(width: 120)
                .help(Self.thresholdHelpText)
                .accessibilityLabel("Similarity threshold")
                .accessibilityValue(snapshot.threshold.title)
                Text("Tight")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(snapshot.threshold.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary, lineWidth: 0.5))
                .frame(minWidth: 96, alignment: .leading)
                .accessibilityHidden(true)
        }

        Picker(
            "Match Mode",
            selection: Binding(
                get: { isNearby(snapshot.matchMode) },
                set: { nearby in
                    model.similarity.setMatchMode(nearby ? .defaultNearby : .anywhere)
                    model.releaseControlFocus()
                }
            )
        ) {
            Text("Nearby").tag(true)
            Text("Anywhere").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Match photos taken nearby in time or anywhere in the view")
        .accessibilityLabel("Similarity match mode")

        Toggle(
            "Hide Resolved",
            isOn: Binding(
                get: { snapshot.hideResolved },
                set: { hide in
                    model.similarity.setHideResolved(hide)
                    model.releaseControlFocus()
                }
            )
        )
        .toggleStyle(.checkbox)
        .help("Hide groups with at most one unrejected photo at or above the initial minimum rating")

        Spacer(minLength: 8)

        Button {
            model.rebuildSimilarPhotos()
            model.releaseControlFocus()
        } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
        }
        .help("Rebuild the similarity snapshot from the current view")

        Button("Exit") {
            model.commands.perform("view.exitSimilar")
        }
        .help("Exit Similar Photos\(model.commands.hint("view.exitSimilar"))")
    }

    @ViewBuilder
    private func failedContent(_ message: String) -> some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.black, Plate.warning)
            .accessibilityHidden(true)

        Text(message)
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.tail)

        Spacer(minLength: 8)

        Button("Retry") {
            model.rebuildSimilarPhotos()
            model.releaseControlFocus()
        }

        Button("Exit") {
            model.commands.perform("view.exitSimilar")
        }
    }

    private func isNearby(_ mode: SimilarityMatchMode) -> Bool {
        switch mode {
        case .nearby: true
        case .anywhere: false
        }
    }

    private func progressText(_ progress: IndexingProgress) -> String {
        switch progress.phase {
        case .scanningCache:
            "Scanning cache…"
        case .extracting:
            "Indexing \(progress.completed.formatted()) of \(progress.total.formatted()) photos…"
        case .matching:
            "Matching \(progress.total.formatted()) photos…"
        }
    }

    private func groupSummary(groups: Int, photos: Int) -> String {
        if groups == 0 {
            return "No similar groups"
        }
        let groupWord = groups == 1 ? "group" : "groups"
        let photoWord = photos == 1 ? "photo" : "photos"
        return "\(groups.formatted()) \(groupWord) · \(photos.formatted()) \(photoWord)"
    }

    private func skippedVideosLabel(_ count: Int) -> some View {
        let label = count == 1 ? "1 video skipped" : "\(count.formatted()) videos skipped"
        return Text("· \(label)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
    }
}
