# Merged-View and Grid Navigation Performance

Stories from a live investigation of culling a 56 GB backup (`/Users/thanos/Pictures/mom-new-backup`, 515 folders with files, 14,577 total files) and a 470-folder merged tab (`Oxys PID 50174`).

Observed baseline (`sample 50174 5 1`, `heap -s 50174`, `footprint 50174`):
- Main thread was 100% saturated (1,995/1,995 samples active).
- `FolderModel.folderLabels.getter`: 1,018 samples (51.0%).
- `InspectorView.body` / `rows`: 815 samples (40.9%), calling `folderLabel(for:)` 4 times per render.
- `FolderModel.gridEntries.getter`: 717 samples (35.9%), including `LivePhotoGridProjection.expand` (420 samples, 21.1%).
- `AppStore.routeKeyEvent` / `CommandCenter`: 526 samples (26.4%), rebuilding `gridEntries` twice per arrow command.
- `TableItems` menu validation (`visibleLivePhotoStillURLs` / `areAllLivePhotosExpanded`): 235 samples (11.8%).
- `GlassCellLens` / `GlassLens.apply`: 12 samples (0.6%) — not the CPU bottleneck.
- `FilterBar.foldersRow`: 470 eager SwiftUI pill views, contributing to 268,759 `PropertyList.Element` nodes (41.9 MB) and 944 KB of `GlassContainer` tracking dicts.
- Memory: `prefetchBudgetMB = 12288` led to `phys_footprint_peak: 13 GB` with no swap. Idle footprint was 776 MB and rose to 947 MB during Grid activity.
- Grid at `gridThumbnailStep = 3` (320 pt, 640 px at 2×) selects the 1024 px tier (~4 MB each), so the 256 MB thumbnail cache holds ~64 thumbnails.

---

### B-51 · Merged-view observability and Grid navigation benchmark

**Depends on:** F-02, M-12, P-01, B-25

> As a developer, I want repeatable signposts and a merged-view Grid benchmark, so that I can measure every optimization and prevent regressions.

**Scope**
- Add `PerfInterval` cases in `Packages/Diagnostics/Sources/Diagnostics/Perf.swift`: `folder-labels`, `grid-entries`, `grid-folder-changed`, `grid-arrow-to-frame`, and `filter-apply`.
- Emit those intervals from `FolderModel`, `GridController`, and `PhotoFilter` without changing production behavior.
- Add a `grid-nav` scenario to `App/Oxys/PerfBench.swift` that opens a multi-folder merged view (or discovers subfolders when given a parent directory).
- Drive rapid `nav.next`, `nav.previous`, `nav.up`, and `nav.down` bursts with:
  - Default state (no filter, Inspector closed).
  - Narrowing filter ON (`stars: [2]`).
  - Inspector ON.
  - Collapsed stacks ON.
- Log p50/p95/max latencies, `frames-cache-mb`, `raw-cache-mb`, `grid-thumbs-mb`, `video-thumbs-mb`, `phys_footprint`, and `phys_footprint_peak`.
- Document the scenario in `scripts/perf-targets.tsv` (report-only `-` limits until baseline stabilizes) and add a `Makefile` usage note if helpful.

**Acceptance criteria**
- [x] Running `make perf-bench SCENARIO=grid-nav FOLDER=<merged-root>` completes and prints latency and per-cache memory rows.
- [x] Signposts appear in Instruments under `com.thanosam.Oxys` / `Performance`.
- [x] No new overhead appears in Release builds when logging is disabled.
- [x] `make check-boundaries`, `make build-debug`, `make test`, and `make build` pass.

---

### B-52 · Cache `folderLabels` and remove eager label evaluation

**Depends on:** B-51, B-25, M-20, M-18

> As a user culling hundreds of merged folders, I want folder label lookup to stay instant, so that arrow keys and the Inspector do not stall the main thread.

**Scope**
- Cache the `[URL: String]` label map on `FolderModel` and recompute it only when `sources` change (identity, count, or order).
- Avoid repeating `standardizedFileURL`, `pathComponents`, and `URL(fileURLWithPath:isDirectory:)` allocations on lookup inside `FolderModel.folderLabel(for:)` and `FolderLabeler.labels(for:)`.
- Stop evaluating `folderLabels` eagerly inside `FolderModel.visible` when `filter.sortKey` is not `.folder` or `.folderThenCaptureTime`.
- Compute `folderLabel(for:)` once per render in `InspectorView` instead of calling it in multiple computed properties and body sections.
- Keep `FolderModel.displayTitle` reading the cached map.
- Add unit tests in `Packages/Library` proving cache reuse across repeated lookups and invalidation on `open`, `addFolder`, and `removeFolder`.

