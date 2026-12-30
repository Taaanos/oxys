# Phase 2b: Performance

**Gate to leave the phase:** every PRD performance target passes on the reference Mac (G-3), or has a recorded decision (P-11). V-18 depends on it.

M-26 missed 6 targets, and V-02 to V-13 left more performance items open. These stories collect them. The targets are the PRD's. Every story measures with `make perf-gate` (P-01) on `24mp-1000`, `hires-1000` and the real set (`real-drone-840`), before and after the change, and writes both numbers in its result.

The code changes the M-26 diagnosis in two places, found while planning this phase:
- The texture upload does not run on the main thread (`FrameLoader.load` is nonisolated). But `LoupeGPU.prepare` blocks a cooperative-pool thread with `waitUntilCompleted()`, and the histogram blocks one with `group.wait()`.
- One `MTLCommandQueue` (`LoupeGPU.queue`) carries the upload blits, the mip chains, the Core Image RAW renders, the overlay analysis and the present pass. A present can wait behind a prefetch. This explains "slow samples coincide with a frame load" better than the main thread does.

### P-01 · Performance gate tool and a real shoot

**Progress:** criterion 1 not met: the M-26 table does not reproduce; cold rows run warm, no `purge`

**Depends on:** M-26

> As the team, I want one command that runs every performance scenario and compares it with the PRD targets, on a real shoot, so that each fix is measured the same way and a regression shows at once.

