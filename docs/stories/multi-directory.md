# Multi-directory, tabs, and merged views

Architecture decision: [ADR-015](../decisions/015-multi-directory-tabs-and-merged-views.md).

This feature adds multi-folder support across two clear layers:
- **`Packages/Library` (functional core):** Shared live `FolderSource` instances, multi-folder `FolderModel`, pure diff-token labeling (`FolderLabeler`), folder sorting/filtering, configurable burst grouping, and safe `FolderTreeScanner`.
- **`App/Oxys` (imperative shell):** App-wide `AppStore` and per-window/tab `SessionModel`, native macOS `WindowGroup` tabs and tear-out windows, `@FocusedValue` menu routing, active memory shedding, merged-view UI, safe `OutlineGroup` selector, merged export layouts, and launch session prompt.

### B-25 · Core multi-folder model, shared live source, and diff-token labels

**Depends on:** M-01, M-08, M-10, M-20

> As a photographer, I want Oxys to model multiple live folders safely with clear short names, so that separate tabs and merged views stay in sync and never clash.

**Scope**
- Introduce `FolderSource` per open folder URL holding photos, decisions, one `FolderWatcher`, one `SidecarWriter`, and per-folder read-only/failure state.
- Generalize `FolderModel` to an ordered list of source folders (`folders: [URL]`) backed by `FolderSource` references, aggregating photos and per-folder banners.
- Implement pure `FolderLabeler` diff-token disambiguation: strip shared prefix and shared suffix path segments across a folder set (for example, `a7c` and `zv1`, not `a7c/photos/raw`), handling single-folder and multi-segment differences cleanly.
- Add `SortKey.folder` and `SortKey.folderThenCaptureTime` plus a source-folder filter set to `PhotoFilter`.
- Make burst grouping (`BurstGrouping`) configurable between per-folder and across-merged-folders timestamp grouping.
- Add unit tests and a seeded property test in `LibraryTests` (printing the failing seed) covering diff-token labeling, multi-folder sorting/filtering, and live decision sync.

**Acceptance criteria**
- [x] Two `FolderModel` instances referencing the same `FolderSource` reflect rating, label, reject, and external XMP changes immediately without duplicate sidecar writers.
- [x] `FolderLabeler` produces unique diff-token labels for identical leaf folders (such as `2026/02026/a7c/photos/raw` and `2026/02026/zv1/photos/raw` -> `a7c`, `zv1`).
- [x] `PhotoFilter` filters by source folder and sorts by `Folder` and `Folder, then Capture Time`.
- [x] Burst grouping respects the per-folder vs across-folders setting when photos come from multiple directories.
- [x] `LibraryTests` passes unit and seeded property tests for `FolderLabeler`, `PhotoFilter`, and `FolderSource` sync.

**Decisions**
- **Decided:** Keep `Photo.id` as its full file `URL` so identical filenames across cameras never collide.
- **Decided:** Share one `FolderSource` per folder URL so original tabs and merged views can remain open simultaneously with zero sidecar conflicts.
- **Decided:** Strip both shared prefix and shared suffix path segments in `FolderLabeler` to isolate distinguishing tokens.
- **Decided:** Default `BurstScope` to `.acrossFolders` in merged views so photos across directories group as one shoot unless switched to `.perFolder`.

---

### B-26 · Multi-window architecture, native macOS tabs, and memory management

**Depends on:** B-25, M-05, M-13, P-04

> As a photographer, I want native macOS tabs that I can tear out into full-screen windows without exhausting memory, so that I can cull multiple camera folders side by side.

**Scope**
- Split `AppModel` into app-wide `AppStore` (keymaps, editors, recents, `FolderSource` registry, shared budgeted image cache) and per-window/tab `SessionModel` (controllers, filter/sort, selection, per-tab `UndoStack`, Focus Mode, modal overlays).
- Switch `OxysApp.swift` from `Window` to `WindowGroup` using native `NSWindowTabGroup` tabs so any tab detaches into an independent full-screen window and re-docks.
- Publish the active `SessionModel` via `.focusedSceneValue` and route `TableCommands` through `@FocusedValue` so the menu bar follows the active window or tab.
- Add `File` menu commands in `CommandTable`: `Open…` (`⌘O`), `Open in New Tab…` (`⇧⌘O`), `Open in New Window…` (`⌥⌘O`), and `Add Folder to View…`.
- Share one memory-budgeted decoded image cache in `AppStore`, shed decoded pixel buffers when a tab moves to the background or becomes occluded, and lazy-load background tabs.
- Verify Focus Mode (`⇥`) and toolbar collapse behavior alongside the native tab bar.

**Acceptance criteria**
- [x] Multiple folders open as native macOS tabs in one window (`Window` menu tab actions and `⌃⇥` work).
- [x] Dragging a tab out creates a standalone window that enters full screen independently and can re-dock into a tab bar.
- [x] Menu bar actions, shortcuts, and `⌘Z` undo apply strictly to the focused window/tab.
- [x] Background or occluded tabs release decoded pixel buffers and stay within the shared `P-04` memory budget with no hard tab limit.
- [x] Focus Mode (`⇥`) collapses window chrome cleanly without breaking tab-bar layout.

**Decisions**
- **Decided:** Manage tab memory via a shared budgeted cache, background pixel shedding, and lazy loading instead of capping or warning on tab counts.
- **Decided:** Keep `UndoStack` per tab (`SessionModel`) so `⌘Z` undoes actions performed in the active tab.

---

### B-27 · Merge, separate, and merged-view UI

**Depends on:** B-26, M-12, M-18, M-20

