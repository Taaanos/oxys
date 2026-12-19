# ADR-020: On-Device Visual Similarity Grouping

- **Date:** 2026-12-19
- **Status:** Accepted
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
5. **Thumbnail-first decode:** Read cached Grid thumbnails from `DiskThumbnailCache` (`512 px`) before falling back to `PreviewSource.decodeGrid(longEdge: 512)`. Do not mix `320 px` fallbacks with `512 px` cache hits (`B-58` measured cross-resolution drift down to `0.7594`). Do not develop RAW files for similarity indexing.
6. **Tiled Accelerate matching:** Compute cosine similarity in `cblas_sgemm` tiles (`tileSize = 512` or `1024`, compiled with `-DACCELERATE_NEW_LAPACK`). Retain only sparse candidate edges (`cos >= 0.70` or inside the time window) and drop the dense vector array immediately.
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
- `B-58` (`SimilaritySpike`, [visual-similarity.md](../spikes/visual-similarity.md)) verified Vision revision `2` on Apple M4 (`macOS 27.3`, `26C62`):
  - **Vector format:** `768` `Float32` elements (3,072 B raw) → `1,536 B` `Float16` (`10.25 MiB` for 7,000 photos). Max `Float16` cosine error: `0.000396` (mean `0.000066`).
  - **Optimal Vision concurrency:** `min(3, P-cores)` (`376.3 img/s` on 200× `24mp-1000`, `399.2 img/s` on `TestData`). Cold 3,000-photo warm-thumb index ≈ `8 s`; 7,000-photo ≈ `19 s`.
  - **Matrix speed (`Float16`, `D=768`, `tile=512` / `1024`):** `1.50 / 1.73 ms` (1k), `8.93 / 10.14 ms` (3k), `43.37 / 45.48 ms` (7k).
  - **Peak memory:** `~200 MB` `phys_footprint` during 200-image Vision indexing; `< 12 MB` scratch delta for tiled matrix matching.
  - **Calibrated presets:** `.tight = 0.90`, `.balanced = 0.84` (default), `.loose = 0.78`; sparse floor `0.70`. Unrelated cross-camera `p95 = 0.5952`, `max = 0.7244`.
- Multi-up Survey View (`B-04`) remains a separate follow-up story.
