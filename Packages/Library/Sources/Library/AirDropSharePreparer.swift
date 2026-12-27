import Foundation
import Imaging

/// One item queued for AirDrop preparation.
public struct AirDropShareItem: Equatable, Sendable {
    public let sourceURL: URL
    public let isRaw: Bool
    public let sidecarURL: URL?

    public init(sourceURL: URL, isRaw: Bool, sidecarURL: URL?) {
        self.sourceURL = sourceURL
        self.isRaw = isRaw
        self.sidecarURL = sidecarURL
    }
}

/// Summary of preparing a batch of items for AirDrop.
public struct AirDropPreparationResult: Equatable, Sendable {
    public let outputURLs: [URL]
    public let cacheHits: Int
    public let newlyPrepared: Int
    public let passedThrough: Int
    public let failed: [ExportSummary.Item]
    public let cancelled: Bool

    public init(
        outputURLs: [URL],
        cacheHits: Int,
        newlyPrepared: Int,
        passedThrough: Int,
        failed: [ExportSummary.Item],
        cancelled: Bool
    ) {
        self.outputURLs = outputURLs
        self.cacheHits = cacheHits
        self.newlyPrepared = newlyPrepared
        self.passedThrough = passedThrough
        self.failed = failed
        self.cancelled = cancelled
    }
}

/// Direct-share transport backed by the session preparation cache (ADR-022, ADR-023).
public enum ShareDestination: String, Equatable, Hashable, Sendable {
    case airDrop
    case localSend

    public var displayName: String {
        switch self {
        case .airDrop: "AirDrop"
        case .localSend: "LocalSend"
        }
    }
}

/// UI state machine for a direct-share preparation job.
public enum AirDropShareState: Equatable, Sendable {
    case idle
    case preparing(destination: ShareDestination, format: ExportFormat, done: Int, total: Int)
    case failed(destination: ShareDestination, message: String, details: [ExportSummary.Item])

    public var isPreparing: Bool {
        if case .preparing = self { true } else { false }
    }

    public var isShowing: Bool {
        if case .idle = self { false } else { true }
    }

    public var destination: ShareDestination? {
        switch self {
        case .idle: nil
        case .preparing(let destination, _, _, _): destination
        case .failed(let destination, _, _): destination
        }
    }
}

/// Prepares photos and videos for direct AirDrop sharing using a session cache (ADR-022).
public enum AirDropSharePreparer: Sendable {
    public typealias RawMaterializer = @Sendable (
        AirDropShareItem,
        URL,
        AirDropShareOptions,
        DevelopedRenderer,
        @Sendable () -> Bool
    ) throws -> URL

    /// Maps target URLs to share items. For RAW+JPEG pairs, `photo.url` is the RAW, so pairs always prepare from RAW.
    public static func makeItems(for targets: [URL], lookup: (URL) -> Photo?) -> [AirDropShareItem] {
        targets.compactMap { url in
            guard let photo = lookup(url) else { return nil }
            return AirDropShareItem(sourceURL: photo.url, isRaw: photo.format.isRaw, sidecarURL: photo.sidecar.file)
        }
    }

    /// Returns ready URLs immediately when every item is non-RAW or already cached. Returns `nil` on any cache miss.
    public static func resolveImmediate(
        items: [AirDropShareItem],
        options: AirDropShareOptions,
        cache: AirDropShareCache
    ) -> [URL]? {
        var ready: [URL] = []
        ready.reserveCapacity(items.count)
        let ext = options.format.fileExtension
        for item in items {
            if !item.isRaw {
                ready.append(item.sourceURL)
                continue
            }
            guard let key = AirDropShareCacheKey.make(sourceURL: item.sourceURL, sidecarURL: item.sidecarURL, options: options),
                  let cached = cache.cachedURL(for: key, stem: item.sourceURL.deletingPathExtension().lastPathComponent, ext: ext)
            else {
                return nil
            }
            ready.append(cached)
        }
        return ready
    }

