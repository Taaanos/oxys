import AppKit
import Library
import Observation
import Synchronization
import SwiftUI

/// Coordinates background RAW preparation, session caching, and direct-share delivery (ADR-022, ADR-023).
@MainActor
@Observable
final class AirDropShareJob: NSObject, NSSharingServiceDelegate {
    private let cache: AirDropShareCache
    private let localSend: LocalSendSupport
    private(set) var state: AirDropShareState = .idle
    @ObservationIgnored private let cancelFlag = Flag()
    @ObservationIgnored private var activeService: NSSharingService?
    @ObservationIgnored private weak var anchorWindow: NSWindow?
    @ObservationIgnored private var announcementHandler: ((String) -> Void)?

    /// Set by the main actor, read between files by the worker.
    nonisolated private final class Flag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set(_ on: Bool) { value.withLock { $0 = on } }
    }

    init(cache: AirDropShareCache, localSend: LocalSendSupport) {
        self.cache = cache
        self.localSend = localSend
    }

    static var isServiceAvailable: Bool {
        NSSharingService(named: .sendViaAirDrop) != nil
    }

    var isRunning: Bool { state.isPreparing }
    var isShowing: Bool { state.isShowing }

    func shareOriginals(
        _ urls: [URL],
        destination: ShareDestination = .airDrop,
        window: NSWindow?,
        announce: @escaping @MainActor (String) -> Void
    ) {
        guard !urls.isEmpty else { return }
        present(urls: urls, destination: destination, window: window, announce: announce)
    }

    func start(
        items: [AirDropShareItem],
        options: AirDropShareOptions,
        destination: ShareDestination = .airDrop,
        window: NSWindow?,
        announce: @escaping @MainActor (String) -> Void
    ) {
        guard !isRunning, !items.isEmpty else { return }
        if let ready = AirDropSharePreparer.resolveImmediate(items: items, options: options, cache: cache) {
            present(urls: ready, destination: destination, window: window, announce: announce)
            return
        }

        cancelFlag.set(false)
        state = .preparing(destination: destination, format: options.format, done: 0, total: items.count)
        announce(Self.startingPhrase(count: items.count, format: options.format, destination: destination))
        let flag = cancelFlag
        let cache = self.cache

        Task.detached(priority: .userInitiated) { [weak self] in
            let lastReport = Mutex(ContinuousClock.now)
            let progress: @Sendable (Int, Int) -> Void = { done, total in
                let now = ContinuousClock.now
                let due = lastReport.withLock { last in
                    guard now - last >= .milliseconds(50) else { return false }
                    last = now
                    return true
                }
                if due {
                    Task { @MainActor in self?.report(done: done, total: total) }
                }
            }
            let result = AirDropSharePreparer.prepare(
                items: items,
                options: options,
                cache: cache,
                progress: progress,
                isCancelled: { flag.isSet }
            )
            await MainActor.run {
                self?.finish(result, destination: destination, window: window, announce: announce)
            }
        }
    }

    func cancel() {
        cancelFlag.set(true)
    }

    func dismiss() {
        if case .failed = state {
            state = .idle
        }
    }

    private func report(done: Int, total: Int) {
        guard case .preparing(let destination, let format, _, _) = state else { return }
        state = .preparing(destination: destination, format: format, done: done, total: total)
    }

    private func finish(
        _ result: AirDropPreparationResult,
        destination: ShareDestination,
        window: NSWindow?,
        announce: @escaping @MainActor (String) -> Void
    ) {
        let name = destination.displayName
        if result.cancelled {
            state = .idle
            announce("\(name) canceled")
            return
        }
        guard !result.outputURLs.isEmpty else {
            state = .failed(destination: destination, message: "No photos could be prepared for \(name).", details: result.failed)
            announce("\(name) failed")
            return
        }
        state = .idle
        if !result.failed.isEmpty {
            let count = result.failed.count
            let phrase = count == 1 ? "\(name) ready (1 skipped)" : "\(name) ready (\(count.formatted()) skipped)"
            HUD.shared.show(phrase)
            announce(phrase)
        }
        present(urls: result.outputURLs, destination: destination, window: window, announce: announce)
    }

    private func present(
        urls: [URL],
        destination: ShareDestination,
        window: NSWindow?,
        announce: @escaping @MainActor (String) -> Void
    ) {
        switch destination {
        case .airDrop:
            presentAirDrop(urls: urls, window: window, announce: announce)
        case .localSend:
            presentLocalSend(urls: urls, announce: announce)
        }
    }

    private func presentAirDrop(
        urls: [URL],
        window: NSWindow?,
        announce: @escaping @MainActor (String) -> Void
    ) {
        guard let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls)
        else {
            state = .failed(destination: .airDrop, message: "AirDrop isn’t available for these files.", details: [])
            announce("AirDrop isn’t available for these files")
            return
        }
        anchorWindow = window
        announcementHandler = announce
        activeService = service
        service.delegate = self
        service.perform(withItems: urls)
    }

    private func presentLocalSend(
        urls: [URL],
        announce: @escaping @MainActor (String) -> Void
    ) {
        localSend.send(urls) { [weak self] errorText in
            guard let errorText else { return }
            self?.state = .failed(destination: .localSend, message: errorText, details: [])
            announce("LocalSend failed: \(errorText)")
        }
    }

    func sharingService(
        _ sharingService: NSSharingService,
        sourceWindowForShareItems items: [Any],
        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
    ) -> NSWindow? {
        anchorWindow
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        // Keep cached files on disk because `sharingd` continues reading them asynchronously after this callback.
        activeService = nil
        announcementHandler = nil
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        let handler = announcementHandler
        activeService = nil
        announcementHandler = nil
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            return
        }
        state = .failed(destination: .airDrop, message: error.localizedDescription, details: [])
        handler?("AirDrop failed: \(error.localizedDescription)")
    }

    static func noun(_ format: ExportFormat, plural: Bool) -> String {
        let name = format == .developedHEIC ? "HEIC" : "JPEG"
        return plural ? name + "s" : name
    }

    private static func startingPhrase(count: Int, format: ExportFormat, destination: ShareDestination) -> String {
        let label = noun(format, plural: count != 1)
        let name = destination.displayName
        return count == 1 ? "Preparing 1 \(label) for \(name)" : "Preparing \(count.formatted()) \(label) for \(name)"
    }
}

