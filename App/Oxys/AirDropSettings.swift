import Foundation
import Imaging
import Library

/// UserDefaults keys and formatting helpers for direct AirDrop sharing (ADR-022).
enum AirDropSettings {
    static let formatKey = "airDropFormat"
    static let removePrivateKey = "exportRemovePrivate"

    static var defaultFormat: ExportFormat {
        DevelopedRenderer.isSupported(.heic) ? .developedHEIC : .developedJPEG
    }

    static var availableFormats: [ExportFormat] {
        let ordered: [ExportFormat] = [.developedHEIC, .developedJPEG, .embeddedJPEG]
        return ordered.filter { format in
            format.developedFormat.map(DevelopedRenderer.isSupported) ?? true
        }
    }

    static func resolvedFormat(defaults: UserDefaults = .standard) -> ExportFormat {
        guard let raw = defaults.string(forKey: formatKey),
              let format = ExportFormat(rawValue: raw),
              availableFormats.contains(format)
        else { return defaultFormat }
        return format
    }

    static func currentOptions(defaults: UserDefaults = .standard) -> AirDropShareOptions {
        let format = resolvedFormat(defaults: defaults)
        let quality: Double = switch format {
        case .developedHEIC:
            defaults.object(forKey: "exportHEICQuality") as? Double ?? 0.80
        case .developedJPEG:
            defaults.object(forKey: "exportJPEGQuality") as? Double ?? 0.92
        case .embeddedJPEG:
            0.92
        }
        return AirDropShareOptions(
            format: format,
            quality: quality,
            removePrivate: defaults.bool(forKey: removePrivateKey)
        )
    }

    static func menuFormatTitle(for format: ExportFormat) -> String {
        switch format {
        case .developedHEIC: "Developed HEIC"
        case .developedJPEG: "Developed JPEG"
        case .embeddedJPEG: "Embedded JPEG"
        }
    }

    static func settingsTitle(for format: ExportFormat) -> String {
        switch format {
        case .developedHEIC: "Developed HEIC (10-bit Display P3)"
        case .developedJPEG: "Developed JPEG (8-bit sRGB)"
        case .embeddedJPEG: "Embedded JPEG (camera preview)"
        }
    }
}
