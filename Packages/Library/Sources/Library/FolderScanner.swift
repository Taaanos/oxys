import Diagnostics
import Foundation
import Metadata

/// What a folder holds. Lists files only; reading capture times is a separate, later step so the list appears at once.
public enum FolderScanner {
    public struct Result: Sendable {
        public var photos: [Photo]
        /// Set when `photos` is empty but a non-symlink subfolder holds supported photos (ADR-015, B-28).
        public var subfolderHasPhotos: Bool
    }

    /// With `pairing`, a RAW and its camera JPEG or HEIC come back as one photo (V-10).
    public static func scan(_ folder: URL, pairing: Bool = true) throws -> Result {
        let token = Perf.begin(.folderScan)
        defer { Perf.end(token) }
        var photos = try list(folder)
        if pairing { photos = RawJpegPairing.pair(photos) }
        photos.sort(by: Photo.isOrderedBefore)   // modification date for now; capture times re-sort later
        return Result(photos: photos, subfolderHasPhotos: photos.isEmpty && FolderTreeScanner.hasPhotoBearingSubfolder(in: folder))
    }

    static func list(_ folder: URL) throws -> [Photo] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let entries = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        var photos: [Photo] = []
        photos.reserveCapacity(entries.count)
        for url in entries {
            let name = url.lastPathComponent
            // `.skipsHiddenFiles` covers dot-files, but AppleDouble `._*` files are dot-files only by name
            // and exFAT cards are full of them, so the check is explicit.
            guard !name.hasPrefix("."),
                  let format = PhotoFormat(pathExtension: url.pathExtension),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            photos.append(Photo(url: url, format: format,
                                fileSize: values.fileSize ?? 0,
                                modificationDate: values.contentModificationDate ?? .distantPast))
        }
        return photos
    }

    /// Reads capture times (and video durations) for `photos` with at most `width` files in flight,
    /// returning them in the order of `photos`.
    public static func mediaMetadata(for photos: [Photo], width: Int = 8) async -> [(captureTime: Date?, videoDuration: VideoDuration?)] {
        let token = Perf.begin(.captureTimes)
        defer { Perf.end(token) }
        let files = photos.map { (url: $0.url, format: $0.format) }
        return await withTaskGroup(of: (Int, Date?, VideoDuration?).self) { group in
            var results = [(captureTime: Date?, videoDuration: VideoDuration?)](repeating: (nil, nil), count: files.count)
            var next = 0
            func addNext() {
                guard next < files.count else { return }
                let (index, file) = (next, files[next])
                next += 1
                group.addTask {
                    let meta = await GatedRead.mediaMetadata(of: file.url, format: file.format)
                    return (index, meta.captureTime, meta.videoDuration)
                }
            }
            for _ in 0..<min(width, files.count) { addNext() }
            while let (index, time, duration) = await group.next() {
                results[index] = (time, duration)
                addNext()
            }
            return results
        }
    }

    /// Reads capture times for `photos` with at most `width` files in flight and returns them in the order of `photos`.
    public static func captureTimes(for photos: [Photo], width: Int = 8) async -> [Date?] {
        await mediaMetadata(for: photos, width: width).map(\.captureTime)
    }
}
