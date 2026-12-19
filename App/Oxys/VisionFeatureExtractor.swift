import CoreGraphics
import Diagnostics
import Foundation
import ImageIO
import Imaging
import Vision

/// On-device Vision feature-print extractor (`ADR-020`).
/// Always uses 512 px thumbnails from `DiskThumbnailCache` or `PreviewSource.decodeGrid(longEdge: 512)`
/// so cached and freshly decoded vectors remain comparable.
nonisolated struct VisionFeatureExtractor: FeatureExtracting {
    // SAFETY: `CGImage` is immutable once constructed.
    struct DecodedThumbnail: @unchecked Sendable {
        let image: CGImage
        let orientation: CGImagePropertyOrientation
    }

    let visionRevision: Int

    init(visionRevision: Int = VNGenerateImageFeaturePrintRequest.currentRevision) {
        self.visionRevision = visionRevision
    }

    func extract(from image: CGImage, orientation: CGImagePropertyOrientation) throws -> FeatureVector {
        try Perf.measure(.similarityExtract) {
            try autoreleasepool {
                let request = VNGenerateImageFeaturePrintRequest()
                request.revision = visionRevision
                let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
                try handler.perform([request])
                guard let observation = request.results?.first as? VNFeaturePrintObservation else {
                    throw FeatureExtractionError.emptyResult
                }
                guard observation.elementType == .float else {
                    throw FeatureExtractionError.unsupportedElementType
                }
                guard let vector = FeatureVector(
                    normalizingFloat32Data: observation.data,
                    elementCount: observation.elementCount
                ) else {
                    throw FeatureExtractionError.invalidVectorData
                }
                return vector
            }
        }
    }

    static func decodeThumbnail(for key: FrameKey, thumbnails: DiskThumbnailCache) -> DecodedThumbnail? {
        autoreleasepool {
            let edge = FrameLoader.thumbnailEdge
            if let hit = thumbnails.thumbnail(
                path: key.url.path,
                size: key.fileSize,
                modified: key.modified,
                longEdge: edge
            ) {
                return DecodedThumbnail(image: hit.image, orientation: hit.orientation)
            }
            guard let source = try? PreviewSource.open(key.url, isRaw: key.isRaw),
                  let decoded = try? source.decodeGrid(longEdge: edge)
            else {
                return nil
            }
            thumbnails.store(
                decoded.image,
                orientation: decoded.orientation,
                path: key.url.path,
                size: key.fileSize,
                modified: key.modified,
                longEdge: edge,
                preserveAlpha: decoded.image.hasAlphaChannel
            )
            return DecodedThumbnail(image: decoded.image, orientation: decoded.orientation)
        }
    }
}
