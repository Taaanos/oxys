# ADR-022: Direct AirDrop Sharing with Session Cache

- **Date:** 2026-12-25
- **Status:** Accepted
- **Legacy ID:** —
- **Area:** sharing, storage, ux
- **Affects:** Library, Commands, App/Oxys

## Context

The right-click `Share` menu passes original file URLs to `NSSharingServicePicker`.
For RAW photos, that sends large RAW files instead of ready-to-view images.
Users want to AirDrop developed images directly without exporting to a separate folder.

## Decision

Oxys adds direct AirDrop sharing backed by a session disk cache:

1. **Commands and Menu Placement (ADR-016):**
   - Add `AirDrop…` (`file.airDrop`) and `AirDrop Originals…` (`file.airDropOriginals`) in `Photo` menu group 4.
   - Show `AirDrop…` in the photo context menu before the system `Share` submenu.
   - Place `AirDrop Originals…` as an `Option`-key alternate of `AirDrop…` in the context menu.
   - Keep default keyboard shortcuts unbound so existing presets stay conflict-free.
2. **Format, Quality, and Privacy:**
   - Default the AirDrop RAW format (`airDropFormat`) to Developed HEIC (10-bit Display P3), falling back to Developed JPEG if unavailable.
   - Allow switching between Developed HEIC, Developed JPEG, and Embedded JPEG in Settings.
   - Reuse `exportHEICQuality`, `exportJPEGQuality`, and `exportRemovePrivate` from Export settings.
   - Expose the synced `Remove location and serial numbers` toggle in Settings next to the AirDrop format picker.
3. **Media Rules:**
   - For RAW+JPEG or RAW+HEIC pairs, always prepare from the RAW file for consistent output.
   - Pass standalone non-RAW photos (JPEG, HEIC, TIFF, PNG) and videos directly without re-encoding.
   - Flush pending sidecar writes before preparing RAW files so ratings, labels, and selection sets stay current.
4. **Session Cache Lifecycle (ADR-007):**
   - Store prepared files at `~/Library/Caches/<bundle id>/airdrop-share/session-<uuid>/<digest>/<stem>.<ext>`.
   - Key each entry by source path, size, modification date, sidecar path/size/date, format, quality, and privacy flag.
   - Enforce a 512 MB LRU cap inside the active session while protecting files from the current batch.
   - Never delete cached files when AirDrop finishes or the window closes, because `sharingd` reads them asynchronously.
   - Prune sibling session directories older than a 10-minute grace period at the next app launch.
   - Expose cache size and a `Clear AirDrop Cache` button in Settings → Memory.

## Consequences

- Photographers can AirDrop ready-to-view HEIC or JPEG photos without managing temporary export folders.
- Repeat AirDrop shares in the same session open immediately with zero re-development.
- Original photo folders stay untouched and Time Machine skips the cache directory.
