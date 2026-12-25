# ADR-021: Named Selection Sets

- **Date:** 2026-12-25
- **Status:** Accepted
- **Legacy ID:** —
- **Area:** culling, sidecar, ux
- **Affects:** Sidecar, Library, Commands, App/Oxys

## Context

Stars (`xmp:Rating`) and color labels (`xmp:Label`) store one value per photo.
A second person who culls a folder overwrites existing ratings or color labels.
Users need independent, multi-person selections that also interoperate with greycard, Lightroom Classic, Adobe Bridge, darktable, and digiKam.

## Decision

Oxys supports **Named Selection Sets** with one active **Target Set**:

1. **Shortcuts and Workflow:**
   - Press `B` (Default) or `T` (Photo Mechanic preset) to toggle membership in the active target set.
   - Hold `⇧` with that key to toggle and advance.
   - Press `⌘B` to open the Target Set popover to switch, create, or filter sets.
   - Press `⇧⌘B` to toggle filtering by the active target set.
   - Set membership never modifies stars, rejects, or color labels.
   - Star, reject, and color label actions never modify set membership.
2. **XMP Persistence:**
   - Store each set `<name>` as `Selection|<name>` in `lr:hierarchicalSubject`.
   - Mirror the flat words `Selection` and `<name>` in `dc:subject`.
   - Update `digiKam:TagsList` with `Selection/<name>` only when that element already exists.
   - Leave `dc:subject`, `lr:hierarchicalSubject`, and `digiKam:TagsList` untouched when a write uses `.keep`.
   - Preserve all non-`Selection` keywords in their original order.
   - Reject set names that are empty, exceed 80 characters, or contain `|`, `/`, or control characters.
3. **Greycard Interoperability:**
   - Greycard maps `Selection|<name>` to `Selection/<name>` in its Keyword filter and `keyword=` search.
   - On RAW+JPEG folders shared with greycard, use `name.ext.xmp` sidecar naming.
   - Greycard ignores short `IMG_0001.xmp` files that contain keywords when a same-name JPEG or video sits beside the RAW.

## Consequences

- Multiple people can cull the same folder without overwriting stars or color labels.
- Existing rating-only and label-only writes remain byte-compatible with the sidecar safety gate.
- Selection sets round-trip cleanly with greycard and standard XMP-aware photo tools.
