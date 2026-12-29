import Foundation
import Imaging

/// UserDefaults persistence for RAW development mode and lens correction.
enum RawSettings {
    static let modeKey = "rawMode"
    static let autoActualKey = "rawAutoActual"
    static let lensCorrectionKey = "rawLensCorrection"

    static func mode(defaults: UserDefaults = .standard) -> RawMode {
        defaults.string(forKey: modeKey).flatMap(RawMode.init(rawValue:)) ?? .default
    }

    static func autoAtActual(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: autoActualKey) as? Bool ?? true
    }

    static func lensCorrection(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: lensCorrectionKey)
    }

    static func setLensCorrection(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: lensCorrectionKey)
    }
}
