# Backlog: v1.x and later

Most items are not broken into stories yet. The JXL items below include their decisions, dependencies, and acceptance criteria.

| ID | Item | Phase | Builds on | Note |
| --- | --- | --- | --- | --- |
| B-01 | Burst and similar-shot stacks | v1.x | M-01 capture times, M-12 Grid | Groups by capture-time gap and sequence number |
| B-02 | Focus-point overlay | v1.x | V-01 | The AF data is already parsed |
| B-03 | Lights out (`L`) | v1.x | M-13 | |
| B-04 | Survey view, 3–4 up | v1.x | V-08, V-09 | Keep Compare's pane code general enough for N panes |
| B-05 | Progress and stats, Unreviewed filter | v1.x | M-20, V-15 | "Reviewed" isn't in XMP, so it lives in session state |
| B-06 | Move or copy rejects to `_Rejected` | v1.x | M-19 | Must move sidecars along with the files |
| B-07 | Save selection as a list file | v1.x | M-19 | |
| B-08 | Hot folder | v1.x | M-10 | Extends the folder watcher to new images |
| B-09 | Finder tags mirror | v1.x | M-08 | |
| B-10 | Group by day and place | v1.x | M-16 GPS, M-12 | |
| B-11 | Battery-friendly mode | v1.x | M-04 | Smaller prefetch window, cheaper overlays |
| B-12 | Opt-in XMP embedding in JPEGs | v1.x? | V-16 | See V-16/Q1 |
| B-13 | Faster cold frames | v1.x | M-26, M-04 | **Moved to P-02 and P-03.** Cold next image p95 was 232 ms at 24 MP (target 100 ms) |
| B-14 | Memory within the budget | v1.x | M-26, M-04 | **Moved to P-02 and P-04.** Footprint peaked at 3.4 GB against a 2 GB budget |
| B-15 | Main-thread frame work | v1.x | M-26, M-14 | **Moved to P-05.** Cull feedback (p95 41 ms), overlay toggles (36 ms) and zoom (36 ms) miss one display frame while a frame loads. The upload is not on the main thread (see P-05) |
| B-16 | Faster capture times | v1.x | M-26, M-01 | **Moved to P-07.** 5,000 files take 3.7 s (target 3 s) |
| B-17 | Gate on the slowest Mac and slow media | v1.x | M-26, G-3, G-11 | **Closed:** no other Mac, SD card or SMB share is available (G-3, G-11). The real 1,000-frame shoot is in P-01 |
| B-18 | Zero idle CPU in Loupe | v1.x | M-26 | **Moved to P-09.** 0.18% with nothing changing (Grid: 0.01%) |
| B-19 | Key remapping and presets | v1.x | M-05, M-22, M-23 | **Moved from V-14** (4 Oct 2026), then **moved back to V-14** the same day: you asked to build it now |
| B-20 | Tags (`dc:subject` XMP keywords) for exported JPEG/HEIC files (I17) | v1.x | V-21, M-08 | Lightweight tag popover (`⌘T`) writing `dc:subject` into XMP and embedding on exported non-RAWs for iOS Photos / Immich |
| B-21 | Spike: native JXL decode, metadata, and encode capabilities | v1.x | M-02, V-21 | macOS 27, Apple silicon; no bundled codec. Gate all JXL stories on runtime evidence |
| B-22 | Basic JXL viewing | v1.x | B-21, M-01, M-02 | Scan and open standard still `.jxl` files; show a grid thumbnail and loupe image |
| B-23 | Complete JXL photo workflow | v1.x | B-22, M-04, M-16, M-17, V-01, V-07 | Full-resolution viewing, useful camera metadata, overlays, ratings, and sidecars |
| B-24 | Export RAWs as JXL | v1.x | B-21, B-23, V-21, V-22, V-30, V-39 | Same export panel and controls; 10-bit Display P3 SDR; keep a path open for later HDR |
| B-30 | Hybrid intent search for commands and shortcuts | v1.x | V-14, V-31 | Curated photography aliases plus on-device `NLEmbedding` fallback in Command Bar and Keys settings |
| B-68 | Sidebar Settings window and complete user preferences | v1.x | M-22, V-37, B-35, B-61, B-67 | Replace 7 toolbar tabs with a `NavigationSplitView` sidebar and expose all meaningful user preferences |
| L-01 | Sharpness score badge | Later | V-06 | Reuses the peaking kernels |
| L-02 | RAW-level histogram and clipping stats | Later | V-02, V-04 | Needs sensor data before white balance |
| L-03 | Waveform, RGB parade, vectorscope | Later | M-17 | |
| L-04 | Shadow boost preview | Later | M-03 | |
| L-05 | Second-display Loupe | Later | M-13 | Breaks the "one window" principle; revisit then |