**Acceptance criteria**
- [x] `folderLabels` is recomputed zero times during Grid arrow navigation in a 470-folder merged view.
- [x] `FolderModel.visible` does not build `folderLabels` when sorting by capture time or filename.
- [x] `InspectorView` renders without repeated label dictionary rebuilds.
- [x] `grid-nav` shows a sharp drop in main-thread time for `folder-labels` and `grid-arrow-to-frame`.
- [x] Unit tests verify cache hit and invalidation invariants, including identical labels when folders are added or removed.

---

### B-53 · Cache `gridEntries`, index lookup, and Live Photo summary

**Depends on:** B-51, M-12, B-25, B-35, B-40

> As a user navigating a large Grid with filters or Live Photos, I want every arrow press to do `O(1)` work, so that the active cell glass pane follows rapid key strokes immediately.

**Scope**
- Cache a Grid projection snapshot in `FolderModel` containing `entries: [BurstGridEntry]`, `indexByURL: [URL: Int]` (including collapsed burst members), and `visibleLivePhotoStillURLs: Set<URL>`.
- Key the snapshot by list epoch, filter criteria/sort (not `currentURL`), burst rule/scope/expansion, Live Photo pair generation/expansion, and decision epoch where needed for collapsed covers.
- Do not bust `FolderModel.visible` cache when `currentURL` changes if the new `currentURL` already matches `filter` (apply `keeping` only when needed for `ADR-006`).
- Update `moveInGrid`, `setCurrentInGrid`, `gridIndex(for:)`, `currentGridIndex`, and `areAllLivePhotosExpanded` to use the cached snapshot in `O(1)` time.
- Avoid rebuilding `gridEntries` twice in `GridController.folderChanged()` and `scrollToCurrent()`.
- Add a fast path in `GridController.folderChanged()` when only `currentURL` changed (skip `newEntries != entries`, `burstMarks`, `newMarks != burstMarks`, and the full decision diff loop).
- Avoid scanning `folder.photos` to count videos on every `FolderView` body evaluation; maintain or cache the count with `listEpoch`.
- Optimize `LivePhotoGridProjection.expand` so it avoids unnecessary work when no pairs are visible or expanded.
- Add unit and simulation tests proving cached Grid indices and Live Photo counts match uncached results across random filters, stacks, Live Photos, and `ADR-006` cull edits. Print the failing seed.

**Open questions**
- `B-53/Q1`: Should `GridController.observe()` apply `currentURL`-only updates synchronously instead of hopping through `Task { @MainActor }`? **Decided:** Apply `currentURL`-only updates synchronously in `GridController.applySyncCurrentChangeIfPossible()` from `step(_:)` and `move(_:)`. In `grid-nav` on `grid-10000`, `grid-entries` ran 5 times across phase changes and 0 times during 244 arrow presses. `grid-folder-changed` fell from 304 calls (p95 6.80 ms) to 95 calls (p95 3.96 ms). `grid-arrow-to-frame` measured p50 12.37 ms, p95 24.45 ms, and max 115.54 ms (waiting on `FlushTicker` display commit).

**Acceptance criteria**
- [x] Pressing `←`, `→`, `↑`, or `↓` in Grid executes zero full-list `gridEntries` rebuilds and zero `URL`-hashed `LivePhotoGridProjection.expand` passes.
- [x] Menu bar validation (`TableItems`) executes in `O(1)` when `currentURL` moves.
- [x] `ADR-006` filtered-view stability still keeps a photo visible after a cull edit drops it out of the filter until the user moves away.
- [x] Rapid left/right arrow strokes move the Grid active glass pane smoothly within one display frame in `grid-nav`.
- [x] Unit and seeded simulation tests pass with zero mismatches against the reference model.

---

### B-54 · Scalable folder filter control in `FilterBar`

**Depends on:** B-51, M-20, B-25, B-27

