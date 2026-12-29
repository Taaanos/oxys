# Automated Screenshot Capture Harness

**Goal:** Capture repeatable, metadata-free marketing and documentation screenshots in one command. Reuse the `D-01` Bench handshake so screenshots never depend on fragile GUI scripting or stale binaries.

### B-69 · Automated screenshot capture harness (`make screenshots`)

**Depends on:** D-01, B-27, B-50, B-61

> As the maintainer, I want one deterministic command that captures all site and documentation screenshots from a photo folder, so UI updates stay in sync without slow manual or AppleScript runs.

**Why:** External GUI automation (`osascript` and `System Events`) is slow and brittle. It depends on blind sleeps, fails when a window loses focus, and requires Accessibility permission. Oxys already has a proven in-app capture handshake in `ContrastProbe.swift` and `scripts/contrast.sh` (`D-01`). Reusing that pattern inside the `Bench` configuration gives deterministic captures in under 30 seconds with zero code shipped in Release.

**Scope**
- **Bench driver (`OXYS_BENCH=screenshots`):** Compiled only under `#if OXYS_DEV_HOOKS` (zero footprint in Release). Reads `OXYS_SCREENSHOT_DIR=<out>` and optional `OXYS_SCREENSHOT_SPEC=<path.json>` through `DevHooks.environment`.
- **Direct in-app state control:** Drives `AppStore`, `SessionModel`, `LoupeController`, `CompareController`, `SimilarityController`, and `LightTableModel` directly without Open dialogs, mouse clicks, or Accessibility permission:
  - Sizes every captured window to the largest `1600:941` rectangle that fits `NSScreen.main.visibleFrame` (for example, `1440×847` pt on a 14-inch Retina display).
  - Opens multiple camera tabs and a merged view, sets stacking rules (for example, `Calendar Day`), and collapses or expands specified stacks by ID or date.
  - Selects exact photos by filename and waits on real readiness predicates (RAW developed, `isActualSize`, thumbnails decoded, Vision indexing complete) instead of fixed sleeps.
  - Drives each shot: `grid.png`, `loupe.png`, `inspect-1to1.png` (RAW 1:1 + Focus Peaking + AF Point + Histogram), `compare-1to1.png` (RAW 1:1 + optional unlinked pan + active Candidate ring + EXIF diff), `similar-photos.png` (Find Similar Photos groups), and `light-table.png` (Light Table 3-column layout).
  - Writes `req-<n>.json` with `{ "window": <CGWindowID>, "image": "<name>.png" }` and waits for the script to move the captured PNG into place, matching `D-01`. Writes `done` on completion.
- **Shell runner (`scripts/capture-screenshots.sh`) and `Makefile` target (`make screenshots`):**
  - Usage: `make screenshots FOLDER=<path> [OUT=<dir>] [SPEC=<spec.json>]`.
  - Runs `make build-bench` first so captures never run against a stale binary.
  - Clones `FOLDER` with APFS copy-on-write (`cp -cR`) into a temporary working directory. Never modifies original photos or source `.xmp` sidecars.
  - Applies optional `.xmp` ratings and color labels from `SPEC` onto the temporary copy.
  - Backs up `com.thanosam.Oxys` defaults and macOS Dark Mode state, forces Dark Mode if needed, and restores both in a `trap` on exit or failure.
  - Launches `Bench/Oxys.app` with `OXYS_OPEN` (so user `SessionStore` and `light-table.json` are never touched) and `--args -AppleLanguages '(en)' -AppleLocale en_US`.
  - Captures each requested window with `screencapture -l <windowID> -o -x`, resamples to exact `1600×941` px with `sips`, strips all metadata with `exiftool -all= -overwrite_original`, and verifies dimensions and zero GPS or private tags.
- **Related bug to check during implementation:** Switching away from a Grid tab and back after opening Compare in another tab left Grid cells blank (ratings and stack bands remained visible, but thumbnails did not reload after `shedDecodedBuffers()`). Verify and fix tab thumbnail reload if it affects multi-tab captures. *(Fixed in commit `580f252`.)*

**Acceptance criteria**
- [ ] `make screenshots FOLDER=<path> OUT=<dir>` builds `Bench/Oxys.app` and outputs all 6 PNGs (`grid.png`, `loupe.png`, `inspect-1to1.png`, `compare-1to1.png`, `similar-photos.png`, `light-table.png`) in under 45 seconds. *(Live Screen Recording run pending user approval.)*
- [ ] Every output PNG measures exactly `1600 × 941` px and contains zero EXIF, GPS, creator, or private metadata (`exiftool` check passes). *(Enforced by `scripts/capture-screenshots.sh`; live run pending.)*
- [ ] The source `FOLDER` is byte-for-byte unchanged (names, sizes, and modification times verified before and after, matching `scripts/contrast.sh`). *(APFS clone and listing check in `scripts/capture-screenshots.sh`; live run pending.)*
- [ ] User `com.thanosam.Oxys` defaults, macOS appearance mode, `SessionStore`, and `light-table.json` remain unchanged after normal completion or `Ctrl-C`. *(Defaults backup/restore trap and per-process Dark Mode implemented; live run pending.)*
- [x] Release build (`make build`) compiles zero screenshot harness code (`#if OXYS_DEV_HOOKS`) and passes `make verify`.
- [x] Requires only macOS Screen Recording permission for the terminal (no Accessibility permission).

**Open questions**
1. **B-69/Q1:** Where should the shot configuration (filenames, ratings, stack collapse list, Compare pair and pan offsets, Light Table sequence) live?
   *Decided:* Pass an optional JSON spec via `SPEC=<path.json>`, with sensible defaults in `ScreenshotShotSelector` when omitted.
2. **B-69/Q2:** Should `scripts/capture-screenshots.sh` optimize PNG file sizes for the web?
   *Decided:* Keep lossless `1600×941` PNG by default, and support `OPTIMIZE=1` (`oxipng` or `pngquant` when installed).
3. **B-69/Q3:** Should the harness force Dark Mode per-process inside `Bench` (`NSApp.appearance = NSAppearance(named: .darkAqua)`) instead of toggling system Dark Mode?
   *Decided:* Set `NSApp.appearance = NSAppearance(named: .darkAqua)` inside `ScreenshotHarness` so system appearance never flickers.
