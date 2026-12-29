import Foundation

/// Wraps a TIFF payload in a JPEG APP1 Exif segment (`FF E1 <len> Exif\0\0 <tiff>`).
public enum ExifAPP1 {
    public static func wrap(_ tiff: Data) -> Data? {
        guard !tiff.isEmpty else { return nil }
        let (headerPlusPayload, overflow) = (2 + JPEGSegments.exifHeader.count).addingReportingOverflow(tiff.count)
        guard !overflow, headerPlusPayload <= 0xFFFF else { return nil }
        return Data([0xFF, 0xE1, UInt8(headerPlusPayload >> 8), UInt8(headerPlusPayload & 0xFF)])
            + JPEGSegments.exifHeader
            + tiff
    }
}

/// Serializes one or more TIFF IFDs with 2-byte aligned out-of-line values and patched IFD pointer tags.
public struct TIFFWriter: Sendable {
    public struct Entry: Sendable, Equatable {
        public var tag: UInt16
        public var type: UInt16
        public var count: UInt32
        public var value: Data

        public init(tag: UInt16, type: UInt16, count: UInt32, value: Data) {
            self.tag = tag
            self.type = type
            self.count = count
            self.value = value
        }
    }

    public struct IFDLink: Sendable, Equatable {
        public let sourceIFD: Int
        public let pointerTag: UInt16
        public let targetIFD: Int

        public init(sourceIFD: Int, pointerTag: UInt16, targetIFD: Int) {
            self.sourceIFD = sourceIFD
            self.pointerTag = pointerTag
            self.targetIFD = targetIFD
        }
    }

    public struct ValueKey: Sendable, Hashable {
        public let ifdIndex: Int
        public let tag: UInt16

        public init(ifdIndex: Int, tag: UInt16) {
            self.ifdIndex = ifdIndex
            self.tag = tag
        }
    }

    public struct Output: Sendable, Equatable {
        public let tiff: Data
        public let valueOffsets: [ValueKey: Int]

        public init(tiff: Data, valueOffsets: [ValueKey: Int]) {
            self.tiff = tiff
            self.valueOffsets = valueOffsets
        }
    }

    public let order: ByteOrder

    public init(order: ByteOrder) {
        self.order = order
    }

    public func encodeU16(_ value: UInt16) -> Data {
        order == .little
            ? Data([UInt8(value & 0xFF), UInt8(value >> 8)])
            : Data([UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    public func encodeU32(_ value: UInt32) -> Data {
        let bytes = [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8(value >> 24),
        ]
        return Data(order == .little ? bytes : bytes.reversed())
    }

    public func asciiEntry(tag: UInt16, text: String) -> Entry {
        var bytes = Data(text.utf8.filter { $0 != 0 })
        bytes.append(0)
        return Entry(tag: tag, type: TIFFDirectory.FieldType.ascii.rawValue, count: UInt32(bytes.count), value: bytes)
    }

    public func shortEntry(tag: UInt16, value: UInt16) -> Entry {
        Entry(tag: tag, type: TIFFDirectory.FieldType.short.rawValue, count: 1, value: encodeU16(value))
    }

    public func longEntry(tag: UInt16, value: UInt32) -> Entry {
        Entry(tag: tag, type: TIFFDirectory.FieldType.long.rawValue, count: 1, value: encodeU32(value))
    }

    /// Serializes `ifds` starting at TIFF offset 8, patching `links` to target IFD offsets.
    /// Returns `nil` when `ifds` is empty, an entry count exceeds `UInt16`, or any offset exceeds `UInt32`.
    public func serialize(ifds: [[Entry]], links: [IFDLink] = []) -> Output? {
        guard let firstIFD = ifds.first, !firstIFD.isEmpty else { return nil }

        var sortedIFDs = ifds.map { $0.sorted { $0.tag < $1.tag } }
        var starts: [Int] = []
        starts.reserveCapacity(sortedIFDs.count)
        var cursor = 8

        for list in sortedIFDs {
            starts.append(cursor)
            guard !list.isEmpty else { continue }
            guard UInt16(exactly: list.count) != nil else { return nil }
            let extraBytes = list.reduce(0) { sum, entry in
                entry.value.count > 4 ? sum + ((entry.value.count + 1) & ~1) : sum
            }
            let (tableBytes, tableOverflow) = (2 + 4).addingReportingOverflow(list.count * 12)
            let (ifdBytes, ifdOverflow) = tableBytes.addingReportingOverflow(extraBytes)
            let (nextCursor, cursorOverflow) = cursor.addingReportingOverflow(ifdBytes)
            guard !tableOverflow, !ifdOverflow, !cursorOverflow, UInt32(exactly: nextCursor) != nil else { return nil }
            cursor = nextCursor
        }

        for link in links {
            guard sortedIFDs.indices.contains(link.sourceIFD),
                  sortedIFDs.indices.contains(link.targetIFD),
                  !sortedIFDs[link.targetIFD].isEmpty,
                  let targetOffset = UInt32(exactly: starts[link.targetIFD])
            else { continue }
            if let index = sortedIFDs[link.sourceIFD].firstIndex(where: { $0.tag == link.pointerTag }) {
                sortedIFDs[link.sourceIFD][index].value = encodeU32(targetOffset)
            }
        }

        let headerMagic: [UInt8] = order == .little ? [0x49, 0x49, 0x2A, 0x00] : [0x4D, 0x4D, 0x00, 0x2A]
        var tiff = Data(headerMagic) + encodeU32(8)
        var valueOffsets: [ValueKey: Int] = [:]

        for (ifdIndex, list) in sortedIFDs.enumerated() where !list.isEmpty {
            guard let count16 = UInt16(exactly: list.count) else { return nil }
            var table = encodeU16(count16)
            var values = Data()
            let valuesStart = starts[ifdIndex] + 2 + list.count * 12 + 4

            for entry in list {
                table += encodeU16(entry.tag) + encodeU16(entry.type) + encodeU32(entry.count)
                if entry.value.count <= 4 {
                    table += entry.value + Data(count: 4 - entry.value.count)
                } else {
                    let position = valuesStart + values.count
                    guard let offset32 = UInt32(exactly: position) else { return nil }
                    valueOffsets[ValueKey(ifdIndex: ifdIndex, tag: entry.tag)] = position
                    table += encodeU32(offset32)
                    values += entry.value
                    if values.count % 2 == 1 { values.append(0) }
                }
            }
            tiff += table + encodeU32(0) + values
        }

        return Output(tiff: tiff, valueOffsets: valueOffsets)
    }
}
