import AVFoundation
import Foundation
import ImageIO

/// Reads the Apple Live Photo Content Identifier from still and QuickTime containers without decoding pixels.
public enum LivePhotoMetadata {
    private static let appleMakerContentIdentifierKey = "17"

    /// Extracts the trimmed Content Identifier from an ImageIO properties dictionary.
    public static func parseStillContentIdentifier(from properties: [CFString: Any]) -> String? {
        if let apple = properties[kCGImagePropertyMakerAppleDictionary] as? [CFString: Any],
           let raw = apple[appleMakerContentIdentifierKey as CFString] as? String {
            return trimmedIdentifier(raw)
        }
        if let apple = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
           let raw = apple[appleMakerContentIdentifierKey] as? String {
            return trimmedIdentifier(raw)
        }
        return nil
    }

    /// Reads the Content Identifier from a HEIC or JPEG file without caching or decoding pixels.
    public static func readStillContentIdentifier(from url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path),
              let properties = ExifReader.properties(of: url) else {
            return nil
        }
        return parseStillContentIdentifier(from: properties)
    }

    /// Reads the QuickTime Content Identifier from a MOV file without decoding video frames.
    public static func readVideoContentIdentifier(from url: URL) async -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        guard let items = try? await asset.loadMetadata(for: .quickTimeMetadata) else { return nil }
        let keyName = AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue
        for item in items {
            let matchesIdentifier = item.identifier == .quickTimeMetadataContentIdentifier
            let matchesKey = (item.key as? String) == keyName
            guard matchesIdentifier || matchesKey else { continue }
            if let value = try? await item.load(.stringValue),
               let trimmed = trimmedIdentifier(value) {
                return trimmed
            }
        }
        return nil
    }

    private static func trimmedIdentifier(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
