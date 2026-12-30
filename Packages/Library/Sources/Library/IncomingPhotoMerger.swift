import Foundation

/// Merges stabilized incoming photos into an existing sorted photo list with late RAW+JPEG pairing (B-08).
public enum IncomingPhotoMerger {
    public struct Result: Sendable, Equatable {
        public let photos: [Photo]
        public let insertedURLs: [URL]
        public let metadataRefreshURLs: [URL]
        public let updatedPhotos: [Photo]
        public let replacedURLs: [URL: URL]
        public let carriedDecisionURLs: [URL]
        public let listChanged: Bool

        public init(
            photos: [Photo],
            insertedURLs: [URL],
            metadataRefreshURLs: [URL],
            updatedPhotos: [Photo],
            replacedURLs: [URL: URL],
            carriedDecisionURLs: [URL],
            listChanged: Bool
        ) {
            self.photos = photos
            self.insertedURLs = insertedURLs
            self.metadataRefreshURLs = metadataRefreshURLs
            self.updatedPhotos = updatedPhotos
            self.replacedURLs = replacedURLs
            self.carriedDecisionURLs = carriedDecisionURLs
            self.listChanged = listChanged
        }
    }

    public static func merge(
        existing: [Photo],
        incoming: [Photo],
        pairsRawAndJpeg: Bool
    ) -> Result {
        guard !incoming.isEmpty else {
            return Result(
                photos: existing,
                insertedURLs: [],
                metadataRefreshURLs: [],
                updatedPhotos: [],
                replacedURLs: [:],
                carriedDecisionURLs: [],
                listChanged: false
            )
        }

        // Deduplicate incoming arrivals by URL, keeping the latest snapshot.
        var dedupedOrder: [URL] = []
        var dedupedByURL: [URL: Photo] = [:]
        dedupedByURL.reserveCapacity(incoming.count)
        for photo in incoming {
            if dedupedByURL[photo.url] == nil {
                dedupedOrder.append(photo.url)
            }
            dedupedByURL[photo.url] = photo
        }
        let uniqueIncoming = dedupedOrder.compactMap { dedupedByURL[$0] }

        var merged = existing
        var insertedURLs: [URL] = []
        var metadataRefreshURLs: [URL] = []
        var updatedURLs = Set<URL>()
        var replacedURLs: [URL: URL] = [:]
        var carriedDecisionURLs: [URL] = []
        var listChanged = false

        var brandNew: [Photo] = []
        for candidate in uniqueIncoming {
            if let primaryIndex = merged.firstIndex(where: { $0.url == candidate.url }) {
                let current = merged[primaryIndex]
                var refreshed = Photo(
                    url: current.url,
                    format: candidate.format,
                    fileSize: candidate.fileSize,
                    modificationDate: candidate.modificationDate,
                    captureTime: current.captureTime,
                    videoDuration: current.videoDuration
                )
                refreshed.preview = nil
                refreshed.decision = current.decision
                refreshed.sidecar = current.sidecar
                refreshed.companion = current.companion
                refreshed.livePhotoVideo = current.livePhotoVideo
                merged[primaryIndex] = refreshed
                metadataRefreshURLs.append(refreshed.url)
                updatedURLs.insert(refreshed.url)
            } else if let ownerIndex = merged.firstIndex(where: { $0.companion?.url == candidate.url }) {
                var owner = merged[ownerIndex]
                owner.companion = Photo.Companion(
                    url: candidate.url,
                    format: candidate.format,
                    fileSize: candidate.fileSize,
                    modificationDate: candidate.modificationDate
                )
                owner.preview = nil
                merged[ownerIndex] = owner
                updatedURLs.insert(owner.url)
            } else {
                brandNew.append(candidate)
            }
        }

        let pairedIncoming = pairsRawAndJpeg ? RawJpegPairing.pair(brandNew) : brandNew

        for candidate in pairedIncoming {
            guard pairsRawAndJpeg else {
                merged.append(candidate)
                insertedURLs.append(candidate.url)
                listChanged = true
                continue
            }

            let candidateStem = stem(of: candidate.name)

            if candidate.companion == nil && (candidate.format == .jpeg || candidate.format == .heic) {
                let matchingRaws = merged.indices.filter {
                    merged[$0].format.isRaw && stem(of: merged[$0].name) == candidateStem
                }
                if matchingRaws.count == 1 {
                    let rawIndex = matchingRaws[0]
                    if merged[rawIndex].companion == nil {
                        merged[rawIndex].companion = Photo.Companion(
                            url: candidate.url,
                            format: candidate.format,
                            fileSize: candidate.fileSize,
                            modificationDate: candidate.modificationDate
                        )
                        merged[rawIndex].preview = nil
                        updatedURLs.insert(merged[rawIndex].url)
                    } else if candidate.format == .jpeg, let oldHEIC = merged[rawIndex].companion, oldHEIC.format == .heic {
                        let demoted = Photo(
                            url: oldHEIC.url,
                            format: oldHEIC.format,
                            fileSize: oldHEIC.fileSize,
                            modificationDate: oldHEIC.modificationDate
                        )
                        merged[rawIndex].companion = Photo.Companion(
                            url: candidate.url,
                            format: candidate.format,
                            fileSize: candidate.fileSize,
                            modificationDate: candidate.modificationDate
                        )
                        merged[rawIndex].preview = nil
                        updatedURLs.insert(merged[rawIndex].url)
                        merged.append(demoted)
                        insertedURLs.append(demoted.url)
                        listChanged = true
                    } else {
                        merged.append(candidate)
                        insertedURLs.append(candidate.url)
                        listChanged = true
                    }
                    continue
                }
                merged.append(candidate)
                insertedURLs.append(candidate.url)
                listChanged = true
                continue
            }

            if candidate.format.isRaw && candidate.companion == nil {
                let hasOtherRaw = merged.contains {
                    $0.format.isRaw && stem(of: $0.name) == candidateStem
                }
                if !hasOtherRaw {
                    let matchingJPEGs = merged.indices.filter {
                        merged[$0].companion == nil
                            && merged[$0].format == .jpeg
                            && stem(of: merged[$0].name) == candidateStem
                    }
                    let matchingHEICs = merged.indices.filter {
                        merged[$0].companion == nil
                            && merged[$0].format == .heic
                            && stem(of: merged[$0].name) == candidateStem
                    }
                    if let companionIndex = matchingJPEGs.first ?? matchingHEICs.first {
                        let old = merged[companionIndex]
                        var upgraded = candidate
                        upgraded.companion = Photo.Companion(
                            url: old.url,
                            format: old.format,
                            fileSize: old.fileSize,
                            modificationDate: old.modificationDate
                        )
                        if !old.decision.isUndecided || old.sidecar.labelPreservation != .managed {
                            upgraded.decision = old.decision
                            upgraded.sidecar.labelPreservation = old.sidecar.labelPreservation
                            if !old.decision.isUndecided {
                                carriedDecisionURLs.append(upgraded.url)
                            }
                        }
                        merged[companionIndex] = upgraded
                        replacedURLs[old.url] = upgraded.url
                        insertedURLs.append(upgraded.url)
                        listChanged = true
                        continue
                    }
                }
                merged.append(candidate)
                insertedURLs.append(candidate.url)
                listChanged = true
                continue
            }

            merged.append(candidate)
            insertedURLs.append(candidate.url)
            listChanged = true
        }

        merged.sort(by: Photo.isOrderedBefore)

        if !listChanged {
            listChanged = merged.count != existing.count || !zip(merged, existing).allSatisfy { $0.url == $1.url }
        }

        let updatedPhotos = merged.filter { updatedURLs.contains($0.url) }
        return Result(
            photos: merged,
            insertedURLs: insertedURLs,
            metadataRefreshURLs: metadataRefreshURLs,
            updatedPhotos: updatedPhotos,
            replacedURLs: replacedURLs,
            carriedDecisionURLs: carriedDecisionURLs,
            listChanged: listChanged
        )
    }

    private static func stem(of name: String) -> String {
        (name as NSString).deletingPathExtension.lowercased()
    }
}
