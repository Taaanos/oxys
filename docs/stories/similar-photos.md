# Visual Similarity Grouping

Find and cull near-duplicate photos across single or merged folders with on-device Vision feature prints (`ADR-020`).
Keep originals untouched, keep photo folders clean, and keep rating edits stable inside snapshot-scoped groups.

### B-58 · Spike: Vision FeaturePrint throughput, accuracy, and threshold calibration

**Depends on:** M-04, P-01, ADR-020

> As a developer, I want measured Vision extraction throughput, matrix latency, and threshold calibration on Apple M4, so that defaults and budgets are backed by data.

**Scope**
- Add `SimilaritySpike` executable target in `Packages/Imaging`.
- Measure `VNGenerateImageFeaturePrintRequest` throughput at concurrency `1`, `2`, `3`, and `4`.
- Compare input decode cost from `DiskThumbnailCache` versus `PreviewSource` (`longEdge >= 320`).
- Measure tiled `cblas_sgemm` matching time and peak RSS for `1,000`, `3,000`, and `7,000` normalized `Float16` vectors.
- Sample cosine similarity distributions across bursts, reframed retakes, duplicates, and unrelated photos.
- Calibrate `.tight`, `.balanced`, and `.loose` presets for `SimilarityThreshold`.
- Record hardware, macOS build, raw numbers, and recommendations in `docs/spikes/visual-similarity.md`.

**Acceptance criteria**
- [x] `SimilaritySpike` runs on `TestData/` and a synthetic 7,000-vector benchmark.
- [x] `docs/spikes/visual-similarity.md` records optimal concurrency, memory peaks, and preset thresholds.
- [x] `ADR-020` updates with measured values and moves to `Accepted` after review.

---

### B-59 · Feature vector format, binary disk cache, and tiled Accelerate similarity matrix

**Depends on:** B-58

> As a developer, I want pure vector types, a fast disk cache, and tiled cosine matching in `Packages/Imaging`, so that similarity analysis runs fast and stays testable.

**Scope**
- Add `PerfInterval` cases (`similarityCacheRead`, `similarityExtract`, `similarityMatrix`, `similarityCluster`) and `OxysLogCategory.similarity` in `Packages/Diagnostics`.
- Add `FeaturePrintKey`, `FeatureVector` (L2-normalized `Float16`), and `FeatureExtracting` protocol in `Packages/Imaging`.
- Add `FeaturePrintCache` using a single indexed binary packfile under `~/Library/Caches/com.thanosam.Oxys/featureprints/` (`256 MB` cap, LRU compaction, `visionRevision` invalidation).
- Add `SimilarityEdge` (`a: UInt32`, `b: UInt32`, `similarity: Float16`) and `SimilarityMatrix` using tiled `cblas_sgemm` (`tileSize: 1024`).
- Support optional capture-time window filtering inside `SimilarityMatrix.candidateEdges(...)`.
- Add unit tests for cache hit, miss, revision invalidation, LRU trim, and tiled-versus-naive equivalence.
- Add a seeded property test verifying cosine symmetry, tile-size invariance, and time-window filtering. Print the failing seed.

**Acceptance criteria**
- [x] Cache reads separate hits from misses in one bulk index scan.
- [x] Changing `visionRevision`, file size, or modification date invalidates cached entries.
- [x] Tiled `cblas_sgemm` produces the same sparse edges as naive pairwise cosine similarity.
- [x] Dense vector storage drops immediately after sparse edge extraction.
- [x] `make verify` passes with zero warnings.

---

### B-60 · Pure similarity clustering, session state machine, and generalized Grid sections

**Depends on:** B-59

> As a developer, I want deterministic clustering, an explicit session state machine, and reusable Grid sections in `Packages/Library`, so that the UI stays thin and predictable.

