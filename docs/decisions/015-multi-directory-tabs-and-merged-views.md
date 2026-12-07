# ADR-015: Multi-directory tabs, windows, merged views, and subfolder selector

- **Date:** 2026-12-07
- **Status:** Accepted
- **Supersedes:** ADR-004
- **Area:** architecture
- **Affects:** B-25..B-29, Library, App/Oxys

## Context

Photographers often split one event across camera or date directories, such as `2026/02026/a7c/photos/raw/` and `2026/02026/zv1/photos/raw/`. They need to open those folders in separate tabs, separate full-screen windows, or one merged culling view. Opening a high-level directory safely also requires excluding folders such as `non-raw/` or `video/` before loading.

## Decision

1. **Native macOS tabs and tear-out windows:** Replace the single `Window` scene in `OxysApp.swift` with `WindowGroup`. Use native `NSWindowTabGroup` tabs so any tab can detach into its own full-screen window and re-dock.
2. **Split app state from session state:** Split `AppModel` into app-wide `AppStore` and per-window/tab `SessionModel`. `AppStore` holds keymaps, editors, recents, the shared `FolderSource` registry, and the shared memory-budgeted image cache. `SessionModel` holds view controllers, filter/sort state, selection, per-tab `UndoStack`, Focus Mode, and modal overlays.
3. **Shared live folder sources and menu routing:** `AppStore` owns one live `FolderSource` per open folder URL with one `FolderWatcher` and one `SidecarWriter`. Multiple tabs or merged views can reference the same `FolderSource` with instant rating sync and no write conflicts. Route `TableCommands` to the active window via `@FocusedValue`.
4. **Diff-token folder labels:** Strip both the common path prefix and the common path suffix across open folders to produce short labels (for example, `a7c` and `zv1`). Display the full path on hover and in the Inspector.
5. **Non-destructive merging and separation:** Sidecars always stay next to each original photo on disk. Default Merge combines the selected tabs into one merged tab and closes the originals. Shared live sources also allow opening a merged view while keeping original tabs open. Support Separate (merged tab into individual tabs) and Remove (drop one folder).
6. **Active tab memory management:** Enforce no tab count cap or warning. Share one budgeted image cache in `AppStore`, shed decoded pixel buffers for background or occluded tabs, and lazy-load background tabs.
7. **Automatic safe subfolder selector:** Opening a folder with direct photos opens immediately with no selector. Opening a folder with zero direct photos and photo-bearing subfolders automatically opens a safe, cancelable `FolderTreeScanner` and SwiftUI `OutlineGroup` selector. Provide a `RAW only` toggle, a name filter, `Open as Tabs`, and `Open Merged`, without adding an extra top-level menu command.
8. **Badge-free Grid and merged-view controls:** Keep Grid thumbnails free of folder badges. Show folder labels in the Filter Bar folder filter, Loupe info strip, Inspector, and optional Grid section headers when sorted by Folder.
9. **Configurable bursts and merged export:** Let the user configure burst grouping as per-folder or across merged folders. Offer two export layouts when merged: a single flat directory (with collision renaming) or mirrored disambiguated relative subfolders.
10. **Session restore prompt:** Restore single-folder sessions automatically on launch. Prompt (`Restore Session (N folders)` vs `Start Fresh`) when the previous session had multiple tabs, multiple windows, or merged folders.

## Consequences

- `Packages/Library` generalizes `FolderModel` to multiple source URLs, adds `FolderSource`, `FolderLabeler`, `FolderTreeScanner`, and folder-aware sorting/filtering.
- `App/Oxys` refactors `AppModel` into `AppStore` and `SessionModel` and adds native multi-window tabbing and sheet/popover UIs.
- Background pixel shedding keeps the memory footprint within the `P-04` budget even when many tabs are open.
- `ADR-004` is superseded by this decision while preserving direct immediate opening for folders that contain photos directly.