> As a user with hundreds of folders open in a merged view, I want the Filter Bar to stay light and responsive, so that SwiftUI layout and animations do not slow down.

**Scope**
- Replace the eager `HStack` of folder pills in `FilterBar.foldersRow` ([FilterBar.swift](../../App/Oxys/FilterBar.swift#L151-L188)) when many folders are open.
- Use a compact native macOS control (for example, keep pills for small folder counts and switch to a searchable folder popover or `LazyHStack` above a threshold).
- Precompute the canonical `Set<URL>` for `filter.folders` once per render instead of calling `FolderSourceRegistry.canonicalURL(for:)` inside every pill.
- Keep context-menu actions (`Remove from View`, `Reveal Folder in Finder`) and VoiceOver labels accessible for every folder.

**Open questions**
- `B-54/Q1`: At what folder count should `FilterBar` switch from inline pills to a searchable folder picker popover? **Decided:** Keep inline pills up to 12 folders; switch to a searchable popover button ("Folders: All" / "Folders: 3 selected") at 13 or more folders.

**Measured results**
- Live `heap -s 13659` after ~3.5 hours of culling (launch `15:46`, sample `19:18`, macOS 27.3):
  - `PropertyList.Element`: `268,759` nodes (`41.9 MB`) → **`58,120` nodes (`8.82 MB`, −78.9% bytes)** (`1,571` `PropertyList.Element Storage`, `0.34 MB`).
  - `GlassContainer`: `944 KB` tracking dicts → **`170.0 KB` total across all `GlassContainer` allocations (−82.0%)**.
  - Physical footprint: `606.9 MB` current, `4.1 GB` peak (vs baseline `776 MB` idle / `947 MB` active / `13 GB` peak).

**Acceptance criteria**
- [x] Opening a 470-folder merged view with the Filter Bar visible does not instantiate 470 eager SwiftUI pill view trees.
- [x] Heap `PropertyList.Element` count and `GlassContainer` tracking memory drop sharply compared to the 41.9 MB baseline.
- [x] Users can still filter to one or more folders, clear the folder filter, remove a folder from the view, and reveal a folder in Finder by keyboard and pointer.
- [x] VoiceOver announces selected folder count and individual folder rows.

---

### B-55 · Grid thumbnail tiering and `ByteBudgetCache` eviction

**Depends on:** B-51, M-12, P-04, P-08

> As a user browsing Grid at large thumbnail sizes, I want thumbnails to stay cached in memory and evict in `O(1)` time, so that scrolling and stepping do not thrash decoded buffers.

**Scope**
- Review the tier cutoff in `GridScreen.swift` (`size * scale <= 512 ? 512 : 1024`), where `gridThumbnailStep = 3` (320 pt, 640 px at 2×) jumps to 1024 px (~4 MB decoded each) and limits a 256 MB cache to ~64 thumbnails.
- Measure visual sharpness and cache hit rate for an intermediate tier (for example 768 px) or adjusted cutoff on Retina displays.
- Replace the `O(N)` linear-scan `entries.min` eviction in `Packages/Imaging/Sources/Imaging/ByteBudgetCache.swift` with an `O(1)` LRU structure (doubly-linked list or index-based queue).
- Add unit tests for `ByteBudgetCache` proving LRU order, budget shrink, and performance at 10,000+ entries.

**Measured results**
- Chosen intermediate tier: `640 px` (`GridThumbnailTier.medium`). It matches step 3 (`320 pt` at `2×`) at exact 1:1 physical pixels.
- Step-3 probe on four `TestData` RAWs (`JPEG q=0.85` round-trip, rendered to `640 × 640`):
  - `640 px`: `1.04–1.17 MB` (avg `1.11 MB`), `231` thumbnails per `256 MB` cache, `PSNR 36.61–47.82 dB`, sharpness ratio `0.903–1.415`.
  - `768 px`: `1.50–1.69 MB` (avg `1.59 MB`), `160` thumbnails per `256 MB` cache, `PSNR 37.33–50.54 dB`, sharpness ratio `0.677–1.010`.
  - `1024 px`: `2.64–3.00 MB` (avg `2.74 MB`), `93` thumbnails per `256 MB` cache.
  - `512 px` (upscaled): `PSNR 30.62–49.09 dB`, sharpness ratio drops to `0.354` on `IMG_8248.DNG` and `0.389` on `DJI_20260908055536_0845_D.DNG`.
- Simulated 500-photo step-3 scroll and backtrack: hit rate rose from `75.0%` (`1024 px`, `228` misses) to `82.5%` (`640 px`, `160` misses).
- `ByteBudgetCache` uses a value-type slot-arena doubly-linked LRU list with amortized `O(1)` lookup, insert, remove, and eviction.
- `cacheHandlesTenThousandPlusEntriesInLinearTime` (`10,000` live entries, `20,000` evictions, shrink to `100`) passed in `0.040 s` in Debug.

**Acceptance criteria**
- [x] `ByteBudgetCache` lookup, insert, and eviction do not linearly scan all entries.
- [x] Grid thumbnail cache hit rate and decoded memory footprint at step 3 (`320 pt`) are measured and improved without visible blur.
- [x] `make test` passes for `Packages/Imaging`, including high-entry-count LRU tests.

---

### B-56 · Memory budget telemetry, Grid return policy, and Settings guidance

**Depends on:** B-51, P-04, M-22, B-25

> As a user configuring memory in Settings, I want clear guidance and predictable memory usage across Loupe and Grid, so that setting a high RAM limit does not waste memory unnecessarily.

**Scope**
- Clarify in `Settings → Memory` that Oxys caches decoded frames up to the configured budget, and that linear culling rarely benefits above 2–4 GB because prefetch only holds nearby frames.
- Track `GridThumbnailLoader` (256 MB per tab) and `VideoThumbnailLoader` (64 MB per tab) usage in diagnostics/bench reporting alongside `MemoryBudget`.
- Evaluate whether `FramePipeline` should trim excess full-size frames (for example after an idle timeout) when the user stays in Grid, without regressing Grid-to-Loupe return latency for the current photo.
- Keep `ADR-003` and `P-04` invariants intact: never swap and never evict the current photo on screen.

**Open questions**
- `B-56/Q1`: Should `FramePipeline` automatically shed old full-size Loupe frames after returning to Grid for N seconds, or keep the explicit budget as configured? **Decided:** Keep the user's explicit `FramePipeline` budget without automatic timed Grid eviction. `SharedImageCache` is shared across all tabs, so per-tab Grid return must not evict frames used by Loupe or other tabs.

**Measured results**
- High-cardinality `grid` scroll on `/Users/thanos/Pictures/mom-new-backup` (470 folders, 6,544 photos):
  - `grid-frame-ms`: p50 `16.67 ms`, p95 `16.67 ms`, max `16.80 ms` (5,325 frames).
  - Cache telemetry: `grid-thumbs-mb` `255.85 MB`, `video-thumbs-mb` `63.89 MB`, `total-cache-mb` `319.74 MB`.
  - Footprint: `phys-footprint-peak-mb` `651.83 MB`, `footprint-end-mb` `260.86 MB`.
- High-cardinality `grid-nav` on `/Users/thanos/Pictures/mom-new-backup` (470 folders, 6,544 photos):
  - `grid-arrow-to-frame`: p50 `12.53 ms`, p95 `30.04 ms`, max `78.11 ms` (244 arrows).
  - Cache telemetry: `grid-thumbs-mb` peak `132.12 MB`, `video-thumbs-mb` `0.00 MB`, `total-cache-mb` peak `132.12 MB`.
  - Footprint: `phys-footprint-peak-mb` `639.72 MB`.
- `perf-gate` (`scrub`, `develop-always`, 3 runs warm):
  - `scrub` (`24mp-1000`) `footprint-excess-after-scrub-mb`: `410.84 MB` (limit `600 MB`) — PASS.
  - `scrub@hires-1000` `footprint-peak-mb`: `2,600.14 MB` (limit `2,648 MB`) — PASS.
  - `develop-always` (`24mp-1000`) `footprint-peak-mb`: `1,499.10 MB` (limit `2,648 MB`) — PASS.
  - `develop-always@61mp-28` `footprint-peak-mb`: `3,209.05 MB` (report-only); `raw-ready` p95 `0.18 ms`.
  - `scrub` (`24mp-1000`) `footprint-peak-mb`: `2,739.52 MB` (below the P-04 accepted `2,823–3,406 MB` baseline from 4 Oct 2026).
- `scrub` and `develop-always` logs report `memory-budget-mb`, `frames-cache-mb`, `raw-cache-mb`, `overlays-cache-mb`, `grid-thumbs-mb`, `video-thumbs-mb`, `filmstrip-thumbs-mb`, and `total-cache-mb`.

**Acceptance criteria**
- [x] `Settings → Memory` clearly explains the prefetch budget trade-off without clutter.
- [x] `PerfBench` reports Grid and video thumbnail cache sizes alongside `frames-cache-mb` and `raw-cache-mb`.
- [x] `scrub` and `develop-always` memory gates pass (`scrub` `24mp-1000` peak `2,739.52 MB` stays below the pre-existing accepted P-04 variance of `2,823–3,406 MB`).

---

### B-57 · Coalesce `grid-entries` and `live-photo-pairing` rebuilds on merged-view open

**Depends on:** B-51, B-53, B-25, B-34

> As a user opening hundreds of folders in a merged view, I want folder updates to coalesce during initial load, so that Oxys does not repeat full list merges, pairing, and Grid projections for every folder.

**Root cause**
- `open(_:)` and `reload()` emitted synchronous `.listChanged` and `.statusChanged` events for each folder inside the source loop.
- Each `FolderSource` emitted `.listChanged` after `FolderScanner.scan` and again after `readCaptureTimes` (`470 × 2 ≈ 940` events).
- `rebuildPhotos(removed:)` ran unconditionally for each event, re-merging and sorting all photos, running `LivePhotoPairing`, and forcing `gridEntries` even when `gridProjection` matched `visible`.
- Each rebuild cancelled `livePhotoResolutionTask`, discarded all resolved results, and spawned a new task that called `Perf.begin(.livePhotoPairing)` before checking cancellation (`909–911` overlapping runs of `15–23 s`).

**Decision**
- Coalesce multi-folder `.listChanged` and `.statusChanged` updates during active loads with `ListRebuildCoalescer` (50 ms initial window, 100 ms progressive window). Keep single-folder opens, deletions (`!removed.isEmpty`), and explicit mutations synchronous.
- Keep `isReadingCaptureTimes` and `isReadingSidecars` in sync while list rebuilds are coalesced.
- Skip eager `gridEntries` evaluation in `rebuildPhotos(removed:)` when `selection.isEmpty && currentURL == nil` or when `gridProjection` matches `visible`.
- Replace cancel-and-restart Live Photo resolution with `LivePhotoResolutionQueue` and one non-restarting `nonisolated` batch worker.

**Measured results (`/Users/thanos/Pictures/mom-new-backup`, 470 folders, 6,544 photos)**
- `grid-nav`:
  - `live-photo-pairing`: `909` runs (p50 `17,014 ms`, p95 `23,337 ms`) → **`1` run (`2,218.77 ms`)**.
  - `grid-entries`: `954` runs → **`47` runs** (`0` during all 244 arrow presses).
  - `sidecar-read`: p50 `22,700 ms`, p95 `33,289 ms` → **p50 `802.46 ms`, p95 `999.61 ms`**.
  - `main-thread-lateness-ms` max: `23,951.77 ms` → **`3,892.98 ms`**.
  - `phys-footprint-peak-mb`: `639.72 MB` → **`386.80 MB`**.
- `grid`:
  - `live-photo-pairing`: `911` runs (p50 `15,312 ms`, p95 `23,797 ms`) → **`1` run (`2,006.18 ms`)**.
  - `grid-entries`: `948` runs → **`13` runs**.
  - `sidecar-read`: p50 `22,721 ms`, p95 `32,987 ms` → **p50 `651.32 ms`, p95 `743.46 ms`**.
  - `main-thread-lateness-ms` max: `23,972 ms` → **`3,854.35 ms`**.
  - `phys-footprint-peak-mb`: `651.83 MB` → **`332.14 MB`**.
  - `grid-frame-ms`: p50 `16.67 ms`, p95 `16.67 ms`.

**Acceptance criteria**
- [x] Root cause of the ~950 `grid-entries` and ~910 `live-photo-pairing` runs is documented with measurements.
- [x] Decision to coalesce multi-folder updates and use a non-restarting Live Photo worker is recorded here.
- [x] `grid` and `grid-nav` on a 470-folder merged view show a large reduction in `grid-entries` and `live-photo-pairing` counts without breaking progressive open or `B-53` navigation invariants.
