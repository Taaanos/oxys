import AppKit
import Observation

/// Detects LocalSend installation and hands file batches to it via Launch Services (ADR-023).
@MainActor
@Observable
final class LocalSendSupport {
    static let bundleIdentifier = "org.localsend.localsendApp"

    private(set) var appURL: URL?

    init() {
        appURL = Self.resolveAppURL()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appURL = Self.resolveAppURL()
            }
        }
    }

    var isInstalled: Bool { appURL != nil }

    @discardableResult
    func refresh() -> URL? {
        let resolved = Self.resolveAppURL()
        appURL = resolved
        return resolved
    }

    func send(_ urls: [URL], completion: @escaping @MainActor (String?) -> Void) {
        guard let app = refresh() else {
            completion("LocalSend isn’t installed.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration) { _, error in
            let text = error.map { "LocalSend couldn’t open the files: \($0.localizedDescription)" }
            Task { @MainActor in completion(text) }
        }
    }

    private static func resolveAppURL() -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }
}
