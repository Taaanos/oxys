import Foundation

/// Canon CR3 (ISO base media file format). Three kinds of JPEG, none of them in the TIFF sense:
/// - `THMB` in Canon's `uuid 85c0b687…` box inside `moov` (160×120);
/// - `PRVW` in the top-level `uuid eaf42b5e…` box (about 1620×1080), after 8 extra bytes
///   that follow the UUID;
/// - the full-size JPEG, which is the single sample of a `trak` whose data sits in `mdat`,
///   found through that track's `stsz` and `stco`/`co64`. Raw tracks (`CRAW`) are the other tracks.
///
/// `THMB` and `PRVW` carry a few fixed fields (dimensions, size) before the JPEG; the JPEG is
/// found by its SOI near the start of the payload rather than by trusting one layout.
/// Orientation, make and model come from `CMT1`, which holds a small TIFF with IFD0.
/// Checked against one real file (EOS R6 Mark III); older CR3 bodies are unverified.
public enum CR3PreviewLocator {
    private static func isBoxType(_ s: String) -> Bool {
        s.utf8.count == 4 && s.utf8.allSatisfy { ($0 >= 0x20 && $0 < 0x7F) }
    }

    public static func locate(in data: Data) -> LocatedPreviews? {
        let reader = ByteReader(data: data, order: .big)
        guard CR3MetadataBoxes.isCR3(reader) else { return nil }
        var previews: [EmbeddedJPEG] = []
        var info = ContainerInfo(make: "Canon")
        var trackNumber = 0

        func addJPEG(_ location: String, at offset: Int, length: Int) {
            guard let header = JPEGHeader.parse(reader, at: offset), !header.isLossless else { return }
            let (end, overflowed) = offset.addingReportingOverflow(length)
            guard length > 4, !overflowed, end <= reader.count else { return }
            previews.append(EmbeddedJPEG(location: location, offset: offset, length: length,
                                         containerOrientation: nil, header: header))
        }

        func jpegInPayload(_ box: ISOBMFFBox) {
            for delta in 0..<64 where reader.u8(box.payload + delta) == 0xFF && reader.u8(box.payload + delta + 1) == 0xD8 {
                // The size field sits just before the JPEG in both THMB and PRVW; fall back to the box end.
                let declared = reader.u32(box.payload + delta - 4).map(Int.init)
                let offset = box.payload + delta
                let length = declared.flatMap { $0 > 4 && $0 <= box.end - offset ? $0 : nil } ?? (box.end - offset)
                addJPEG(box.type, at: offset, length: length)
                return
            }
        }

        /// First sample of a track: its size from `stsz`, its offset from `stco` or `co64`.
        func firstSample(ofTrack trak: ISOBMFFBox) -> (offset: Int, size: Int)? {
            var size: Int?
            var offset: Int?
            func descend(_ range: Range<Int>, depth: Int) {
                guard depth < CR3MetadataBoxes.maxDepth else { return }
                for b in ISOBMFFBox.boxes(in: reader, range: range) {
                    switch b.type {
                    case "mdia", "minf", "stbl": descend(b.payloadRange, depth: depth + 1)
                    case "stsz":
                        // version/flags, sample_size, sample_count, [entry_size...]
                        if let fixed = reader.u32(b.payload + 4).map(Int.init) {
                            size = fixed != 0 ? fixed : reader.u32(b.payload + 12).map(Int.init)
                        }
                    case "stco": offset = reader.u32(b.payload + 8).map(Int.init)
                    case "co64": offset = reader.u64(b.payload + 8).map { Int(clamping: $0) }
                    default: break
                    }
                }
            }
            descend(trak.payloadRange, depth: 0)
            guard let size, let offset else { return nil }
            return (offset, size)
        }

        func visit(_ range: Range<Int>, depth: Int) {
            guard depth < CR3MetadataBoxes.maxDepth else { return }
            for box in ISOBMFFBox.boxes(in: reader, range: range) {
                switch box.type {
                case "moov":
                    visit(box.payloadRange, depth: depth + 1)
                case "trak":
                    trackNumber += 1
                    if let (offset, size) = firstSample(ofTrack: box), reader.u8(offset) == 0xFF, reader.u8(offset + 1) == 0xD8 {
                        addJPEG("Track\(trackNumber)", at: offset, length: size)
                    }
                case "uuid":
                    guard box.end - box.payload >= 16, let id = reader.bytes(box.payload, 16) else { break }
                    let body = box.payload + 16
                    if id == CR3MetadataBoxes.canonMetadataUUID {
                        visit(body..<box.end, depth: depth + 1)
                    } else if id == CR3MetadataBoxes.canonPreviewUUID {
                        // 8 bytes (version and count) precede the child boxes.
                        let skip = ISOBMFFBox.boxes(in: reader, range: body..<box.end).first.map { isBoxType($0.type) } == true ? 0 : 8
                        guard box.end - body >= skip else { break }
                        visit((body + skip)..<box.end, depth: depth + 1)
                    }
                case "CMT1":
                    if let tiff = reader.bytes(box.payload, box.end - box.payload),
                       let main = TIFFPreviewLocator.locate(in: tiff)?.info {
                        info.make = main.make ?? info.make
                        info.model = main.model
                        info.orientation = main.orientation
                    }
                case "THMB", "PRVW":
                    jpegInPayload(box)
                default:
                    break
                }
            }
        }
        visit(0..<reader.count, depth: 0)
        guard !previews.isEmpty else { return nil }
        // CR3 JPEGs carry no orientation of their own; the container's applies to all.
        previews = previews.map { var p = $0; p.containerOrientation = info.orientation; return p }
        return LocatedPreviews(format: "CR3", info: info, previews: previews, skipped: [])
    }
}
