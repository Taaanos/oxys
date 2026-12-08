import Foundation

/// Validated QuickTime / Apple MakerNote Content Identifier linking a Live Photo still to its MOV (ADR-018, B-34).
public struct ContentIdentifier: Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String
    private let normalized: String

    public init?(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            return nil
        }
        self.rawValue = trimmed
        self.normalized = trimmed.lowercased()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let valid = Self(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ContentIdentifier")
        }
        self = valid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.normalized == rhs.normalized
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(normalized)
    }

    public var description: String { rawValue }
}

/// A paired Live Photo still (HEIC or JPEG) and its matching MOV clip (ADR-018, B-34).
public struct LivePhotoPair: Sendable, Hashable, Identifiable {
    public let still: Photo
    public let video: Photo
    public let contentIdentifier: ContentIdentifier

    public var id: URL { still.url }

    public init?(still: Photo, video: Photo, contentIdentifier: ContentIdentifier) {
        guard LivePhotoPairing.isEligibleStill(still),
              LivePhotoPairing.isEligibleVideo(video) else {
            return nil
        }
        self.still = still
        self.video = video
        self.contentIdentifier = contentIdentifier
    }
}

/// Pure, order-independent Live Photo pairing across one or more open folders (ADR-018, B-34).
public enum LivePhotoPairing {
    public struct Result: Sendable, Equatable {
        public let photos: [Photo]
        public let pairs: [URL: LivePhotoPair]
        public let stillByVideoURL: [URL: URL]
        public let splitPairs: [URL: LivePhotoPair]
        public let splitStillByVideoURL: [URL: URL]
    }

    private struct FolderGroupKey: Hashable {
        let folder: URL
        let stem: String
        let id: ContentIdentifier
    }

    private struct CrossFolderGroupKey: Hashable {
        let stem: String
        let id: ContentIdentifier
    }

    public static func isEligibleStill(_ photo: Photo) -> Bool {
        !photo.isPair && (photo.format == .heic || photo.format == .jpeg)
    }

    public static func isEligibleVideo(_ photo: Photo) -> Bool {
        photo.format == .mov
    }

    public static func stem(of photo: Photo) -> String {
        (photo.name as NSString).deletingPathExtension.lowercased()
    }

    /// Returns only files whose filename stem has both an eligible still and an eligible MOV across `photos`.
    public static func candidateFiles(in photos: [Photo]) -> [Photo] {
        var stillStems = Set<String>()
        var videoStems = Set<String>()
        for photo in photos {
            if isEligibleStill(photo) {
                stillStems.insert(stem(of: photo))
            } else if isEligibleVideo(photo) {
                videoStems.insert(stem(of: photo))
            }
        }
        let sharedStems = stillStems.intersection(videoStems)
        guard !sharedStems.isEmpty else { return [] }
        return photos.filter { photo in
            (isEligibleStill(photo) || isEligibleVideo(photo)) && sharedStems.contains(stem(of: photo))
        }
    }

