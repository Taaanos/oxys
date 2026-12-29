import Foundation
import Sidecar

/// Writes XMP decisions from the Light Table while keeping open folder windows synced live (ADR-024).
/// When an item's source folder is currently open in a `FolderSource`, edits flow through that source
/// and notify every tab/window watching it. When the source folder window is closed, edits patch the
/// sidecar on disk directly through a dedicated `SidecarWriteQueue` without touching originals.
@MainActor
public final class LightTableSidecarBridge {
    private let registry: FolderSourceRegistry
    private let fallbackWriter: SidecarWriteQueue

    public init(
        registry: FolderSourceRegistry,
        fallbackWriter: SidecarWriteQueue? = nil
    ) {
        self.registry = registry
        self.fallbackWriter = fallbackWriter ?? SidecarWriteQueue()
    }

    public var hasUnsavedDecisions: Bool {
        fallbackWriter.unsavedCount > 0
    }

    public func flushSidecarWrites() {
        fallbackWriter.flush()
    }

    public func retryAndFlush() {
        fallbackWriter.retryFailed()
        fallbackWriter.flush()
    }

    /// Applies `action` to `items`, writing standard XMP sidecars and returning updated snapshots plus one undo step.
    public func apply(
        _ action: CullAction,
        to items: [LightTableItem],
        naming: SidecarNaming
    ) -> (updated: [LightTableItem], undoStep: UndoStep?) {
        var changes: [DecisionChange] = []
        var updated: [LightTableItem] = []
        var name = ""
        var seen = Set<LightTableItemID>()

        for var item in items {
            guard seen.insert(item.id).inserted else { continue }
            guard item.availability == .available else { continue }

            let folderURL = item.primaryURL.deletingLastPathComponent()
            if let liveSource = registry.existingSource(for: folderURL),
               let livePhoto = liveSource.photo(for: item.primaryURL) {
                let before = livePhoto.decision
                let after = action.applied(to: before)
                let preservationBefore = livePhoto.sidecar.labelPreservation
                guard let change = DecisionChange.make(
                    url: livePhoto.url,
                    before: before,
                    after: after,
                    labelPreservationBefore: preservationBefore
                ) else { continue }
                if liveSource.applyDecision(after, labelPreservation: change.labelPreservationAfter, to: livePhoto.url) != nil {
                    changes.append(change)
                    item.decision = after
                    updated.append(item)
                    if name.isEmpty { name = action.undoName(from: before, to: after) }
                }
                continue
            }

            // Source folder window is closed: inspect sidecar on disk so we respect unknown labels and SelectionSets.
            let sidecarState = readSidecarState(for: item, naming: naming)
            guard sidecarState.info.problem == nil else { continue }
            let before = sidecarState.decision ?? item.decision
            let after = action.applied(to: before)
            let preservationBefore = sidecarState.info.labelPreservation
            guard let change = DecisionChange.make(
                url: item.primaryURL,
                before: before,
                after: after,
                labelPreservationBefore: preservationBefore
            ) else { continue }

            writeStandalone(
                item: item,
                decision: after,
                labelPreservation: change.labelPreservationAfter,
                info: sidecarState.info,
                naming: naming,
                restoring: false
            )
            changes.append(change)
            item.decision = after
            updated.append(item)
            if name.isEmpty { name = action.undoName(from: before, to: after) }
        }

        guard !changes.isEmpty else { return ([], nil) }
        return (updated, UndoStep(name: name, changes: changes))
    }

