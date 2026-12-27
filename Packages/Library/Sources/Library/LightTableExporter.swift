import Foundation
import Imaging

/// Formats zero-padded sequence prefixes (`01_`, `02_`, ..., scaling to 3+ digits at 100+ items).
public enum SequencePrefix: Sendable {
    public static func digitWidth(forTotal count: Int) -> Int {
        max(2, String(max(1, count)).count)
    }

    public static func prefix(oneBasedIndex index: Int, total: Int) -> String {
        let width = digitWidth(forTotal: total)
        let clamped = max(1, index)
        let digits = String(clamped)
        let pad = max(0, width - digits.count)
        return String(repeating: "0", count: pad) + digits + "_"
    }

    public static func stem(for source: URL, oneBasedIndex index: Int, total: Int, enabled: Bool) -> String {
        let base = source.deletingPathExtension().lastPathComponent
        guard enabled else { return base }
        return prefix(oneBasedIndex: index, total: total) + base
    }
}

/// Exports Light Table items in display order (ADR-024):
/// - RAW files export in the chosen format (embedded JPEG, developed JPEG, or developed HEIC).
/// - Non-RAW photos and videos are cloned with APFS `clonefile` when possible, falling back to copy.
/// - Optional zero-padded sequence prefixes preserve the displayed order in Finder and external tools.
public enum LightTableExporter: Sendable {
    public static func run(
        _ items: [LightTableItem],
        into folder: URL,
        format: ExportFormat,
        exactBytes: Bool = false,
        sizing: ExportSizing? = nil,
        sidecars: [URL: URL] = [:],
        removePrivate: Bool = false,
        prefixWithSequenceNumber: Bool = true,
        progress: @Sendable (Int) -> Void = { _ in },
        isCancelled: @Sendable () -> Bool = { false }
    ) -> ExportSummary {
        var summary = ExportSummary()
        summary.total = items.count
        summary.destination = folder
        summary.removedPrivate = removePrivate
        if case .maxFileSize(let bytes) = sizing {
            summary.maxFileSizeBytes = bytes
        }

        let renderer = DevelopedRenderer()
        let fm = FileManager.default
        let total = items.count

        for (zeroIndex, item) in items.enumerated() {
            if isCancelled() {
                summary.cancelled = true
                break
            }

            let source = item.primaryURL
            let name = source.lastPathComponent
            guard fm.fileExists(atPath: source.path) else {
                summary.failed.append(.init(name: name, detail: "File is missing or offline"))
                progress(zeroIndex + 1)
                continue
            }

            let stem = SequencePrefix.stem(
                for: source,
                oneBasedIndex: zeroIndex + 1,
                total: total,
                enabled: prefixWithSequenceNumber
            )

            do {
                if item.format.isRaw {
                    let result: ExportedFile
                    if let developed = format.developedFormat {
                        result = try autoreleasepool {
                            try DevelopedExporter.export(
                                source,
                                into: folder,
                                as: developed,
                                sizing: sizing,
                                sidecar: sidecars[source],
                                removePrivate: removePrivate,
                                renderer: renderer,
                                stemOverride: stem,
                                isCancelled: isCancelled
                            )
                        }
                    } else {
                        result = try EmbeddedJPEGExtractor.extract(
                            source,
                            into: folder,
                            exactBytes: exactBytes,
                            sidecar: sidecars[source],
                            removePrivate: removePrivate,
                            stemOverride: stem
                        )
                    }
                    summary.written += 1
                    if result.exifAdded { summary.exifAdded += 1 }
                    if result.xmpAdded { summary.xmpAdded += 1 }
                    if result.makerNoteSkipped { summary.makerNoteSkipped.append(name) }
                    if result.xmpSkipped { summary.xmpSkipped.append(name) }
                    if !result.attributeWarnings.isEmpty {
                        summary.attributeWarnings.append(.init(name: name, detail: result.attributeWarnings.joined(separator: ", ")))
                    }
                    if result.renamed {
                        summary.renamed.append(.init(name: name, detail: result.output.lastPathComponent))
                    }
                    if let actual = result.exceededMaxFileSizeBytes {
                        summary.exceededMaxFileSize.append(.init(name: result.output.lastPathComponent, detail: ExportSizeFormatter.formatActual(bytes: actual)))
                    }
                } else {
                    let placed = try SafeWrite.cloneOrCopy(
                        from: source,
                        into: folder,
                        stem: stem,
                        ext: source.pathExtension
                    )
                    summary.written += 1
                    if placed.renamed {
                        summary.renamed.append(.init(name: name, detail: placed.output.lastPathComponent))
                    }
                    if !placed.warnings.isEmpty {
                        summary.attributeWarnings.append(.init(name: name, detail: placed.warnings.joined(separator: ", ")))
                    }
                }
            } catch is CancellationError {
                summary.cancelled = true
                break
            } catch ExportFailure.noEmbeddedJPEG {
                summary.withoutEmbeddedJPEG.append(name)
            } catch ExportFailure.cannotDevelop(let reason) {
                summary.couldNotDevelop.append(.init(name: name, detail: reason))
            } catch ExportFailure.notRaw {
                summary.notRaw.append(name)
            } catch {
                summary.failed.append(.init(name: name, detail: error.localizedDescription))
            }

            progress(zeroIndex + 1)
        }

        return summary
    }
}
