import Foundation
import Library

extension SessionModel {
    func airDropPhotos() {
        let targets = fileActionTargets
        guard !targets.isEmpty, !airDrop.isRunning else { return }
        folder.flushSidecarWrites()
        let items = AirDropSharePreparer.makeItems(for: targets) { folder.photo(for: $0) }
        guard !items.isEmpty else { return }
        let options = AirDropSettings.currentOptions()
        airDrop.start(items: items, options: options, window: attachedWindow) { [weak self] message in
            self?.announce(message)
        }
    }

    func airDropOriginals() {
        let targets = fileActionTargets
        guard !targets.isEmpty else { return }
        airDrop.shareOriginals(targets, window: attachedWindow) { [weak self] message in
            self?.announce(message)
        }
    }

    func localSendPhotos() {
        let targets = fileActionTargets
        guard !targets.isEmpty, !airDrop.isRunning else { return }
        folder.flushSidecarWrites()
        let items = AirDropSharePreparer.makeItems(for: targets) { folder.photo(for: $0) }
        guard !items.isEmpty else { return }
        let options = AirDropSettings.currentOptions()
        airDrop.start(items: items, options: options, destination: .localSend, window: attachedWindow) { [weak self] message in
            self?.announce(message)
        }
    }

    func localSendOriginals() {
        let targets = fileActionTargets
        guard !targets.isEmpty else { return }
        airDrop.shareOriginals(targets, destination: .localSend, window: attachedWindow) { [weak self] message in
            self?.announce(message)
        }
    }

    var hasRawAirDropTarget: Bool {
        fileActionTargets.contains { folder.photo(for: $0)?.format.isRaw == true }
    }
}
