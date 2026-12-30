# Codebase Audit: Duplicate Logic Report

**Date:** 2026-12-29  
**Commit:** `36ded27` (`main`)  
**Scope:** All 56,869 lines of production Swift across `App/Oxys/` (83 files) and all eight `Packages/` modules (`Canvas`, `Commands`, `Containers`, `Diagnostics`, `Imaging`, `Library`, `Metadata`, `Sidecar`).  
**Stories:** [B-70 through B-75](stories/duplicate-logic-cleanup.md)

## Executive Summary

This audit identifies **29 consolidated production findings** (**11 High**, **12 Medium**, **6 Low**) and **3 non-shipped dev-tool findings**. Ten findings reveal verified behavioral bugs or regressions caused by copies diverging over time.

Three structural hotspots account for most high-severity duplication:

1. **Light Table vs. Main Session and Grid (ADR-024):** Light Table re-implements cells, drag sources, context menus, editor choosers, geometry, selection transitions, and sidecar writes alongside the main session.
2. **Binary container parsers (`Containers` and `Metadata`):** ISO-BMFF box walking, JPEG marker scanning, and TIFF IFD parsing each exist in four to six independent implementations.
3. **Canvas, Loupe, Compare, Video, and Settings:** Trackpad gestures, GPU overlay pyramids, `AVPlayer` lifecycle code, and `UserDefaults` keys repeat across views and controllers.

Every recommendation below preserves package dependency boundaries and Functional Core, Imperative Shell rules from [AGENTS.md](../AGENTS.md).

---

## Verified Bugs and Drift Caused by Duplication

