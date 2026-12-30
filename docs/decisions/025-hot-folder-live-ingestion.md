# ADR-025: Hot Folder Live Ingestion

- **Date:** 2026-12-30
- **Status:** Accepted
- **Legacy ID:** —
- **Area:** architecture, library, sidecar, ux
- **Affects:** B-08, Sidecar, Library, App/Oxys

## Context

In `M-10`, `FolderWatcher` detected new photo files and only counted them in the window subtitle.
Users had to press `⌥⌘R` to reload the folder and see incoming shots.
Tethered shoots, card-reader syncs, and background exports benefit from live ingestion without manual reloads.

## Decision

1. **Always auto-ingest stabilized arrivals:** Remove the count-only `newFileCount` subtitle prompt. Keep `Reload Folder` (`⌥⌘R`) in the File menu for manual rescans.
2. **Stabilize before ingest:** Add `IncomingFileTracker` in `Packages/Library/`. Require unchanged size, modification time, and inode for 250 ms before ingestion. Stop polling zero-byte files after 5 s until another FSEvents event arrives.
3. **Incremental merge and late pairing:** Add `IncomingPhotoMerger` in `Packages/Library/`. Insert new files in sorted order, update modified files in place, and pair late RAW+JPEG arrivals in either order. Upgrading a standalone JPEG/HEIC to a RAW+JPEG pair preserves the user's decision and remaps `currentURL` and selections.
4. **Silent ingestion:** Do not auto-jump to incoming photos. Preserve active photo, selection, scroll position when scrolled away, active filters, and frozen visual similarity snapshots.
5. **Handle dropped FSEvents:** Extend `FolderWatcher` to expose `Batch` with `requiresRescan` when FSEvents sets `MustScanSubDirs`, `UserDropped`, or `KernelDropped`. Trigger a directory diff when `requiresRescan` is true.
6. **Buffer initial-load events and protect vanished folders:** Buffer events received during `.opening` and replay them after the initial scan finishes. Keep the vanished-folder guard so disconnected media never clears in-memory photos or unsaved decisions.

## Consequences

- `FolderSource` owns stabilization, targeted metadata loading, and empty-to-photos activation.
- Shared `FolderSource` instances push live arrivals to all open tabs and merged views at once.
- `TimelineSubtitle` drops `newFileCount` and `reloadKey`.
- Existing `M-10` tests that asserted count-only behavior update to assert automatic ingestion.
