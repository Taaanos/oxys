import Foundation
import Library

/// UserDefaults persistence for photo stacking (shared by Settings → General, View → Group into Stacks, and View → Stacking…).
enum BurstSettings {
    static let gapKey = "burstGroupingGap"
    static let lastGapKey = "burstGroupingLastGap"
    static let customValueKey = "stackCustomGapValue"
    static let customUnitKey = "stackCustomGapUnit"
    static let expansionModeKey = "burstExpansionDefaultMode"
    static let burstStripKey = "showBurstStrip"

    static let defaultCustomValue: Double = 100
    static let defaultCustomUnit: StackTimeUnit = .milliseconds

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

    static var customValue: Double {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: customValueKey) != nil else { return defaultCustomValue }
        let stored = defaults.double(forKey: customValueKey)
        return customUnit.clampedValue(stored)
    }

    static var customUnit: StackTimeUnit {
        guard let raw = UserDefaults.standard.string(forKey: customUnitKey),
              let unit = StackTimeUnit(rawValue: raw) else { return defaultCustomUnit }
        return unit
    }

    static func setCustom(value: Double, unit: StackTimeUnit) {
        let clamped = unit.clampedValue(value)
        let defaults = UserDefaults.standard
        defaults.set(clamped, forKey: customValueKey)
        defaults.set(unit.rawValue, forKey: customUnitKey)
    }

    static var configuredRule: StackRule {
        guard let raw = UserDefaults.standard.string(forKey: gapKey),
              let rule = StackRule(storageValue: raw) else { return .defaultRule }
        return rule
    }

    static var lastEnabledRule: StackRule {
        guard let raw = UserDefaults.standard.string(forKey: lastGapKey),
              let rule = StackRule(storageValue: raw), rule.isEnabled else { return .defaultRule }
        return rule
    }

    static func setRule(_ rule: StackRule) {
        let defaults = UserDefaults.standard
        if rule.isEnabled { defaults.set(rule.storageValue, forKey: lastGapKey) }
        if case .gap(let value, let unit) = rule, rule.preset == .custom {
            setCustom(value: value, unit: unit)
        }
        defaults.set(rule.storageValue, forKey: gapKey)
    }

    /// Toggles stacking off, or restores the last active rule when turning back on.
    @discardableResult
    static func toggle() -> StackRule {
        let next: StackRule = configuredRule.isEnabled ? .off : lastEnabledRule
        setRule(next)
        return next
    }
}
