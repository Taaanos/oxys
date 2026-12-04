import Foundation
import Testing
@testable import Containers

private struct JXLSplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextInt(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
    mutating func nextBool() -> Bool { (next() & 1) == 1 }
}

private struct LSBinaryBitWriter {
    private(set) var data = Data()
    private var currentByte: UInt8 = 0
    private var bitOffset = 0

    mutating func writeBit(_ bit: Bool) {
        writeBits(bit ? 1 : 0, count: 1)
    }

    mutating func writeBits(_ value: UInt32, count: Int) {
        for i in 0..<count {
            if ((value >> i) & 1) == 1 {
                currentByte |= (1 << bitOffset)
            }
            bitOffset += 1
            if bitOffset == 8 {
                data.append(currentByte)
                currentByte = 0
                bitOffset = 0
            }
        }
    }

    mutating func writeU32(_ value: UInt32, _ b0: Int, _ b1: Int, _ b2: Int, _ b3: Int) {
        let widths = [b0, b1, b2, b3]
        for (selector, width) in widths.enumerated() {
            let maxVal: UInt64 = width == 32 ? UInt64(UInt32.max) : ((UInt64(1) << width) - 1)
            if UInt64(value) <= maxVal {
                writeBits(UInt32(selector), count: 2)
                writeBits(value, count: width)
                return
            }
        }
    }

    mutating func finish() -> Data {
        if bitOffset > 0 {
            data.append(currentByte)
            currentByte = 0
            bitOffset = 0
        }
        return data
    }
}

private func writeSizeHeader(_ w: inout LSBinaryBitWriter, width: Int, height: Int, ratio: Int = 0) {
    func writeDim(_ dim: Int) {
        if dim % 8 == 0 && dim >= 8 && dim <= 256 {
            w.writeBit(true)
            w.writeBits(UInt32(dim / 8 - 1), count: 5)
        } else {
            w.writeBit(false)
            w.writeU32(UInt32(dim - 1), 9, 13, 18, 30)
        }
    }
    writeDim(height)
    w.writeBits(UInt32(ratio), count: 3)
    if ratio == 0 {
        writeDim(width)
    }
}

private func makeSyntheticCodestream(
    width: Int,
    height: Int,
    ratio: Int = 0,
    allDefault: Bool = true,
    extraFields: Bool = false,
    orientation: ExifOrientation = .up,
    intrinsicSize: (Int, Int)? = nil,
    previewSize: (Int, Int)? = nil,
    hasAnimation: Bool = false
) -> Data {
    var w = LSBinaryBitWriter()
    writeSizeHeader(&w, width: width, height: height, ratio: ratio)
    w.writeBit(allDefault)
    if !allDefault {
        w.writeBit(extraFields)
        if extraFields {
            w.writeBits(UInt32(orientation.rawValue - 1), count: 3)
            w.writeBit(intrinsicSize != nil)
            if let intrinsicSize {
                writeSizeHeader(&w, width: intrinsicSize.0, height: intrinsicSize.1)
            }
            w.writeBit(previewSize != nil)
            if let previewSize {
                // PreviewHeader: div8 + U32(6, 8, 10, 12) + ratio(3)
                w.writeBit(false)
                w.writeU32(UInt32(previewSize.1 - 1), 6, 8, 10, 12)
                w.writeBits(0, count: 3)
                w.writeBit(false)
                w.writeU32(UInt32(previewSize.0 - 1), 6, 8, 10, 12)
            }
            w.writeBit(hasAnimation)
        }
    }
    return Data([0xFF, 0x0A]) + w.finish()
}

