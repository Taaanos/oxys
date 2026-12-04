# Phase 2d: Usage fixes & polish

Collected from real culling sessions (Tier 1).

### V-25 · Reset filters when opening a new folder (I6)

**Depends on:** M-20, V-15

> As a photographer, I want the filter to reset whenever I open a new folder, so that a filter from the previous shoot doesn't hide photos in the new one.

**Scope**
- Reset `filter = PhotoFilter()` inside `FolderModel.open(_:restoring:)` (`Packages/Library/Sources/Library/FolderModel.swift`).
- Keep `restoreLate(_:)` restoring the saved sort order (`sortKey`, `ascending`) when reopening a folder with a saved session, while leaving filter criteria (`stars`, `labels`, `noLabel`, `rejects`, `search`, `isOn`) cleared as specified in [PRD.md](../../PRD.md).
- Leave the Filter Bar's open/closed state (`showFilterBar`) as the user left it, and keep `File > Reload` preserving the active filter.

**Acceptance criteria**
- [ ] Opening a new folder while a filter (stars, label, reject, or search text) is active clears the filter and shows all photos in the new folder.
- [ ] Reopening a folder with a saved session restores its sort order without restoring a narrowing filter.
- [ ] `File > Reload` on the current folder keeps the active filter intact.
- [x] Unit test in `LibraryTests` covering filter reset on `FolderModel.open`.

**Decisions**
- **Decided:** Keep Filter Bar visibility (`showFilterBar`) unchanged on folder open, and keep `File > Reload` preserving the current filter.

### V-26 · Standard text editing and defocus in filter search (I7)

**Progress:** needs live check

**Depends on:** M-20, M-05

> As a photographer, I want `⌘A` (and standard editing shortcuts) to work inside the filter search box, and clicking outside the box to return focus to the photos.

**Scope**
- When a text field editor (`NSTextView` with `isEditable || isFieldEditor`) is first responder, route `⌘A` (and `⌘Z` / `⌘C` / `⌘V` / `⌘X`) to the responder chain (`NSResponder.selectAll(_:)`, etc.) rather than `AppModel`'s `select.all` / `edit.undo` photo commands.
- Resign first responder from the filter search field (`releaseKeyboardFromFilterBar()`) on mouse-down outside the search box: Grid cells and empty Grid background, FilmStrip, Compare panes, and Inspector.

**Acceptance criteria**
- [ ] With the filter search field focused, `⌘A` selects all text in the search field (not all photos in the folder).
- [ ] `⌘Z`, `⌘C`, `⌘V`, and `⌘X` act on the search text while the field is focused.
- [ ] Clicking on a Grid cell, Grid background, FilmStrip, Compare pane, or Inspector removes focus from the search box so bare cull/navigation keys work immediately.

**Decisions**
- **Decided:** Dispatch `⌘A`, `⌘C`, `⌘V`, `⌘X`, `⌘Z`, and `⇧⌘Z` directly to the responder chain via `NSApp.sendAction(_:to:from:)` in `CommandCenter.route(_:)` when an `NSTextView` (`isEditable || isFieldEditor`) is first responder, consuming the key-down before menu-bar equivalents (`select.all`, `edit.undo`, `edit.redo`, `info.copy`) can intercept it.
- **Decided:** Resign first responder from the field editor on `mouseDown` in `GridCellView`, `GridCollectionView`, and `FilmStripCollectionView`, and on tap in `CompareScreen`, `InspectorView`, and `AppModel.activateInspector(at:)`.

### V-27 · Rename "Keep Zoom Between Photos" to "Sticky Zoom" (I19)

**Depends on:** M-15

> As a photographer, I want the `⌥Z` command to be named "Sticky Zoom" so it matches how I think about the feature.

**Scope**
- Rename `"Keep Zoom Between Photos"` to `"Sticky Zoom"` in `CommandTable` (`Packages/Commands/Sources/Commands/CommandTable.swift`), and update any matching references in docs or tests.

**Acceptance criteria**
- [x] View menu and Cheat Sheet (`?`) display `"Sticky Zoom"` for `zoom.sticky` (`⌥Z`).
- [x] `make test` and `make build` pass.

### V-28 · Spike + fix: ZV-1 ARW edge distortion with lens correction (Bug 1)

**Progress:** spiked on macOS 27.2.1; edge streaks no longer reproduce upstream; regression test added

**Depends on:** V-19

> As a photographer, I want Sony ZV-1 RAWs with lens correction enabled to render clean edges without messed-up sides.

