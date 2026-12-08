import Foundation
import Library

/// UserDefaults persistence for Live Photo Grid expansion and Loupe autoplay (ADR-018, B-35).
enum LivePhotoSettings {
    static let defaultExpansionModeKey = "livePhotoExpansionDefaultMode"
    static let autoplayInLoupeKey = "livePhotoAutoplayInLoupe"
    static let deletePreferenceKey = "livePhotoDeletePreference"

    static var defaultExpansionMode: LivePhotoExpansionState.DefaultMode {
        guard let raw = UserDefaults.standard.string(forKey: defaultExpansionModeKey),
              let mode = LivePhotoExpansionState.DefaultMode(rawValue: raw) else {
            return .collapsed
        }
        return mode
    }

    static func setDefaultExpansionMode(_ mode: LivePhotoExpansionState.DefaultMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: defaultExpansionModeKey)
    }

    static var autoplayInLoupe: Bool {
        UserDefaults.standard.object(forKey: autoplayInLoupeKey) as? Bool ?? true
    }

    static func setAutoplayInLoupe(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: autoplayInLoupeKey)
    }

    static var deletePreference: LivePhotoDeletePreference {
        guard let raw = UserDefaults.standard.string(forKey: deletePreferenceKey),
              let pref = LivePhotoDeletePreference(rawValue: raw) else {
            return .ask
        }
        return pref
    }

    static func setDeletePreference(_ preference: LivePhotoDeletePreference) {
        UserDefaults.standard.set(preference.rawValue, forKey: deletePreferenceKey)
    }
}