## JPEG XL stories

### B-21 · Spike: native JXL decode, metadata, and encode capabilities

**Depends on:** M-02, V-21

> As a developer, I want to verify macOS image support for JXL before implementation, so that Oxys uses only supported system capabilities.

**Context and decisions**
- Oxys targets macOS 27 or newer and Apple silicon only.
- Do not bundle `libjxl` or another JXL codec. A JXL feature must use macOS-provided frameworks.
- Apple publishes `UTType.jpegxl` as `public.jpeg-xl`: [Apple UTType documentation](https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/jpegxl). A declared type does not prove that Image I/O can encode files.
- Public documentation found so far does not confirm Image I/O JXL encoding or 10-bit output. Verify the runtime behavior on macOS 27.
- JXL viewing compatibility must cover macOS 26 and 27. Oxys itself still requires macOS 27.
- Animated JXL is out of scope.

**Scope**
- Check Image I/O source type recognition, full decode, thumbnail decode, alpha, color profile, and metadata extraction.
- Check destination support and encode still JXL images at 10-bit Display P3 SDR.
- Verify output with an independent reader available on macOS 26 and 27. Check sample depth, color profile, orientation, and metadata.
- Test lossy and lossless files. Include files with camera EXIF, maker notes, GPS, XMP, alpha, and wide-gamut color.
- Record macOS build, hardware, sample files, API results, and output inspection in `docs/spikes/jpeg-xl.md`.

**Acceptance criteria**
- [x] The spike report records system decode and thumbnail results for lossy and lossless files.
- [x] The report records metadata fields the system APIs can read and write, including maker notes.
- [x] The report confirms or rejects 10-bit Display P3 SDR encoding through system frameworks. (Rejected: no macOS system encoder exists.)
- [ ] An exported sample opens on macOS 26 and 27 and reports the expected sample depth and profile. (Blocked: no system-exported JXL sample can be produced without a bundled codec; see [jpeg-xl.md](../spikes/jpeg-xl.md).)
- [x] If any required capability is missing, the report marks dependent stories blocked by the no-bundled-codec decision and proposes reduced scope. (B-24 marked `parked`; reduced scope implements B-22 and B-23 only.)

**Open questions**
1. If macOS cannot encode 10-bit JXL through a system framework, should Oxys defer JXL export or offer another system-supported JXL mode? **Decided:** defer export (`B-24` parked); do not lower precision and do not bundle a codec.
2. Which independent JXL reader will verify output on macOS 26 without adding a product dependency? **Decided:** use Homebrew `jpeg-xl` (`cjxl`/`jxlinfo` 0.13.0) and `exiftool` (13.55) locally for the spike only.

### B-22 · Basic JXL viewing

**Status:** Done (commit `3074556`).

**Depends on:** B-21, M-01, M-02

> As a photographer, I want to open JXL still images in Oxys, so that I can review them during a cull.

**Decisions**
- Scan `.jxl` files and accept them as open targets.
- Support still images encoded with lossy or lossless compression.
- Support standard JXL files with embedded metadata. Let macOS handle the file layout.
- Reject animated JXL files. Do not select only their first frame.

**Scope**
- Add JXL to `PhotoFormat`, folder scanning, and open-target validation.
- Decode a grid image and a full loupe image with the system image framework.
- Apply orientation and color information as reported by the decoder.
- Keep the original file unchanged. Do not extract or rewrite embedded metadata.
- Show a clear unsupported or corrupt-file result when decode fails.

