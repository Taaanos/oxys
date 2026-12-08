import Foundation

/// How to handle the paired MOV when trashing a Live Photo (ADR-018, B-36).
public enum LivePhotoDeleteAction: String, Sendable, Equatable, CaseIterable, Codable {
    case both
    case photoOnly
}

/// Global preference for deleting Live Photos (ADR-018, B-36).
public enum LivePhotoDeletePreference: String, Sendable, Equatable, CaseIterable, Codable {
    case ask
    case both
    case photoOnly

    public var title: String {
        switch self {
        case .ask: "Ask Each Time"
        case .both: "Move Both to Trash"
        case .photoOnly: "Move Photo Only to Trash"
        }
    }
}

/// Pure plan describing which Live Photo pairs and plain items a Trash action affects (ADR-018, B-36).
public struct LivePhotoTrashPlan: Sendable, Equatable {
    public let livePhotoPairs: [LivePhotoPair]
    public let plainPhotos: [Photo]

    public var isEmpty: Bool { livePhotoPairs.isEmpty && plainPhotos.isEmpty }
    public var totalItemCount: Int { livePhotoPairs.count + plainPhotos.count }

    public init(livePhotoPairs: [LivePhotoPair], plainPhotos: [Photo]) {
        self.livePhotoPairs = livePhotoPairs
        self.plainPhotos = plainPhotos
    }

    public func needsPrompt(preference: LivePhotoDeletePreference) -> Bool {
        !livePhotoPairs.isEmpty && preference == .ask
    }

    public func resolvedAction(preference: LivePhotoDeletePreference) -> LivePhotoDeleteAction? {
        switch preference {
        case .ask: nil
        case .both: .both
        case .photoOnly: .photoOnly
        }
    }

    /// Returns the deduplicated file URLs to move to Trash in selection order.
    public func urlsToTrash(livePhotoAction: LivePhotoDeleteAction) -> [URL] {
        var result: [URL] = []
        var seen = Set<URL>()

        func appendUnique(_ url: URL) {
            if seen.insert(url).inserted {
                result.append(url)
            }
        }

        for pair in livePhotoPairs {
            appendUnique(pair.still.url)
            if livePhotoAction == .both {
                appendUnique(pair.video.url)
            }
        }
        for photo in plainPhotos {
            appendUnique(photo.url)
            if let companion = photo.companion {
                appendUnique(companion.url)
            }
        }
        return result
    }

    /// Builds a trash plan from `targets`, keeping paired Live Photo files together unless explicitly split.
    public static func plan(
        targets: [URL],
        photos: [Photo],
        livePhotoPairs: [URL: LivePhotoPair],
        stillURLByVideoURL: [URL: URL]
    ) -> LivePhotoTrashPlan {
        guard !targets.isEmpty else {
            return LivePhotoTrashPlan(livePhotoPairs: [], plainPhotos: [])
        }
        let photosByURL = Dictionary(uniqueKeysWithValues: photos.map { ($0.url, $0) })
        var seenPairStillURLs = Set<URL>()
        var seenPlainURLs = Set<URL>()
        var matchedPairs: [LivePhotoPair] = []
        var matchedPlain: [Photo] = []

        for url in targets {
            let pair = livePhotoPairs[url] ?? stillURLByVideoURL[url].flatMap { livePhotoPairs[$0] }
            if let pair {
                if seenPairStillURLs.insert(pair.still.url).inserted {
                    matchedPairs.append(pair)
                }
                continue
            }
            if let photo = photosByURL[url], seenPlainURLs.insert(photo.url).inserted {
                matchedPlain.append(photo)
            }
        }

        return LivePhotoTrashPlan(livePhotoPairs: matchedPairs, plainPhotos: matchedPlain)
    }
}

/// Copy and choice resolution for the Live Photo delete confirmation dialog (ADR-018, B-36).
public struct LivePhotoDeleteDialogCopy: Sendable, Equatable {
    public enum Choice: Sendable, Equatable {
        case moveBoth
        case movePhotoOnly
        case cancel
    }

    public struct Resolution: Sendable, Equatable {
        public let action: LivePhotoDeleteAction?
        public let nextPreference: LivePhotoDeletePreference

        public init(action: LivePhotoDeleteAction?, nextPreference: LivePhotoDeletePreference) {
            self.action = action
            self.nextPreference = nextPreference
        }
    }

    public let messageText: String
    public let informativeText: String
    public let moveBothTitle = "Move Both to Trash"
    public let movePhotoOnlyTitle = "Move Photo Only to Trash"
    public let cancelTitle = "Cancel"
    public let dontAskAgainTitle = "Don’t ask again"

    public init(plan: LivePhotoTrashPlan) {
        if plan.livePhotoPairs.count == 1, plan.plainPhotos.isEmpty, let pair = plan.livePhotoPairs.first {
            self.messageText = "Move “\(pair.still.name)” to the Trash?"
            self.informativeText = "This Live Photo includes both a photo and a video. Choose whether to move both files or only the photo to the Trash."
        } else {
            if plan.plainPhotos.isEmpty {
                self.messageText = "Move \(plan.livePhotoPairs.count.formatted()) Live Photos to the Trash?"
            } else {
                self.messageText = "Move \(plan.totalItemCount.formatted()) items to the Trash?"
            }
            let liveCount = plan.livePhotoPairs.count
            let livePhrase = liveCount == 1 ? "1 Live Photo" : "\(liveCount.formatted()) Live Photos"
            self.informativeText = "The selection includes \(livePhrase) with paired videos. Choose whether to move both files or only the photos to the Trash."
        }
    }

    public static func resolve(
        choice: Choice,
        dontAskAgain: Bool,
        currentPreference: LivePhotoDeletePreference
    ) -> Resolution {
        switch choice {
        case .moveBoth:
            Resolution(
                action: .both,
                nextPreference: dontAskAgain ? .both : currentPreference
            )
        case .movePhotoOnly:
            Resolution(
                action: .photoOnly,
                nextPreference: dontAskAgain ? .photoOnly : currentPreference
            )
        case .cancel:
            Resolution(action: nil, nextPreference: currentPreference)
        }
    }
}
