# ADR-017: Video Culling and Mixed-Media Timeline

- **Date:** 2026-12-07
- **Status:** Accepted
- **Area:** architecture, ux
- **Affects:** B-31..B-33, Library, App/Oxys, PRD

## Context

Photographers often capture both photos and video clips in the same shoot.
With multi-folder merged views (ADR-015), sorting all media by capture time creates a single chronological timeline.
Users need a fast way to view, rate, label, and reject video clips alongside photos without turning Oxys into a video editor.

## Decision

1. **Quick video culling scope:** Support viewing, rating, color labeling, and rejecting `.mov`, `.mp4`, and `.m4v` files alongside photos. Never modify original video files.
2. **XMP sidecar persistence:** Store `xmp:Rating` and `xmp:Label` in standard XMP sidecars (`name.xmp` or `name.ext.xmp` per user setting) for Lightroom Classic and Bridge interoperability.
3. **Core media model:** Generalize the library item model with a `MediaKind` (`photo` or `video`) so sorting, filtering, selection, undo, and `SidecarWriter` handle both types uniformly.
4. **Automatic inclusion and timeline interleaving:** Include supported videos automatically when opening folders. Interleave photos and videos by capture time in single and merged views. Normalize video QuickTime `creationDate` and photo EXIF timestamps carefully.
5. **Grid visuals and media-type filter:** Show a minimal play icon and duration label on video thumbnails. Add an `All` / `Photos` / `Videos` filter to the Filter Bar.
6. **Poster-first Loupe playback:** Load the poster frame first when a user selects a video in Loupe. Keep `Space` for play/pause, `←`/`→` for previous/next item, and `J`/`L` (or the scrub bar) for seeking.
7. **Separate video pipeline:** Decode Grid poster thumbnails with `AVAssetImageGenerator` and play clips in Loupe with `AVPlayer`. Keep video buffers outside `AppStore`'s RAW/JPEG image cache.
8. **Silent photo-only action guards:** Disable or ignore 1:1 RAW develop (`R`), Compare (`C`), focus peaking (`F`), clipping (`H`/`S`), and JPEG/HEIC Export (`⇧⌘E`) on videos without showing a popup notice.

## Consequences

- `Packages/Library` adds `MediaKind`, video extension discovery, capture-time normalization, and media-type filtering in `PhotoFilter`.
- `App/Oxys` adds an `AVFoundation` thumbnail and playback pipeline in Loupe and Grid without changing RAW/JPEG cache behavior.
- Users can cull mixed photo and video shoots in one timeline, while unsupported camera codecs show a clean fallback state in Loupe.
