import Foundation
import Imaging
import Library

/// UserDefaults persistence for export format, sizing, quality, and privacy settings.
enum ExportSettings {
    static let formatKey = "exportFormat"
    static let layoutKey = "exportLayout"
    static let removePrivateKey = "exportRemovePrivate"
    static let jpegQualityKey = "exportJPEGQuality"
    static let heicQualityKey = "exportHEICQuality"
    static let sizingModeKey = "exportSizingMode"
    static let maxFileSizeMBKey = "exportMaxFileSizeMB"
    static let lastFolderKey = "extractFolder"
    static let exactBytesKey = "extractExactBytes"
    static let lightTableSequencePrefixKey = "lightTableExportSequencePrefix"

    static func quality(for format: ExportFormat, defaults: UserDefaults = .standard) -> Double {
        let fallback = AirDropShareOptions.defaultQuality(for: format)
        switch format {
        case .developedHEIC:
            let raw = defaults.object(forKey: heicQualityKey) as? Double ?? fallback
            return ExportSizing.clampQuality(raw, default: fallback)
        case .developedJPEG:
            let raw = defaults.object(forKey: jpegQualityKey) as? Double ?? fallback
            return ExportSizing.clampQuality(raw, default: fallback)
        case .embeddedJPEG:
            return fallback
        }
    }

    static func setQuality(_ value: Double, for format: ExportFormat, defaults: UserDefaults = .standard) {
        let fallback = AirDropShareOptions.defaultQuality(for: format)
        let clamped = ExportSizing.clampQuality(value, default: fallback)
        switch format {
        case .developedHEIC:
            defaults.set(clamped, forKey: heicQualityKey)
        case .developedJPEG:
            defaults.set(clamped, forKey: jpegQualityKey)
        case .embeddedJPEG:
            break
        }
    }

    static func sizingMode(defaults: UserDefaults = .standard) -> ExportSizingMode {
        defaults.string(forKey: sizingModeKey).flatMap(ExportSizingMode.init(rawValue:)) ?? .quality
    }

    static func setSizingMode(_ mode: ExportSizingMode, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: sizingModeKey)
    }

    static func maxFileSizeMB(defaults: UserDefaults = .standard) -> Double {
        let raw = defaults.object(forKey: maxFileSizeMBKey) as? Double ?? ExportSizing.defaultMaxFileSizeMB
        return ExportSizing.clampMaxFileSizeMB(raw)
    }

    static func setMaxFileSizeMB(_ mb: Double, defaults: UserDefaults = .standard) {
        defaults.set(ExportSizing.clampMaxFileSizeMB(mb), forKey: maxFileSizeMBKey)
    }

    static func removePrivate(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: removePrivateKey)
    }

    static func setRemovePrivate(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: removePrivateKey)
    }

    static func exactBytes(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: exactBytesKey)
    }

    static func rememberedFormat(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: formatKey)
    }

    static func setRememberedFormat(_ rawValue: String, defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: formatKey)
    }

    static func rememberedLayout(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: layoutKey)
    }

    static func setRememberedLayout(_ rawValue: String, defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: layoutKey)
    }

    static func lastFolder(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastFolderKey)
    }

    static func setLastFolder(_ path: String, defaults: UserDefaults = .standard) {
        defaults.set(path, forKey: lastFolderKey)
    }

    static func lightTableSequencePrefix(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: lightTableSequencePrefixKey) as? Bool ?? true
    }

    static func setLightTableSequencePrefix(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: lightTableSequencePrefixKey)
    }
}
