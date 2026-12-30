# Oxys — Now

## Active

None. Pick an item from Up Next or [BACKLOG.md](BACKLOG.md).

## Up Next

- **v1.0 Slice 1 · Parsers, metadata, and sidecar safety** — Fix `BUG-10`, `BUG-12`, `BUG-13`, and `BUG-21`.
- **v1.0 Slice 2 · Playback, cancellation, and Loupe/Compare stability** — Fix `BUG-09`, `BUG-19`, `BUG-20`, `BUG-22`, `BUG-23`, `BUG-30`, and `BUG-31`.
- **v1.0 Slice 3 · Hot folder correctness and large-folder performance** — Fix `BUG-11`, `BUG-14`–`BUG-18`, `BUG-24`–`BUG-29`, and `BUG-32`.
- **v1.0 Slice 4 · Polish and pre-release verification gates** — Fix `BUG-33`–`BUG-36`, then run `make keys-selftest`, `make perf-gate`, `make sidecar-stress`, `ui-walk`, and `contrast`.

## Parked

- [B-24 · Export RAWs as JXL](active/B-24-jxl-export.md) — Blocked because macOS 27.2.1 has no system JXL encoder.
- [B-68 · Sidebar Settings window](active/B-68-sidebar-settings.md) — Parked by choice.

## Open Bugs

### Critical

- **BUG-09 · `MainActor.assumeIsolated` crash in `AVPlayer.seek` completion** — `App/Oxys/ManagedAVPlayer.swift:133-148` calls `MainActor.assumeIsolated` inside a non-isolated `AVPlayer.seek` callback. Hop with `Task { @MainActor in ... }` instead.
- **BUG-10 · Fatal `Range` trap on malformed CR3 `uuid` boxes** — `Packages/Containers/Sources/Containers/CR3PreviewLocator.swift:84-93` checks `reader.count` instead of `box.end`, allowing `body > box.end` or `body + skip > box.end`. Guard both bounds and add regression tests.
- **BUG-11 · Hot-folder arrival jumps `currentURL` to photo #1 on collapsed stacks** — `Packages/Library/Sources/Library/FolderModel.swift:726-745` requires `projection.entries[$0].photo.url == url`, which fails for non-cover burst frames. Check `visibleIndex(of: url) != nil` instead.

### High

- **BUG-12 · Fatal `UInt16(v)` trap on EXIF `ColorSpace` (`0xA001`)** — `Packages/Containers/Sources/Containers/TIFFPreviewLocator.swift:89-91` converts signed `Int` values with trapping `UInt16(v)`. Use `UInt16(exactly: v)`.
- **BUG-13 · `ExifTransplant` wipes EXIF on RW2 and Exif-less TIFFs** — `Packages/Metadata/Sources/Metadata/ExifTransplant.swift:90-103, 163-175` appends `0x0213` before the empty guard and accepts RW2 (`0x0055`). Evaluate the guard before synthetic tags, and return `nil` when `source.exif` and `source.gps` are empty.
- **BUG-14 · Out-of-order probes can ingest partial hot-folder writes** — `Packages/Library/Sources/Library/FolderSource.swift:563-605` and `Packages/Library/Sources/Library/IncomingFileTracker.swift:68-156` spawn untracked probes without epochs. Track a per-file probe epoch and discard stale probe results.
- **BUG-15 · Late RAW+JPEG upgrade races sidecars and drops `captureTime`** — `Packages/Library/Sources/Library/IncomingPhotoMerger.swift:167-194` and `Packages/Library/Sources/Library/FolderSource.swift:644-699` persist before reading disk sidecars, drop `hasSelectionSets`, and leave `captureTime` nil. Inherit provisional `captureTime` and `hasSelectionSets`, and read pre-existing RAW sidecars before persisting.
- **BUG-16 · Grid cells stay blank on in-place edits or late JPEG companions** — `App/Oxys/GridScreen.swift:541-557` refreshes cells when `shownAssetChanged` is true without calling `viewportChanged(force: true)`. Call `viewportChanged(force: true)` when `shownAssetChanged` is true.
- **BUG-17 · Compare loses active photo on late RAW+JPEG upgrade and keeps stale edits** — `App/Oxys/CompareController.swift:128-132, 525-545` and `Packages/Library/Sources/Library/ComparePair.swift:57-77` ignore `replacedURLs` and deduplicate `ComparePane.show` by URL only. Remap `replacedURLs` in `ComparePair` and deduplicate by `FrameLoader.compareKey(for:)`.
- **BUG-18 · MainActor `O(N log N)` stalls per incoming photo on large folders** — `Packages/Library/Sources/Library/FolderSource.swift:462-498, 718-728`, `IncomingPhotoMerger.swift:72-206`, and `FolderModel.swift:631` allocate `bySidecarName` on every event and run repeated full sorts on `MainActor`. Build `bySidecarName` only for `.xmp` events, insert by binary search, and skip redundant single-source sorts.
- **BUG-19 · Video audio leaks on `LoupeScreen` unmount; Loupe misses late Live Photo pairing and video edits** — `App/Oxys/LoupeScreen.swift:128-154`, `SessionModel.swift:543-558`, and `VideoPlaybackState.swift:212-215`. Add `.onDisappear { loupe.setActive(false) }`, stop playback on folder open, include `livePhotoVideo?.url` in `LoadKey`, and reload active videos when file size or mtime changes.
- **BUG-20 · Unstructured `Task.detached` breaks cancellation in preview and poster decodes** — `App/Oxys/FrameLoader.swift:179-191`, `LightTablePreviewView.swift:173-185`, and `LoupeVideoController.swift:118-121` call `Task.detached { ... }.value` without forwarding cancellation. Wrap detached tasks in `withTaskCancellationHandler`.

