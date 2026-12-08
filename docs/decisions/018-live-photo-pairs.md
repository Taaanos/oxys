# ADR-018: Live Photo Pairs

- **Date:** 2026-12-08
- **Status:** Accepted
- **Area:** architecture, ux
- **Affects:** B-34..B-36, Library, App/Oxys, PRD

## Context

A Live Photo is two files on disk: a HEIC or JPEG still and a short MOV.
Both files carry the same QuickTime Content Identifier.
Ingest tools often split stills and videos into separate folders.
Users drag the parent folder into Oxys and expect one item for each Live Photo.

## Decision

1. **Pair value object:** Add `LivePhotoPair` in `Packages/Library`. It holds the still, the MOV, and a validated `ContentIdentifier`.
2. **Pairing rule:** Group files by filename stem across the whole opened tree. Then verify the Content Identifier of each stem match. The ID resolves stem collisions.
3. **Broken pair:** If the MOV is missing or the ID differs, treat the still as a plain photo with no badge. Treat the MOV as a plain video item (ADR-017).
4. **Grid:** Show one cell with a Live badge. Support expanding a pair into two cells. A setting sets the default (collapsed or expanded).
5. **Metadata:** Write rating, label, and flag to one XMP sidecar next to the still. The MOV has no sidecar. Never modify original files.
6. **Loupe playback:** Autoplay the MOV once on open, silent by default. Press and hold replays it. A setting turns autoplay off.
7. **Delete and Reject:** Show a dialog each time. Offer "Move Both to Trash", "Move Photo Only to Trash", and "Cancel". Follow the macOS HIG for wording. A "Don't ask again" checkbox sets the global default.
8. **Split and Rejoin:** A Split command shows the still and the MOV as two items in Oxys only. It copies the metadata to both sidecars. A Rejoin command restores the pair.
9. **Photo Only to Trash:** The MOV stays as a plain video item.

## Consequences

- `Packages/Library` adds `LivePhotoPair`, `ContentIdentifier`, and pairing logic with tests.
- `App/Oxys` adds the badge, the autoplay, the expand setting, and the delete dialog as thin wiring.
- Split state is Oxys-only. It must persist in the session, not in the files.
- New commands follow ADR-016.
