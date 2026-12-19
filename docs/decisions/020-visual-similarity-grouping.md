# ADR-020: On-Device Visual Similarity Grouping

- **Date:** 2026-12-19
- **Status:** Proposed
- **Area:** architecture, ux, perf
- **Affects:** B-58..B-62, Diagnostics, Imaging, Library, Commands, App/Oxys

## Context

Photographers culling large backups (for example, 7,000 photos across 470 folders) face near-duplicate shots.
Existing time-based stacking (`BurstGrouping`) misses shots without EXIF capture times, cross-folder copies, and retakes separated by minutes.
Users also need to review similar shots inside a filtered merged view (for example, 3,000 2-star photos) without groups collapsing mid-cull.

## Decision

1. **System Vision only:** Use macOS `VNGenerateImageFeaturePrintRequest` for visual feature extraction. Do not bundle ML models or third-party dependencies.
2. **Snapshot-scoped session:** Freeze the input URL set when the user starts **Find Similar Photos**. Rating or rejecting updates badges in place without removing photos from their group.
3. **No photo-folder writes:** Store cached feature vectors only in `~/Library/Caches/com.thanosam.Oxys/featureprints/` (`ADR-007`). Key entries by `(path, fileSize, modified, visionRevision)`. Never modify originals or add custom XMP keys.
4. **Binary packfile cache:** Store vectors as L2-normalized `Float16` values in an indexed binary packfile with a 256 MB cap and LRU compaction.
5. **Thumbnail-first decode:** Read cached Grid thumbnails from `DiskThumbnailCache` before falling back to `PreviewSource` (`longEdge >= 320`). Do not develop RAW files for similarity indexing.
6. **Tiled Accelerate matching:** Compute cosine similarity in `cblas_sgemm` tiles (`1024 x N`). Retain only sparse candidate edges (`cos >= 0.70` or inside the time window) and drop the dense vector array immediately.
7. **Two match modes:** Support **Anywhere** (all pairs across merged folders) and **Nearby** (pairs inside a capture-time window).
8. **Non-chaining clustering:** Use anchor-radius clustering so every member matches the group anchor. Do not use single-linkage chaining.
9. **Still-photo scope in v1:** Evaluate still photos and Live Photo stills (`livePhotoPairs`). Skip plain videos and report the skipped count.
10. **Reuse existing cull workflow:** Generalize `GridSectionGeometry` with `GridSectionID` (`.folder(URL)` and `.similarityGroup(Int)`). Keep Loupe (`Space`), Compare (`C`), Undo (`⌘Z`), `Esc` layering (`ADR-013`), and group jump shortcuts (`⌥⌘←` / `⌥⌘→`).
11. **Sibling group action (`⌥X`):** Default `⌥X` in Similar View to **Reject Rest of Group**, matching time-based stacks. Offer **Clear Stars on Rest of Group** and **Demote Rest by 1 Star** in the Command Bar and context menu.
12. **Resolved-group definition:** Treat a group as resolved when at most 1 unrejected member stays at or above the group's initial minimum star rating.
13. **Package boundaries:** Keep pure vector math, caching, clustering, and state machines in `Packages/Imaging` and `Packages/Library`. Isolate Vision behind `FeatureExtracting` in `App/Oxys`. Keep `SessionModel.swift`, `GridScreen.swift`, and `LoupeController.swift` thin.

## Consequences

- Threshold slider changes re-cluster cached sparse edges in under 2 ms with zero disk I/O.
- Culling keys update badges in place without rebuilding clusters or `GridSectionGeometry`.
- Background tab occlusion (`SessionMemoryLifecycle.shedBuffers`) cancels active extraction and frees RAM while keeping the disk cache warm.
- Feature-print caches invalidate automatically when the macOS Vision revision changes.
- `B-58` (`SimilaritySpike`) verifies Vision concurrency, matrix speed, peak RSS, and threshold presets on Apple M4 before implementation continues.
- Multi-up Survey View (`B-04`) remains a separate follow-up story.