**Scope**
- Add `SimilarityThreshold` (clamped `0.65...0.99`, presets `.tight`, `.balanced`, `.loose`, `.custom(Float)`).
- Add `SimilarityMatchMode` (`.anywhere` and `.nearby(windowSeconds: TimeInterval)`).
- Add `SimilarityGroup` (`id`, `anchorURL`, `memberURLs`, `minSimilarity`).
- Add `SimilarityClustering` using non-chaining anchor-radius clustering with deterministic capture-time ordering.
- Add `SimilaritySessionState` enum (`.inactive`, `.indexing(IndexingProgress)`, `.ready(SimilaritySnapshot)`, `.failed(String)`).
- Add `SimilarityAction` (`.reject`, `.clearStars`, `.demoteOneStar`) and `SimilarityActions.siblingTargets(...)` mirroring `BurstGrouping.rejectRest`.
- Define resolved-group check: at most 1 unrejected member stays at or above the group's initial minimum star rating.
- Generalize `GridSectionGeometry.SectionInput.id` to `GridSectionID` (`.folder(URL)` and `.similarityGroup(Int)`).
- Add unit tests for non-chaining clusters, deterministic order, snapshot stability, resolved-group detection, and sibling action rules.
- Add a seeded property test over random edge graphs and threshold sweeps. Print the failing seed.

**Acceptance criteria**
- [x] Anchor-radius clustering never chains unrelated photos (`A ≈ B ≈ C` without `A ≈ C`).
- [x] Rating or rejecting photos leaves group membership and order intact in `SimilaritySnapshot`.
- [x] `GridSectionGeometry` lays out both folder sections and similarity groups in `O(visible)` time.
- [x] `make verify` passes with zero warnings.

---

### B-61 · Vision extractor, `SimilarityController`, and Similar Photos Grid view

**Depends on:** B-60

> As a photographer, I want to find similar photos inside my current view or merged folders, adjust similarity live, and cull groups without layout jumps.

**Scope**
- Add `VisionFeatureExtractor.swift` in `App/Oxys` implementing `FeatureExtracting` with `VNGenerateImageFeaturePrintRequest`. Read `DiskThumbnailCache` first and fall back to `PreviewSource`.
- Add `SimilarityController.swift` in `App/Oxys` with bounded decode (`min(4, P-cores)`, queue cap 8) and Vision inference pools, `10 Hz` progress throttling, cancel support, and `SessionMemoryLifecycle.shedBuffers` cleanup.
- Add `SimilarityBar.swift` below `FilterBar` with indexing progress/cancel, group count, Tight–Loose slider, Nearby/Anywhere picker, Hide Resolved toggle, Refresh, and Exit.
- Add `view.findSimilar` and `view.exitSimilar` commands in `Packages/Commands` (`ADR-016`) and wire `Esc` layering (`ADR-013`).
- Wire thin entry points in `SessionModel.swift` and `GridScreen.swift`.
- Support live photos via their still frame (`livePhotoPairs`), skip plain videos, and report the skipped count.
- Preserve `Space` (Loupe), `C` (Compare), `⌘Z` (Undo), and in-place badge updates.

**Acceptance criteria**
- [x] Starting **Find Similar Photos** from a filtered merged view freezes those URLs into one snapshot.
- [x] Indexing shows progress, supports Cancel, and stays responsive during scrolling.
- [x] Dragging the similarity slider updates groups from cached sparse edges without re-running Vision.
- [x] Rating or rejecting a photo updates its badge in place without collapsing the group mid-cull.
- [x] `Space`, `C`, `⌘Z`, and `Esc` follow existing Grid, Loupe, and Compare rules.
- [x] `make build`, `make test-corpus`, and `make keys-selftest` pass.

---

### B-62 · Sibling group actions, Settings cache clear, and performance gate benchmark

**Depends on:** B-61

> As a photographer, I want one-key sibling culling, cache management, and verified performance budgets, so that large similarity culls stay fast and maintainable.

**Scope**
- Route `⌥X` (**Reject Rest of Group**) and `⌥⌘←` / `⌥⌘→` (Previous/Next Group) to the active similarity group when Similar View is active.
- Expose **Clear Stars on Rest of Group** and **Demote Rest by 1 Star** in the Command Bar and context menu (`ADR-016`).
- Confirm before rejecting 25 or more unstarred siblings, matching `BurstGrouping.rejectRest`.
- Add feature-print cache clearing alongside thumbnail cache clearing in `SettingsView.swift` (`V-23`).
- Add a `PerfBench` scenario verifying 3,000-photo warm re-cluster (`< 150 ms`) and in-place Grid cull latency (`< 8 ms`).

**Acceptance criteria**
- [ ] `⌥X` rejects unstarred siblings in the active similarity group and supports `⌘Z` undo.
- [ ] Clear-stars and demote-one-star actions appear in the Command Bar and context menu.
- [ ] Settings clears the feature-print disk cache and reports freed bytes.
- [ ] `make build`, `make keys-selftest`, and the scoped `perf-gate` scenario pass.