**Acceptance criteria**
- [x] Lossy and lossless still JXL files appear in a folder scan and open directly.
- [x] Grid and loupe show the expected image, orientation, transparency, and color profile.
- [x] Animated JXL and corrupt JXL files do not crash the app and show a useful failure state.
- [x] The source file hash and metadata remain unchanged after viewing.
- [x] Existing JPEG, HEIC, TIFF, and RAW viewing behavior remains unchanged.

**Open questions**
1. Should a JXL with multiple non-animated frames be unsupported with animated files? **Proposed:** yes; Oxys treats one still image as one photo.

### B-23 · Complete JXL photo workflow

**Status:** Done (commit `1d49a93`).

**Depends on:** B-22, M-04, M-16, M-17, V-01, V-07

> As a photographer, I want JXL images to work throughout Oxys, so that I can judge and rate them like other photos.

**Decisions**
- JXL follows the existing image workflow for thumbnail caching, prefetch, full-resolution zoom, histogram, clipping, ratings, and XMP sidecars.
- Preserve and expose camera information that is useful for identifying and judging a photograph.
- Useful fields include camera make and model, lens make and model, focal length, exposure time, aperture, ISO, exposure compensation, capture date, orientation, GPS, serial numbers, AF and focus data, maker notes, and embedded XMP.
- Use embedded previews when available. Otherwise, decode the JXL image at the size required by the view.
- Respect the existing private-metadata display and export behavior. Never write into a JXL original; ratings and labels use sidecars.

**Scope**
- Integrate JXL decode with the frame loader, cache keys, cancellation, prefetch, and memory budget.
- Feed decoded pixels into zoom, histogram, clipping, and focus-peaking paths.
- Read camera metadata through the system APIs and maker-note parser where supported.
- Read embedded ratings and labels when no sidecar exists, following G-8 and the existing sidecar precedence.
- Keep lossy and lossless still images in the same workflow. Animated JXL remains unsupported.

**Acceptance criteria**
- [x] JXL thumbnails use the existing cache and prefetch paths without stale frames after navigation.
- [x] Full-resolution zoom reaches native image pixels and respects orientation and color profile.
- [x] Histogram, clipping, and focus peaking use the decoded JXL pixels and follow existing image behavior.
- [x] Camera metadata appears in the inspector when present and supported. Missing fields remain empty without misleading defaults.
- [x] Ratings and labels write to XMP sidecars. The JXL source file is never modified.
- [x] Memory, cancellation, and decode failures follow existing image-pipeline behavior.
- [x] Representative lossy, lossless, high-bit-depth, wide-gamut, alpha, and large images are checked.

**Open questions**
1. If maker notes exist but macOS cannot expose or preserve them, should Oxys report the missing data or leave the field unavailable? **Proposed:** show only values the system can read; document unsupported maker-note fields in the spike report.
2. Are embedded XMP ratings and labels authoritative when no sidecar exists? **Proposed:** yes, following the existing embedded-metadata fallback rules for supported formats.

### B-24 · Export RAWs as JXL

**Status:** Parked (blocked by the no-bundled-codec decision; macOS 27.2.1 provides no system JXL encoder, see [jpeg-xl.md](../spikes/jpeg-xl.md)).

**Depends on:** B-21, B-23, V-21, V-22, V-30, V-39

> As a photographer, I want to export a developed RAW as JXL, so that I can keep a high-bit-depth image in a compact format.

**Decisions**
- JXL is an additional format in the existing export panel. Export from RAW files only.
- Develop at the decoder's defaults, as for developed JPEG and HEIC.
- Start with 10-bit Display P3 SDR. Keep future HDR support possible, but do not add HDR export in this story.
- Use the same quality control, maximum file-size control, progress, cancellation, collision naming, and destination-folder guard as other developed formats.
- Copy useful camera and capture metadata from the RAW: EXIF, GPS, IPTC/XMP, maker notes, camera and lens details, and file attributes when supported by the destination and system APIs.
- Preserve the existing private-metadata removal option. When enabled, apply its current rules.
- Preserve Oxys ratings and labels. Remove RAW develop settings and source-layout tags that would be wrong on the developed image, following V-21.
- Do not silently drop useful camera metadata. Report any field category that cannot be copied. Define fail-versus-warn behavior after B-21 measures system support.

