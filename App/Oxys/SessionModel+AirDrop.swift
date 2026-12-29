import Foundation
import Library

extension SessionModel {
    func sharePhotos(via destination: ShareDestination) {
        let targets = fileActionTargets
        guard !targets.isEmpty, !airDrop.isRunning else { return }
        folder.flushSidecarWrites()
        let items = AirDropSharePreparer.makeItems(for: targets) { folder.photo(for: $0) }
        guard !items.isEmpty else { return }
        let options = AirDropSettings.currentOptions()
        airDrop.start(items: items, options: options, destination: destination, window: attachedWindow) { [weak self] message in
            self?.announce(message)
        }
    }

    func shareOriginals(via destination: ShareDestination) {
        let targets = fileActionTargets
        guard !targets.isEmpty else { return }
        airDrop.shareOriginals(targets, destination: destination, window: attachedWindow) { [weak self] message in
            self?.announce(message)
        }
    }

    var hasRawAirDropTarget: Bool {
        fileActionTargets.contains { folder.photo(for: $0)?.format.isRaw == true }
    }
}