> As a photographer, I want to merge folders, separate tabs, filter by directory, and choose how dropped folders open, so that multi-camera culling stays fast and non-destructive.

**Scope**
- Add commands to merge open tabs (default combines selected tabs into one merged tab and closes originals; also allow opening a merged view while keeping originals open via `FolderSource`).
- Add commands to separate a merged tab back into individual tabs and to remove one folder from a merged view.
- Add a folder filter control (diff-token pills or dropdown with full-path hover tooltips) to `FilterBar` when 2 or more folders are present.
- Keep Grid thumbnails free of folder badges; add optional section headers in Grid when sorted by `Folder`.
- Display the photo's diff-token label and full path in the Loupe info strip and Inspector.
- Present a compact native choice popover (`Open in New Tab`, `Open in New Window`, `Add to Current View`, `Replace Current Tab`) when dropping a folder onto an open window or opening from Finder while a folder is already open.

**Acceptance criteria**
- [x] Merging two tabs creates a non-destructive merged session without moving files or sidecars on disk.
- [x] Default Merge closes the source tabs into the merged tab; the alternative action keeps original tabs open and synced.
- [x] Separating a merged tab restores one tab per folder; removing one folder drops only its photos from the view.
- [x] Filter Bar filters by diff-token folder pills, Loupe and Inspector show the source folder label/path, and Grid thumbnails stay badge-free.
- [x] Dropping a folder onto an open window or opening from Finder shows the 4-action choice popover.

**Decisions**
- **Decided:** Keep Grid thumbnails clean with no folder badges; show folder identity in Filter Bar, Loupe info strip, Inspector, and optional Folder-sort headers.
- **Decided:** Combine and close original tabs on default Merge while supporting separate merged windows through shared `FolderSource`.

---

### B-28 · Safe nested-directory selector

**Depends on:** B-26, B-27

> As a photographer, I want to open a year or event folder and exclude `non-raw` or `video` subfolders safely, so that Oxys loads only the folders I want to cull.

**Scope**
- Implement off-main-thread, cancelable `FolderTreeScanner` in `Packages/Library` that skips hidden files, AppleDouble `._*` files, symbolic links, and zero-photo directories (such as `video/`), counting RAW and non-RAW files per folder.
- Open folders that contain direct photos immediately without showing the selector.
- Automatically trigger the selector sheet when opening a folder with zero direct photos and photo-bearing subfolders (no extra `Open Subfolders…` menu item).
- Build a SwiftUI `.sheet` backed by `OutlineGroup` with tri-state checkboxes, per-folder RAW/JPEG counts, a `RAW only` toggle (`PhotoFormat.isRaw`), a name search/exclude filter, and footer actions (`Open as Tabs`, `Open Merged`).
- Add unit tests in `LibraryTests` verifying `FolderTreeScanner` safety (symbolic link loops, hidden files, empty/video-only folders, deep nesting, cancellation).

**Acceptance criteria**
- [x] Opening a leaf photo folder opens directly with no selector sheet.
- [x] Opening a parent directory with zero direct photos (such as `2026/` or `02026/`) automatically opens the tree selector without hanging the UI.
- [x] Folders with zero supported photos (such as `video/`) are excluded automatically; symbolic links cannot cause infinite recursion.
- [x] Toggling `RAW only` or filtering by folder name excludes `non-raw/` folders before Oxys loads EXIF or sidecars.
- [x] `Open as Tabs` opens one tab per checked folder; `Open Merged` opens all checked folders in one merged view.

**Decisions**
- **Decided:** Trigger the selector automatically only when a folder has zero direct photos and photo-bearing subfolders; do not add a separate `Open Subfolders…` menu item.
- **Decided:** Exclude zero-photo folders and symbolic links during the fast filename scan so large trees stay responsive and safe.

---

### B-29 · Merged-view export options and multi-session restore prompt

**Depends on:** B-27, V-15, V-21

> As a photographer, I want to export merged culls flat or mirrored by folder and choose whether to restore large multi-tab sessions on launch, so that exports stay organized and relaunches stay fast.

**Scope**
- Add an export layout option in `ExportPanel` when 2 or more folders are in the active session: `Single folder` (flat destination using `SafeWrite` `-1`/`-2` collision renaming) or `Mirror source folders` (subfolders built from disambiguated relative paths so identical `raw/` folders do not collide).
- Extend session persistence to record open windows, tabs, and merged folder lists.
- Restore single-folder sessions automatically on launch, matching existing `V-15` behavior.
- Prompt on launch (`Restore Session (N folders)` vs `Start Fresh`) whenever the previous session had multiple tabs, multiple windows, or merged folders.
- Add unit tests in `LibraryTests` for mirrored export relative paths and launch restore prompt classification.

**Acceptance criteria**
- [ ] Exporting from a merged view lets the user choose between `Single folder` (collision-safe renaming) and `Mirror source folders`.
- [ ] Mirrored export writes `a7c` and `zv1` outputs into distinct relative subfolders even when both leaf folders are named `raw`.
- [ ] Relaunching after a single-folder session restores automatically without prompting.
- [ ] Relaunching after a multi-tab, multi-window, or merged session presents `Restore Session (N folders)` and `Start Fresh`.
- [ ] Choosing `Start Fresh` opens cleanly without loading the previous multi-folder tabs.

**Decisions**
- **Decided:** Use disambiguated relative paths for mirrored exports so identical leaf names never overwrite or mix files.
- **Decided:** Prompt before restoring multi-tab or merged sessions to avoid unexpected work on relaunch while keeping single-folder resume instant.
