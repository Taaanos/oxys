# Light Table

A single, minimal sequencing window for editorial curation. Use it pre-edit on RAWs to choose a story before editing, and post-edit on exported JPEGs to finalize sequence order.

Design principle: keep one live Light Table per app session instead of a catalog of named boards. Never modify original files, never write extra files into photo folders, and never write custom Light Table metadata into XMP sidecars.

### B-49 · Light Table core model and session persistence

**Depends on:** B-25, B-31, B-34, M-09

> As a user, I want an ordered, undoable Light Table that remembers my sequence across restarts, so that I can curate photos across folders without building a catalog.

**Scope**
- Add pure value types in `Packages/Library`: `LightTableState`, `LightTableItem`, `LightTableColumns` (`one`, `two`, `three`, `auto`), and `LightTableSort` (`custom`, `captureTime`, `filename`, `rating`, `colorLabel`, with direction).
- Express every state change as a pure transition (`toggle`, `insert`, `move`, `nudge`, `remove`, `clear`, `setSort`, `setColumns`) returning explicit undo snapshots.
- Enforce toggle semantics: adding a selection inserts missing items; when every selected item is already on the table, toggle removes them.
- Guard against duplicate items by canonical identity. Treat RAW+JPEG pairs and Live Photo pairs as one item.
- Keep `customOrder` separate from the active sort mode. Switching to an automatic sort changes the displayed order only. Switching back to `custom` restores the saved manual sequence.
- When the user drags or nudges an item during an automatic sort, adopt the displayed order as the new `customOrder` and switch to `custom`. Undo restores the previous `customOrder` and sort mode.
- Persist the single Light Table in Application Support as lightweight session state. Retain missing or offline files as placeholder entries so the sequence order stays intact.
- Add unit tests and a seeded property test over random toggle, reorder, sort, and undo sequences. Print the failing seed.

**Acceptance criteria**
- [x] Toggling a mixed selection adds only missing items; toggling a fully present selection removes all of them.
- [x] Duplicate entries of the same photo or pair cannot exist on the Light Table.
- [x] Switching to an automatic sort and back to `custom` preserves the exact manual order.
- [x] Dragging or nudging during an automatic sort adopts the displayed order as `custom`, and undo restores the prior `custom` order and sort mode.
- [x] Quitting and relaunching Oxys restores the Light Table items, order, column mode, and sort mode.
- [x] Missing or disconnected files stay in place as placeholders instead of shifting sequence positions.
- [x] No files are written into photo folders and no custom Light Table keys are written to XMP sidecars.

---

### B-50 · Light Table window, sequence preview, and hand-off

**Depends on:** B-49, B-26, B-32, B-33, V-21, D-12, D-13

> As a user, I want a dedicated Light Table window where I can arrange photos and videos, preview sequence flow, tag keepers in XMP, and export in order.

**Scope**
- Add a native macOS Light Table window reachable from the Window menu and Command Bar (`ADR-016`).
- Bind `T` in Grid, Loupe, and Compare to toggle the active photo or selection in and out of the Light Table. Use `Y` in the Photo Mechanic preset.
- On a collapsed stack in Grid, toggle the cover photo only. Allow video items on the Light Table with their poster thumbnail and duration badge.
- Show a subtle Light Table badge on Grid cells and in Loupe for items currently on the Light Table.
- Keep Light Table items alive when the user closes their source folder window.
- Provide a column selector (`1`, `2`, `3`, `Auto`) and `-` / `=` thumbnail sizing:
  - `1` column checks vertical blog rhythm.
  - `2` columns checks book pairings and diptychs.
  - `3` columns checks Instagram profile grid balance.
  - `Auto` shows a neutral contact-sheet wall.
- Support drag-and-drop from Grid or Filmstrip, drag-and-drop reordering, `⌥←` / `⌥→` keyboard nudge, `⌫` remove (never deletes files on disk), and Clear Light Table (with confirmation when non-empty and undo).
- Open a lightweight full-window preview on `Space` inside the Light Table. Show a fitted image, video playback, cull keys, and a position counter. Let `←` and `→` step through the sequence in display order, and let `Esc` return to the Light Table grid (`ADR-013`).
- Support `⌘A` and standard cull keys (`0`–`5`, `6`–`9`, `X`) on selected Light Table items, writing XMP sidecars directly and syncing live with open folder windows.
- Support `⌘R` (Reveal in Finder), `⌘E` / `⌥⌘E` (Open in External Editor), and `⇧⌘E` (Export). Add a **Prefix filenames with sequence number (`01_`, `02_`, ...)** option to the Export sheet when exporting from the Light Table. Scale padding to 3+ digits at 100+ items. Export RAWs in the chosen format, and copy non-RAW photos and videos directly with APFS clone (`clonefile`) when possible.
- Add VoiceOver labels for sequence position, column mode, missing placeholders, and the Grid/Loupe membership badge.

**Open questions**
- `B-50/Q1`: Which shortcut opens or focuses the Light Table window? **Decided (`ADR-024`):** `⇧⌘L` opens or focuses the window. `T` toggles membership (`Y` in Photo Mechanic preset) because `B` chords belong to Target Set (`ADR-021`) and Stacks.
- `B-50/Q2`: Should Light Table mutations share the folder window's undo stack or use a Light Table window undo stack? **Decided (`ADR-024`):** Use a dedicated Light Table undo stack for table edits (`toggle`, `insert`, `move`, `nudge`, `remove`, `clear`, `sort-to-custom`), while XMP cull edits use the standard sidecar undo flow.

**Acceptance criteria**
- [x] Pressing `T` (`Y` in Photo Mechanic) in Grid, Loupe, or Compare toggles the target item or selection in and out of the Light Table and updates the Grid/Loupe badge.
- [x] Pressing `T` (`Y` in Photo Mechanic) on a collapsed stack toggles only the stack cover. Videos appear with poster thumbnails and duration badges.
- [x] Dragging from Grid or Filmstrip, dragging inside the Light Table, and pressing `⌥←` / `⌥→` reorder items smoothly.
- [x] Switching columns between `1`, `2`, `3`, and `Auto` reflows the Light Table without changing item order.
- [x] Pressing `Space` opens full-window sequence preview; `←` and `→` step in Light Table display order; `Esc` returns to the Light Table grid.
- [x] Closing a source folder window keeps its items visible and usable in the Light Table.
- [x] Rating or labeling selected Light Table items writes standard XMP sidecars and updates open folder windows immediately.
- [x] Exporting from the Light Table with sequence prefix enabled writes files named `01_...`, `02_...` in the displayed Light Table order.
- [x] Pressing `⌫` or Clear Light Table never deletes or modifies files on disk.

---

## Deferred Candidates (Validate After Real Trips)

Do not build these in v1. Revisit only after using `B-49` and `B-50` on at least three real shoots:
- Blank spacer slots for book facing-page alignment.
- Optional frame-fill aspect preview (1:1 / 4:5) for post-edit JPEGs.
- Optional paper-white canvas surface.
- Standard macOS Save / Open portable sequence list files (`.oxys-sequence` or plain path list).
