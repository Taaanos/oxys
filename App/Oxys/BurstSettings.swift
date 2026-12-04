import Foundation
import Library

/// UserDefaults persistence for burst grouping (shared by Settings → General and View → Group Bursts).
enum BurstSettings {
    static let gapKey = "burstGroupingGap"
    static let lastGapKey = "burstGroupingLastGap"
    static let expansionModeKey = "burstExpansionDefaultMode"
    static let burstStripKey = "showBurstStrip"

    static var showBurstStrip: Bool {
        UserDefaults.standard.object(forKey: burstStripKey) as? Bool ?? true
    }

    static func setShowBurstStrip(_ show: Bool) {
        UserDefaults.standard.set(show, forKey: burstStripKey)
    }

    static var defaultExpansionMode: BurstExpansionState.DefaultMode {
        guard let raw = UserDefaults.standard.string(forKey: expansionModeKey),
              let mode = BurstExpansionState.DefaultMode(rawValue: raw) else { return .expanded }
        return mode
    }

    static func setDefaultExpansionMode(_ mode: BurstExpansionState.DefaultMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: expansionModeKey)
    }

    static var configuredGap: BurstGap {
        guard let raw = UserDefaults.standard.string(forKey: gapKey),
              let gap = BurstGap(rawValue: raw) else { return .defaultGap }
        return gap
    }

    static var lastEnabledGap: BurstGap {
        guard let raw = UserDefaults.standard.string(forKey: lastGapKey),
              let gap = BurstGap(rawValue: raw), gap.isEnabled else { return .defaultGap }
        return gap
    }

    static func setGap(_ gap: BurstGap) {
        let defaults = UserDefaults.standard
        if gap.isEnabled { defaults.set(gap.rawValue, forKey: lastGapKey) }
        defaults.set(gap.rawValue, forKey: gapKey)
    }

    /// Toggles burst grouping off, or restores the last non-off gap when turning back on.
    @discardableResult
    static func toggle() -> BurstGap {
        let next: BurstGap = configuredGap.isEnabled ? .off : lastEnabledGap
        setGap(next)
        return next
    }
}