    /// Replays a cull `UndoStep` forward (redo) or backward (undo) for Light Table items.
    public func restore(
        _ step: UndoStep,
        forward: Bool,
        itemsByURL: [URL: LightTableItem],
        naming: SidecarNaming
    ) -> [LightTableItem] {
        var updated: [LightTableItem] = []
        let itemsByCanonical = Dictionary(
            itemsByURL.map { (LightTableItemID(url: $0.key), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        for change in step.changes {
            let decision = forward ? change.after : change.before
            let preservation = forward ? change.labelPreservationAfter : change.labelPreservationBefore
            let folderURL = change.url.deletingLastPathComponent()
            let canonicalID = LightTableItemID(url: change.url)

            if let liveSource = registry.existingSource(for: folderURL),
               let livePhoto = liveSource.photo(for: change.url) {
                _ = liveSource.applyDecision(decision, labelPreservation: preservation, to: livePhoto.url, restoring: true)
            } else if let item = itemsByCanonical[canonicalID] {
                let sidecarState = readSidecarState(for: item, naming: naming)
                if sidecarState.info.problem == nil {
                    writeStandalone(
                        item: item,
                        decision: decision,
                        labelPreservation: preservation,
                        info: sidecarState.info,
                        naming: naming,
                        restoring: true
                    )
                }
            }

            if var item = itemsByCanonical[canonicalID] {
                item.decision = decision
                updated.append(item)
            }
        }
        return updated
    }

    /// Returns existing sidecar URLs for items (used when exporting from Light Table).
    public func sidecars(for items: [LightTableItem], naming: SidecarNaming) -> [URL: URL] {
        var result: [URL: URL] = [:]
        let fm = FileManager.default
        for item in items {
            let folderURL = item.primaryURL.deletingLastPathComponent()
            if let liveSource = registry.existingSource(for: folderURL),
               let photo = liveSource.photo(for: item.primaryURL),
               let sidecar = photo.sidecar.file {
                result[item.primaryURL] = sidecar
                continue
            }
            let preferred = folderURL.appendingPathComponent(naming.fileName(for: item.fileName))
            let alternate = folderURL.appendingPathComponent(naming.other.fileName(for: item.fileName))
            if fm.fileExists(atPath: preferred.path) {
                result[item.primaryURL] = preferred
            } else if fm.fileExists(atPath: alternate.path) {
                result[item.primaryURL] = alternate
            }
        }
        return result
    }

    /// URLs to highlight in Finder (skips missing files, includes companion/Live Photo movie URLs when present).
    public static func revealURLs(for items: [LightTableItem]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        var seen = Set<URL>()
        for item in items {
            let candidates = [item.primaryURL, item.companionURL, item.livePhotoVideoURL].compactMap { $0 }
            for url in candidates where fm.fileExists(atPath: url.path) {
                if seen.insert(url).inserted {
                    result.append(url)
                }
            }
        }
        return result
    }

    /// Flushes pending sidecar writes and returns all existing files on disk belonging to `items`:
    /// each available item's primary, companion, Live Photo movie, and existing `.xmp` sidecar(s), deduplicated.
    public func transferURLs(for items: [LightTableItem], naming: SidecarNaming) -> [URL] {
        let available = items.filter { $0.availability == .available }
        guard !available.isEmpty else { return [] }
        flushSidecarWrites()

        var flushedFolders = Set<URL>()
        return OriginalTransfer.urls(
            for: available.map(OriginalTransfer.TransferItem.init(lightTableItem:)),
            sidecarIndexForFolder: { folderURL in
                if let liveSource = registry.existingSource(for: folderURL) {
                    if flushedFolders.insert(folderURL).inserted {
                        liveSource.flushSidecarWrites()
                    }
                    return liveSource.sidecarIndex()
                }
                return SidecarIndex(folder: folderURL)
            },
            sidecarNaming: naming,
            requireOnDisk: true
        )
    }

    /// Primary file URLs to open in external editors (skips missing files).
    public static func editorURLs(for items: [LightTableItem]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        var seen = Set<URL>()
        for item in items where fm.fileExists(atPath: item.primaryURL.path) {
            if seen.insert(item.primaryURL).inserted {
                result.append(item.primaryURL)
            }
        }
        return result
    }

    // MARK: - Standalone Sidecar Helpers

    private func readSidecarState(for item: LightTableItem, naming: SidecarNaming) -> (info: SidecarInfo, decision: Decision?) {
        let folderURL = item.primaryURL.deletingLastPathComponent()
        let index = SidecarIndex(folder: folderURL)
        let read = SidecarReader.read(
            photo: item.primaryURL,
            embeddedFallback: item.format.hasEmbeddedXMP,
            index: index,
            naming: naming
        )
        return SidecarInfo.resolve(read)
    }

    private func writeStandalone(
        item: LightTableItem,
        decision: Decision,
        labelPreservation: SidecarInfo.LabelPreservation,
        info: SidecarInfo,
        naming: SidecarNaming,
        restoring: Bool
    ) {
        let folderURL = item.primaryURL.deletingLastPathComponent()
        let edit = SidecarEdit.make(
            decision: decision,
            labelPreservation: labelPreservation,
            hasSelectionSets: info.hasSelectionSets
        )
        let removeIfCreated = SidecarEdit.shouldRemoveIfCreatedByUs(
            restoring: restoring,
            decision: decision,
            labelPreservation: labelPreservation
        )

        let rawPrimary = info.file ?? folderURL.appendingPathComponent(naming.fileName(for: item.fileName))
        let primary = CanonicalURL.resolve(rawPrimary)
        fallbackWriter.submit(edit, to: SidecarTarget(primary: primary), removeIfCreatedByUs: removeIfCreated)

        if let companion = item.companionURL, naming == .fullName {
            let companionTarget = CanonicalURL.resolve(
                folderURL.appendingPathComponent(SidecarNaming.fullName.fileName(for: companion.lastPathComponent))
            )
            fallbackWriter.submit(edit, to: SidecarTarget(primary: companionTarget), removeIfCreatedByUs: removeIfCreated)
        }
    }
}