/// Non-modal progress and failure plate shown at the bottom left while preparing direct-share items (ADR-022, ADR-023).
struct AirDropPlate: View {
    let job: AirDropShareJob
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var listHeight: CGFloat = 0

    var body: some View {
        GlassEffectContainer {
            Group {
                switch job.state {
                case .idle:
                    EmptyView()
                case .preparing(let destination, let format, let done, let total):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Preparing \(AirDropShareJob.noun(format, plural: total != 1)) for \(destination.displayName)")
                            .font(.callout.weight(.semibold))
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                            .tint(.white)
                            .accessibilityLabel("\(destination.displayName) preparation progress")
                            .accessibilityValue("\(done.formatted()) of \(total.formatted()) files")
                        HStack {
                            Text("\(done.formatted()) of \(total.formatted())")
                                .foregroundStyle(Plate.secondary)
                                .monospacedDigit()
                            Spacer()
                            Button("Cancel") { job.cancel() }
                        }
                        .font(.callout)
                    }
                case .failed(let destination, let message, let details):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(destination.displayName) Failed")
                            .font(.callout.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(Plate.secondary)
                        if !details.isEmpty {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(details.prefix(50).enumerated()), id: \.offset) { _, item in
                                        Text("\(item.name): \(item.detail)")
                                            .font(.caption)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    if details.count > 50 {
                                        Text("and \((details.count - 50).formatted()) more")
                                            .font(.caption)
                                            .foregroundStyle(Plate.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                            }
                            .frame(height: listHeight > 0 ? min(listHeight, 140) : 140)
                        }
                        HStack {
                            Spacer()
                            Button("Close") { job.dismiss() }
                        }
                        .font(.callout)
                    }
                }
            }
            .padding(12)
            .frame(width: 340, alignment: .leading)
            .glassPlate(in: .rect(cornerRadius: 10), transition: reduceMotion ? .identity : .materialize)
        }
        .accessibilityElement(children: .contain)
    }
}
