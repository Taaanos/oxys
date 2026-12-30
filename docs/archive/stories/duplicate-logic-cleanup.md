# Codebase Deduplication

These stories consolidate verified duplicate logic and fix divergence bugs recorded in [duplicate-logic-audit.md](../duplicate-logic-audit.md).

---

### B-70 · Fix divergence bugs and remove dead key monitor

**Depends on:** V-09, B-49, B-50, B-62, B-64, B-66

> As a user, I want Compare badges, Selection Sets, Light Table drags, Editor Chooser, and video/clipping resets to behave consistently, so that duplicated code paths do not cause regressions.

**Scope**
- Derive `OverlayPixelSource` on `ComparePane` from `photo.format.isRaw` so Compare does not show `"Camera JPEG"` for RAW+JPEG pairs (Audit Bug #1, H-10).
- Add `Decision.withRating(_:)` in `Packages/Library/` and update `FolderModel+Bursts.rejectRestOfBurst` and `SimilarityActions.siblingTargets` to preserve `sets` (Audit Bug #3, H-04).
- Merge `LightTableDragSource` into `PhotoDragSource` so Light Table drags set `isInternalDragActive` and clean up on drag end (Audit Bug #4, H-06).
- Parameterize `EditorChooserView`, delete `LightTableEditorChooserView`, move initial installed-editor selection into `Packages/Commands/`, and align `file.editIn` availability (Audit Bug #5, H-05).
- Add `player?.replaceCurrentItem(with: nil)` in `LoupeVideoController.preparePlayer` teardown (Audit Bug #6, H-09).
- Make `ClippingThresholdsPopover` call `ClippingSettings.reset()` to match Settings (Audit Bug #7, M-01).
- Delete the dead local key monitor and duplicate `settingsWindow` guard from `CommandCenter`, keeping single ownership in `AppStore` (H-11).

**Acceptance criteria**
- [x] Compare peaking and clipping badges show `"Preview"` or `"RAW"` (never `"Camera JPEG"`) for RAW+JPEG pairs.
- [x] Unit tests prove burst and similarity reject-rest actions preserve Selection Set membership.
- [x] Dragging from Light Table onto a main folder window does not trigger external drop handling.
- [x] `file.editIn` opens when any external editor is installed and highlights the first installed editor.
- [x] `CommandCenter` contains no local `NSEvent` monitor setup.
- [x] `make verify`, `make build`, and `make keys-selftest` pass with zero warnings.

---

### B-71 · Unify ISO-BMFF, JPEG, TIFF, and XMP parsers in `Containers`, `Metadata`, and `Sidecar`

**Depends on:** F-03, M-16, V-01, V-13, V-21

> As a developer, I want one bounds-checked parser per binary container and XMP format, so that camera format quirks and safety guards stay aligned across preview, metadata, and export paths.

**Scope**
- Add an `ISOBMFFBox` iterator and `CR3MetadataBoxes` locator (full 16-byte Canon UUID check, safe `Int` bounds) in `Packages/Containers/` and reuse them in `CR3PreviewLocator`, `JXLHeader`, `JXLMetadata`, `CaptureTime`, `MakerNoteReader`, and `ExifTransplant` (Audit Bug #9, H-01).
- Share `JXLMetadata.isContainer(_:)` with `JXLHeader` (H-01).
- Add one `ByteReader`-based JPEG marker scanner and Exif APP1 offset helper in `Packages/Containers/Sources/Containers/JPEGSegments.swift` and route `JPEGHeader`, `CaptureTime.jpegExifDirectory`, and `MakerNoteReader.readRAF` through it (Audit Bug #9, H-02).
- Move `TIFFDirectory` with overflow guards into `Packages/Containers/` and reuse it across `TIFFPreviewLocator`, `JPEGHeader`, `CaptureTime`, `MakerNoteReader`, and `ExifTransplant` (Audit Bug #2, H-03).
- Enable ORF and RW2 TIFF magic validation in `ExifTransplant` and add a `ContainerIFDLocator` in `Packages/Metadata/` (Audit Bug #2, H-03).
- Extract a shared `TIFFWriter` and `ExifAPP1.wrap(_:)` helper in `Packages/Containers/` for `ExifSegment` and `ExifTransplant` (M-09).
- Extract internal `XMPNamespaces` and unify `XMLParserDelegate` bag parsing in `Packages/Sidecar/` to avoid double parsing in `SidecarWriter` (M-08).
- Unify `nilIfEmpty`, `nonEmpty`, and `trimmedIdentifier` in `Packages/Metadata/` (L-02).

**Acceptance criteria**
- [x] `ExifTransplant` preserves EXIF and GPS data for Olympus ORF and Panasonic RW2 test fixtures.
- [x] JPEG marker scanning handles `0xFF` fill bytes and standalone markers across all callers with unit and fuzz coverage.
- [x] All CR3 metadata lookups validate the full 16-byte Canon UUID and use overflow-safe offsets.
- [x] `SidecarWriter` parses existing XMP once per write when updating selection sets.
- [x] `make verify`, `make test-corpus`, and `make sidecar-gate` pass with zero warnings.

---

### B-72 · Consolidate Library sidecar, transfer, geometry, selection, and store primitives

**Depends on:** B-25, B-49, B-65

> As a developer, I want shared pure domain primitives in `Packages/Library/`, so that main folders and Light Table share tested behavior instead of parallel implementations.

**Scope**
- Extract `SidecarEdit.make(...)`, `DecisionChange.make(...)`, and a generalized `OriginalTransfer` accepting a `TransferItem` struct for `FolderSource`, `FolderModel`, and `LightTableSidecarBridge` (H-04).
- Extract `GridTrackMetrics` and `PhotoAccessibilityLabel` in `Packages/Library/` for `GridGeometry`, `LightTableLayoutGeometry`, `GridSectionGeometry`, Grid cells, and Light Table views (H-06).
- Generalize `Selection` to `OrderedSelection<ID: Hashable & Sendable>` and move pure Light Table selection, grid-step, preview-step, and subtitle helpers from `App/Oxys/` onto `LightTableState` (M-05, L-06).
- Add one `CanonicalURL` helper and one directory-entry classifier unifying hidden, symlink, package, and `PhotoFormat` checks across `FolderScanner` and `FolderTreeScanner` (M-06).
- Extract internal `HistoryStack<Step>`, `ExpansionState<ID>`, and `AtomicJSONFile` helpers backing `UndoStack`, `LightTableUndoStack`, `BurstExpansionState`, `LivePhotoExpansionState`, `SessionStore`, and `LightTableStore` (M-07).
- Collapse duplicate `FolderLabelCache` overloads and share `FolderLabeler.label(for:in:)` between `FolderModel` and `PhotoFilter` (M-12).
- Extract `LivePhotoPlaybackState.startReplay(trigger:)` to remove duplicated replay switch arms (L-05).

**Acceptance criteria**
- [x] `LightTableSidecarBridge.transferURLs` uses `SidecarIndex` and preserves `alsoPresent` sidecars and case-insensitive matching.
- [x] `GridGeometry`, `LightTableLayoutGeometry`, and `GridSectionGeometry` delegate core track math to `GridTrackMetrics`.
- [x] Pure Light Table selection and navigation transitions live in `Packages/Library/` with unit tests.
- [x] `make verify` passes with zero warnings and zero boundary violations.

---

### B-73 · Unify Grid and Light Table UI shells, context menus, pills, and thumbnail batching

**Depends on:** B-70, B-72, B-50, B-63

> As a user, I want consistent cell rendering, menus, pills, and thumbnail loading across Grid and Light Table, without duplicate AppKit views drifting apart.

**Scope**
- Move the canonical `(CommandID, CullAction)` mapping into `Packages/Commands/` and extract a shared `CommandMenuBuilder` and `FileHandoffActions` helper in `App/Oxys/` so `LightTableContextMenu` routes through `CommandCenter` (H-05).
- Extract a shared `ThumbnailCellShell` and `NSView.resignTransientFocus()` helper for `GridCellView` and `LightTableCellView` (H-06).
- Consolidate `BurstStackBadgeView`, `SequenceIndexPillView`, `LivePhotoBadgeView`, and `VideoBadgeView` into one `CellPillBadgeView` using `GridBadgeView.font(...)` to preserve the CoreText safety workaround (Audit Bug #8, M-04).
- Extract `ResolvedKeyBatcher<Key>` and `ThumbnailCacheLookup`, reuse `GridScrollView` in `LightTableGridView` (restoring `viewDidMoveToWindow()`), and add starvation recovery and scroll-direction tracking to `LightTableGridController` (Audit Bug #10, M-03). Keep `VideoThumbnailLoader`'s single-lane loop instead of adopting `ThumbnailLoadScheduler`.
- Centralize `ColorLabel` SwiftUI/AppKit color mappings and remove `PlateIconStyle` in favor of `PlateLabel` (L-01). Skip `.glassBadge(in:)` and `AccessibilityAnnouncer` because existing helpers already avoid duplication without extra indirection.
- Collapse `GridThumbnailLoader` and `VideoThumbnailLoader` `reset()`/`shedMemory()` bodies and `LightTableWindowAccessor` key/main observer closures (L-05).

**Acceptance criteria**
- [x] `LightTableContextMenu` queries `model.commands` for titles, availability, and actions (ADR-016).
- [x] All top-left cell pills render through `CellPillBadgeView` using `GridBadgeView.font(...)`.
- [x] Light Table grid recovers from idle thumbnail starvation and updates layout on `viewDidMoveToWindow()`.
- [x] `make verify` and `make build` pass with zero warnings.

---

### B-74 · Deduplicate Canvas GPU overlay pyramids, gesture routing, and video playback helpers

**Depends on:** B-70, V-06, V-07, V-08, B-33, B-35

> As a developer, I want shared gesture routing, Metal overlay pyramids, and `AVPlayer` host helpers across Canvas, Loupe, Compare, and Light Table Preview, so that rendering and input fixes apply everywhere.

**Scope**
- Add `SwipeTracker.Phase(eventPhase:)` and a `TrackpadGestureRouter` in `Packages/Canvas/` for all six gesture views, and reuse `LoupeDragTracker` in `PlayerHostView` (H-07).
- Extract internal `OverlayPyramidTexture` and shared MSL helpers (odd-edge reduction, 9-tap mip footprint, 3×3 binomial smoothing) for `ClippingGPU` and `PeakingGPU` (H-08).
- Extract `ManagedAVPlayer`, `VideoPosterDecoder`, and `AVPlayerLayerHostView` in `App/Oxys/` shared by `LoupeVideoController`, `LoupeLivePhotoController`, `VideoThumbnails`, `LoupeVideoView`, and `LoupeLivePhotoOverlay` (H-09, M-10).
- Factor private staging helpers in `LoupeGPU`, unify preview upload and error normalization in `FrameLoader`, and extract `LightTablePreviewView` decoding into `FrameLoader.decodeUprightPreview` and `LightTableModel.immediatePreviewThumbnail` with `LightTableItem.showsRaw` in `Packages/Library/` (M-10). Skip merging `LoupeGPU.readback` (BGRA) and `PeakingGPU.peakingMaskBytes` (R8) because they differ in pixel format and caller scope.
- Extend `ErrorTile` with optional `detail` (reused by `LoupeVideoStage`), show `LightTableCornerBadge` in `CompareScreen` when info is hidden, and share `FrameTicker` / `Perf.Token` helpers (H-10, M-11). Skip merging `LoupeCanvas` and `CompareCanvas` because their callback sets and owners differ with minimal shared code.
- Skip L-04 (`ClipSpaceRect.ndc`, `render(with:)`, `encodeOverlay`) because the duplication is small and isolated inside `Packages/Canvas/`.

**Acceptance criteria**
- [x] `ClippingGPU` and `PeakingGPU` share one pyramid allocator and one shared MSL helper source with all existing `CanvasTests` passing.
- [x] All six swipe/pinch views delegate `NSEvent.Phase` conversion to `Packages/Canvas/`.
- [x] `CompareScreen` displays `LightTableCornerBadge` when the info strip is hidden, matching `LoupeScreen`.
- [x] `make verify` and `make build` pass with zero warnings.

---

### B-75 · Consolidate export pipelines, typed settings namespaces, and imaging caches

**Depends on:** B-70, V-21, B-55, B-61, B-67

> As a developer, I want unified export/share pipelines, typed `UserDefaults` namespaces, and one LRU cache primitive, so that export limits, privacy settings, and memory budgets stay consistent.

**Scope**
- Delegate `LoupeController.automaticBudget` to `FrameCacheBudgetGuidance.automaticBudgetBytes`, centralize raw `UserDefaults` keys into typed `RawSettings`, `CacheSettings`, and `ExportSettings` namespaces with shared quality clamping, and parameterize `SettingsView.MemoryPane` cache rows (M-01).
- Extract `SafeWrite.commitUnique`, `ExportSummary.record(...)`, `DevelopedExporter.developSource`, and `ExportFormat.noun(plural:)` in `Packages/Library/` (M-02).
- Extract `ProgressPlateView`, unify `ExtractJob` and `AirDropShareJob` cancellation/throttling helpers, parameterize `SessionModel+AirDrop` by `ShareDestination`, and add an Option-alternate menu helper in `PhotoContextMenu` (M-02).
- Extract `SessionModel.performCull`, `FolderTreeScanner.needsSubfolderSelector`, a pure reject-confirmation dialog copy struct, and private teardown/update helpers in `SimilarityController` (M-12).
- Collapse `FeaturePrintCache`'s duplicate little-endian byte readers, parameterize `DiskThumbnailCache.standardDirectory(bundleID:subdirectory:)`, and add optional `maxCount` / `minimumEntries` to `ByteBudgetCache` to back `RawFrameCache` (L-02, L-03).

**Acceptance criteria**
- [x] `AirDropSettings` and `ExportPanel` read the same clamped quality defaults from `ExportSettings`.
- [x] `SafeWrite.place` and `SafeWrite.cloneOrCopy` share one collision-safe `RENAME_EXCL` commit loop handling empty extensions.
- [x] `RawFrameCache` uses `ByteBudgetCache` with all existing `RawFrameCacheTests` passing.
- [x] `make verify` and `make build` pass with zero warnings.