**Scope**
- Add a developed JXL format to the existing export path, sizing estimator, panel, job summary, and remembered format settings.
- Render the developed RAW at 10-bit Display P3 SDR and encode JXL using only macOS-provided frameworks.
- Preserve orientation 1, developed pixel dimensions, the embedded color profile, camera metadata, XMP, and file attributes.
- Reuse atomic writes, no-overwrite suffixes, cancellation cleanup, and the folder guard.
- Do not implement HDR, animation, or exports from non-RAW images.

**Acceptance criteria**
- [ ] JXL appears in the existing export panel only when system encoding is available.
- [ ] Output is verified as 10-bit Display P3 SDR and opens on macOS 26 and 27.
- [ ] Output keeps useful camera and capture metadata, including maker notes when system encoding allows it.
- [ ] Output keeps XMP ratings and labels, dates, permissions, and extended attributes where supported.
- [ ] The private-metadata option removes the same fields as other developed formats.
- [ ] Quality and max-file-size modes work with a JXL-specific estimator and preserve full resolution.
- [ ] Cancel, name collisions, metadata loss, and encode failures produce accurate summaries and leave no partial files.
- [ ] The output never overwrites a file and never writes into a folder containing a selected source.

**Open questions**
1. What JXL quality scale and default match the existing 50–100 quality slider? **Proposed:** choose a default from visual and size comparisons in B-21; persist a JXL-specific value.
2. If the system encoder cannot preserve maker notes or another useful camera field, should the export fail or proceed with a warning? **Proposed:** decide after the B-21 capability report; never silently lose fields.
3. Does the system encoder produce alpha for developed RAWs? **Proposed:** preserve alpha if present; otherwise export opaque pixels.

## Command and shortcut search

### B-30 · Hybrid intent search for commands and shortcuts

**Depends on:** V-14, V-31

> As a photographer, I want to find commands and shortcuts by intent, so that I do not have to guess exact command titles.

**Decisions**
- Apply hybrid intent search in both the Command Bar (`V-31`) and Keys settings (`V-14`).
- Match queries across command titles, category names, shortcut keys, curated aliases, and on-device `NLEmbedding` similarity.
- Support photography terms (such as `burst`, `stack`, `pick`, `bin`, `cull`) and general English synonyms.
- Rank exact and substring matches on title, category, or key binding first, followed by curated alias matches, then embedding matches.
- Evaluate multi-word queries with AND logic: every query word must match the command through title, category, key binding, alias, or embedding.
- Apply a strict embedding similarity threshold so weak or unrelated matches stay hidden.
- Keep result rows clean. Do not add extra match badges or separate section headers for intent matches.
- Keep search scoring and ranking pure in `Packages/Commands`. Isolate `NaturalLanguage` (`NLEmbedding`) access behind a small boundary protocol for deterministic unit tests.

**Scope**
- Add curated search aliases to `Command` entries in `Packages/Commands`.
- Unify Command Bar search (`CheatSheet.search`) and Keys settings search (`KeysPane`) on one shared search engine in `Packages/Commands`.
- Load the system English `NLEmbedding` lazily on first non-exact search so app launch stays fast.
- Precompute or cache command term vectors in memory after the first embedding load.
- Handle missing or unavailable system embeddings gracefully by falling back to title, category, key, and alias matching.
- Add unit tests covering ranking order, multi-word AND queries, curated aliases, threshold filtering, and embedding fallback with a deterministic test double.

**Acceptance criteria**
- [x] Searching `stack` or `burst` finds group-related commands in both the Command Bar and Keys settings.
- [x] Searching general English synonyms not listed in aliases (for example, `discard` for reject) returns relevant commands when above the similarity threshold.
- [x] Exact title, category, and key-binding matches rank ahead of alias and embedding matches.
- [x] Multi-word queries (for example, `hide rejected` or `group burst`) require every word to match.
- [x] Unrelated or nonsense queries return no results instead of low-confidence embedding matches.
- [x] Result rows keep the existing visual layout with no extra match badges or extra section headers.
- [x] Search works offline and degrades cleanly if the system embedding asset is unavailable.
- [x] `Packages/Commands` unit tests verify ranking, AND matching, alias lookup, and threshold behavior without loading the live system embedding.

