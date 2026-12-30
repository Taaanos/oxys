# B-08 · Hot Folder

**Status:** Done
**ADR:** [ADR-025](../../decisions/025-hot-folder-live-ingestion.md)

## Goal

Detect new incoming photos and videos in open folders automatically.
Ingest each file silently after it stabilizes on disk.
Do not interrupt active culling or move the viewport.

## Scope

- Extend `FolderWatcher` (`Sidecar`) to report FSEvents dropped-event rescan flags.
- Add pure `IncomingFileTracker` (`Library`) to stabilize incoming writes before ingestion.
- Add pure `IncomingPhotoMerger` (`Library`) to insert, pair, and update photos incrementally.
- Update `FolderSource` (`Library`) to buffer `.opening` events, stabilize arrivals, and load metadata in the background.
- Update `FolderModel` and `ListRebuildCoalescer` (`Library`) to remap selection and active URLs on late RAW+JPEG upgrades.
- Remove `newFileCount` and the reload subtitle prompt from `TimelineSubtitle`, keeping `Reload Folder` (`⌥⌘R`) in the File menu.
- Keep `GridScreen`, `LoupeScreen`, `CompareScreen`, and `FolderView` stable during live ingestion.

## Acceptance Criteria

1. New photos and videos appear automatically in open folders, empty open folders, and merged views.
2. Partial or multi-chunk writes wait until file size, mtime, and inode remain unchanged for 250 ms.
3. Abandoned zero-byte files stop polling after 5 s until a new FSEvents notification arrives.
4. Late RAW+JPEG pairs merge cleanly in either arrival order; upgraded standalone JPEGs preserve decisions and remap selection.
5. Late Live Photo pairs resolve through the existing background queue. (Follow-up: `BUG-08`.)
6. Active photo, selection, scroll offset, filters, and frozen similarity snapshots do not jump on arrival.
7. Pulled cards and deleted folders still keep in-memory photos and unsaved decisions.
8. FSEvents dropped-event flags trigger a directory diff rescan.

## Verification

- `make verify` and `make build` run before commit.
- `HotFolderTests.lateLivePhotoMOVPairsWithExistingHEIC` is disabled under `BUG-08` in `docs/NOW.md`.