    /// Pairs eligible stills with eligible MOVs by stem and Content Identifier.
    /// Same-folder 1-to-1 matches resolve first, then cross-folder 1-to-1 matches.
    /// Pairs whose still URL is in `splitStillURLs` stay separated as plain items while recording `splitPairs`.
    public static func pair(
        _ photos: [Photo],
        identifiers: [URL: ContentIdentifier],
        splitStillURLs: Set<URL> = []
    ) -> Result {
        var sameFolderStills: [FolderGroupKey: [Int]] = [:]
        var sameFolderVideos: [FolderGroupKey: [Int]] = [:]

        for (index, photo) in photos.enumerated() {
            guard let id = identifiers[photo.url] else { continue }
            if isEligibleStill(photo) {
                let key = FolderGroupKey(folder: photo.folderURL, stem: stem(of: photo), id: id)
                sameFolderStills[key, default: []].append(index)
            } else if isEligibleVideo(photo) {
                let key = FolderGroupKey(folder: photo.folderURL, stem: stem(of: photo), id: id)
                sameFolderVideos[key, default: []].append(index)
            }
        }

        var matchedVideoForStill: [Int: Int] = [:]
        var matchedIDForStill: [Int: ContentIdentifier] = [:]
        var usedStills = Set<Int>()
        var usedVideos = Set<Int>()

        for (key, stillIndices) in sameFolderStills {
            guard stillIndices.count == 1,
                  let stillIndex = stillIndices.first,
                  let videoIndices = sameFolderVideos[key],
                  videoIndices.count == 1,
                  let videoIndex = videoIndices.first else {
                continue
            }
            matchedVideoForStill[stillIndex] = videoIndex
            matchedIDForStill[stillIndex] = key.id
            usedStills.insert(stillIndex)
            usedVideos.insert(videoIndex)
        }

        var crossFolderStills: [CrossFolderGroupKey: [Int]] = [:]
        var crossFolderVideos: [CrossFolderGroupKey: [Int]] = [:]

        for (index, photo) in photos.enumerated() {
            guard let id = identifiers[photo.url] else { continue }
            if isEligibleStill(photo), !usedStills.contains(index) {
                let key = CrossFolderGroupKey(stem: stem(of: photo), id: id)
                crossFolderStills[key, default: []].append(index)
            } else if isEligibleVideo(photo), !usedVideos.contains(index) {
                let key = CrossFolderGroupKey(stem: stem(of: photo), id: id)
                crossFolderVideos[key, default: []].append(index)
            }
        }

        for (key, stillIndices) in crossFolderStills {
            guard stillIndices.count == 1,
                  let stillIndex = stillIndices.first,
                  let videoIndices = crossFolderVideos[key],
                  videoIndices.count == 1,
                  let videoIndex = videoIndices.first else {
                continue
            }
            matchedVideoForStill[stillIndex] = videoIndex
            matchedIDForStill[stillIndex] = key.id
            usedStills.insert(stillIndex)
            usedVideos.insert(videoIndex)
        }

        guard !matchedVideoForStill.isEmpty else {
            let cleared = photos.map { photo -> Photo in
                guard photo.livePhotoVideo != nil else { return photo }
                var copy = photo
                copy.livePhotoVideo = nil
                return copy
            }
            return Result(photos: cleared, pairs: [:], stillByVideoURL: [:], splitPairs: [:], splitStillByVideoURL: [:])
        }

        var activeVideoForStill: [Int: Int] = [:]
        var activeIDForStill: [Int: ContentIdentifier] = [:]
        var splitVideoForStill: [Int: Int] = [:]
        var splitIDForStill: [Int: ContentIdentifier] = [:]
        var activeUsedVideos = Set<Int>()

        for (stillIndex, videoIndex) in matchedVideoForStill {
            guard let id = matchedIDForStill[stillIndex] else { continue }
            if splitStillURLs.contains(photos[stillIndex].url) {
                splitVideoForStill[stillIndex] = videoIndex
                splitIDForStill[stillIndex] = id
            } else {
                activeVideoForStill[stillIndex] = videoIndex
                activeIDForStill[stillIndex] = id
                activeUsedVideos.insert(videoIndex)
            }
        }

        var resultPhotos: [Photo] = []
        resultPhotos.reserveCapacity(photos.count - activeUsedVideos.count)
        var pairs: [URL: LivePhotoPair] = [:]
        var stillByVideoURL: [URL: URL] = [:]
        var splitPairs: [URL: LivePhotoPair] = [:]
        var splitStillByVideoURL: [URL: URL] = [:]

        for (index, photo) in photos.enumerated() {
            if activeUsedVideos.contains(index) { continue }
            var copy = photo
            if let videoIndex = activeVideoForStill[index],
               let id = activeIDForStill[index] {
                let video = photos[videoIndex]
                copy.livePhotoVideo = Photo.LivePhotoVideo(
                    url: video.url,
                    format: video.format,
                    fileSize: video.fileSize,
                    modificationDate: video.modificationDate,
                    captureTime: video.captureTime,
                    contentIdentifier: id
                )
                if let pair = LivePhotoPair(still: copy, video: video, contentIdentifier: id) {
                    pairs[copy.url] = pair
                    stillByVideoURL[video.url] = copy.url
                }
            } else {
                copy.livePhotoVideo = nil
                if let videoIndex = splitVideoForStill[index],
                   let id = splitIDForStill[index] {
                    let video = photos[videoIndex]
                    if let pair = LivePhotoPair(still: copy, video: video, contentIdentifier: id) {
                        splitPairs[copy.url] = pair
                        splitStillByVideoURL[video.url] = copy.url
                    }
                }
            }
            resultPhotos.append(copy)
        }

        return Result(
            photos: resultPhotos,
            pairs: pairs,
            stillByVideoURL: stillByVideoURL,
            splitPairs: splitPairs,
            splitStillByVideoURL: splitStillByVideoURL
        )
    }
}