| # | Bug or Drift | Affected Files | Root Cause | Story |
| --- | --- | --- | --- | --- |
| 1 | Compare peaking and clipping badges falsely show `"Camera JPEG"` on RAW+JPEG pairs. | [CompareScreen.swift](../App/Oxys/CompareScreen.swift#L81-L84), [LoupeController.swift](../App/Oxys/LoupeController.swift#L221-L223), [LoupeController.swift](../App/Oxys/LoupeController.swift#L338-L343), [FrameLoader.swift](../App/Oxys/FrameLoader.swift#L81-L84) | Compare loads the RAW file directly, but calls Loupe helpers that pass `photo.showsRaw` (`false` for pairs) instead of `photo.format.isRaw`. | B-70 |
| 2 | `ExifTransplant` drops EXIF and GPS data for Olympus ORF and Panasonic RW2 files. | [ExifTransplant.swift](../Packages/Metadata/Sources/Metadata/ExifTransplant.swift#L85-L94), [TIFFDirectory.swift](../Packages/Metadata/Sources/Metadata/TIFFDirectory.swift#L57), [TIFFPreviewLocator.swift](../Packages/Containers/Sources/Containers/TIFFPreviewLocator.swift#L227) | `ExifTransplant.reader` accepts only TIFF magic `42`, whereas sibling parsers accept `42`, `0x4F52`, `0x5352`, and `0x0055`. | B-71 |
| 3 | Reject-rest actions silently drop Selection Set membership (ADR-021). | [FolderModel+Bursts.swift](../Packages/Library/Sources/Library/FolderModel+Bursts.swift#L231), [SimilarityActions.swift](../Packages/Library/Sources/Library/SimilarityActions.swift#L194) | Both call sites build `Decision(rating: .rejected, label: ...)` manually without `sets:`, unlike `CullAction.applied(to:)`. | B-70 |
| 4 | Dragging from Light Table onto a main window triggers external drop handling. | [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L133-L224), [PhotoDragSource.swift](../App/Oxys/PhotoDragSource.swift#L9-L65), [SessionModel.swift](../App/Oxys/SessionModel.swift#L671-L675) | `LightTableDragSource` omits `PhotoDragSource.isInternalDragActive` and `draggingSession(_:endedAt:operation:)`. | B-70 |
| 5 | Main-session Editor Chooser highlights disabled rows and blocks `file.editIn` when no default editor is set. | [SessionModel.swift](../App/Oxys/SessionModel.swift#L852-L856), [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L171-L178), [LightTableModel.swift](../App/Oxys/LightTableModel.swift#L987-L997) | `SessionModel` skips `isInstalled` filtering and gates `file.editIn` on `defaultEditor != nil`, diverging from `LightTableModel`. | B-70 |
| 6 | `LoupeVideoController.preparePlayer` omits `replaceCurrentItem(with: nil)` on re-prepare. | [LoupeVideoController.swift](../App/Oxys/LoupeVideoController.swift#L93-L112), [LoupeVideoController.swift](../App/Oxys/LoupeVideoController.swift#L152-L167) | `preparePlayer` copies teardown lines from `stopPlayerOnly` but drops the item-release line. | B-70 |
| 7 | Clipping Reset button behaves differently in popover vs. Settings. | [ClippingViews.swift](../App/Oxys/ClippingViews.swift#L48), [SettingsView.swift](../App/Oxys/SettingsView.swift#L233) | `ClippingThresholdsPopover` resets only highlight and shadow, leaving `pattern` unchanged, while `SettingsView` calls `ClippingSettings.reset()`. | B-70 |
| 8 | All four top-left cell pill views bypass the CoreText crash workaround for `NSFont`. | [GridBadgeView.swift](../App/Oxys/GridBadgeView.swift#L196-L205), [GridCellView.swift](../App/Oxys/GridCellView.swift#L376-L469), [LightTableCellView.swift](../App/Oxys/LightTableCellView.swift#L291-L334), [LivePhotoBadgeView.swift](../App/Oxys/LivePhotoBadgeView.swift#L5-L151), [VideoBadgeView.swift](../App/Oxys/VideoBadgeView.swift#L5-L82) | All four pill views call `NSFont.systemFont` or `monospacedDigitSystemFont` directly instead of `GridBadgeView.font(...)`. | B-73 |
| 9 | Duplicate JPEG and CR3 parsers miss edge-case bounds and UUID checks. | [MakerNoteReader.swift](../Packages/Metadata/Sources/Metadata/MakerNoteReader.swift#L45-L92), [CaptureTime.swift](../Packages/Metadata/Sources/Metadata/CaptureTime.swift#L144-L214), [CR3PreviewLocator.swift](../Packages/Containers/Sources/Containers/CR3PreviewLocator.swift#L15-L16) | `readRAF` skips `0xFF` fill bytes and standalone markers; `jpegExifDirectory` checks `0x00` instead of `0x01`; `Metadata` CR3 walkers check only 4 of 16 UUID bytes; `dateTimeOriginalString` omits overflow checks. | B-71 |
| 10 | Light Table grid omits thumbnail starvation recovery and window-attach sizing. | [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L49-L56), [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L479-L504), [GridScreen.swift](../App/Oxys/GridScreen.swift#L34-L46), [GridScreen.swift](../App/Oxys/GridScreen.swift#L665-L702) | `LightTableScrollView` drops `viewDidMoveToWindow()`, and `LightTableGridController.viewportChanged` omits `loader.isIdle` starvation recovery and scroll direction tracking. | B-73 |

---

## High-Severity Findings

### H-01. ISO-BMFF Box Parsing and Canon CR3 `CMT*` Traversal (`B-71`)
- **Locations:**
  - [CR3PreviewLocator.swift](../Packages/Containers/Sources/Containers/CR3PreviewLocator.swift#L15-L52) (`canonMetadataUUID`, `boxes(_:in:)`, `visit(_:depth:)` at `#L102-L139`)
  - [JXLHeader.swift](../Packages/Containers/Sources/Containers/JXLHeader.swift#L25-L29) and `#L64-L121` (`containerSignature`, `extractContainerCodestreamPrefix`)
  - [JXLMetadata.swift](../Packages/Containers/Sources/Containers/JXLMetadata.swift#L10-L14) and `#L44-L91` (`containerSignature`, `extractBoxPayload`)
  - [CaptureTime.swift](../Packages/Metadata/Sources/Metadata/CaptureTime.swift#L167-L201) (`cr3ExifDirectory`)
  - [MakerNoteReader.swift](../Packages/Metadata/Sources/Metadata/MakerNoteReader.swift#L60-L92) (`readCR3`)
  - [ExifTransplant.swift](../Packages/Metadata/Sources/Metadata/ExifTransplant.swift#L136-L175) (`readCR3`)
- **Duplication and Drift:** Six parsers repeat ISO-BMFF box length handling (`size32 == 1` 64-bit `largesize`, `size32 == 0` EOF box, overflow-checked advance). Three `Metadata` walkers duplicate CR3 `moov -> uuid -> CMT1..CMT4` traversal. `CR3PreviewLocator` checks all 16 Canon UUID bytes and caps recursion at depth `8`, while the three `Metadata` copies check 4 bytes and cap depth at `4`. `JXLHeader` and `JXLMetadata` reject `big > UInt64(Int.max)`, whereas CR3 walkers clamp with `Int(clamping: big)`.
- **Consolidation:** Add an `ISOBMFFBox` iterator and a `CR3MetadataBoxes` locator in `Packages/Containers/` with full 16-byte UUID validation and safe `Int` bounds. Share `JXLMetadata.isContainer(_:)` with `JXLHeader`.

### H-02. JPEG Marker Scanning and Exif APP1 Locating (`B-71`)
- **Locations:**
  - [JPEGHeader.swift](../Packages/Containers/Sources/Containers/JPEGHeader.swift#L51-L104) (`JPEGHeader.parse`)
  - [JPEGSegments.swift](../Packages/Containers/Sources/Containers/JPEGSegments.swift#L41-L72) (`JPEGSegments.list`)
  - [CaptureTime.swift](../Packages/Metadata/Sources/Metadata/CaptureTime.swift#L144-L165) (`jpegExifDirectory`)
  - [MakerNoteReader.swift](../Packages/Metadata/Sources/Metadata/MakerNoteReader.swift#L45-L57) (`readRAF`)
  - [ExifSegment.swift](../Packages/Containers/Sources/Containers/ExifSegment.swift#L80-L93) (`ExifSegment.insert`, unused in production)
- **Duplication and Drift:** Four marker loops scan from SOI (`0xFFD8`) to SOS (`0xFFDA`) to locate APP1 `"Exif\0\0"`. `MakerNoteReader.readRAF` omits `0xFF` fill-byte skipping, standalone marker guards, `length >= 2` checks, and overflow-safe addition. `CaptureTime.jpegExifDirectory` checks `marker == 0x00` instead of `0x01` and omits `0xFF` fill-byte skipping. `JPEGSegments.list` duplicates `"Exif\0\0"` and `"ICC_PROFILE\0"` detection using raw `Data` indexing instead of `ByteReader`.
- **Consolidation:** Provide one `ByteReader`-based JPEG marker scanner and `firstExifTIFFOffset(in:from:)` helper in `Packages/Containers/Sources/Containers/JPEGSegments.swift`. Route all four callers through it and remove or delegate `ExifSegment.insert`.

### H-03. TIFF Header Validation, IFD Walking, and Container Dispatch (`B-71`)
- **Locations:**
  - [TIFFPreviewLocator.swift](../Packages/Containers/Sources/Containers/TIFFPreviewLocator.swift#L27-L102) and `#L220-L232`
  - [JPEGHeader.swift](../Packages/Containers/Sources/Containers/JPEGHeader.swift#L107-L145) (`exifOrientation`, `exifInteropIndex`)
  - [TIFFDirectory.swift](../Packages/Metadata/Sources/Metadata/TIFFDirectory.swift#L6-L138)
  - [ExifTransplant.swift](../Packages/Metadata/Sources/Metadata/ExifTransplant.swift#L74-L119)
  - [CaptureTime.swift](../Packages/Metadata/Sources/Metadata/CaptureTime.swift#L116-L142) and `#L206-L214`
  - [MakerNoteReader.swift](../Packages/Metadata/Sources/Metadata/MakerNoteReader.swift#L28-L39) and `#L140-L144`
- **Duplication and Drift:** Four independent TIFF IFD parsers duplicate byte-order switching (`0x4949`/`0x4D4D`), field-type unit tables, 12-byte entry decoding, and inline-vs-offset value resolution. `ExifTransplant.reader` rejects ORF and RW2 magic numbers. `TIFFDirectory.valuePosition` and `CaptureTime.dateTimeOriginalString` omit `addingReportingOverflow`. `CaptureTime.exifDirectory` and `MakerNoteReader.read` duplicate the TIFF -> RAF -> CR3 -> JXL dispatch ladder.
- **Consolidation:** Move `TIFFDirectory` (with overflow guards) into `Packages/Containers/` so all four parsers share one IFD reader. Add an internal `ContainerIFDLocator` in `Packages/Metadata/` shared by `CaptureTime`, `MakerNoteReader`, and `ExifReader`.

### H-04. Sidecar Writes, Decision Mutation Loop, and Transfer-URL Resolution (`B-70`, `B-72`)
- **Locations:**
  - Sidecar edit building: [FolderSource.swift](../Packages/Library/Sources/Library/FolderSource.swift#L665-L711) vs. [LightTableSidecarBridge.swift](../Packages/Library/Sources/Library/LightTableSidecarBridge.swift#L259-L290)
  - Decision mutation and `LabelPreservation` loop: [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L1165-L1185), [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L1406-L1434), [LightTableSidecarBridge.swift](../Packages/Library/Sources/Library/LightTableSidecarBridge.swift#L35-L102), [FolderModel+Bursts.swift](../Packages/Library/Sources/Library/FolderModel+Bursts.swift#L224-L234), [SimilarityActions.swift](../Packages/Library/Sources/Library/SimilarityActions.swift#L180-L228)
  - Transfer URLs: [OriginalTransfer.swift](../Packages/Library/Sources/Library/OriginalTransfer.swift#L6-L57), [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L1004-L1035), [LightTableSidecarBridge.swift](../Packages/Library/Sources/Library/LightTableSidecarBridge.swift#L189-L237)
- **Duplication and Drift:** `FolderSource` and `LightTableSidecarBridge` repeat `SidecarEdit` construction (`LabelChange`, `SelectionSetsChange`, `removeIfCreatedByUs`, companion `.fullName` write), while differing on URL canonicalization and `fallback` targets. Four call sites repeat `LabelPreservation` transitions and `UndoStep` construction; two reject-rest helpers drop `sets:`. `LightTableSidecarBridge.transferURLs` bypasses `SidecarIndex`, dropping `alsoPresent` sidecars and case-insensitive lookup.
- **Consolidation:** Extract pure `SidecarEdit.make(...)`, `DecisionChange.make(...)`, `Decision.withRating(_:)`, and a generalized `OriginalTransfer` accepting a lightweight `TransferItem` value type in `Packages/Library/`.

### H-05. Light Table Context Menu, Editor Chooser, Cull Table, and File Hand-off (`B-70`, `B-73`)
- **Locations:**
  - Editor chooser: [EditorChooserView.swift](../App/Oxys/EditorChooserView.swift#L7-L50) vs. [LightTableWindowView.swift](../App/Oxys/LightTableWindowView.swift#L186-L231)
  - Context menu: [PhotoContextMenu.swift](../App/Oxys/PhotoContextMenu.swift#L6-L228) vs. [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L754-L919)
  - Cull action table: [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L637-L643) vs. [LightTableModel.swift](../App/Oxys/LightTableModel.swift#L938-L945)
  - File hand-off and export defaults: [SessionModel.swift](../App/Oxys/SessionModel.swift#L852-L856), `#L941-L956`, `#L1013-L1057`, `#L1110-L1119` and [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L134-L178) vs. [LightTableModel.swift](../App/Oxys/LightTableModel.swift#L622-L715), `#L844-L859`, `#L960-L997`
- **Duplication and Drift:** `LightTableEditorChooserView` is a verbatim copy of `EditorChooserView`. `LightTableContextMenu` ignores `model.commands` and reconstructs all items, symbols, enabled checks, and the `"Edit In"` submenu manually. `SessionModel` and `LightTableModel` diverge on initial chooser selection, `file.editIn` availability, and auto-advance behavior. [PhotoContextMenu.swift](../App/Oxys/PhotoContextMenu.swift#L155-L160) contains unreachable code due to the guard at line 29.
- **Consolidation:** Parameterize `EditorChooserView` and delete `LightTableEditorChooserView`. Put the canonical `(CommandID, CullAction)` table and chooser-selection helper in `Packages/Commands/`. Extract a shared `CommandMenuBuilder` and thin `FileHandoffActions` helper in `App/Oxys/` so both windows drive menus from `CommandCenter` (ADR-016).

### H-06. Grid vs. Light Table Cell Shell, Drag Source, and Layout Geometry (`B-70`, `B-72`, `B-73`)
- **Locations:**
  - Cells: [GridCellView.swift](../App/Oxys/GridCellView.swift#L35-L372) vs. [LightTableCellView.swift](../App/Oxys/LightTableCellView.swift#L12-L288)
  - Drag sources: [PhotoDragSource.swift](../App/Oxys/PhotoDragSource.swift#L7-L80) vs. [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L133-L224)
  - Geometry: [GridGeometry.swift](../Packages/Library/Sources/Library/GridGeometry.swift#L5-L93) vs. [LightTableLayoutGeometry.swift](../Packages/Library/Sources/Library/LightTableLayoutGeometry.swift#L6-L151) vs. [GridSectionGeometry.swift](../Packages/Library/Sources/Library/GridSectionGeometry.swift#L142-L279)
  - Collection layouts: [GridLayout.swift](../App/Oxys/GridLayout.swift#L10-L70) vs. [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L14-L47)
- **Duplication and Drift:** `GridCellView` and `LightTableCellView` duplicate tile/image `CALayer` setup, reject opacity, badge placement, and `GridPointerTracker` mouse/menu/VoiceOver routing, with first-responder and VoiceOver wording drift. `LightTableDragSource` duplicates `PhotoDragSource` including `aspectFitRect`, but drops `isInternalDragActive`. `LightTableLayoutGeometry` copies every core method of `GridGeometry` (`moved` is verbatim), while adding clamps missing from `GridGeometry`.
- **Consolidation:** Extract `GridTrackMetrics` and `PhotoAccessibilityLabel` in `Packages/Library/`. Merge `PhotoDragSource` and `LightTableDragSource`. Extract a shared `ThumbnailCellShell` and `NSView.resignTransientFocus()` in `App/Oxys/`.

### H-07. Trackpad Gesture Phase Mapping (6×) and Swipe/Pinch View Boilerplate (4×) (`B-74`)
- **Locations:**
  - `NSEvent.Phase -> SwipeTracker.Phase` (6 copies): [LoupeView.swift](../Packages/Canvas/Sources/Canvas/LoupeView.swift#L659-L665), [LoupeVideoView.swift](../App/Oxys/LoupeVideoView.swift#L267-L273), [LightTablePreviewView.swift](../App/Oxys/LightTablePreviewView.swift#L313-L319), [SlideshowOverlay.swift](../App/Oxys/SlideshowOverlay.swift#L78-L84), [GridScreen.swift](../App/Oxys/GridScreen.swift#L20-L24), [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L78-L82)
  - `scrollWheel` + `magnify` routing (4 copies): [LoupeView.swift](../Packages/Canvas/Sources/Canvas/LoupeView.swift#L638-L657), [LoupeVideoView.swift](../App/Oxys/LoupeVideoView.swift#L248-L265), [LightTablePreviewView.swift](../App/Oxys/LightTablePreviewView.swift#L294-L311), [SlideshowOverlay.swift](../App/Oxys/SlideshowOverlay.swift#L51-L67)
- **Duplication and Drift:** All six views map `NSEvent.Phase` identically, and four views repeat identical swipe and pinch-in reset logic. `PlayerHostView.mouseDragged` ([LoupeVideoView.swift](../App/Oxys/LoupeVideoView.swift#L234-L241)) hand-rolls file drag with a 6 pt threshold without resetting on context menu, whereas `LoupeView` uses [LoupeDragTracker.swift](../Packages/Canvas/Sources/Canvas/LoupeDragTracker.swift#L23) with a 4 pt threshold.
- **Consolidation:** Add `SwipeTracker.Phase(eventPhase:)` and a `TrackpadGestureRouter` in `Packages/Canvas/`. Reuse `LoupeDragTracker` in `PlayerHostView`.

### H-08. GPU Overlay Pyramid Textures and Metal Shaders (`ClippingGPU` vs. `PeakingGPU`) (`B-74`)
- **Locations:**
  - [ClippingGPU.swift](../Packages/Canvas/Sources/Canvas/ClippingGPU.swift#L11-L35), `#L76-L112`, `#L179-L187`, `#L208-L230`
  - [PeakingGPU.swift](../Packages/Canvas/Sources/Canvas/PeakingGPU.swift#L11-L35), `#L73-L113`, `#L193-L202`, `#L223-L232`, `#L242-L269`, `#L292-L313`
- **Duplication:** Both classes duplicate `.private` mipmapped pyramid allocation (up to 8 levels), per-level texture views, `OverlayMemory.Allocation` tracking, reuse donation, and overlay `MTLRenderPipelineDescriptor` setup. In MSL, odd-edge 2×2-to-3×3 reduction bounds appear 3 times, 9-tap mip-footprint sampling appears verbatim in both fragment shaders, and 3×3 binomial luma smoothing appears verbatim in `peakEdges` and `peakFine`.
- **Consolidation:** Extract an internal `OverlayPyramidTexture` type and a shared MSL helper snippet in `Packages/Canvas/` compiled alongside both shaders.

### H-09. `AVPlayer` Asset Probing, Observers, and Teardown (`B-70`, `B-74`)
- **Locations:**
  - [LoupeVideoController.swift](../App/Oxys/LoupeVideoController.swift#L93-L112) and `#L152-L237`
  - [LoupeLivePhotoController.swift](../App/Oxys/LoupeLivePhotoController.swift#L90-L102) and `#L124-L181`
- **Duplication and Drift:** Both controllers asynchronously probe `AVURLAsset` `.isPlayable` and `.video` tracks, create `AVPlayerItem` and `AVPlayer` with `actionAtItemEnd = .pause`, attach KVO status and end-of-item observers, and tear them down on stop. Inside `LoupeVideoController.preparePlayer`, the copied teardown block omits `player?.replaceCurrentItem(with: nil)`.
- **Consolidation:** Extract a thin `ManagedAVPlayer` shell helper in `App/Oxys/` while keeping `VideoPlaybackState` and `LivePhotoPlaybackState` pure in `Packages/Library/`.

### H-10. Loupe vs. Compare Content ADTs, Overlay Wiring, and Helpers (`B-70`, `B-74`)
- **Locations:**
  - [LoupeController.swift](../App/Oxys/LoupeController.swift#L23-L114), `#L184-L255`, `#L338-L370`, `#L974-L1000`, `#L1075-L1104`, `#L1165-L1195`, `#L1298-L1303`
  - [CompareController.swift](../App/Oxys/CompareController.swift#L17-L58), `#L89-L120`, `#L157-L212`, `#L698-L711`
  - [CompareScreen.swift](../App/Oxys/CompareScreen.swift#L81-L84)
- **Duplication and Drift:** `LoupeController.PresentedContent` and `ComparePane.Content` mirror the same four-case content ADT, `truthBadge` assembly, RAW develop orchestration, EXIF/AF wiring, `FrameTicker.endAtNextDisplayFrame`, and `Perf.Token` consumption. Passing `photo.showsRaw` from `CompareScreen` into `LoupeController` causes the RAW+JPEG `"Camera JPEG"` badge bug. Inside `LoupeController`, `canPeak` and `canClip` are identical, and `navigate` and `navigateBurst` repeat timed-frame dispatch.
- **Consolidation:** Move pure `TruthBadge` and `OverlayPixelSource` classification into `Packages/Canvas/` or `Packages/Imaging/`. Have `ComparePane` compute its own `OverlayPixelSource` from `photo.format.isRaw`. Extract small shared `FrameTicker` and `Perf.Token` helpers.

### H-11. Local Key Monitor and Settings-Window Key Guard (`AppStore` vs. `CommandCenter`) (`B-70`)
- **Locations:**
  - [AppStore.swift](../App/Oxys/AppStore.swift#L431-L502) (`startKeyMonitor`, `isKey`, `routeKeyEvent`)
  - [CommandCenter.swift](../App/Oxys/CommandCenter.swift#L59), `#L219-L263`, `#L324-L329` (`settingsWindow`, `start`, `route`, `isKey`)
- **Duplication and Drift:** Both files install identical `NSEvent` key monitors, notification observers, window/panel/sheet guards, `keyCapture` checks, and `settingsWindow` checks. Every caller passes `installKeyMonitor: false`, leaving `CommandCenter`'s monitor dead code. `AppStore` checks shortcuts across all `ViewMode.allCases`, while `CommandCenter` checks only the current mode.
- **Consolidation:** Keep the single monitor and guards in `AppStore`, pass `(event, input)` into `CommandCenter.route` and `LightTableModel.routeKeyEvent`, and delete the dead monitor code from `CommandCenter`.

---

## Medium-Severity Findings

### M-01. Scattered `UserDefaults` Keys, Budget/Export Defaults, and Settings Drift (`B-70`, `B-75`)
- **Locations:** [LoupeController.swift](../App/Oxys/LoupeController.swift#L404-L411), `#L572-L587`; [SettingsView.swift](../App/Oxys/SettingsView.swift#L99-L101), `#L224-L267`, `#L387-L498`; [MemoryTelemetry.swift](../Packages/Imaging/Sources/Imaging/MemoryTelemetry.swift#L98-L100); [AirDropSettings.swift](../App/Oxys/AirDropSettings.swift#L8-L38); [ExportPanel.swift](../App/Oxys/ExportPanel.swift#L102-L113), `#L262-L265`; [ClippingViews.swift](../App/Oxys/ClippingViews.swift#L27-L54); `*Settings.swift`
- **Duplication and Drift:** `LoupeController.automaticBudget` repeats `FrameCacheBudgetGuidance.automaticBudgetBytes`. Raw key strings (`"rawMode"`, `"prefetchBudgetMB"`, `"exportHEICQuality"`, `"exportJPEGQuality"`, `"exportRemovePrivate"`) repeat across four files; `ExportPanel` clamps quality to `0.50...1.0` while `AirDropSettings` does not. `SettingsView.MemoryPane` copies disk-cache rows and clear methods 3 times. `ClippingThresholdsPopover` omits resetting `pattern`.
- **Consolidation:** Delegate `LoupeController.automaticBudget` to `FrameCacheBudgetGuidance`. Centralize keys in typed settings namespaces with a shared `UserDefaults` helper. Align both clipping reset actions and parameterize `MemoryPane`'s cache row.

### M-02. Export `RENAME_EXCL` Loop, `ExportSummary` Accumulation, and Background Job Plates (`B-75`)
- **Locations:** [ExportCommon.swift](../Packages/Library/Sources/Library/ExportCommon.swift#L92-L150), `#L175-L232`; [LightTableExporter.swift](../Packages/Library/Sources/Library/LightTableExporter.swift#L72-L135); [DevelopedExporter.swift](../Packages/Library/Sources/Library/DevelopedExporter.swift#L100-L118), `#L166-L180`; [EmbeddedJPEGExtractor.swift](../Packages/Library/Sources/Library/EmbeddedJPEGExtractor.swift#L92-L104); [ExportSizeEstimator.swift](../Packages/Library/Sources/Library/ExportSizeEstimator.swift#L141-L161); [AirDropSharePreparer.swift](../Packages/Library/Sources/Library/AirDropSharePreparer.swift#L188-L237); [ExtractJob.swift](../App/Oxys/ExtractJob.swift#L32-L199); [AirDropShareJob.swift](../App/Oxys/AirDropShareJob.swift#L20-L287); [SessionModel+AirDrop.swift](../App/Oxys/SessionModel+AirDrop.swift#L5-L43); [PhotoContextMenu.swift](../App/Oxys/PhotoContextMenu.swift#L120-L154)
- **Duplication and Drift:** `SafeWrite.place` and `cloneOrCopy` duplicate the `RENAME_EXCL` retry loop (only `cloneOrCopy` handles empty extensions). `LightTableExporter.run` duplicates `ExportRunner.run`'s summary accumulation. `DevelopedExporter` and `ExportSizeEstimator` duplicate RAW develop setup. `ExtractJob` and `AirDropShareJob` duplicate `Flag`, 50 ms progress throttling (3×), `noun(_:plural:)`, and the 340 pt progress plate. `SessionModel+AirDrop` repeats bodies for AirDrop vs. LocalSend, and `PhotoContextMenu` repeats Option-alternate item wiring.
- **Consolidation:** Extract `SafeWrite.commitUnique`, `ExportSummary.record(...)`, `DevelopedExporter.developSource`, and `ExportFormat.noun(plural:)` in `Packages/Library/`. Share `ProgressPlateView` and parameterize `SessionModel+AirDrop` by `ShareDestination`.

### M-03. Thumbnail Prefetch, Tier-Fallback Lookup, Display-Link Batching, and Video Scheduling (`B-73`)
- **Locations:** [GridScreen.swift](../App/Oxys/GridScreen.swift#L34-L46), `#L665-L702`, `#L803-L822`; [LightTableGridView.swift](../App/Oxys/LightTableGridView.swift#L49-L56), `#L479-L534`; [FilmStrip.swift](../App/Oxys/FilmStrip.swift#L269-L302); [GridThumbnails.swift](../App/Oxys/GridThumbnails.swift#L31-L34), `#L234-L261`; [VideoThumbnails.swift](../App/Oxys/VideoThumbnails.swift#L19-L22), `#L40-L118`, `#L166-L192`
- **Duplication and Drift:** `cachedThumbnailEntry` is copy-pasted across `GridController` and `LightTableGridController`. `GridThumbnailLoader` and `VideoThumbnailLoader` copy `FlushTicker` display-link batching and `Space`. `VideoThumbnailLoader` hand-rolls scheduling instead of reusing [ThumbnailLoadScheduler.swift](../Packages/Imaging/Sources/Imaging/ThumbnailLoadScheduler.swift). `LightTableGridController` omits starvation recovery and `viewDidMoveToWindow()`.
- **Consolidation:** Extract `ResolvedKeyBatcher<Key>` in `App/Oxys/`, reuse `GridScrollView` in `LightTableGridView`, share a tier-fallback lookup helper, and back `VideoThumbnailLoader` with `ThumbnailLoadScheduler`.

### M-04. Four Duplicated AppKit Top-Left Cell Pill Views (`B-73`)
- **Locations:** [GridCellView.swift](../App/Oxys/GridCellView.swift#L376-L469) (`BurstStackBadgeView`), [LightTableCellView.swift](../App/Oxys/LightTableCellView.swift#L291-L334) (`SequenceIndexPillView`), [LivePhotoBadgeView.swift](../App/Oxys/LivePhotoBadgeView.swift#L5-L151), [VideoBadgeView.swift](../App/Oxys/VideoBadgeView.swift#L5-L82)
- **Duplication and Drift:** All four subclasses duplicate capsule geometry (`pillHeight = 17`, `horizontalPadding = 5–6`), fill/stroke drawing, SF Symbol placement, and hover tracking (in two of them). All four skip `GridBadgeView.font(...)`, and `BurstStackBadgeView` has a 1 pt measure-vs-draw icon width mismatch.
- **Consolidation:** Replace all four with one thin `CellPillBadgeView` configured by a `CellPillStyle` value struct using `GridBadgeView.font(...)`.

### M-05. Selection State-Machine Logic Split Across `Selection`, `FolderModel`, `LightTableState`, and `LightTableModel` (`B-72`)
- **Locations:** [Selection.swift](../Packages/Library/Sources/Library/Selection.swift#L69-L129), [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L1308-L1350), [FolderModel+Bursts.swift](../Packages/Library/Sources/Library/FolderModel+Bursts.swift#L155-L177), [LightTable.swift](../Packages/Library/Sources/Library/LightTable.swift#L591-L622), `#L854-L900`, [LightTableModel.swift](../App/Oxys/LightTableModel.swift#L443-L496)
- **Duplication and Drift:** `LightTableState.clicking` duplicates `Selection.toggle` and `Selection.extend`. `FolderModel` duplicates click/extend helpers for `visible` vs. `gridEntries`. `LightTableModel` implements pure selection transitions (`invertSelection`, `deselectActive`, `stepGrid`, `extendGrid`, `stepGridEdge`) inside `App/Oxys/`.
- **Consolidation:** Generalize `Selection` to `OrderedSelection<ID: Hashable & Sendable>` in `Packages/Library/` and move `LightTableModel`'s pure selection transitions onto `LightTableState`.

### M-06. Canonical URL Normalization and Directory Enumeration (`B-72`)
- **Locations:** [FolderSource.swift](../Packages/Library/Sources/Library/FolderSource.swift#L23-L29), [PhotoFilter.swift](../Packages/Library/Sources/Library/PhotoFilter.swift#L265-L271), [OpenTarget.swift](../Packages/Library/Sources/Library/OpenTarget.swift#L48-L71), [SessionModel.swift](../App/Oxys/SessionModel.swift#L530), [FolderScanner.swift](../Packages/Library/Sources/Library/FolderScanner.swift#L22-L41), [FolderTreeScanner.swift](../Packages/Library/Sources/Library/FolderTreeScanner.swift#L121-L139), `#L180-L209`, `#L262-L373`
- **Duplication and Drift:** `PhotoFilter.canonicalFolderPath` copies `FolderSourceRegistry.canonicalURL` verbatim; other callers fall back to `resolvingSymlinksInPath()`. Four directory-scanning methods duplicate `contentsOfDirectory` and `PhotoFormat` filtering with inconsistent symlink and package guards (`FolderScanner.list` checks neither; `hasDirectPhotos` checks only symlinks). `FolderTreeScanner` re-sums subtree totals already computed by `FolderTreeNode.init`.
- **Consolidation:** Add one `CanonicalURL` helper and one directory-entry classifier in `Packages/Library/`.

### M-07. Generic State Machines and Atomic JSON Stores (`B-72`)
- **Locations:**
  - Undo stacks: [UndoStack.swift](../Packages/Library/Sources/Library/UndoStack.swift#L38-L75) vs. [LightTable.swift](../Packages/Library/Sources/Library/LightTable.swift#L235-L275)
  - Expansion states: [BurstGrouping.swift](../Packages/Library/Sources/Library/BurstGrouping.swift#L226-L288) vs. [LivePhotoPresentation.swift](../Packages/Library/Sources/Library/LivePhotoPresentation.swift#L4-L75)
  - JSON stores: [SessionStore.swift](../Packages/Library/Sources/Library/SessionStore.swift#L19-L112), [LightTableStore.swift](../Packages/Library/Sources/Library/LightTableStore.swift#L39-L91), [KeymapStore.swift](../App/Oxys/KeymapStore.swift#L35-L39), `#L152-L159`
- **Duplication:** `UndoStack` and `LightTableUndoStack` are identical generic history stacks. `BurstExpansionState` and `LivePhotoExpansionState` are identical `defaultMode + overrides: Set<ID>` toggle state machines. `SessionStore` and `LightTableStore` repeat directory creation, ISO-8601 `JSONEncoder`/`JSONDecoder`, version checks, and `.atomic` writes.
- **Consolidation:** Extract internal `HistoryStack<Step>`, `ExpansionState<ID>`, and `AtomicJSONFile` helpers in `Packages/Library/`.

### M-08. XMP Namespace Constants and Double `XMLParser` Bag Parsing (`B-71`)
- **Locations:** [XMPReader.swift](../Packages/Sidecar/Sources/Sidecar/XMPReader.swift#L36-L41), `#L59-L171`; [XMPPatcher.swift](../Packages/Sidecar/Sources/Sidecar/XMPPatcher.swift#L44-L48), `#L415-L483`; [SidecarWriter.swift](../Packages/Sidecar/Sources/Sidecar/SidecarWriter.swift#L74-L80)
- **Duplication:** Both files repeat the five namespace URI constants and implement parallel `XMLParserDelegate` scope-stack and `rdf:li` bag collectors. `SidecarWriter.writeReturningBytes` parses the same XMP bytes twice when selection sets change.
- **Consolidation:** Extract an internal `XMPNamespaces` enum and share one `XMLParserDelegate` implementation in `Packages/Sidecar/`.

### M-09. TIFF IFD Serialization and Exif APP1 Wrapping (`B-71`)
- **Locations:** [ExifSegment.swift](../Packages/Containers/Sources/Containers/ExifSegment.swift#L27-L77), `#L96-L97` vs. [ExifTransplant.swift](../Packages/Metadata/Sources/Metadata/ExifTransplant.swift#L208-L282)
- **Duplication:** Both serialize TIFF headers, 12-byte IFD tables, 2-byte aligned value sections, pointer fixups, and `FF E1 <len> Exif\0\0` APP1 wrapping.
- **Consolidation:** Extract a small `TIFFWriter` and `ExifAPP1.wrap(_:)` utility in `Packages/Containers/` shared by both callers.

### M-10. GPU Upload/Readback, `FrameLoader`, Video Poster Decoding, and `LightTablePreviewView` (`B-74`)
- **Locations:**
  - GPU upload/readback: [LoupeGPU.swift](../Packages/Canvas/Sources/Canvas/LoupeGPU.swift#L95-L198), `#L234-L249` vs. [PeakingGPU.swift](../Packages/Canvas/Sources/Canvas/PeakingGPU.swift#L340-L358)
  - Frame decoding: [FrameLoader.swift](../App/Oxys/FrameLoader.swift#L104-L172) vs. [LightTablePreviewView.swift](../App/Oxys/LightTablePreviewView.swift#L125-L218)
  - Video poster & layer host: [LoupeVideoController.swift](../App/Oxys/LoupeVideoController.swift#L18-L21), `#L239-L277` vs. [VideoThumbnails.swift](../App/Oxys/VideoThumbnails.swift#L24-L27), `#L219-L248`; [LoupeVideoView.swift](../App/Oxys/LoupeVideoView.swift#L166-L218) vs. [LoupeLivePhotoOverlay.swift](../App/Oxys/LoupeLivePhotoOverlay.swift#L6-L45)
- **Duplication and Drift:** Both `LoupeGPU.prepare` overloads duplicate staging-buffer drawing and blit encoding; `readback` and `peakingMaskBytes` duplicate shared-buffer readback. `FrameLoader.loadScreenSize` omits the error normalization present in `FrameLoader.load`. `LightTablePreviewView` re-implements thumbnail stand-in lookup and `PreviewSource` decoding directly in a SwiftUI view. `LoupeVideoController` and `VideoThumbnailLoader` duplicate `GeneratorBox` and `AVAssetImageGenerator` cancellation; `PlayerHostView` and `LivePhotoLayerHostView` duplicate `AVPlayerLayer` layout.
- **Consolidation:** Factor private staging/readback helpers in `LoupeGPU`, unify preview upload in `FrameLoader`, extract a shared `VideoPosterDecoder` and `AVPlayerLayerHostView`, and move `LightTableItem.showsRaw` into `Packages/Library/`.

### M-11. Canvas Wrappers, Overlay Chrome, and Error Tiles (`B-74`)
- **Locations:** [LoupeScreen.swift](../App/Oxys/LoupeScreen.swift#L71-L116), `#L140-L170`, `#L204-L315`, `#L581-L595`; [CompareScreen.swift](../App/Oxys/CompareScreen.swift#L41-L49), `#L77-L104`, `#L140-L163`; [LightTablePreviewView.swift](../App/Oxys/LightTablePreviewView.swift#L77-L112); [LoupeVideoView.swift](../App/Oxys/LoupeVideoView.swift#L20-L35)
- **Duplication and Drift:** `LoupeCanvas` and `CompareCanvas` duplicate `NSViewRepresentable` bridging. `CompareScreen` omits `LightTableCornerBadge` when the info strip is hidden, diverging from `LoupeScreen`. `LightTablePreviewView` rebuilds the `InfoStrip` pill, and `LoupeVideoView` rebuilds `ErrorTile`.
- **Consolidation:** Unify `LoupeCanvas` and `CompareCanvas`, extend `ErrorTile` with an optional `detail` string, and share badge subviews across Loupe, Compare, and Light Table Preview.

### M-12. App-Shell Controller Duplication and `FolderLabelCache` Overloads (`B-72`, `B-75`)
- **Locations:** [SessionModel.swift](../App/Oxys/SessionModel.swift#L561-L621), `#L876-L905`, `#L1190-L1231`; [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L644-L677); [SimilarityController.swift](../App/Oxys/SimilarityController.swift#L575-L601), `#L632-L682`; [FolderModelCaches.swift](../Packages/Library/Sources/Library/FolderModelCaches.swift#L28-L126); [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L39-L47); [PhotoFilter.swift](../Packages/Library/Sources/Library/PhotoFilter.swift#L279-L286)
- **Duplication and Drift:** `SessionModel` duplicates 3-mode cull dispatch (`toggleSelectionSet` vs. `cullActions`), subfolder-selector pre-checks (`openFolders` vs. `addFolders`), and reject-confirmation `NSAlert` assembly (`confirmRejectRestOfStack` vs. `confirmSimilarityAction`). `SimilarityController` repeats 14-line teardown across `cancel`, `exit`, and `shedBuffers`, and 7-line resync across three setters. `FolderLabelCache` duplicates `matches`, `labels`, and `buildLabels` for `SourceDescriptor` vs. `FolderSource`, and `FolderModel.folderLabel` omits one fallback key checked in `PhotoFilter.apply`.
- **Consolidation:** Extract `SessionModel.performCull`, `FolderTreeScanner.needsSubfolderSelector`, a pure reject-dialog copy struct, private teardown/update helpers in `SimilarityController`, and `FolderLabeler.label(for:in:)` in `Packages/Library/`.

---

## Low-Severity Findings

### L-01. `ColorLabel` Platform Color Mapping (4×) and SwiftUI Glass Badge Styling (`B-73`)
- **Locations:** [GridBadgeView.swift](../App/Oxys/GridBadgeView.swift#L221-L231), [LoupeScreen.swift](../App/Oxys/LoupeScreen.swift#L531-L569), [SelectByView.swift](../App/Oxys/SelectByView.swift#L97-L105), [FilterBar.swift](../App/Oxys/FilterBar.swift#L16-L18), [TruthBadgeView.swift](../App/Oxys/TruthBadgeView.swift#L7-L55), [PeakingBadgeView.swift](../App/Oxys/PeakingBadgeView.swift#L6-L20), [ClippingViews.swift](../App/Oxys/ClippingViews.swift#L6-L24), [InfoPlate.swift](../App/Oxys/InfoPlate.swift#L16-L23), `#L55-L67`
- **Consolidation:** Define one internal `ColorLabel` extension for `swiftUIColor` and `nsColor`. Add `textColor` to `PlateLabel` (removing `PlateIconStyle`) and add a `.glassBadge(in:)` modifier.

### L-02. Small Cross-Package Utility Repeats (`B-71`, `B-75`)
- **Locations:**
  - Five LE byte readers in [FeaturePrintCache.swift](../Packages/Imaging/Sources/Imaging/FeaturePrintCache.swift#L86-L91) and `#L814-L853` (`KeyDigest.readUInt64LE` is an exact duplicate)
  - `~/Library/Caches/<bundleID>/<subdir>` builders (4×): [DiskThumbnailCache.swift](../Packages/Imaging/Sources/Imaging/DiskThumbnailCache.swift#L41-L44), [FeaturePrintCache.swift](../Packages/Imaging/Sources/Imaging/FeaturePrintCache.swift#L128-L133), [AirDropShareCache.swift](../Packages/Library/Sources/Library/AirDropShareCache.swift#L126-L131), [VideoThumbnails.swift](../App/Oxys/VideoThumbnails.swift#L29-L36)
  - `swapsAxes` (3×): [ExifOrientation.swift](../Packages/Containers/Sources/Containers/ExifOrientation.swift#L13), [PreviewSource.swift](../Packages/Imaging/Sources/Imaging/PreviewSource.swift#L63-L65), [OrientationMap.swift](../Packages/Canvas/Sources/Canvas/OrientationMap.swift#L37-L40)
  - Empty-string trimmers in `Metadata` (3×): [ExifReader.swift](../Packages/Metadata/Sources/Metadata/ExifReader.swift#L139-L141), [ExifFormat.swift](../Packages/Metadata/Sources/Metadata/ExifFormat.swift#L171-L173), [LivePhotoMetadata.swift](../Packages/Metadata/Sources/Metadata/LivePhotoMetadata.swift#L49-L52)
- **Consolidation:** Collapse `FeaturePrintCache`'s LE readers into one helper, parameterize `DiskThumbnailCache.standardDirectory(bundleID:subdirectory:)`, and add one internal `String.trimmedNonEmpty` helper in `Packages/Metadata/`.

### L-03. `RawFrameCache` Manual O(N) LRU vs. `ByteBudgetCache` O(1) LRU (`B-75`)
- **Locations:** [RawFrameCache.swift](../Packages/Imaging/Sources/Imaging/RawFrameCache.swift#L12-L80), `#L152-L160` vs. [ByteBudgetCache.swift](../Packages/Imaging/Sources/Imaging/ByteBudgetCache.swift#L4-L198)
- **Consolidation:** Both live in `Packages/Imaging/`. Adding optional `maxCount` and `minimumEntries` parameters to `ByteBudgetCache` lets `RawFrameCache` drop its separate `clock`/`tick` dictionary and O(N) eviction scan.

### L-04. `LoupeView` Internal Boilerplate and `Canvas` Clip-Space Math (`B-74`)
- **Locations:** [LoupeView.swift](../Packages/Canvas/Sources/Canvas/LoupeView.swift#L215-L279), `#L378-L389`, `#L580-L581`, `#L772-L773`, `#L834-L847`, `#L912-L915`; [FocusOverlayGPU.swift](../Packages/Canvas/Sources/Canvas/FocusOverlayGPU.swift#L40-L48), `#L79-L88`; [LoupeGPU.swift](../Packages/Canvas/Sources/Canvas/LoupeGPU.swift#L265-L272)
- **Consolidation:** Extract private `render(with token:)`, `encodeOverlay(...)`, and `ClipSpaceRect.ndc(_:in:)` helpers in `Packages/Canvas/`.

### L-05. VoiceOver Announcements, Window Bridging, Replay Arms, and Small Shell Repeats (`B-72`, `B-73`)
- **Locations:**
  - `NSAccessibility.post` (8 files, mixed priorities): [SessionModel.swift](../App/Oxys/SessionModel.swift#L1343-L1350), [LightTableModel.swift](../App/Oxys/LightTableModel.swift#L1025-L1031), [LoupeController.swift](../App/Oxys/LoupeController.swift#L1291-L1295), [CompareController.swift](../App/Oxys/CompareController.swift#L692-L696), [FolderView.swift](../App/Oxys/FolderView.swift#L375-L378), [GridScreen.swift](../App/Oxys/GridScreen.swift#L853-L857), [FilmStrip.swift](../App/Oxys/FilmStrip.swift#L499-L503), [SettingsView.swift](../App/Oxys/SettingsView.swift#L461-L495)
  - Window observer closures: [LightTableWindowView.swift](../App/Oxys/LightTableWindowView.swift#L300-L325)
  - Replay switch arms: [LivePhotoPresentation.swift](../Packages/Library/Sources/Library/LivePhotoPresentation.swift#L329-L382)
  - Loader `reset()` vs. `shedMemory()`: [GridThumbnails.swift](../App/Oxys/GridThumbnails.swift#L114-L137), [VideoThumbnails.swift](../App/Oxys/VideoThumbnails.swift#L97-L118)
  - Duplicate 160 px thumbnail loader and compact decision marks: [BurstMiniFilmstrip.swift](../App/Oxys/BurstMiniFilmstrip.swift#L66-L139) vs. [FilmStrip.swift](../App/Oxys/FilmStrip.swift#L89-L93)
  - Folder-item action menus: [FilterBar.swift](../App/Oxys/FilterBar.swift#L180-L194) vs. [FolderFilterPopover.swift](../App/Oxys/FolderFilterPopover.swift#L225-L259)
- **Consolidation:** Add a small `AccessibilityAnnouncer` helper, have `reset()` call `shedMemory()`, collapse duplicate key/main observers and replay switch arms, and consider sharing one 160 px `GridThumbnailLoader`.

### L-06. Pure Domain and Formatting Helpers Placed in `App/Oxys/` (`B-72`)
- **Locations:** [LightTableModel.swift](../App/Oxys/LightTableModel.swift#L145-L167), `#L496-L608` (mirrored `undo()`/`redo()` bodies and preview navigation); [LightTableWindowView.swift](../App/Oxys/LightTableWindowView.swift#L57-L76) (`subtitle`, `sortTitle`); [SessionModel.swift](../App/Oxys/SessionModel.swift#L1087-L1110) (`lightTableTargetPhotos`); [AppStore.swift](../App/Oxys/AppStore.swift#L320-L346) (4 pending-open helpers); [SubfolderSelectorSheet.swift](../App/Oxys/SubfolderSelectorSheet.swift#L159-L178); [FolderFilterPopover.swift](../App/Oxys/FolderFilterPopover.swift#L166-L184); [SelectByView.swift](../App/Oxys/SelectByView.swift#L83-L118)
- **Consolidation:** Move pure query, navigation, and subtitle formatting into `Packages/Library/`, collapse `LightTableModel.undo()`/`redo()` into one helper, and collapse `AppStore`'s four `open*InNew*` methods onto one `enqueueOpen` helper.

---

## Non-Shipped Dev and Spike CLI Tools

These duplicates reside in benchmark or verification executables. They do not affect shipped app behavior, but drift can weaken regression checks.

| ID | Dev Tool Locations | Shipped Counterpart | Drift Noted |
| --- | --- | --- | --- |
| D-01 | [SimilaritySpike/main.swift](../Packages/Imaging/Sources/SimilaritySpike/main.swift#L79-L84), `#L580-L645`, `#L848-L878`, `#L987-L1054` | [SimilarityMatrix.swift](../Packages/Imaging/Sources/Imaging/SimilarityMatrix.swift#L32-L193), [FeaturePrint.swift](../Packages/Imaging/Sources/Imaging/FeaturePrint.swift#L42-L130), [LatencyStats.swift](../Packages/Diagnostics/Sources/Diagnostics/LatencyStats.swift#L19-L22), [Photo.swift](../Packages/Library/Sources/Library/Photo.swift#L9-L50) | Different percentile formula (rounded vs. nearest-rank) and different extension list (`srw`, `heif`, `png`). |
| D-02 | [PreviewSpike/main.swift](../Packages/Containers/Sources/PreviewSpike/main.swift#L38-L73) and [ExtractBench/main.swift](../Packages/Library/Sources/ExtractBench/main.swift#L208-L236) | ExifTool oracle helpers | Duplicated group/tag fallback table across two benchmark binaries. |
| D-03 | [RawSpike/main.swift](../Packages/Imaging/Sources/RawSpike/main.swift#L28-L36) and [ExtractBench/main.swift](../Packages/Library/Sources/ExtractBench/main.swift#L62-L88) | [RawDeveloper.swift](../Packages/Imaging/Sources/Imaging/RawDeveloper.swift#L77-L86) and [ExportMetadata.swift](../Packages/Imaging/Sources/Imaging/ExportMetadata.swift#L59-L83) | `RawSpike` skips `isLensCorrectionEnabled = false`; `ExtractBench` verifies only 3 of 11 `privateIPTCKeys`. |
