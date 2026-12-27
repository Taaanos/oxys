# ADR-024: Light Table Sequencing Window

- **Date:** 2026-12-27
- **Status:** Accepted
- **Legacy ID:** —
- **Area:** culling, storage, ux
- **Affects:** B-49, B-50, Library, Commands, App/Oxys

## Context

Photographers need a minimal sequencing window to curate a story before editing RAWs or after exporting JPEGs.
Existing `B` chords are already bound to Target Set (`ADR-021`) and Stacks.
The Light Table must keep photo folders clean and never alter originals or XMP sidecars with sequence data.

## Decision

Oxys uses one app-wide Light Table window with these rules:

1. **Shortcuts:**
   - Bind `T` in Grid, Loupe, and Compare to toggle membership in the Light Table.
   - Use `Y` in the Photo Mechanic preset because `T` toggles the Target Set there.
   - Bind `⇧⌘L` to open or focus the Light Table window.
   - Keep `B`, `⌘B`, `⇧⌘B`, `⌥B`, and `⌥⌘B` bound to Target Set and Stacks.
2. **Undo Scope (`B-50/Q2`):**
   - Use a dedicated Light Table undo stack for table edits (`toggle`, `insert`, `move`, `nudge`, `remove`, `clear`, `sort-to-custom`).
   - Route XMP cull edits made in the Light Table through the standard sidecar undo flow.
3. **Export from Light Table (`⇧⌘E`):**
   - Add an optional zero-padded sequence prefix (`01_`, `02_`, ..., scaling to 3+ digits at 100+ items).
   - Export RAW files in the chosen format.
   - Copy non-RAW photos (JPEG, HEIC, TIFF, JXL) and videos directly with the sequence prefix.
   - Use APFS cloning (`clonefile`) when source and destination share an APFS volume. Fall back to atomic copy otherwise.
4. **Sequence Preview (`Space`):**
   - Provide a lightweight full-window sequence preview inside the Light Table.
   - Include a fitted image view, video playback, cull keys, and a position counter.
   - Keep full RAW develop, peaking, clipping, histogram, and EXIF inspector in Loupe.
5. **Storage and Invariants:**
   - Keep one live Light Table per app session instead of a catalog of named boards.
   - Persist Light Table state in `~/Library/Application Support/Oxys/light-table.json`.
   - Write no extra files into photo folders and no custom Light Table keys into XMP sidecars.
   - Retain missing or offline files in place as placeholder entries.
   - Treat RAW+JPEG pairs and Live Photo pairs as one canonical item.

## Consequences

- Light Table shortcuts do not conflict with Named Selection Sets or Stacks.
- Sequencing across folders persists across restarts without changing photo folders or sidecars.
- Post-edit JPEG and video sequences export quickly with zero-padded filenames via APFS clones.