**Open questions**
1. What cosine distance threshold best balances recall and noise for `NLEmbedding.wordEmbedding(for: .english)`? **Decided:** `0.56` on unit-normalized cosine distance (`1 - cosSimilarity`), recorded in `CosineDistanceThreshold.standard` and calibrated on `CommandTable.standard`.
2. Should `NLEmbedding` run per word token or on whole command phrases (`sentenceEmbedding`)? **Decided:** use per-token word embeddings (`NLEmbedding.wordEmbedding(for: .english)`) with cached unit vectors and lexical-miss fallback.

## Diagnostics and observability

### B-48 · Unified logging (`os.Logger`) without disk overhead

**Depends on:** F-02, M-03, M-04

> As a developer, I want structured system logging across render, navigation, pipeline, and sidecar boundaries, so that I can diagnose runtime bugs without adding disk I/O.

**Decisions**
- Use Apple Unified Logging (`os.Logger`) with subsystem `com.thanosam.Oxys`. Do not write custom log files to disk during normal use.
- Centralize `Logger` definitions in `Packages/Diagnostics` (`OxysLog`) alongside `Perf`.
- Use `.debug` for high-frequency events (`render()`, `layout()`, `show(_:)`, `presentedHandler`). These messages stay inactive unless a log stream or debugger attaches.
- Use `.info` for state transitions (mode switches, `setActive`, folder open/close, memory lifecycle events). These messages stay in the system RAM ring buffer.
- Use `.error` and `.fault` for real failures (`nextDrawable()` returning `nil`, decode failures, sidecar write errors).
- Never log inside per-cell Grid loops or continuous pointer-drag streams.
- Keep `FrameLog` (`OXYS_FRAME_LOG`) intact for automated stale-frame verification.

**Scope**
- Add `OxysLog` in `Packages/Diagnostics` with categories: `canvas`, `loupe`, `navigation`, `pipeline`, `sidecar`, `commands`, and `export`.
- Migrate the existing loggers in `KeymapStore` and `ExportSizeEstimator` to `OxysLog`.
- Add `.debug` and `.error` logs in `LoupeView` (`render`, `show`, `viewDidMoveToWindow`, `nextDrawable` failure, and `presentedHandler`).
- Add `.info` and `.debug` logs in `LoupeController` (`setActive`, `load`, stand-in vs full preview, cancellation, failure) and `SessionModel` (mode switches and memory lifecycle events).
- Add `.info` and `.error` logs in `ImagePipeline` / `FramePipeline` and `SidecarWriter` for cache misses, decode failures, and write errors.
- Document `log stream` and `log show` commands for capturing debug and info traces.

**Acceptance criteria**
- [x] `OxysLog` provides all category loggers from `Packages/Diagnostics` under subsystem `com.thanosam.Oxys`.
- [x] Normal app usage produces zero custom log files and does not persist `.debug` or `.info` messages to disk.
- [x] `log stream --predicate 'subsystem == "com.thanosam.Oxys"' --level debug` traces Grid-to-Loupe transitions, `LoupeView.render()`, and `presentedHandler` completion.
- [x] `make check-boundaries`, `make build-debug`, `make test`, and `make build` pass with zero warnings.

**Open questions**
1. Should Oxys also add a Help menu action that exports recent in-memory logs via `OSLogStore(scope: .currentProcessIdentifier)`? **Decided:** defer to a follow-up enhancement if `log stream` and `log show` prove insufficient.

## Settings

### B-68 · Sidebar Settings window and complete user preferences

**Depends on:** M-22, V-37, B-35, B-61, B-67

> As a user opening Settings (`⌘,`), I want a sidebar Settings window that fits small screens and exposes all useful preferences.

**Decisions**
- Replace the toolbar `TabView` in `App/Oxys/SettingsView.swift` with a `NavigationSplitView` sidebar and scrollable `.formStyle(.grouped)` detail pane.
- Use a fixed window size (proposed `680 × 520 pt`) so Settings fits 13-inch and 14-inch MacBook screens without vertical jumping.
- Preserve `SettingsWindowTag` so `CommandCenter` ignores key events while Settings is the key window.
- Expose only durable user preferences that change default behavior or workflow ergonomics. Keep transient per-session toggles out of Settings.
- Keep every existing `UserDefaults` and `@AppStorage` key backward-compatible so upgrades preserve user choices.

