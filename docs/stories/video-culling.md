# Video culling and mixed-media timeline

Architecture decision: [ADR-017](../decisions/017-video-culling-and-mixed-timeline.md).

This feature adds quick video culling across two layers:
- **`Packages/Library` (functional core):** `MediaKind` (`photo` or `video`), video extension discovery, capture-time normalization across EXIF and QuickTime metadata, and media-type filtering in `PhotoFilter`.
- **`App/Oxys` (imperative shell):** `AVAssetImageGenerator` poster thumbnails, minimal Grid video badges, Filter Bar media-type control, poster-first `AVPlayer` playback in Loupe, and silent photo-only action guards.

### B-31 · Spike and core media model, video indexing, and capture-time normalization

**Depends on:** B-25, M-07, M-08, M-20

> As a user, I want Oxys to index supported videos alongside photos and sort them by normalized capture time, so that single and merged folders form an accurate timeline and store video decisions in XMP sidecars.

**Scope**
- Verify Lightroom Classic and Bridge behavior when reading `name.xmp` and `name.ext.xmp` sidecars for `.mov` and `.mp4` files.
- Add `MediaKind` (`photo`, `video`) to the library item model and index `.mov`, `.mp4`, and `.m4v` files in `FolderSource` and `FolderTreeScanner`.
- Normalize QuickTime `creationDate` (with time-zone offset) and EXIF `DateTimeOriginal` into a consistent capture-time sort key.
- Add `MediaTypeFilter` (`all`, `photos`, `videos`) to `PhotoFilter` so Grid, selection, undo, and `SidecarWriter` handle photos and videos uniformly.
- Add unit tests and a seeded property test in `LibraryTests` (printing the failing seed) for mixed-media sorting and filtering.

**Acceptance criteria**
- [x] `FolderSource` discovers `.mov`, `.mp4`, and `.m4v` files automatically without modifying original video files.
- [x] Mixed photos and videos sort chronologically by normalized capture time across single and merged folders.
- [x] `SidecarWriter` and `UndoStack` write and revert `xmp:Rating` and `xmp:Label` for videos using the active sidecar naming rule.
- [x] `PhotoFilter` filters by `all`, `photos`, and `videos` cleanly.
- [x] `LibraryTests` passes unit and seeded property tests for `MediaKind`, capture-time normalization, and `MediaTypeFilter`.

**Decisions**
- **Decided:** Include `.mov`, `.mp4`, and `.m4v` automatically on folder open (ADR-017).
- **Decided:** Never modify original video files; write decisions only to XMP sidecars ([video-xmp-interop.md](../spikes/video-xmp-interop.md)).

---

### B-32 · Grid video thumbnails, duration badge, and timeline media filter

**Depends on:** B-31, M-12, M-20, D-06

> As a user, I want to see video thumbnails with a minimal play icon and duration label in the Grid, and filter between all media, photos, or videos.

**Scope**
- Decode video poster thumbnails asynchronously with `AVAssetImageGenerator` in a dedicated video thumbnail pipeline, separate from `AppStore`'s RAW/JPEG image cache.
- Display a minimal play icon and formatted duration label (`0:12`) on video cells in the Grid.
- Add an `All` / `Photos` / `Videos` segmented control to the Filter Bar (`\`) and corresponding Filter menu items per ADR-016.
- Verify smooth Grid scrolling and background tab memory shedding when mixed photo and video folders are open.

**Acceptance criteria**
- [ ] Video cells render poster thumbnails with a minimal play icon, duration label, and standard star/color/reject badges.
- [ ] Filter Bar switches between `All`, `Photos`, and `Videos` immediately and updates the window subtitle count.
- [ ] Grid scrolling stays smooth and respects memory limits without evicting photo caches unnecessarily.

**Decisions**
- **Decided:** Keep video thumbnail buffers separate from `AppStore`'s RAW/JPEG image cache (ADR-017).

---

### B-33 · Loupe video playback, scrub controls, and photo-only action guards

**Depends on:** B-32, M-03, M-05, M-06

> As a user, I want Loupe to show a video poster frame immediately, play or pause with Space, and ignore photo-only commands without interrupting my cull flow.

**Scope**
- Load the poster frame first when selecting a video in Loupe so rapid arrow-key navigation stays instant and quiet.
- Wire `AVPlayer` playback in Loupe with `Space` to play/pause, `J`/`L` and a scrub bar to seek, and `←`/`→` to move to the previous/next item.
- Show a clean unsupported-codec fallback state in Loupe when `AVFoundation` cannot decode a camera codec.
- Disable or ignore 1:1 RAW develop (`R`), Compare (`C`), focus peaking (`F`), clipping (`H`/`S`), and JPEG/HEIC Export (`⇧⌘E`) on videos without showing a popup notice.
- Register new video playback commands in `CommandTable` and update menus and the shortcut sheet per ADR-016.

**Acceptance criteria**
- [ ] Selecting a video in Loupe shows its poster frame immediately with no auto-play sound.
- [ ] `Space` toggles play/pause, `J`/`L` and the scrub bar seek within the clip, and `←`/`→` move to the previous or next item.
- [ ] Rating, color labeling, rejecting, and `⌘Z` undo work identically on videos and photos in Loupe.
- [ ] Photo-only commands (`R`, `C`, `F`, `H`, `S`, `⇧⌘E`) do nothing on videos and show no popup notice.
- [ ] Unsupported video codecs display a clear, non-blocking fallback state in Loupe.

**Decisions**
- **Decided:** Keep `←` and `→` for item navigation in Loupe, `Space` for play/pause, and `J`/`L` for seeking (ADR-017).
- **Decided:** Ignore photo-only actions on videos silently without a popup notice (ADR-017).
