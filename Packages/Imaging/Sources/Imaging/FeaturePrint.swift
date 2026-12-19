import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// Cache identity for one photo's Vision feature print (B-59, ADR-020).
/// Changing `path`, `fileSize`, `modified`, or `visionRevision` produces a different key.
public struct FeaturePrintKey: Hashable, Sendable {
    public let path: String
    public let fileSize: Int
    public let modified: Date
    public let visionRevision: Int

    public init(path: String, fileSize: Int, modified: Date, visionRevision: Int) {
        self.path = path
        self.fileSize = fileSize
        self.modified = modified
        self.visionRevision = visionRevision
    }

    public init(url: URL, fileSize: Int, modified: Date, visionRevision: Int) {
        self.init(path: url.path, fileSize: fileSize, modified: modified, visionRevision: visionRevision)
    }
}

/// Errors thrown by `FeatureExtracting` implementations when a feature print cannot be produced.
public enum FeatureExtractionError: Error, Sendable, Equatable {
    case emptyResult
    case unsupportedElementType
    case invalidVectorData
}

/// Immutable, L2-normalized `Float16` feature vector (B-59, ADR-020).
/// Stores 768-element Vision outputs in 1,536 bytes with ~0.000066 mean cosine error.
public struct FeatureVector: Equatable, Sendable {
    public let values: [Float16]

    public var dimension: Int { values.count }
    public var byteCount: Int { values.count * MemoryLayout<Float16>.size }

    /// Normalizes `float32Values` to unit L2 length and quantizes to `Float16`.
    /// Returns `nil` for empty, zero-norm, or non-finite inputs.
    public init?(normalizing float32Values: [Float]) {
        guard !float32Values.isEmpty else { return nil }
        guard float32Values.allSatisfy(\.isFinite) else { return nil }

        var normSq: Float = 0
        vDSP_svesq(float32Values, 1, &normSq, vDSP_Length(float32Values.count))
        let norm = sqrt(normSq)
        guard norm.isFinite, norm > 0 else { return nil }

        var normalized = float32Values
        var inv = 1.0 / norm
        vDSP_vsmul(float32Values, 1, &inv, &normalized, 1, vDSP_Length(float32Values.count))

        var quantized: [Float16] = []
        quantized.reserveCapacity(normalized.count)
        for value in normalized {
            let half = Float16(value)
            guard half.isFinite else { return nil }
            quantized.append(half)
        }
        self.values = quantized
    }

    /// Reads `elementCount` raw `Float32` values from `data`, normalizes them to unit length, and quantizes to `Float16`.
    public init?(normalizingFloat32Data data: Data, elementCount: Int) {
        let byteLength = elementCount * MemoryLayout<Float>.size
        guard elementCount > 0, data.count >= byteLength else { return nil }
        var floats = [Float](repeating: 0, count: elementCount)
        let copied = floats.withUnsafeMutableBytes { dest in
            data.copyBytes(to: dest, count: byteLength)
        }
        guard copied == byteLength else { return nil }
        self.init(normalizing: floats)
    }

    /// Decodes packed little-endian `Float16` bytes written by `rawFloat16Data()`.
    /// Rejects empty, odd-length, non-finite, or all-zero payloads.
    public init?(rawFloat16Data data: Data) {
        guard !data.isEmpty, data.count % MemoryLayout<UInt16>.size == 0 else { return nil }
        let count = data.count / MemoryLayout<UInt16>.size
        var decoded: [Float16] = []
        decoded.reserveCapacity(count)
        var hasNonZero = false

        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let offset = i * MemoryLayout<UInt16>.size
                let lo = UInt16(raw[offset])
                let hi = UInt16(raw[offset + 1])
                let bits = lo | (hi << 8)
                let half = Float16(bitPattern: bits)
                if !half.isFinite {
                    decoded.removeAll()
                    return
                }
                if half != 0 { hasNonZero = true }
                decoded.append(half)
            }
        }

        guard decoded.count == count, hasNonZero else { return nil }
        self.values = decoded
    }

    /// Encodes values as packed little-endian `Float16` bytes (`values.count * 2` bytes).
    public func rawFloat16Data() -> Data {
        var data = Data(count: byteCount)
        data.withUnsafeMutableBytes { dest in
            for i in 0..<values.count {
                let bits = values[i].bitPattern.littleEndian
                let offset = i * MemoryLayout<UInt16>.size
                dest[offset] = UInt8(truncatingIfNeeded: bits)
                dest[offset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
            }
        }
        return data
    }

    /// Dot product in `Float32` for unit-normalized vectors. Returns `0` if dimensions differ.
    public func cosineSimilarity(to other: FeatureVector) -> Float {
        guard values.count == other.values.count else { return 0 }
        var sum: Float = 0
        for i in 0..<values.count {
            sum += Float(values[i]) * Float(other.values[i])
        }
        return sum
    }
}

/// Boundary protocol separating Vision feature extraction (`App/Oxys`) from pure math and caching (`Packages/Imaging`).
public protocol FeatureExtracting: Sendable {
    var visionRevision: Int { get }
    func extract(from image: CGImage, orientation: CGImagePropertyOrientation) throws -> FeatureVector
}