**Scope**
- **Sidebar layout and navigation:**
  - Add a keyboard-navigable sidebar list with SF Symbols and remember the selected category during the session.
  - Let `KeysPane` fill the detail pane instead of using a hardcoded `470 pt` height.
- **Categories and configurable options:**
  1. **General (Workflow and Startup):** Reopen last folder (`reopenLastFolder`), Auto-advance (`autoAdvance`), Stacking rule and custom gap (`burstGroupingGap`, `stackCustomGapValue`, `stackCustomGapUnit`). Add default stack expansion in Grid (`burstExpansionDefaultMode`) and show burst mini-filmstrip in Loupe (`showBurstStrip`).
  2. **Viewing and Overlays (new):** Sticky zoom (`stickyZoom`), default Loupe info overlay level (`infoLevel`), show decision badge (`showDecision`), show truth badge (`showTruthBadge`), show histogram (`showHistogram`), show film strip (`showFilmStrip`), show inspector (`showInspector`), show merged-view folder headers (`showFolderHeaders`), and default Grid thumbnail size (`gridThumbnailStep`).
  3. **Media:** RAW development mode (`rawMode`), Automatic RAW at 1:1 (`rawAutoActual`), Lens correction (`rawLensCorrection`), RAW+JPEG pairing (`pairRawJpeg`), and Live Photos in Grid, Loupe autoplay, and delete behavior (`LivePhotoSettings`).
  4. **Analysis:** Focus Peaking (mode, color, sensitivity, reset) and Highlight and Shadow Clipping (thresholds, stripes, reset). Add default Visual Similarity threshold (persisted in `UserDefaults`, replacing session-only `SimilarityController.preferredThreshold`).
  5. **Keys:** Existing `KeysPane` (search, presets, import/export, reset). Add key-hold threshold (`keyHoldThresholdSeconds`).
  6. **Sidecars:** Sidecar naming style (`sidecarNaming`) and interop guidance.
  7. **Sharing and Export:** AirDrop RAW format (`AirDropSettings.formatKey`) and remove location and serial numbers (`AirDropSettings.removePrivateKey`). Add Export defaults: compression mode (`exportSizingMode`), JPEG quality (`exportJPEGQuality`), HEIC quality (`exportHEICQuality`), max file size cap (`exportMaxFileSizeMB`), and merged-view folder layout.
  8. **Editors:** Default external editor and configured editors list (`EditorStore`).
  9. **Memory and Caches:** Frame Cache limit (`prefetchBudgetMB`), Cached RAW Frames (`rawCacheCount`), and Disk Caches (Thumbnails, Feature prints, AirDrop cache, and Clear actions).
- **Live sync:** Update open windows immediately when a preference changes, via `UserDefaults.didChangeNotification` or `@AppStorage`.

**Acceptance criteria**
- [ ] Settings (`⌘,`) opens as a fixed-size `NavigationSplitView` window that fits cleanly on a 13-inch MacBook display.
- [ ] Every category uses `.formStyle(.grouped)` with native macOS controls and scrolls smoothly when content exceeds the detail height.
- [ ] All existing `UserDefaults` keys continue to load and save without migration loss.
- [ ] New Viewing, Stacking, Similarity, Key-hold, and Export preferences apply immediately or on next use as documented.
- [ ] Full keyboard navigation (sidebar focus, arrow keys, Tab, `Esc`, VoiceOver labels) works without `CommandCenter` intercepting shortcuts.
- [ ] `make verify` and `make keys-selftest` pass with zero warnings.

**Open questions**
1. Should Settings include a sidebar search field that filters preferences by keyword, or start without search? **Proposed:** start without sidebar search; `Keys` keeps its own command search field.
2. Should per-window chrome toggles (`showToolbar`, `showInspector`, `showFilmStrip`, `showHistogram`) live in `Viewing and Overlays` or stay menu-only? **Proposed:** include default visibility in `Viewing and Overlays` as "Defaults for New Windows" while View menu toggles still control the active window.