### Medium

- **BUG-21 · Double `close(fd)` on `rename` failure** — `Packages/Sidecar/Sources/Sidecar/SidecarWriter.swift:125-130` closes `fd` before `rename` and again in `catch`. Track `fdOpen` before closing in `catch`.
- **BUG-22 · KVO `statusObservation` can fire `onReady` twice** — `App/Oxys/ManagedAVPlayer.swift:88-107` does not check `self.statusObservation != nil` inside the `MainActor` task. Add that guard.
- **BUG-23 · `ManagedAVPlayer` lacks `deinit` observer cleanup** — `App/Oxys/ManagedAVPlayer.swift:8-169` leaks `endObserver`, `timeObserver`, and `prepareTask` if released without `tearDown()`. Add cleanup in `deinit`.
- **BUG-24 · Dropped-FSEvents rescan skips `.xmp` sidecars** — `Packages/Library/Sources/Library/FolderSource.swift:520-561` filters with `DirectoryEntryClassifier.classify`, ignoring `.xmp`. Reconcile `.xmp` sidecar changes when `requiresRescan` triggers.
- **BUG-25 · Late RAW+JPEG upgrade misses `undoStack`, `similarityGroups`, and Light Table sync** — `Packages/Library/Sources/Library/FolderModel.swift:637-656` and `FolderSource.swift:650-655`. Remap upgraded URLs in `undoStack` and `similarityGroups`, and emit `.photosUpdated` whenever `updatedPhotos` is non-empty.
- **BUG-26 · Grid `currentWasOnScreen` checks new indices against old `wantedRange`** — `App/Oxys/GridScreen.swift:512-525` overwrites `indexByURL` before computing `currentWasOnScreen`. Compute it with the old `indexByURL`.
- **BUG-27 · `readCaptureTimes` can overwrite fresh hot-folder metadata during scan** — `Packages/Library/Sources/Library/FolderSource.swift:638-640, 810-845`. Check matching `fileSize` and `modificationDate` before applying snapshot metadata, and bump `catalogMutationEpoch` on metadata refreshes.
- **BUG-28 · In-place HEIC/JPEG/MOV edits never re-evaluate Live Photo pairing** — `Packages/Library/Sources/Library/FolderSource.swift:650-655` and `FolderModel.swift:591-623`. Trigger Live Photo candidate re-evaluation when updated `.heic`/`.jpeg`/`.mov` attributes change.
- **BUG-29 · External RAW deletion in a RAW+JPEG pair hides the surviving JPEG** — `Packages/Library/Sources/Library/FolderSource.swift:488-496`. When a paired RAW vanishes, check whether `photo.companion` still exists and promote or re-ingest it.
- **BUG-30 · Undo/redo visual feedback glitches in Compare and Grid (`B-42`)** — `App/Oxys/CompareController.swift:549-572`, `GridScreen.swift:429-436`, and `ThumbnailCellShell.swift:274-289`. Defer Compare `undoPulse` until the restored photo loads, call `collectionView.layoutSubtreeIfNeeded()` in `highlightRestored`, and disable implicit animations in `flashHighlight()`.

### Low

- **BUG-31 · `LoupeController.pendingUndoPulseURL` persists across navigation and reset** — `App/Oxys/LoupeController.swift:123-126, 438, 1303-1309`. Clear it in `setActive(false)`, `shedDecodedBuffers()`, `reset()`, `clearPresented()`, and on other loads.
- **BUG-32 · Shared `FolderSource` observer leak and untracked incoming tasks** — `Packages/Library/Sources/Library/FolderModel.swift:479-483` and `FolderSource.swift:214-243, 566, 668`. Prune dead observers weakly or add teardown, and cancel incoming probe and metadata tasks on `reload()` and `stopWatcher()`.
- **BUG-33 · `FolderModel.transferURLs` runs `O(|targets| × |photos|)` `realpath` calls** — `Packages/Library/Sources/Library/FolderModel.swift:1004-1035`. Resolve targets once via `photo(for:)` and call batched `OriginalTransfer.urls(for: [TransferItem], ...)`.
- **BUG-34 · Post-stack advance (`B-47`) diverges on non-capture-time sorts** — `Packages/Library/Sources/Library/FolderModel+Bursts.swift:201-218` and `App/Oxys/CompareController.swift:454-460`. Align the sort-key guard across Grid, Loupe, and Compare.
- **BUG-35 · `CellPillBadgeView.onPress.didSet` rebuilds tracking areas on every reconfigure** — `App/Oxys/CellPillBadgeView.swift:198-206`. Run tracking-area and display updates only when `(oldValue != nil) != (onPress != nil)`.
- **BUG-36 · `ScreenshotHarness.openSessions` traps if `spec.tabs` lists only missing paths** — `App/Oxys/ScreenshotHarness.swift:127-156` (Bench-only). Fall back to `[rootURL]` when filtered explicit tabs are empty.

## Workflow

- `docs/NOW.md` is the live dashboard.
- `docs/active/` holds specs in progress or parked.
- `docs/BACKLOG.md` holds unstarted ideas.
- `docs/archive/` holds completed specs and closed reports.