private func be32(_ v: UInt32) -> Data {
    Data([UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
}

private func box(_ type: String, payload: Data) -> Data {
    be32(UInt32(8 + payload.count)) + Data(type.utf8) + payload
}

private let jxlSigBox = Data([
    0x00, 0x00, 0x00, 0x0C,
    0x4A, 0x58, 0x4C, 0x20,
    0x0D, 0x0A, 0x87, 0x0A,
])

@Suite struct JXLHeaderTests {
    @Test func inspectsBareAndContainerRealFixtures() throws {
        // Real cjxl outputs (lossy bare, lossless multi-part jxlp container, orient=6, animated bare & container).
        let lossyBare = Data(base64Encoded: "/wrLQEJxIQATiAIAvAC1n+AljM32wiAhAC6Id9LFePEawJoiA3LiUfETAx5wGBRmZmQDCBG9xRkuva0kAQ==")!
        let losslessContainer = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAATanhscAAAAAD/CgfBguJCAAAARmJyb2JFeGlmG0cAAARKdvfbYMBRHEUygogSfZ0cH9T+nQ5U1tIsT9kkFILvQTvD6W/0H+UoWESnBV/FcnzMde7bAAAAADJqeGxwgAAAAQgAEACAAEsYixUA1Igx7m6Me4AhgLkOgCI2CiAQzy8EG/My2zL+")!
        let orient6 = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAUanhscAAAAAD/CgctkFBcEgAAAEticm9iRXhpZhtTAAAEqnZ7f00TBxQFUSRPEFGi75TTwALkQJMWXG7nw8YYeKrVU7SZnN9BaOJ90eE/WgzbHFwyIFbkltkFAAAAADxqeGxwgAAAAQATiAIApAC1n+AljM32wiAhAC6IkVJkZGSDWM+zAIKh9ATA/QwUJmcpbECA0bKSBA==")!
        let animBare = Data(base64Encoded: "/wpDBANIKC4JABOQTFAAdAC1n+AljM32wiAh4Qxxt+dCNQ9Y4jhg+YChKKCSBAATkCwKAHgAtZ/gJYzN9sIgIeEIcTf3lJpngB3KQUcNGIoCKkkA")!
        let animContainer = Data(base64Encoded: "AAAADEpYTCANCocKAAAAFGZ0eXBqeGwgAAAAAGp4bCAAAAAVanhscAAAAAD/CkMEA0goLgkAAABGYnJvYkV4aWYbRwAABGp49xWE8QBHHsGIJvo6OT6o/TsdqLTAMstTNgmF4HvQ7HJ7G/1HOQoO0WnBV7EcH2+cewEAAAAAMWp4bHAAAAABABOQTFAAdAC1n+AljM32wiAh4Qxxt+dCNQ9Y4jhg+YChKKCSBAAAADJqeGxwgAAAAgATkCwKAHgAtZ/gJYzN9sIgIeEIcTf3lJpngB3KQUcNGIoCKkkA")!

        #expect(JXLHeader.inspect(lossyBare) == .valid(JXLHeader(width: 64, height: 48, orientation: .up, hasAnimation: false, isContainer: false)))
        #expect(JXLHeader.inspect(losslessContainer) == .valid(JXLHeader(width: 48, height: 32, orientation: .up, hasAnimation: false, isContainer: true)))
        #expect(JXLHeader.inspect(orient6) == .valid(JXLHeader(width: 48, height: 32, orientation: .right, hasAnimation: false, isContainer: true)))
        #expect(JXLHeader.inspect(animBare) == .valid(JXLHeader(width: 16, height: 16, orientation: .up, hasAnimation: true, isContainer: false)))
        #expect(JXLHeader.inspect(animContainer) == .valid(JXLHeader(width: 16, height: 16, orientation: .up, hasAnimation: true, isContainer: true)))
    }

    @Test func parsesOrientationsIntrinsicPreviewAndAnimation() {
        for orientation in ExifOrientation.allCases {
            let cs = makeSyntheticCodestream(
                width: 4000, height: 3000,
                allDefault: false, extraFields: true,
                orientation: orientation,
                intrinsicSize: (1600, 1200),
                previewSize: (320, 240),
                hasAnimation: orientation == .leftMirrored
            )
            let expected = JXLHeader(width: 4000, height: 3000, orientation: orientation,
                                     hasAnimation: orientation == .leftMirrored, isContainer: false)
            #expect(JXLHeader.inspect(cs) == .valid(expected))
        }
    }

    @Test func handlesContainerBoxesJxlcJxlpAndRejectsMalformedContainers() {
        let cs = makeSyntheticCodestream(width: 120, height: 80, allDefault: false, extraFields: true, orientation: .down, hasAnimation: false)
        let ftyp = box("ftyp", payload: Data("jxl \0\0\0\0jxl ".utf8))

        // Single jxlc box
        let single = jxlSigBox + ftyp + box("jxlc", payload: cs)
        #expect(JXLHeader.inspect(single) == .valid(JXLHeader(width: 120, height: 80, orientation: .down, hasAnimation: false, isContainer: true)))

        // Split across jxlp boxes where bit 31 marks the final box
        let splitAt = 3
        let p0 = box("jxlp", payload: be32(0) + cs.prefix(splitAt))
        let p1 = box("jxlp", payload: be32(0x8000_0001) + cs.dropFirst(splitAt))
        #expect(JXLHeader.inspect(jxlSigBox + ftyp + p0 + p1) == .valid(JXLHeader(width: 120, height: 80, orientation: .down, hasAnimation: false, isContainer: true)))

        // Missing final jxlp marker -> corrupt
        let p1NotFinal = box("jxlp", payload: be32(1) + cs.dropFirst(splitAt))
        #expect(JXLHeader.inspect(jxlSigBox + ftyp + p0 + p1NotFinal) == .corrupt)

        // Truncated container -> corrupt
        #expect(JXLHeader.inspect(single.dropLast(1)) == .corrupt)

        // Crafted largesize overflow box -> corrupt without trapping
        var huge = jxlSigBox + ftyp
        huge += be32(1) + Data("free".utf8) + Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0])
        #expect(JXLHeader.inspect(huge) == .corrupt)

        // Non-JXL data -> notJXL
        #expect(JXLHeader.inspect(Data("not a jxl".utf8)) == .notJXL)
        #expect(JXLHeader.inspect(Data()) == .notJXL)
    }

    @Test func seededPropertyAndFuzzCheck() {
        let seed: UInt64 = 0xB22_4A58_4C5F_0001
        var rng = JXLSplitMix64(seed: seed)
        let ratios: [(Int, (Int) -> Int)] = [
            (1, { $0 }),
            (2, { ($0 * 12) / 10 }),
            (3, { ($0 * 4) / 3 }),
            (4, { ($0 * 3) / 2 }),
            (5, { ($0 * 16) / 9 }),
            (6, { ($0 * 5) / 4 }),
            (7, { $0 * 2 }),
        ]

        for iteration in 0..<250 {
            let useRatio = rng.nextBool()
            let h: Int
            let w: Int
            let ratioCode: Int
            if useRatio {
                h = 1 + rng.nextInt(8000)
                let entry = ratios[rng.nextInt(ratios.count)]
                ratioCode = entry.0
                w = entry.1(h)
            } else {
                h = 1 + rng.nextInt(16000)
                w = 1 + rng.nextInt(16000)
                ratioCode = 0
            }
            let allDefault = rng.nextBool()
            let extraFields = rng.nextBool()
            let orient = ExifOrientation.allCases[rng.nextInt(ExifOrientation.allCases.count)]
            let anim = rng.nextBool()
            let cs = makeSyntheticCodestream(
                width: w, height: h, ratio: ratioCode,
                allDefault: allDefault, extraFields: extraFields,
                orientation: orient,
                intrinsicSize: rng.nextBool() ? (1 + rng.nextInt(4096), 1 + rng.nextInt(4096)) : nil,
                previewSize: rng.nextBool() ? (1 + rng.nextInt(512), 1 + rng.nextInt(512)) : nil,
                hasAnimation: anim
            )
            let isContainer = rng.nextBool()
            let payload: Data
            if isContainer {
                let ftyp = box("ftyp", payload: Data("jxl \0\0\0\0jxl ".utf8))
                payload = jxlSigBox + ftyp + box("jxlc", payload: cs)
            } else {
                payload = cs
            }
            let expectedOrient = (!allDefault && extraFields) ? orient : .up
            let expectedAnim = (!allDefault && extraFields) ? anim : false
            let parsed = JXLHeader.inspect(payload)
            #expect(
                parsed == .valid(JXLHeader(width: w, height: h, orientation: expectedOrient,
                                           hasAnimation: expectedAnim, isContainer: isContainer)),
                "seed=\(seed) iteration=\(iteration)"
            )

            // Truncated payloads never trap; container truncations (past the 12-byte signature) are rejected as corrupt.
            let minCut = isContainer ? jxlSigBox.count : 2
            if payload.count > minCut + 1 {
                let cut = minCut + rng.nextInt(payload.count - minCut)
                let truncated = Data(payload.prefix(cut))
                let truncResult = JXLHeader.inspect(truncated)
                if isContainer {
                    #expect(truncResult == .corrupt, "seed=\(seed) iteration=\(iteration)")
                } else {
                    #expect(truncResult != .notJXL, "seed=\(seed) iteration=\(iteration)")
                }
            }
        }
    }
}