    /// Prepares all items in order, caching materialized RAW outputs in `cache`.
    public static func prepare(
        items: [AirDropShareItem],
        options: AirDropShareOptions,
        cache: AirDropShareCache,
        progress: @Sendable (Int, Int) -> Void = { _, _ in },
        isCancelled: @Sendable () -> Bool = { false },
        materializeRaw: RawMaterializer? = nil
    ) -> AirDropPreparationResult {
        let total = items.count
        var outputURLs: [URL] = []
        var cacheHits = 0
        var newlyPrepared = 0
        var passedThrough = 0
        var failed: [ExportSummary.Item] = []
        var protectedDigests: Set<String> = []
        var cancelled = false
        var done = 0
        let ext = options.format.fileExtension
        let renderer = DevelopedRenderer()
        let materializer = materializeRaw ?? defaultMaterializeRaw

        for item in items {
            if isCancelled() {
                cancelled = true
                break
            }

            if !item.isRaw {
                outputURLs.append(item.sourceURL)
                passedThrough += 1
                done += 1
                progress(done, total)
                continue
            }

            let name = item.sourceURL.lastPathComponent
            let stem = item.sourceURL.deletingPathExtension().lastPathComponent
            guard let key = AirDropShareCacheKey.make(sourceURL: item.sourceURL, sidecarURL: item.sidecarURL, options: options) else {
                failed.append(.init(name: name, detail: "The file couldn’t be read."))
                done += 1
                progress(done, total)
                continue
            }

            if let cached = cache.cachedURL(for: key, stem: stem, ext: ext) {
                protectedDigests.insert(key.digest)
                outputURLs.append(cached)
                cacheHits += 1
                done += 1
                progress(done, total)
                continue
            }

            do {
                let stored: URL = try autoreleasepool {
                    let stagingDir = try cache.makeStagingDirectory()
                    defer { try? FileManager.default.removeItem(at: stagingDir) }
                    let produced = try materializer(item, stagingDir, options, renderer, isCancelled)
                    return try cache.store(stagedFile: produced, for: key, stem: stem, ext: ext)
                }
                protectedDigests.insert(key.digest)
                outputURLs.append(stored)
                newlyPrepared += 1
            } catch is CancellationError {
                cancelled = true
                break
            } catch ExportFailure.noEmbeddedJPEG {
                failed.append(.init(name: name, detail: "No embedded JPEG found."))
            } catch ExportFailure.notRaw {
                outputURLs.append(item.sourceURL)
                passedThrough += 1
            } catch ExportFailure.cannotDevelop(let reason) {
                failed.append(.init(name: name, detail: reason))
            } catch {
                failed.append(.init(name: name, detail: error.localizedDescription))
            }

            done += 1
            progress(done, total)
        }

        if !cancelled && newlyPrepared > 0 {
            cache.trim(excluding: protectedDigests)
        }

        return AirDropPreparationResult(
            outputURLs: outputURLs,
            cacheHits: cacheHits,
            newlyPrepared: newlyPrepared,
            passedThrough: passedThrough,
            failed: failed,
            cancelled: cancelled
        )
    }

    private static let defaultMaterializeRaw: RawMaterializer = { item, stagingDir, options, renderer, isCancelled in
        if let developed = options.format.developedFormat {
            return try DevelopedExporter.export(
                item.sourceURL,
                into: stagingDir,
                as: developed,
                sizing: .quality(options.quality),
                sidecar: item.sidecarURL,
                removePrivate: options.removePrivate,
                renderer: renderer,
                isCancelled: isCancelled
            ).output
        }
        return try EmbeddedJPEGExtractor.extract(
            item.sourceURL,
            into: stagingDir,
            exactBytes: false,
            sidecar: item.sidecarURL,
            removePrivate: options.removePrivate
        ).output
    }
}
