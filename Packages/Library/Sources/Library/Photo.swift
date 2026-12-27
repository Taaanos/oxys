import Foundation

/// Distinguishes still photographs from video clips across the library and timeline (ADR-017).
public enum MediaKind: String, Sendable, Hashable, CaseIterable, Codable {
    case photo
    case video
}

public enum PhotoFormat: String, Sendable, CaseIterable, Codable {
    case arw, cr2, cr3, nef, raf, dng, orf, rw2, pef
    case jpeg, heic, tiff, jxl
    case mov, mp4, m4v

    public var mediaKind: MediaKind {
        switch self {
        case .arw, .cr2, .cr3, .nef, .raf, .dng, .orf, .rw2, .pef, .jpeg, .heic, .tiff, .jxl:
            .photo
        case .mov, .mp4, .m4v:
            .video
        }
    }

    public var isVideo: Bool { mediaKind == .video }

    public var isRaw: Bool {
        switch self {
        case .arw, .cr2, .cr3, .nef, .raf, .dng, .orf, .rw2, .pef:
            true
        case .jpeg, .heic, .tiff, .jxl, .mov, .mp4, .m4v:
            false
        }
    }

    /// Formats whose files can carry XMP inside (Lightroom writes there instead of a sidecar, G-8).
    public var hasEmbeddedXMP: Bool {
        switch self {
        case .jpeg, .heic, .tiff, .dng, .jxl:
            true
        case .arw, .cr2, .cr3, .nef, .raf, .orf, .rw2, .pef, .mov, .mp4, .m4v:
            false
        }
    }

    /// The format for a file extension in any case, or nil when Oxys does not handle it.
    public init?(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "heic": self = .heic
        case "tif", "tiff": self = .tiff
        case let ext: self.init(rawValue: ext)
        }
    }
}

/// The image Loupe shows for a photo, as read from the file (M-02). Upright pixel size, orientation applied.
public struct PreviewInfo: Sendable, Hashable {
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(pixelWidth: Int, pixelHeight: Int) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct Photo: Sendable, Identifiable, Hashable {
    public let url: URL
    public let format: PhotoFormat
    public let fileSize: Int
    public let modificationDate: Date
    /// From EXIF `DateTimeOriginal`. Nil until the background read finishes, and for frames that have none.
    public var captureTime: Date?
    /// Container duration for videos, populated during folder scan. Nil for photos and until scanned.
    public var videoDuration: VideoDuration?
    /// Set once the preview has been opened; nil until then, and for files that have none.
    public var preview: PreviewInfo?
    /// Stars, reject and label. Saved to the sidecar on every change (M-08).
    public var decision: Decision = .none
    /// Where the decision was read from, and anything the inspector should say about it (M-07).
    public var sidecar: SidecarInfo = SidecarInfo()

    /// The camera JPEG or HEIC that came with this RAW, when pairing found one (V-10). The frame is the RAW's:
    /// its URL, sidecar and hand-off. The companion is what the photographer sees, and goes along to Finder.
    public var companion: Companion?

    public struct Companion: Sendable, Hashable {
        public let url: URL
        public let format: PhotoFormat
        public let fileSize: Int
        public let modificationDate: Date
    }

    /// The short MOV paired with a Live Photo still (ADR-018, B-34).
    public var livePhotoVideo: LivePhotoVideo?

    public struct LivePhotoVideo: Sendable, Hashable {
        public let url: URL
        public let format: PhotoFormat
        public let fileSize: Int
        public let modificationDate: Date
        public let captureTime: Date?
        public let contentIdentifier: ContentIdentifier

        public init(
            url: URL,
            format: PhotoFormat,
            fileSize: Int,
            modificationDate: Date,
            captureTime: Date?,
            contentIdentifier: ContentIdentifier
        ) {
            self.url = url
            self.format = format
            self.fileSize = fileSize
            self.modificationDate = modificationDate
            self.captureTime = captureTime
            self.contentIdentifier = contentIdentifier
        }
    }

    public var id: URL { url }
    public var name: String { url.lastPathComponent }
    public var mediaKind: MediaKind { format.mediaKind }
    public var isVideo: Bool { mediaKind == .video }
    /// Standardized directory URL containing this photo.
    public var folderURL: URL { url.deletingLastPathComponent().standardizedFileURL }

    public var isPair: Bool { companion != nil }
    public var isLivePhoto: Bool { livePhotoVideo != nil }
    /// The file whose pixels Loupe, Compare and Grid show: the companion of a pair, else the photo itself.
    public var shownURL: URL { companion?.url ?? url }
    public var shownFormat: PhotoFormat { companion?.format ?? format }
    public var shownFileSize: Int { companion?.fileSize ?? fileSize }
    public var shownModificationDate: Date { companion?.modificationDate ?? modificationDate }
    /// True when the pixels on screen come from a RAW container (a pair shows its JPEG, so it does not).
    public var showsRaw: Bool { shownFormat.isRaw }
    /// Every file of the frame, for Reveal in Finder: the primary file, then any paired companion or Live Photo MOV.
    public var files: [URL] {
        var result = [url]
        if let companion { result.append(companion.url) }
        if let livePhotoVideo { result.append(livePhotoVideo.url) }
        return result
    }

    /// The time the photo sorts by: capture time, else the file's modification date (screenshots, exported JPEGs).
    public var sortDate: Date { captureTime ?? modificationDate }

    public init(
        url: URL,
        format: PhotoFormat,
        fileSize: Int,
        modificationDate: Date,
        captureTime: Date? = nil,
        videoDuration: VideoDuration? = nil
    ) {
        self.url = url
        self.format = format
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.captureTime = captureTime
        self.videoDuration = videoDuration
    }

    /// Capture time, then filename (Finder-style numeric ordering, so IMG_2 comes before IMG_10), then full path.
    public static func isOrderedBefore(_ a: Photo, _ b: Photo) -> Bool {
        if a.sortDate != b.sortDate { return a.sortDate < b.sortDate }
        let nameOrder = a.name.localizedStandardCompare(b.name)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
    }
}