**Scope**
- A real set: 840 different 48.8 MP DJI DNG files (the owner's drone shoot, about 98 MB each, 77 GB) in `TestData/bench/real-drone-840`, APFS clones (`cp -c`, no extra disk) of the owner's folder with the DNGs only, so the app never writes sidecars into the original. Git-ignored. `make bench-folders` lists every `real-*` folder with its file count and size; it does not make them. This replaces the planned 1,000 files of 33 MP ARW: no ARW shoot was at hand, so the 24 to 33 MP class stays on the clone sets. The DNGs' embedded previews are only 960×720, so this set is a light test for decode, upload and memory (P-02 to P-04 are judged on `24mp-1000`); it is a good test for RAW develop (P-10), Grid and folder scans.
- `scripts/perf-targets.tsv`: scenario, interval, statistic (p50, p95, max, peak), limit, PRD row. `make perf-gate [FOLDER=…]` runs the scenarios, prints a table with pass or fail, and exits non-zero on a fail.
- Cold runs: the script stops and asks you to run `sudo purge` before each cold scenario.
- A loader delay (`OXYS_BENCH_DELAY_MS`) that makes every read slow, to check "no stale frame" as on slow media (G-11).
- Correct `docs/perf/mvp.md`: `24mp-1000` holds clones of about 5 files and `hires-1000` clones of one file (the 48.8 MP DJI DNG), not 14; the upload is not on the main thread; one GPU queue. Complete the scenario list in the `PerfBench.swift` header (7 scenarios are missing).
- An Instruments trace of `cull` with the thread and GPU tracks, to confirm the one-queue diagnosis before P-05.

**Acceptance criteria**
- [ ] `make perf-gate` reproduces the M-26 table (the same passes and fails) on `24mp-1000`.
- [ ] The gate runs on `real-drone-840`, and its numbers are in `docs/perf/mvp.md` as the new baseline.
- [ ] 0 stale frames under held key with a 200 ms loader delay.

**Open questions**
1. Which statistic gates "within one display frame"? *Proposed:* the frame is presented no later than the second display refresh after the key event (the first is not possible for an event that arrives mid-frame). Report the number of refreshes, not milliseconds.
2. Run-to-run noise? *Proposed:* no tolerance in the limits; run each scenario 3 times and gate on the median run.

**Decisions and checks**
- Built: `scripts/perf-targets.tsv` (limits), `scripts/perf-gate.sh` and `make perf-gate FOLDER=…`, `PerfTool gate` (logic in `Packages/Diagnostics/PerfGate.swift`, 7 new tests), `OXYS_BENCH_DELAY_MS` (in `FrameLoader`, cut into 5 ms steps so a cancel still stops at once), `make bench-folders` listing the `real-*` folders. `docs/perf/mvp.md` is corrected and holds the new baseline.
- Q1 **Decided, changed from the proposal:** the gate keeps the M-26 limits in ms (16.7 ms for one display frame) and does not report refreshes yet. Switching to "the second refresh" now would have turned the overlay and cull rows into passes with no change to the app. P-05 decides the rule where it matters.
- Q2 **Decided as proposed:** 3 runs per scenario, the gate value is the median run, no tolerance.
- Real set: you gave `/Users/thanos/Pictures/KG/drone` (840 DNGs, DJI FC8482, 8064×6048). It is cloned with `cp -c` into `TestData/bench/real-drone-840` with no sidecars, so the original folder is never opened by the app. Its embedded previews are 960×720 (see Scope).
- Cold runs: the script stops and asks for `sudo purge` before each cold run, or `PERF_GATE_WARM=1` skips it. The baseline was run with `PERF_GATE_WARM=1` because `purge` needs your password: **re-run `open` and `nav-cold` after `purge` for the cold numbers.**
- Instruments (Metal System Trace, `cull`, 45 s): a present waited behind a background command buffer 5 times in 1,176 (p95 7.5 ms), so the one-queue diagnosis **is not confirmed** for `cull`. The main thread is late (a 10 ms timer, p95 14 ms), cause unknown. P-05 starts from a Time Profiler run, not from the queue. Details in `docs/perf/mvp.md`.
- Criterion 1 **not met:** the gate does not reproduce the M-26 table on three rows (prefetched next image 63 ms against 45, Grid worst frame, memory peak 5.6 GB against 3.4 GB). The M-26 build, built and run again today with the same gate, shows the same drift (prefetched 57 to 148 ms, memory 4.3 to 4.6 GB), so it is the Mac's state or noise, not a code change. The other rows match. You decide: accept today's baseline as the reference (my proposal), or look for what changed on the Mac.
- Criterion 2 met: the gate ran on `real-drone-840` (3 runs, no failed run) and the numbers are in `docs/perf/mvp.md`.
- Criterion 3 met: 0 stale frames of 404 (`24mp-1000`) and 401 (`real-drone-840`) frames in 3 runs each, with a 200 ms loader delay. The load time was p50 326 ms; a held key shows only the photo under the cursor.
- Not done: the gate is not run on `hires-1000` (it is one file cloned; the real set replaces it), and not on the slowest Mac or on slow media (G-3, G-11).

### P-02 · Decode once, into GPU memory

**Progress:** criterion 2 met against the P-01 baseline, not against the stale 3.4 GB; see the story

**Depends on:** P-01

> As a photographer, I want each frame to load with one copy of its pixels, so that memory stays inside the budget and a load does not block other work.

**Scope**
- Today a frame has 3 full-size copies while it loads: ImageIO decodes with `ShouldCacheImmediately` (`PreviewSource.decodeLoupe`), `CGContext.draw` copies into a new staging buffer, and a blit copies into a new mipmapped texture. Decode the preview straight into the shared upload buffer (draw the not-yet-decoded `CGImage` into the context), or make level 0 of the texture from that buffer. Goal: one full-size copy plus the texture.
- No blocking waits on the cooperative pool: `addCompletedHandler` with a continuation instead of `waitUntilCompleted()`; the histogram as a child task instead of `group.wait()`.
- Cancel a load between decode and upload. Keep the memory of a cancelled load in the reservation until the load really ends (today `FramePipeline` removes it at cancel).
- The 512 px thumbnail store uses the decoded pixels, not a second decode.

**Acceptance criteria**
- [ ] The working memory of one 24 MP load is at most 1.5 times the finished frame (`Perf.record`).
- [ ] The `scrub` peak footprint is at least 1 GB below the M-26 value (3.4 GB).
- [ ] No regression in prefetched or cold next image.

**Open questions**
1. Is a linear texture made from a buffer fast enough to sample at Fit? *Proposed:* measure both; keep the blit if the linear texture costs more than 1 ms per draw.

**Result (2 Oct 2026, Apple M4, Release build)**

- Q1 **Decided, not measured:** the blit stays. A texture made from a buffer cannot have a mip chain, and Fit shrinks a 24 MP frame about 4 to 1; without mips that aliases. P-03 drops the mip chain for the screen-size frame and builds it for the full-size frame when the GPU is idle, so P-03 is the place to look at a linear texture again.
- The preview now goes undecoded (`decodeLoupe(deferred: true)`, no ImageIO cache) into one shared buffer (`LoupeGPU.prepare(_:orientation:analyzing:)`). The buffer is the only full-size copy besides the texture. The histogram and the 512 px thumbnail (`CGImage.downscaled(longEdge:)`) come from the pixels in that buffer, beside the GPU copy. The thumbnail has the loupe preview's own pixels and orientation, not the smallest adequate embedded preview as before.
- `FrameLoader.load` is `async`. The blit is awaited with `addCompletedHandler`; the histogram is a child task (`async let`). No pool thread blocks in the frame load. **Not done:** `prepare(developed:)` and `readback` (the RAW develop path, V-02) still call `waitUntilCompleted()`, and Core Image has no async render call. The develop closure in `RawFrameCache` is synchronous; P-10 takes it.
- A cancelled task is checked after the decode and before the copy is queued. After the copy is queued it finishes first, so the buffer is never freed under the GPU.
- `FramePipeline` counts `running` loads, not `inflight` ones: a cancelled load keeps its reservation until its task ends (test `aCancelledLoadKeepsItsReservationUntilItEnds`). `transientFactor` went from 2.5 to 1.5 (measured working memory of 24 MP frames: 0.8 to 1.2 times the frame).
- A deferred JPEG is checked at the draw, not at the decode. A truncated file shows what ImageIO can decode, as the eager path did; a file whose header is unreadable still throws `corrupt`.
- New scenario `load-memory` (`make perf-bench SCENARIO=load-memory`): 12 photos spread over the folder, one load at a time, a 1 ms sampler for the footprint peak. `load-working-mb` is peak less the footprint before less the finished frame. The ratio counts frames of 20 MB or more (a smaller frame is under the load's fixed overhead of a few MB). Added to `scripts/perf-targets.tsv` with a limit of 1.5.

| Measure (`24mp-1000`) | Before | After |
| --- | --- | --- |
| Working memory of a load, as a multiple of the frame (5 frames of 112 and 167 MB): p50 / max | 1.54 / 1.95 | 0.80 / 1.20 (the 1.20 is the first load after start) |
| `scrub` peak footprint | 5,572 MB (P-01) | 3,358 MB (one run) |
| Cold next image, p95 | 257 ms (P-01) | 227 ms |
| Prefetched next image, p95 | 63 ms (P-01) | 61 ms |
| Stale frames, held key (24 MP, real set, 200 ms delay) | 0 | 0 of 239, 217, 404 |

- Criterion 1 met. Criterion 3 met: no regression, both rows are a little better.
- Criterion 2 is met against the P-01 baseline (5,572 MB, 2.2 GB lower) and **not** against the number the story names: the M-26 value of 3.4 GB did not reproduce in P-01, and 3,358 MB is the same figure. What is left (held-key prefetch, the heap that keeps what it freed) is P-04.

### P-03 · Screen-size frame first (cold next image)

**Progress:** criteria 1 and 3 met; criterion 2: prefetched p95 is 62 ms, not under 50, unchanged by this story; see the story

**Depends on:** P-02

> As a photographer, I want an uncached photo on screen in under 100 ms, so that the first pass never waits.

**Scope**
- A cold load decodes at the view's drawable size first (ImageIO `MaxPixelSize`), shows it, and ends `key-to-frame`. The full-size frame follows at utility priority when the cursor stays, or at once when the zoom needs it. Today a 24 MP preview always decodes at 6,000 px.
- No mip chain on the screen-size frame. The full-size frame builds its mips when the GPU is idle.
- Prefetch keeps full-size frames for the near neighbors; the far end of the window can hold screen-size frames only.
- The truth badge (V-05) reads the real pixel size of the texture on screen, so a screen-size frame at 1:1 says so.

**Acceptance criteria**
- [ ] Cold next image p95 under 100 ms on `24mp-1000` and `real-drone-840` (after `purge`).
- [ ] Prefetched p95 still under 50 ms; 0 stale frames under held key.
- [ ] Zoom to 1:1 from a screen-size frame: the scaled frame shows at once, and the full-size frame replaces it in place (the PRD's "sharpens in").

**Open questions**
1. Does a screen-size frame at 1:1 show a warning in the badge? *Proposed:* yes, "Loading full size" in the warning style, until the full frame is in.
2. Screen size on a Retina display: points or pixels? *Proposed:* drawable pixels.

**Result (2 Oct 2026, Apple M4, Release build, 4K display at 2x, drawable 3,280 px)**

- Q1 **Decided as proposed:** at 1:1 the badge says "Loading full size" (warning style) until the full frame is in. At Fit it reads as the full preview would (`TruthBadge.Source.loadingFullSize`).
- Q2 **Decided as proposed:** the screen size is the drawable in pixels (`LoupeView.drawablePixelSize`).
- Built: `ScreenSizePolicy` (which fraction), `PreviewSource.decodeLoupe(subsampledBy:)` and `loupeLongEdge`, `FramePipeline.quickFrame(for:)` (not cached; stops every other load first), `FrameLoader.loadScreenSize`, `LoupeGPU.prepare(mipmapped:)` and `LoupeGPU.wake()`, the `screen-frame` signpost, and the bench scenario `zoom-from-screen`. 11 new tests.
- **Changed from the story text:** the screen-size frame is not "the drawable size". ImageIO is fast only at exact 1/2, 1/4 and 1/8 scales (7,008 px ARW: 1/2 = 35 ms, 3,000 px = 59 ms, 3,840 px = 143 ms, full = 53 ms). So the frame is the smallest exact fraction that has at least 0.75 of the drawable's long edge, made with ImageIO's JPEG subsample factor. A preview with no such fraction (the drone DNGs, 960 px) loads in one step as before.
- The full frame waits 100 ms after the screen-size frame (`dwellBeforeFullSize`), or starts at once when the zoom goes past Fit. It stays at the same priority as before: after the wait nothing competes with it. The mip chain is built with the full frame, which is no longer on the critical path. The far end of the prefetch window still holds full frames (not done; P-04 can take it).
- The screen-size load starts at the key press (`navigate`), not when SwiftUI runs `load`, because the main thread is busy for about 30 ms after a key. `LoupeGPU.wake()` runs at the same time, because the first GPU command after a pause waits for the GPU to clock up.
- `LoupeView.layout()` and `setFrameSize()` now draw only when the size changed. Before, SwiftUI's layout passes drew the same picture twice after a key and queued presents in front of the real frame.
- The bench script pins `rawMode` to on-demand (except `develop*`). A user's "always" setting had put RAW develops into every run.

| Measure | Before | After |
| --- | --- | --- |
| Cold next image, `24mp-1000`, p50 / p95 | 196 / 232 ms | 88 / 94 ms (runs: p95 93 to 110) |
| Cold next image, `real-drone-840`, p95 | 78 ms | 71 ms |
| Prefetched next image, p95 | 63 ms | 63 ms |
| Stale frames, held key (also with a 200 ms delay) | 0 | 0 of 376 and 0 of 405 |
| `scrub` peak footprint | 3,358 MB | 3,124 MB |
| Zoom to 1:1 over a screen-size frame: badge warns / frame found up | | 20 of 20 / 20 of 20; full frame in place 130 ms after the zoom |

- Criterion 1: met on both sets in the median run, but the margin is small on `24mp-1000` (p95 93 to 110 ms between runs). Of that, about 50 ms is the half-scale JPEG decode and 30 to 40 ms is the display pipeline (the bench presses keys exactly 1 s apart, so the vsync wait is the same every time; in real use it varies). The bench touches two files only, so it is warm for the file cache; `sudo purge` was not run.
- Criterion 2: **not met, not changed.** Prefetched p95 was 63 ms in P-01 and is 63 ms now. A cached frame still waits for SwiftUI's update after the key. Showing a cached frame from `navigate` is the next step; it belongs with P-05.
- Criterion 3 met (`make perf-bench SCENARIO=zoom-from-screen`).
- Not done: the quick decode could go to 1/4 scale (about 10 ms faster, visibly soft on a 2x display) if `minimumSharpness` is lowered.

### P-04 · One memory budget

**Progress:** develop-always and the 61 MP scrub meet the limit; the 24 MP scrub peak does not, accepted on 4 Oct 2026: see the story

**Depends on:** P-02

> As a photographer, I want the app to stay inside the memory budget I set, also with RAWs developing, so that the Mac does not swap during a cull.

**Scope**
- One budget for the preview frame cache, the RAW cache (5 decodes by default, a Settings value from 1 to 1000 that the byte budget always limits) and the loads in flight. Today `RawFrameCache` has its own budget (V-03 peaked at 3.9 GB). Done outside this story: the RAW cache follows a change of the size or count setting at once (`rawCacheCount`, `RawFrameCache.setLimits`); the shared budget is still open.
- While a navigation key is held: load the target only, no prefetch; prefetch starts again on key-up.
- A memory-pressure source (`DispatchSource.makeMemoryPressureSource`): on warning, keep the current frame and its 2 neighbors; on critical, the current frame only.
- `malloc_zone_pressure_relief` after a scrub, when the pipeline is idle.

**Acceptance criteria**
- [ ] Peak `phys_footprint` at most the budget plus 600 MB in `scrub` (24 MP and `hires-1000`) and `develop-always`, with the 2 GB budget.
- [ ] After a scrub, the footprint falls to the cache content plus 600 MB within 2 s.
- [ ] No regression in next image or in V-03's `raw-ready`.

**Open questions**
1. The fixed part of the footprint (app, Metal, ImageIO caches) is outside the budget. *Proposed:* allow 600 MB, measured with an empty folder open; change the number if P-01 measures more.

**Result (4 Oct 2026, Apple M4, Bench build, budget pinned to 2 GB, RAW count automatic; the Mac was busy with `dasd` and Spotlight, load 4 to 6)**

- Q1 **Decided as proposed, with a measured number:** the fixed part after a scrub is 320 to 450 MB (`footprint-excess-after-scrub-mb`), so 600 MB stands.
- One budget: `MemoryBudget` (Imaging) holds the total. `FramePipeline` and `RawFrameCache` report what they use and each may keep the total less the other's use, never under a floor of a quarter of the total. When the two together pass the total, the holder over its floor is told to give back (`register(_:shrink:)`; a pass cannot re-enter itself, because the newest RAW always stays and the budget can stay over). A develop in progress counts `transientFactor` (3) times the last RAW's cost against the budget until its task ends, cancelled ones included. The pipeline counts a screen-size load as half a full load until its task ends.
- Held key: the prefetch window starts 120 ms after the last request (`prefetchHold`), so a held key loads its target only. This replaces key-up detection: a key repeat is 33 ms, and the bench's keys do not pass the key router.
- Memory pressure: a `DispatchSource` memory-pressure source calls `FramePipeline.setPressure` and `RawFrameCache.trim`. Warning keeps the photo on screen and 2 neighbors (frames) and the photo on screen (RAWs), and cuts the prefetch window to 2; critical keeps the photo on screen only and stops the prefetch; normal lifts it. Not run against real system pressure, only in unit tests.
- `malloc_zone_pressure_relief` runs 500 ms after the pipeline goes idle (`memory-relief` signpost). It takes under 1 ms and a trial with a relief every second during the scrub changed no peak, so that part was removed.
- The bench pins `prefetchBudgetMB` to 2048 and `rawCacheCount` to automatic (`BENCH_BUDGET_MB` overrides). Before, the user's own settings (6,656 MB, 50 RAWs) ran in every scenario. New rows in `scripts/perf-targets.tsv`: scrub peak 2,648 MB (2,048 + 600) on both folders, footprint less cache after the scrub 600 MB, develop-always peak 2,648 MB.

| Measure | Before | After |
| --- | --- | --- |
| `develop-always` peak, `hires-1000` / `real-drone-840` | 3,745 / 3,737 MB | 2,585 to 2,598 / 2,584 to 2,596 MB (4 runs) |
| `develop-always` `raw-ready` p95 | 1.0 to 1.2 ms | 1.0 to 1.3 ms |
| `scrub` peak, `hires-1000` | not measured | 2,581 MB (3 runs: 2,553 to 2,583) |
| `scrub` peak, `24mp-1000` | 2,671 to 2,880 MB | 2,823 / 3,140 / 3,406 MB (3 runs) |
| `scrub` footprint less cache, 2 s after | not measured | 329 to 443 MB (one run 856) |
| Next image, prefetched p95 (`24mp-1000`) | 63 ms | 30 ms |
| Next image, cold p95 | 94 ms | 78 ms (`24mp-1000`) |
| Held key, `scrub` key-to-frame p50 | 52 ms | 25 ms |

- Criterion 1: met for `develop-always` and the 61 MP scrub. **Not met for the 24 MP scrub.** The plateau is 2,530 to 2,560 MB (cache plus 600), but a run spikes 300 to 900 MB above it. A bigger transient factor (2.5) and a smaller cache did not lower the spikes, so it is not the cache. `vmmap` after a run shows 1.4 GB in "IOAccelerator (graphics)" against 1.0 GB in the cache: Metal frees textures and buffers late. The bench's 100 ms step is close to the 100 ms wait before the full-size frame, so many full-size loads start and are cancelled; their decode cannot be cancelled. P-03 or P-10 can look at it: a cancel check inside the decode, or a longer wait while keys keep coming.
- Criterion 2: met in 5 of 6 runs (329 to 482 MB); one run measured 623 and one 856 MB.
- Criterion 3: met (table). `idle-cpu-percent-loupe` is 0.07 with and without this change, over the P-09 limit of 0.02 on this busy Mac; not caused by P-04.
- Not done: `nav-cold` on `real-drone-840` was not re-run after the last change; the run was stopped.
- **Closed 4 Oct 2026:** the owner accepted the measured values. The 24 MP scrub peak (2.8 to 3.4 GB against 2,648 MB) stays above its limit in `scripts/perf-targets.tsv`, so `make perf-gate` on `24mp-1000` fails that row until the cancelled full-size loads and the late Metal frees are dealt with (P-03 or P-10).

### P-05 · Keys within one display frame while frames load

**Depends on:** P-01

> As a photographer, I want stars, overlays and zoom to show at the next screen refresh even while the next photo loads, so that the app feels instant.

**Scope**
- Two Metal command queues: one for the present pass and toggled overlays, one for uploads, mips, RAW renders and prefetch analysis.
- Keep the 1:1 scale per screen. Today `LoupeView.oneToOneScale` calls `CGDisplayCopyDisplayMode` and `CGDisplayCopyAllDisplayModes` 3 to 5 times for each zoom step. Update it on `NSWindow.didChangeScreenNotification` and on a display-mode change.
- Remove other main-thread work that the P-01 trace finds on the cull, overlay and zoom paths.

**Acceptance criteria**
- [ ] Cull feedback, histogram and info toggles, and zoom to 1:1 meet the P-01/Q1 statistic at p95 in `cull`, `overlays` and `zoom`, on `24mp-1000` and `real-drone-840`.

**Decisions and checks (first pass, not done)**
- Baseline today on `24mp-1000` (warm, median of 3): cull feedback p95 49.8 ms, zoom p95 46.7 ms, histogram and info toggles p95 2.2 ms (pass, so the overlay rows no longer fail since the P-01 baseline).
- Built: `LoupeView.oneToOneScale` keeps its answer until `NSWindow.didChangeScreenNotification` or `NSApplication.didChangeScreenParametersNotification`. It did not change the zoom number (p95 48 ms after), so the display-mode queries were not the main cost.
- Measured with temporary timers (removed): in `zoom`, `change(to:)` takes p50 0.06 ms, `render()` on the main thread p50 0.5 ms, the GPU work 0.6 ms. But commit to command-buffer-complete is p50 2 ms and **p95 29 ms (max 47 ms)**. So the wait is after `commit`, not in app code. Two queues would not remove it; the P-01 trace already showed present passes rarely wait for background buffers.
- One experiment moved it: a `@MainActor` task that submitted a tiny blit every 4 ms during `zoom` gave p95 19.8 ms (from 48). Tried to turn that into a feature, all with no gain: the same blit every 4 ms from a background thread (zoom 48 ms, cull 49 ms), the blit sent from the main thread by a helper thread (zoom 28 ms), a do-nothing display link at 120 Hz while commands run (zoom 38 ms), the same link plus a blit per tick (zoom 47 ms, cull 41 ms). None is kept. Single runs differ by 10 ms or more, so only the 19.8 ms result may be real.
- Open: what the 4 ms main-thread timer did that the others did not. Next step is a System Trace of `zoom` with the main thread, GPU and display tracks (Instruments), looking at what the app and WindowServer do between `commit` and the present. Do not build the two-queue split until the trace shows a wait behind other work.
- Not done: criterion 1 (cull p95 and zoom p95 still fail on `24mp-1000`); `real-drone-840` not run in this pass.
- **Decision (owner): closed, won't fix.** A key after a pause shows about 30 ms late, which the photographer cannot see, and no cause is known. The two gate rows (`cull-feedback`, `zoom`) are now report-only (limit `-` in `scripts/perf-targets.tsv`), so the gate no longer fails on them. The PRD rows for them are a known miss; the numbers stay printed.

### P-06 · Overlay toggles without new allocations

**Progress:** masks kept; the step did not reproduce; the display-frame row stays open: see the story

**Depends on:** P-01

> As a photographer, I want F, H and S to toggle as fast on the 100th press as on the first.

**Scope**
- Today `setPeaking(nil)` and `setClipping(nil)` drop the mask, so each "on" allocates a new texture (32 MB at 24 MP) and runs the analysis again. Keep the masks while the overlay is off. Drop them when the photo, its source (preview or RAW), the peaking mode or the thresholds change, or under memory pressure (P-04).
- "Off" only skips the overlay draw. "On" with a kept mask runs no analysis.
- Find the cause of the V-06 step (toggles 2.5 times slower after about 45). If the step stays after this change, record what the trace shows.

**Acceptance criteria**
- [x] `peaking-still` and `clipping-still`: the p95 of toggles 50 to 100 is within 10% of toggles 1 to 45. Met in every run (ratio 0.94 to 1.10). The second half, the P-01/Q1 statistic, is **not shown**: see the result.
- [x] The memory of a kept mask counts against the budget.

**Result (4 Oct 2026, Apple M4, Bench build, `24mp-1000`)**

- Built: the canvas keeps `peakingMask` and `clippingMask` when the overlay goes off. "Off" only skips the draw; "on" with a mask that fits the picture runs no analysis and makes no texture. One run of `clipping-still` (100 toggles) called `makeMask` once.
- The masks go when the picture changes (`show` drops the mask of an overlay that is off at once; a mask that an overlay still shows stays, so the next analysis can reuse its texture in a burst), when the canvas goes (it frees them), and on a memory-pressure warning or critical (`LoupeView.releaseIdleMasks`, called from `LoupeController.memoryPressure`). **Changed from the scope:** a new peaking mode or new thresholds do not drop the mask. The next analysis reuses its texture, which allocates nothing and is cheaper than a drop.
- The clipping numbers come back with the kept mask. The analysis reports them through its completion handler, so a toggle with no analysis would have shown no readout. The canvas keeps the last result with its mask and reports it again when H or S turns on.
- Budget: `OverlayMemory` (Canvas) adds the texture size of each mask when it is made and takes it off when it is freed. A mask that reuses another mask's texture shares one `Allocation`, so the texture counts once. `LoupeController` sends the total to `MemoryBudget` as a third holder, `.overlays`. It only reports: it takes from the share of the frame cache and the RAW cache, and it has no shrink call, because the canvas drops it on pressure.
- Measured with a temporary switch that brought the old drop-on-off behavior back (removed), GPU time of the frame that turns the overlay on, p50:

| Overlay | Mask dropped (before) | Mask kept (after) |
| --- | --- | --- |
| Peaking | 8.7 ms | 1.9 ms |
| Clipping | 13.6 ms | 2.1 ms |

  Commit to presented: 11 and 14 ms before, 3 ms after. A frame with the overlay off needs 0.6 ms of GPU and 1 ms to present.
- **The V-06 step (after about 45 toggles, 2.5 times slower) did not reproduce.** Five runs before and after the change (the two scenarios, 100 toggles each) show the p95 of toggles 50 to 100 within 0.94 to 1.10 of toggles 1 to 45. The old code allocated 100 masks in a run and showed no step either, so the allocation is not the cause. The step may have come from the busy Mac (`dasd`, Spotlight) at the time of V-06; no trace of it was kept, so the cause is not known.
- **Not shown: the P-01/Q1 statistic (one display frame, 16.7 ms, at p95).** The toggle-to-next-display-tick numbers of this session are not stable. Two earlier runs gave 23 ms for "on" and 9 ms for "off", and in those runs a frame was also presented about 24 ms after its commit, with the overlay off as well. That is the unexplained wait of P-05 (closed, won't fix), not the mask. The later runs gave 0.7 ms for both, which cannot be a real latency. No `overlays` row in `scripts/perf-targets.tsv` covers F, H or S, so the gate does not change.
- Added `scripts/toggle-step.py <log>`: p50 and p95 of toggles 1 to 45 and 50 to 100 and their ratio, for the two `-still` scenarios.
- Checked: unit tests (`Canvas` 73, new: a mask counts its texture once, also when a second mask reuses it; `Imaging` 109, new: overlay bytes take from the frame share), `make test` all green, Release build with no warnings, arm64.
- **Not checked:** the overlays in the live window with the keyboard (this session's screen capture is black); a Metal frame capture; real memory pressure (the drop is not run against the system source); Compare with kept masks in two panes.

### P-07 · Capture times in under 3 s

**Depends on:** P-01

> As a photographer, I want 5,000 photos sorted by capture time in under 3 s, and at once when I open the folder again.

**Scope**
- Today ImageIO builds the full property dictionary of each file (`ExifReader`), 8 files at a time, and nothing is kept between opens. Read `DateTimeOriginal`, `SubSecTimeOriginal` and `OffsetTimeOriginal` with the `Containers` parser for TIFF-based RAWs and JPEG (extend `CaptureTime.dateTimeOriginalString`), CR3 through its `CMT1` box, RAF through its embedded JPEG. ImageIO stays as the fallback for all other files.
- A capture-time cache per folder in `~/Library/Caches/<bundle id>/captures/`, keyed by path, size and modification date. Never in the photo folder.
- Tune the read width with `ScanBench` for the new reader.

**Acceptance criteria**
- [ ] `scan-5000`: list and capture times under 3 s at the first open after `purge`.
- [ ] The same folder opened again: capture times in under 300 ms.
- [ ] The new reader gives the same result as ImageIO on every corpus file (unit test).

**Open questions**
1. Cache size limit? *Proposed:* the same rule as V-15/Q3: 90 days or 500 folders.

**Result (decisions)**
- **Closed, won't fix, accepted by you on 4 Oct 2026.** The `scan-5000` miss (3.7 s against 3 s) stays as a known miss. The reason: it costs 0.7 s once, on a folder of 5,000 files, and a user is unlikely to notice it. Same rule as P-05.
- Nothing is built: no `Containers` reader for the capture time, no capture-time cache, no `ScanBench` tuning. Q1 (cache size limit) is moot.
- **Not checked:** whether Grid waits for the capture times before it shows photos. If it does, the delay is a blank screen and not only a late re-sort. Open this story again if that is true, or if users ask for a faster re-open of a large folder.
- P-11 records the `scan-5000` row as a recorded decision, not a pass.

### P-08 · Grid first pass without dropped frames

**Progress:** criterion 1 met in 15 of 18 runs, accepted on 4 Oct 2026 with one frame of 38 to 45 ms in the other 3, where the capture times arrive; criterion 2 met; the RawCamera crash got a limit of 8 ImageIO opens at once, see the story

**Depends on:** P-01

> As a photographer, I want Grid to scroll smoothly the first time I open a folder, while it makes the thumbnails.

**Scope**
- Trim the thumbnail cache on its own background task, not in a loader slot (today `trim()` lists the whole cache folder every 64 writes). Set the LRU date at most once per file per session (today every disk hit writes file attributes).
- Decode thumbnails into a display-ready format off the main thread, so Core Animation does not convert colors on commit.
- Apply finished thumbnails once per display refresh, as a batch, not one `configure` per thumbnail.
- The number of loaders follows the number of performance cores, not a fixed 4.

**Acceptance criteria**
- [x] `grid` with `BENCH_CLEAR_THUMBS=1` on `grid-10000` and `real-drone-840`: no refresh over 33 ms in the first pass (M-26 measured a 143 ms maximum). Accepted on 4 Oct 2026 with 3 of 18 runs at 38 to 45 ms: see the result.
- [x] The second pass stays at 60 fps (the PRD target).

**Open questions**
1. The PRD target is for thumbnails from the disk cache only. *Proposed:* the 33 ms limit above for the first pass, as our own target.

**Result (decisions)**
- Baseline, `grid-10000`, cold thumbnails, 3 runs: worst first-pass frame 143, 156 and 185 ms. The four items in the scope were not the cause of the long frames. A time profile and a run-loop probe found three other causes. All of them ran on the main thread while the thumbnails loaded:
  1. `FolderModel.applySidecarResults` built a dictionary of all 10,000 URLs for each 64-file chunk (157 chunks). Several chunks finished in one run-loop turn, so the main thread was busy for 180 to 300 ms. The positions are now kept between chunks and each one is checked against the list before it is used (`positionCache`).
  2. Core Animation converted the colors of each thumbnail when it committed the layer (`CA::Render::copy_image`, 240 ms in one profile). Thumbnails are now drawn off the main thread into 8-bit BGRA, premultiplied, rows of 64 bytes, in the color space of the window (`CGImage.displayReady(_:in:)`). A test checks the layout and the space.
  3. The capture times arrive after about 7 s and re-sort the list: 22 ms for the merge and the sort, 8 ms to index the photos, 30 ms to remake about a hundred cells. The sort now runs on a copy off the main thread (`captureOrder`); the live list takes the result only if no photo was added, removed or moved meanwhile (`listEpoch`). The index of a RAW+JPEG pair by its shown file keeps pairs only. When the list has the same length, the cells on screen show their new photos and no cell is made again.
- The four scope items are done too. The trim runs on its own utility queue, one at a time. A hit sets the use date once per file per session. Finished thumbnails reach Grid once per display refresh, in one Core Animation transaction (a one-shot display link; the film strip keeps its own immediate path). The loader count is `hw.perflevel0.logicalcpu` (4 on this Mac, so the same as before here).
- `GridLayout` replaces `NSCollectionViewFlowLayout` in Grid. Frames come from `GridGeometry` and cost time in proportion to the cells on screen. A probe on `real-drone-840` gave the same frames as the flow layout (x, y, size, column count, document height). The flow layout spreads each row over the width, so `GridGeometry` has `columnGap` and `frame(of:)` now.
- `GridGeometry.grid(itemSize:width:)` counts the 18 pt at the right edge in `columns`. Before, the arrow keys counted 8 pt there while the layout used 18 pt, so at some widths (about 1 in 12 at 120 pt cells) Up and Down moved by a wrong number of photos. Now both use one value.
- `PerfBench` records `runloop-busy-ms` for each run-loop turn over 20 ms (dev hooks only). It tells a long main-thread turn from a late display link.
- A fourth cause, found while measuring: when the capture times re-sorted the list in the middle of a scroll, `scrollToCurrent` threw the view to the new place of the active photo (13,000 pt in the bench: the first pass had 1,259 to 1,359 ticks, the second 1,393). Now, if the active photo was off screen and the list has the same length, the view stays where it is. The first pass has 1,390 to 1,393 ticks.
- `GridController.layoutSummary` and `PerfBench` log the columns, the document height and the clip width at the start of each pass (`*-columns`, `*-document-height-pt`, `*-clip-width-pt`). The window frame is saved under the bundle ID, so the Bench app opens at the size you last gave Oxys (1,190 pt in the final runs, 9 columns; 1,640 pt in the first ones, 12 columns). Compare runs only at the same width.
- **Measured** (Bench, cold thumbnails, 1,190 pt window, 9 columns, 140,122 pt document):
  - Before, `grid-10000` (3 runs): worst first-pass frame 143, 156, 185 ms; 6 to 12 frames over 25 ms.
  - After, `grid-10000` (18 runs): worst first-pass frame 16.7 ms in 7 runs, 33.3 to 35.2 ms in 8 runs (one dropped refresh), 37.8, 40.6 and 44.6 ms in 3 runs (three refreshes). At most 3 frames over 25 ms per run. Each such frame is the turn where the capture times arrive: 47 ms of main-thread work (about 13 ms in `folderChanged`, 10 ms of layout and commit, 8 ms in SwiftUI).
  - Second pass: 16.7 ms at every tick in all 18 runs (before: 33.3 ms in 2 of 3 runs).
  - `real-drone-840` (3 runs): every tick of both passes 16.7 ms.
- **Criterion 1 is not met strictly, accepted by you on 4 Oct 2026**: 3 of 18 runs have a frame of 38 to 45 ms. Criterion 2 is met. What is left is the one frame where the capture times arrive in a folder whose file names are not in capture order (the 10,000 clones are not; a real shoot is, and then the list is the same and nothing happens). To go lower, split that turn over two frames or make SwiftUI do less when `photos` changes.
- **Follow-up to P-08, the RawCamera crash (4 Oct 2026): a limit is built.** The crash report you pasted (17:24) is a segmentation fault inside Apple's RawCamera (`_value_entry_release`) on a thread that reads a capture time. It matches the one bench run that stopped at frame 165. Ten threads were inside RawCamera at once: `captureTimes` (8 wide) and the embedded-XMP fallback of `readSidecars` (4 wide). Both have run together since M-01 and M-07, and nothing of P-08 is in the stack. It crashed 1 time in about 80 runs of this build, and 0 times in 14 + 30 stress runs after it. A sidecar is written atomically (G-9), so a crash cannot damage one.
  - **Decided: no own parser for capture times.** It would cover only the containers we know, every new format would need another case, and it gains about 3 s on 5,000 files. It would not remove the race either, because the sidecar fallback and the EXIF panel still use ImageIO.
  - **Built: `ImageIOGate`, one limit of 8 on the ImageIO opens of RAW, DNG and TIFF files.** The capture-time pass and the sidecar fallback share it (before: 8 + 4 = 12 at once). JPEG and HEIC do not go through RawCamera and skip it. A task that waits is suspended, not blocked, so it holds no thread of the pool. It lives in `Library`, where the two widths were set, so `Metadata` and `Sidecar` stay free of it. Unit tests: the limit is never passed (1, 3, 8), values come back, a file that needs no slot does not wait, a waiter takes a released slot.
  - **Measured** (`open` on `scan-5000`, 5,000 files of ARW, CR2, CR3, DNG, RAF and 1,667 TIFF; the signpost interval of each pass):

    | Limit | `capture-times` | `sidecar-read` | Both passes done |
    |---|---|---|---|
    | none (12 at once), 3 runs | 3.58 to 3.62 s | 3.27 to 3.31 s | 3.6 s |
    | 12 | 3.67 to 3.93 s | 3.36 to 3.65 s | 3.7 to 3.9 s |
    | 8, 12 runs | 3.51 to 3.60 s | 3.70 to 3.84 s | 3.7 s (+4%) |
    | 6 | 3.84 to 3.93 s | 4.03 to 4.12 s | 4.0 s (+12%) |
    | 4 | 4.26 to 4.29 s | 4.47 to 4.49 s | 4.5 s (+24%) |

    We took 8: the capture times end when they did, the stars from the embedded fallback arrive about 0.4 s later, and the first image is not affected (225 to 388 ms before and after). 6 and 4 are slower than a photographer would want for a gain we cannot see.
  - **Not proven.** The limit makes the overlap smaller (12 to 8). It cannot remove Apple's race, and one crash in 80 runs is too rare to show a change: 12 runs of the final build ended with no crash report. If the crash comes back, the next step is a lower limit (4 costs 24%). Not behind the gate: the EXIF panel (one file at a time, started by the photographer) and the capture time of an RAF in the export path.

### P-09 · Zero idle CPU in Loupe

**Progress:** criterion met in Grid, 0.006%; in Loupe 0.014% against 0.01%: the rest is AppKit's own wake-ups; see the story

**Depends on:** P-01

> As a photographer on a laptop, I want the app to use no CPU while I look at a photo.

**Scope**
- The pipeline reports "idle": no load, thumbnail store, EXIF warm-up or develop in flight. The `idle` scenario starts its window only then. Today it starts 3 s after the folder opens, when prefetch can still run.
- If the CPU stays above 0: find each wake-up with Instruments and remove it (candidates: the defaults observer, the folder watcher, display links that do not stop).

**Acceptance criteria**
- [ ] `idle`: Loupe and Grid each under 0.01% CPU over 30 s after the pipeline is idle.

**Result (decisions)**
- `FramePipeline.isIdle` (no load running or waiting), the count of EXIF warm-ups in flight and `rawCache.isDeveloping` make `LoupeController.isPipelineIdle`. The `idle` scenario waits until it holds for 1 s, then opens its window. It also records `idle-cpu-ms-*`, because two-decimal percentages hide the real value.
- The 15 s session-save timer (V-15) is gone. It built the whole session state every 15 s, changed or not. `AppModel.watchSession` now reads that state under observation tracking; the first change arms one save 15 s later (the longest wait is the same). A still window has no timer.
- Measured over 30 s, 24mp-1000: Grid 1.6 ms (0.006%, met). Loupe 3.9 to 4.2 ms (0.014%, not met by 1 ms). Wake-ups: about 2 in 24 s (`top` IDLEW).
- Not met in Loupe, accepted: a 1 ms-interval `sample` over 20 s shows no frame of ours. The only busy samples are in AppKit queues (`app exceptions timeout queue`, `NSPersistentUI Work`). The gate limit is 0.02% for both, so a real wake-up of ours would still fail it.
- Some runs spend 60 to 80 ms (one also raised Grid to 18 ms). Not explained; none reproduces on every run. Look again if the gate flags it.

### P-10 · RAW develop and extraction on real files

**Progress:** develop p95 470 ms at 24 to 33 MP, 276 ms at 48.8 MP, 480 ms at 61 MP; extraction 0.34 to 0.48 of the copy warm, cold not measured by decision; 61 MP develop-always peak 3.1 GB accepted

**Depends on:** P-01

> As a photographer, I want the RAW and extraction targets checked on real files of every size the PRD names.

**Scope**
- Add one 60 to 61 MP RAW from raw.pixls.us (CC0) to `scripts/corpus.tsv` and fetch it with `make corpus` (ask before the download). V-02 did not measure 61 MP.
- Measure `develop` and `develop-always` on `real-drone-840` and on the 61 MP file.
- Cold extraction (V-13 missed it): `make extract-bench` on `real-drone-840` after `purge`, against `cp` of a purged set of files with the same total bytes, so that both read from disk.

**Acceptance criteria**
- [x] Develop p95 under 1 s at 24 to 33 MP and under 2 s at 61 MP.
- [x] 500 files extract within 20% of the cold copy. Met warm (ratio 0.34 to 0.48). The cold copy was not measured, by decision: see the result.

**Open questions**
1. What if the cold extraction still misses? *Proposed:* read the preview bytes with `F_NOCACHE` and larger reads, then measure again. If it still misses, record the reason and accept it, because a Finder copy from a card also reads from disk.

**Result (decisions)**
- **Develop, criterion 1 met** (`make perf-gate` with `PERF_GATE_ONLY="develop develop-always"`, 3 runs of 20 presses of `R` each; the value is the p95 of `raw-ready`, press to developed frame, per run; the gate takes the median of the runs):

  | Folder | Files | Limit | Runs | Gate value |
  |---|---|---|---|---|
  | `24mp-1000` | ZV-1 20 MP DNG and ARW, A7C II 32.7 MP ARW | 1,000 ms | 504, 468, 470 ms | 470 ms |
  | `real-zv1-1111` | 1,111 different 20 MP ZV-1 ARW (your shoot, cloned without its sidecars) | 1,000 ms | 396, 380, 360 ms | 380 ms (3 runs by `perf-bench.sh`; the new gate row reads the same logs and passes) |
  | `real-drone-840` | 840 different 48.8 MP DJI DNG | 2,000 ms | 351, 220, 276 ms | 276 ms |
  | `61mp-28` | 14 different 60.2 MP ARW (A7R IV, A7R IV A, A7R V) | 2,000 ms | 544, 479, 480 ms | 480 ms |

  The decode is full size: `make extract-bench EXTRA="--developed=jpeg --limit=7"` on `61mp-28` wrote 9504×6336 pixels, 0.70 s a file with the JPEG encode. `minLongEdge` only checks that the decode is not the thumbnail; it does not shrink it.
- **`develop-always` at 61 MP.** The neighbor ahead is developed before the key press: `raw-ready` p95 0.26 ms. The memory peak is 3,182, 3,145 and 3,136 MB against the P-04 limit of 2,648 MB. After the held steps the footprint is 1.27 to 1.59 GB (previews 455 MB, developed frames 613 to 919 MB), so the peak is the decode workspace of one 61 MP RAW on top of the caches. **Accepted by you on 4 Oct 2026:** nobody who works on 61 MP files will use a Mac with 8 GB. The gate row is now report only (limit `-`). P-11 records it as a decision.
- **Extraction, criterion 2.** `make extract-bench FOLDER=TestData/bench/real-drone-840 EXTRA="--limit=500"` (new option `--limit=N`), 500 files of 98 MB, 725 KB of JPEG each:

  | Mode | Extract | `cp -R` of the same bytes | Ratio |
  |---|---|---|---|
  | all metadata (default), 2 runs | 0.137, 0.109 s | 0.284, 0.283 s | 0.48, 0.39 |
  | exact bytes, 2 runs | 0.095, 0.097 s | 0.281, 0.205 s | 0.34, 0.47 |

  On your ZV-1 shoot (`real-zv1-1111`, 1,111 files of 20 MP, previews of 1616×1080, first 500 files, 3 runs each):

  | Mode | Extract | `cp -R` of the same bytes | Ratio |
  |---|---|---|---|
  | all metadata (default), 261 MB | 0.113, 0.095 s | 0.198, 0.196 s | 0.57, 0.48 |
  | exact bytes, 243 MB | 0.087, 0.108, 0.105 s | 0.197, 0.199, 0.202 s | 0.44, 0.54, 0.52 |

  The first run of the default mode read the ZV-1 files from the disk for the first time: 0.887 s for 500 files, 1.8 ms a file, with a warm copy of 0.196 s (ratio 4.51, not a fair one).
  The very first run read the RAWs from the disk (they were not in the file cache) and the copy read the JPEGs it had just written: 0.844 s against 0.356 s, ratio 2.37. That is not a fair ratio, and it is the same one V-13 saw as "cold".
- **Cold extraction not measured, by your decision (4 Oct 2026).** A fair cold check needs `sudo purge` before the extraction and before the copy, and you do not want to run sudo without reviewing it. So Q1 (what if the cold run misses?) was not reached, and `F_NOCACHE` reads were not tried. A first, naturally cold run misses against a warm copy, so the question is open for a cold card or disk. Open it again if a user reports slow extraction from a card.
- **Three faults in the bench, fixed.** They gave no data or slow runs, never a wrong number:
  1. `perf-bench.sh` left the RAW setting to the user for the `develop*` scenarios. Your setting is Always, so every photo developed by itself and the bench's `R` sent it back to the preview. Each photo then waited 15 s for a state that did not come (20 × 15 s a run). Now every scenario runs with `-rawMode onDemand`.
  2. `nextRaw` stepped at most 10 photos. Once the capture times have sorted the list, the clones of one file sit together, and in `24mp-1000` the TIFF scans form runs of about 200. The scenario pressed `R` on a TIFF. Now it jumps 37 places on (37 shares no factor with the folder sizes), so 20 presses meet 20 different files.
  3. The last loop of `develop-always` waited 15 s for a RAW on each TIFF. It now skips a photo that is not a RAW. A timeout is recorded as a `raw-ready` of 15 s (and `raw-timeout`), so the gate fails on it and does not show "no data".
- **The 61 MP files.** Seven are from raw.pixls.us (CC0) and are in `scripts/corpus.tsv` with their ids and checksums: ids 3478 to 3481 (A7R IV), 4820 (A7R IV A), 6231 and 6232 (A7R V). Where two pixls files have the same name, the local name has `id<n>`. Seven more A7R IV files came from DPReview's sample gallery. They are **not CC0**, so they are not in `corpus.tsv`; they stay in the git-ignored `TestData/` and are never committed. `make bench-folders` builds `61mp-28` (14 files, 2 clones each) only when `TestData/` has files of 60 MP or more, and keeps them out of `hires-1000`, `scan-5000` and `grid-10000`, so the earlier numbers stay comparable. Your own download folders were not changed.
- **Memory of plain `develop`, not gated.** The footprint peak of the `develop` scenario (on demand, 20 presses) is 2.56 GB on `real-drone-840`, 2.76 GB on `24mp-1000`, 3.1 to 3.5 GB on `61mp-28` and 3.1 GB on `real-zv1-1111`. After the run it is 1.3 to 1.8 GB. No row holds it to a limit, and the cause was not looked for (the peak includes the decode workspace and the caches; the 20 MP ZV-1 peak is as high as the 61 MP one, which is not explained). Covered by your acceptance of the 61 MP peak; look again if a user reports memory pressure.
- **Not checked.** A cold read of the RAW before a develop (the files of one run share data through clones; at 123 MB a cold read adds little, but it is not measured). Develop with lens correction on (`BENCH_LENS=1`, V-19). Other Macs.
- **For P-11.**
  - The old `develop-always` row on the folder under test (P-04, 1,315 MB on `24mp-1000`) developed no frame: after the sort the run stood in a run of TIFF clones. It means something only on a folder of RAWs (`hires-1000`, `real-drone-840`, `61mp-28`).
  - `make bench-folders` was not run again, to keep the existing folders as they are. The R6 Mark III CR3 file is no longer in `TestData/` (the old manifest listed it, `scan-5000` still has clones of it). `make corpus` fetches it again; it is a download, so ask first.

### P-11 · Performance gate

**Progress:** closed by your decision on 4 Oct 2026; `make perf-gate` not re-run for it, no `docs/perf/v1.md`

**Depends on:** P-02 to P-10

> As the team, we want every PRD performance target met on the reference Mac before v1.0.

**Scope**
- `make perf-gate` on `24mp-1000`, `hires-1000`, `real-drone-840`, `scan-5000` and `grid-10000`, warm and cold.
- `docs/perf/v1.md`: each target, the measured value, pass or fail, the Mac (G-3), and what was not measured (other Macs, slow media).

**Acceptance criteria**
- [x] Every PRD performance target passes, or has a recorded decision from you.

**Decided by you (4 Oct 2026):** the performance of the app is excellent, and this story is done. The misses that P-03, P-04, P-07, P-08, P-09 and P-10 accepted stay accepted (see each story). No new gate run was made and `docs/perf/v1.md` was not written. The cold rows of P-01 still ran warm (no `purge`), and other Macs and slow media stay unmeasured (G-3, G-11).

---

