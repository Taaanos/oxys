import Foundation

enum DirectoryEntryKind: Sendable {
    case photo(format: PhotoFormat, fileSize: Int, modificationDate: Date)
    case directory
    case ignored
}

enum DirectoryEntryClassifier {
    static let baseKeys: [URLResourceKey] = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isPackageKey,
    ]
    static let baseKeySet = Set(baseKeys)

    static let photoKeys: [URLResourceKey] = baseKeys + [
        .fileSizeKey,
        .contentModificationDateKey,
    ]
    static let photoKeySet = Set(photoKeys)

    static func classify(
        _ url: URL,
        keys: Set<URLResourceKey>,
        includePhotoAttributes: Bool = false
    ) -> DirectoryEntryKind {
        let name = url.lastPathComponent
        // `.skipsHiddenFiles` misses AppleDouble `._*` entries on exFAT volumes, so check the dot prefix explicitly.
        guard !name.hasPrefix("."),
              let values = try? url.resourceValues(forKeys: keys),
              values.isSymbolicLink != true,
              values.isPackage != true
        else { return .ignored }

        if values.isRegularFile == true {
            guard let format = PhotoFormat(pathExtension: url.pathExtension) else {
                return .ignored
            }
            let fileSize = includePhotoAttributes ? (values.fileSize ?? 0) : 0
            let modificationDate = includePhotoAttributes ? (values.contentModificationDate ?? .distantPast) : .distantPast
            return .photo(format: format, fileSize: fileSize, modificationDate: modificationDate)
        }
        if values.isDirectory == true {
            return .directory
        }
        return .ignored
    }
}