**Scope**
- **Prerequisite:** Copy `/Users/thanos/Pictures/KG/ZV1 Photos/DSC00170.ARW` into the git-ignored `TestData/` before starting.
- Spike with `RawSpike lens` on `DSC00170.ARW` to inspect `CIRAWFilter.outputImage.extent`, Sony crop/distortion metadata, and border pixels when `isLensCorrectionEnabled = true`.
- Implement the fix (e.g., cropping to the valid active image extent or handling `CIRAWFilter`'s edge behavior) and add a regression check.

**Acceptance criteria**
- [x] `DSC00170.ARW` with lens correction enabled renders clean edges in Loupe and Compare without stretched or corrupted side pixels. (Spiked on macOS 27.2.1: decoder output extent is 5472×3648 at (0, 0), identical to nativeSize; edge streak ratios around 1.0; verified clean in live app by user.)
- [x] Other lens-corrected RAWs in `TestData/` (e.g., DJI DNG, ZV-1 `DSC01014.ARW`) continue to pass `LensCorrectionTests`.

**Decisions and checks**
- **Original bug:** User screenshot showed ~40 pt (80 px) horizontal streaks on the left edge in Loupe at Fit 51%, caused by an upstream `CIRAWFilter` coordinate warp clamping to the boundary during lens correction.
- **Upstream fix:** On macOS 27.2.1 (26B131), the bug is no longer reproducible in `CIRAWFilter`, `LoupeGPU` or in the live app.
- **No artificial inset crop applied:** Rather than cropping field-of-view from all lens-corrected cameras for an upstream bug that is now resolved, we keep full sensor coverage.
- **Regression test:** Added `LensCorrectionTests.zv1EdgesHaveNoClampStreaksWithCorrection` (plus checks on `DSC01014.ARW` and DJI FC8482 DNG) asserting `edgeStreakRatio > 0.5` across all 4 edges. Clamped borders fail this test with ratio 0.0 (verified).
- **Spike tool updated:** `RawSpike lens` now computes and prints edge streak ratios for both correction on and off.
- **Documentation:** Updated `docs/spikes/lens-correction.md` with ZV-1 findings.

### V-29 · Shortcut for lens correction (I11)

**Depends on:** V-19, M-05

> As a photographer, I want a keyboard shortcut to toggle RAW lens correction on and off, so I can check geometry and corners without opening Settings.

**Scope**
- Add `zoom.lensCorrection` to `CommandTable` (`Packages/Commands/Sources/Commands/CommandTable.swift`) in the View menu (proposed default key: `⌥L`, since `L` is reserved for Lights Out and `⌘L` is Toggle Filters).
- Register the handler in `AppModel`: toggle `rawLensCorrection` in `UserDefaults`, re-develop the current RAW in place (Loupe/Compare), and show `"Lens correction on"` / `"Lens correction off"` in the HUD and VoiceOver announcement.
- Update `Settings → RAW` note to mention the shortcut via `center.keyPhrase`.

**Acceptance criteria**
- [x] Pressing `⌥L` (or choosing View → Lens Correction) toggles RAW lens correction, re-develops the current RAW in place, and updates the Inspector's Lens correction row.
- [x] Command appears in the View menu, Cheat Sheet (`?`), and `Settings → Keys` for remapping.
- [x] Disabled/no-op when `RAW decode` is set to `Never`.

### V-30 · Export format labels and JPEG/HEIC quality sliders (I12, I13)

**Depends on:** V-21

> As a photographer, I want clear format labels and compression quality sliders in the export panel, so I can trade file size against quality for developed JPEGs and HEICs.

**Scope**
- Rename format menu items in `ExportPanel` (`App/Oxys/ExportPanel.swift`):
  - `Embedded JPEG (camera preview, fastest)`
  - `Developed JPEG (best compatibility)`
  - `Developed HEIC (best compression)`
- Add a Quality slider (`50%`–`100%`, with percentage readout) in `ExportPanel` when `Developed JPEG` or `Developed HEIC` is selected, reading and persisting `exportJPEGQuality` (default `0.92`) and `exportHEICQuality` (default `0.80`) in `UserDefaults`.
- Hide or disable the quality slider when `Embedded JPEG` is selected (since embedded JPEGs are copied byte-for-byte).

**Acceptance criteria**
- [x] Format menu displays the updated compatibility/compression labels.
- [x] Switching between `Developed JPEG` and `Developed HEIC` shows and persists each format's own quality slider value (`50%–100%`).
- [x] Selecting `Embedded JPEG` hides or disables the quality slider.
- [x] Exported files reflect the chosen quality setting (`DevelopedRenderer.encode` uses the slider value).

### V-31 · Spotlight-style searchable and executable shortcut panel (I14)

**Depends on:** M-23, D-03

> As a photographer, I want to search the `?` shortcut panel and press Return to run a command directly, like Spotlight, so I can both discover shortcuts and trigger rarely-used actions fast.

**Scope**
- Add a search field at the top of `CheatSheetView` (`App/Oxys/CheatSheetView.swift`), focused automatically when `?` opens.
- When the search query is empty, display the full grouped shortcut list for the current mode as today.
- When typing a query, filter commands across the command table by title or shortcut label, with `↑`/`↓` moving a selection highlight and `Return` executing the highlighted enabled command and closing the sheet.
- `Esc` (or `?` when search is empty) closes the sheet.

**Acceptance criteria**
- [x] Opening `⌘K` focuses the search field; typing filters commands live by name, group, or shortcut.
- [x] `↑`/`↓` moves the highlight through enabled matching commands; `Return` runs the selected command (`.perform`) and dismisses the bar.
- [x] Disabled commands are shown dimmed and non-selectable, and cannot be executed via `Return`.
- [x] Pressing `Esc` (or `⌘K`) closes the bar and returns keyboard focus to the canvas.

**Decisions & notes**
- Replaced `?` with `⌘K` (`Shortcut(.position(.k), [.command])`) and renamed `help.cheatsheet` to `"Command Bar"`.
- Scoped to commands available in the current `ViewMode`, displaying SF Symbols, dynamic titles, and toggle checkmarks (`isOn`).
- Anchored in the top-third of the window (`540pt` wide, `.glassEffect(.regular)`) and shrinks to fit filtered results.

### V-32 · Photo context menu, Copy Path, and AirDrop (I5, I10, I3)

**Depends on:** M-19, M-21, V-12, V-21

> As a photographer, I want a right-click context menu on any photo to rate, reveal in Finder, copy its file path, AirDrop the original file, or open it in an editor.

**Scope**
- Attach a right-click `NSMenu` (built from `CommandCenter` / `AppModel` actions) to photo items in Grid (`GridCellView`), Loupe (`LoupeView`), Compare (`CompareScreen`), and FilmStrip.
- Right-clicking an unselected photo makes it the active/target photo; right-clicking inside an existing selection acts on the whole selection.
- Menu items:
  - Rate (`1–5 Stars`, `Clear Rating`), `Reject`, Label (`Red`–`Purple`)
  - `Reveal in Finder` (`⌘R`)
  - `Copy Path` (new command `file.copyPath`, default `⌥⌘C`; copies newline-separated POSIX paths of `cullTargets`)
  - `Share via AirDrop…` (`NSSharingService(named: .sendViaAirDrop)` sending the original file URLs on disk, e.g. `.ARW`/`.DNG`)
  - `Edit in <Default Editor>` (`⌘E`) and `Edit In` submenu
  - `Export…` (`⇧⌘E`)

**Acceptance criteria**
- [x] Right-clicking any photo in Grid, Loupe, Compare, or FilmStrip opens the context menu and acts on the clicked photo or current selection.
- [x] `Copy Path` (and `⌥⌘C`) copies the file path(s) to the pasteboard and shows a HUD confirmation (`"Copied path"` / `"Copied N paths"`).
- [x] `Share via AirDrop…` opens the macOS AirDrop sheet with the original file URL(s) on disk.
- [x] `file.copyPath` is in `CommandTable` and appears in the File/Photo menu and Cheat Sheet.

### V-33 · Clean color label circles respecting Differentiate Without Color (I16)

**Depends on:** M-06, D-13

> As a photographer, I want color labels on photos to appear as clean colored circles without letters, while still showing letters when macOS "Differentiate Without Color" is enabled.

**Scope**
- Update `LabelChip` (Info Strip / Rating Corner) and the Grid/FilmStrip capsule mark drawing (`GridScreen.swift`, `GlassCell.swift`) to draw a clean colored circle (matching `FilterBar` swatches) instead of a lettered square by default.
- Observe `NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor` (and `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`): when enabled, render the label letter (`R`, `Y`, `G`, `B`, `P`) inside the mark so color is never the sole indicator for users who need it.
- Keep VoiceOver labels unchanged (announcing the color name).

**Acceptance criteria**
- [x] With Differentiate Without Color off, color labels render as clean colored circles in Loupe, Compare, Grid, and FilmStrip.
- [x] With Differentiate Without Color on, color labels render with their letter (`R`, `Y`, `G`, `B`, `P`).
- [x] Contrast on dark glass (`Plate.glassOpacity`) and Grid/FilmStrip capsules remains readable.

### V-34 · Trackpad swipe and pinch navigation (I18)

**Depends on:** M-12, M-15

> As a photographer on a MacBook trackpad, I want natural swipe and pinch gestures to step through photos and move between Grid and Loupe.

**Scope**
- In `LoupeView` when `zoom == .fit`, recognize a two-finger horizontal swipe (`scrollWheel` with `phase` / momentum coalescing, or `NSSwipeGestureRecognizer`) to step `nav.previous` / `nav.next` once per gesture.
- Keep two-finger scroll panning when zoomed in (`zoom != .fit`).
- Optional/complementary: pinch-in at `Fit` in Loupe transitions to Grid (`view.grid`); pinch-out on a cell in Grid opens it in Loupe (`view.loupe`).

**Acceptance criteria**
- [x] In Loupe at `Fit`, swiping left/right with two fingers advances one photo per swipe without skipping multiple frames.
- [x] When zoomed in (`zoom != .fit`), two-finger scrolling pans the image as before without triggering photo navigation.
- [x] Pinch-to-zoom in Loupe and Compare continues to zoom smoothly around the pointer.

### V-35 · HIG window chrome, empty states, and quit alert

**Depends on:** M-01, M-11, M-13

> As a Mac user, I want the window title bar, empty/loading/error states, and unsaved-decisions quit alert to follow Apple's macOS HIG.

**Scope**
- Hide the redundant `"Oxys"` window title when no folder is open (`NSWindow.titleVisibility = .hidden`) while keeping `"Oxys"` in the Window menu, and set `NSWindow.representedURL` when a folder is open so the native document proxy icon and `⌘`-click path menu appear.
- Update `EmptyStateView` to native `ContentUnavailableView` states with iconography, clear hierarchy, an action button (`Open Folder…` / `Open Another Folder…`), and a `ProgressView` spinner while opening, preserving `LaunchMetrics.reportFirstWindow()`.
- Set `alert.alertStyle = .warning`, format the unsaved count, and label the quit button `"Quit Anyway"` in `AppModel.confirmQuit()`.

**Acceptance criteria**
- [x] Opening and closing folders updates `titleVisibility` and `representedURL` without recreating SwiftUI canvas state.
- [x] `make build` succeeds with zero warnings and `make launch-time` passes under 1,000 ms.

### V-36 · HIG menu bar naming, submenus, Command Bar `?` alias, and context menu Share

**Depends on:** M-05, M-23, D-10, V-32

> As a photographer, I want clean menu bar titles without redundant checkmarks or status parentheticals, proper submenus for Peaking Mode and Info Overlay, `?` alongside `⌘K` for Command Bar, and standard SF Symbols and Share submenu in photo context menus.

**Scope**
- Extend `MenuPlacement` with optional `submenu` and add `CommandTable.menuNodes(in:)` so consecutive submenu items coalesce and separate toggle choices from action items with a divider.
- Make panel visibility commands (`filter.bar`, `info.decision`, `info.truthBadge`, `info.histogram`, `info.inspector`, `view.filmstrip`) stateless `Show …` / `Hide …` actions without checkmarks, rename `zoom.raw` / `zoom.rawAlways` to `Develop RAW` / `Always Develop RAW`, remove conversational parentheticals, and add `Peaking Mode` and `Info Overlay` submenus.
- Fix `TableItems` to read `center.title(for:)` on toggle items too.
- Add `?` alias and ellipsis to `Command Bar…` (`help.cheatsheet`), keeping `⌘K` primary and allowing `?` typing once Command Bar search has text.
- Add SF Symbols to file/hand-off commands and `PhotoContextMenu` roots, and replace hardcoded AirDrop with `NSSharingServicePicker.standardShareMenuItem`.

**Acceptance criteria**
- [x] `CommandsTests` unit tests and seeded `MenuNodesPropertyTests` pass.
- [x] `make build` succeeds with zero warnings and `make keys-selftest` passes (`done failures=0`).

### V-37 · HIG Settings tabs, grouped forms, and native default-editor picker

**Depends on:** M-22, V-06, V-07, V-12

> As a user opening Settings (`⌘,`), I want a clean 6-tab Settings window with consistent grouped forms, section footers, and native macOS controls.

**Scope**
- Consolidate the 8 Settings tabs into 6 (`General`, `Keys`, `RAW`, `Analysis`, `Memory`, `Editors`) at `540 pt` width by folding `Sidecars` into `General` and combining `Peaking` and `Clipping` into `Analysis`.
- Use `.formStyle(.grouped)` consistently across every pane (including `EditorsPane`), move explanatory notes out of form rows into `Section` `footer:`s or two-`Text` `Toggle` labels, and replace fake `Image` radio buttons in `EditorsPane` with a native `Picker("Default editor", ...)` plus app icons.

**Acceptance criteria**
- [x] All 6 Settings tabs build cleanly with `.formStyle(.grouped)` and no deprecated/custom radio button hacks.
- [x] `make build` succeeds with zero warnings and `make keys-selftest` passes with the Settings window.

### V-38 · HIG inline search fields, transient clipping popover, and glass Select-By overlay

**Depends on:** M-19, M-20, M-22, D-03, V-07

> As a photographer, I want search fields with inline clear affordances, a clearly separated filter Reset button, a transient clipping popover without a redundant Done button, and a centered glass Select-By overlay.

**Scope**
- Add `InlineSearchField` (`App/Oxys/InlineSearchField.swift`) and use it in `FilterBar` and `Settings → Keys`.
- Move `FilterBar`'s whole-filter clear action to an explicit `"Reset"` button grouped with the filter controls so it cannot be mistaken for clearing only the filename search.
- Remove the redundant `"Done"` button from `ClippingThresholdsPopover` (`App/Oxys/ClippingViews.swift`) while preserving `Esc`, `Return`, and click-outside dismissal.
- Replace the unanchored `NSPopover` for `⌥⌘A` (`Select by Rating or Label…`) with a `ModalOverlay.selectBy` Liquid Glass floating palette (`SelectByView`), wired through `CommandCenter.modalKey` using physical keys.

**Acceptance criteria**
- [x] Filter search and Keys search display magnifying glass + inline clear button while preserving `V-26` text-editing and `Esc` defocus behavior.
- [x] `ClippingThresholdsPopover` dismisses on click outside, `Esc`, and `Return` with no `"Done"` button.
- [x] `⌥⌘A` opens the centered glass `SelectByView` palette, supports live keyboard/pointer selection, and closes on `Return`, `Esc`, `⌥⌘A`, or backdrop click.

### V-39 · Export file size estimation and max-file-size cap (JPEG/HEIC)

**Depends on:** V-21, V-30

> As a photographer exporting developed JPEG or HEIC photos for sharing, I want an accurate live file size estimate for the chosen quality and an optional per-photo max file size cap that picks compression automatically.

**Scope**
- Extend `DevelopedRenderer.encode` to allow full `0.0...1.0` quality and add `PerfEvent.exportEstimate`.
- Add `ExportSizingMode`, `ExportSizing`, `ExportEstimateState`, `ExportSizeFormatter` (decimal MB/KB/GB single-integer estimate), and `SizeCappedSolver` (binary search over integer quality percents with floor fallback) in `Packages/Library/Sources/Library/ExportSizing.swift`.
- Refactor `DevelopedExporter` metadata preparation and encoding so `ExportSizeEstimator` runs the exact same JPEG/HEIC + metadata/segment path on up to 3 evenly spaced RAW samples (within a 600 MB pixel budget) and extrapolates batch totals.
- Update `ExportCommon`, `DevelopedExporter`, and `ExtractBench` (`--max-mb=N`) to support `ExportSizing` and record files that hit minimum quality above the cap in `ExportSummary.exceededMaxFileSize`.
- Update `ExportPanel` with a `Compression:` segmented control (`Quality` / `Max File Size`), live debounced `Estimated size:` readout + spinner, and `Max size:` field + stepper, plus a calm HIG notice in `ExtractJob` (`ExtractPlate` + spoken summary) when files hit the minimum-quality floor.

**Decisions**
- **Formats:** Developed JPEG and Developed HEIC only (no JXL).
- **Estimation:** Sample up to 3 RAWs, extrapolate total, and display a single integer value (`~800 KB` for 1 photo, or `~6 MB total (7 photos, ~800 KB each)` for a batch).
- **Max file size cap:** Decimal MB (`1 MB = 1,000,000 bytes`) with numeric field and stepper (no presets).
- **Floor behavior:** Quality-only (never silently resize); save at minimum achievable size and show a calm notice.

**Acceptance criteria**
- [x] `ExportSizingTests` unit tests, real JPEG/HEIC `ImageIO` round-trip tests, and seeded property test pass; `DevelopedExporterTests` floor-tracking test passes (`make test`).
- [x] `make build` (Release arm64) succeeds with zero compiler warnings under Swift 6 strict concurrency.
- [x] Live `⇧⌘E` `NSOpenPanel` visual layout, live estimation scrubbing, and summary plate floor notice checked in the running app.

---

