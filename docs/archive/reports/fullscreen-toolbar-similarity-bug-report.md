# Bug Report: Full-Screen Navigation Bar, Photo Counts, and Similarity Walkthrough

**Date:** 2026-12-20  
**Scope:** Full screen, unified toolbar, top-left subtitle counts, Grid / Loupe / Compare transitions, and Similar Photos (`ADR-020`).  
**Source:** Code-trace cognitive walkthrough against `6f8eed6` (`main`). Live GUI `ui-walk` stopped with TCC error `-1743` (`Not authorized to send Apple events to System Events`).

> [!NOTE]
> Reproduce each bug in the live app after granting Automation permission, or fix the root causes directly and verify with unit tests and a manual full-screen check.

---

## Summary of Findings

| ID | Severity | Area | Symptom | Status |
|---|---|---|---|---|
| **BUG-01** | High | Toolbar layout | `Grid \| Loupe \| Compare` and toggles hug the left and jump horizontally | Fixed (`1e45cf5`) |
| **BUG-02** | High | Multi-folder titlebar | Top-left title and photo count vanish in merged views (2+ folders) | Fixed (`1e45cf5`) |
| **BUG-03** | High | Full-screen chrome | Toolbar visibility and title state race during full-screen transitions | Fixed (`1e45cf5`) |
| **BUG-04** | High | Similarity + reload | Changing `pairRawJpeg` in Settings leaves stale `SimilarityBar` counts | Fixed (`ed6d825`) |
| **BUG-05** | Medium | Similarity + filter | Filter edits during Similarity change UI state without updating photos | Fixed (Slice 3) |
| **BUG-06** | Medium | Full-screen layout | Switching between Grid and Loupe in Similarity shifts the top canvas edge | Fixed (Slice 3) |
| **BUG-07** | Medium | Subtitle counts | Top-left subtitle drops `"X of Y shown"` when all photos match groups | Fixed (`ed6d825`) |
| **BUG-08** | Medium | Subtitle counts | Top-left subtitle reverts during Similarity indexing or failure | Fixed (`ed6d825`) |
| **BUG-09** | Low | Copy / Discoverability | `SimilarityBar` tooltip says `78%` to `90%`; slider range is `0.72...0.96` | Fixed (`1e45cf5`) |
| **BUG-10** | Low | Counts / Consistency | Subtitle counts differ from Grid tiles (collapsed bursts) and drop selection in Loupe/Compare | Verified (Slice 3) |
| **BUG-11** | Low | Key routing (`Esc`) | `Esc` cannot exit Similarity from Loupe or Compare | Verified (Slice 3) |

---

## Detailed Bugs

### BUG-01 · Mode picker and toolbar toggles hug the left and jump horizontally
- **Severity:** High
- **Location:** [FolderView.swift](../App/Oxys/FolderView.swift#L184-L264)
- **Root cause:** `mode`, `filter`, `stacking`, and `similar` all omit `placement:` (defaulting to `.automatic`). The toolbar has only a trailing `ToolbarSpacer(.flexible)` before `inspector` (`placement: .primaryAction`), with no leading flexible spacer and no `.principal` placement for `mode`.
- **User impact:** AppKit packs `Grid | Loupe | Compare` and the toggles tightly against the leading title/subtitle. When title width, subtitle width, or full-screen traffic-light space changes, the controls shift left or right.
- **Repro:**
  1. Open a folder with 10+ photos.
  2. Toggle full screen and watch `Grid | Loupe | Compare`.
  3. Select multiple photos in Grid, then switch to Loupe and back.
  4. Toggle Similar Photos so the subtitle switches between `"N photos"` and `"M of N shown"`.
- **Decided fix:** Place `mode` (`Grid | Loupe | Compare`) in `placement: .principal`. Separate the leading tool toggles (`filter`, `stacking`, `similar`) with a leading `ToolbarSpacer(.flexible)` so title/subtitle changes never push the mode picker. Keep `inspector` at `placement: .primaryAction`.

### BUG-02 · Merged views hide the window title and top-left photo count
- **Severity:** High
- **Location:** [FolderView.swift](../App/Oxys/FolderView.swift#L144), [FolderView.swift](../App/Oxys/FolderView.swift#L377-L380)
- **Root cause:** `FolderView` passes `folderURL: folder.folders.count == 1 ? folder.folder : nil` to `WindowToolbarCollapser`. `WindowToolbarCollapser` sets `window.titleVisibility = folderURL == nil ? .hidden : .visible`.
- **User impact:** Whenever 2 or more folders are merged, the entire title and `navigationSubtitle` photo count disappear from the top left, even though `folder.displayTitle` and `TimelineSubtitle` format multi-folder strings. The toolbar also jumps left into the vacated space.
- **Repro:**
  1. Open one folder and confirm the top-left title and count show.
  2. Merge a second folder into the same view.
  3. Observe the top-left title and photo count vanish.
- **Recommended fix:** Pass an explicit `showsTitle: folder.content == .photos` flag to `WindowToolbarCollapser` separately from `representedURL` (which stays `nil` for merged views).

### BUG-03 · Competing toolbar visibility writes during full-screen transitions
- **Severity:** High
- **Location:** [FolderView.swift](../App/Oxys/FolderView.swift#L143-L145), [FolderView.swift](../App/Oxys/FolderView.swift#L367-L385)
- **Root cause:** `FolderView` drives toolbar visibility with `.toolbarVisibility(model.toolbarVisible ? .visible : .hidden, for: .windowToolbar)` **and** `WindowToolbarCollapser` asynchronously writes `window.toolbar?.isVisible = !hidden` inside `DispatchQueue.main.async`. Unlike [CompareScreen.swift](../App/Oxys/CompareScreen.swift#L34-L39), `WindowToolbarCollapser` does not re-sync on `NSWindow.didEnterFullScreenNotification` or `NSWindow.didExitFullScreenNotification`.
- **User impact:** In full screen, AppKit owns hover-reveal toolbar state. Racing SwiftUI's modifier with an async AppKit write can produce inconsistent bar height, missing items, or stale `titleVisibility`.
- **Repro:**
  1. Enter full screen in Grid.
  2. Toggle toolbar (`⌥⌘T`) and Focus Mode (`⇥`) while moving between Grid, Loupe, and Similarity.
  3. Hover the top edge to trigger macOS full-screen bar reveal, then exit full screen.
- **Recommended fix:** Keep one source of truth for toolbar visibility, avoid redundant async flips when AppKit is animating full-screen transitions, and re-apply `titleVisibility` on full-screen transition completion.

### BUG-04 · Changing `pairRawJpeg` in Settings leaves stale `SimilarityBar`
- **Severity:** High
- **Location:** [SessionModel.swift](../App/Oxys/SessionModel.swift#L220-L224), [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L604-L610)
- **Root cause:** When `pairRawJpeg` changes in `UserDefaults`, `SessionModel` calls `folder.reload()` without calling `similarity.exit()`. `FolderModel.reload()` sets `similarityGroups = nil`, but `SimilarityController.state` stays `.ready(snapshot)`.
- **User impact:** After reload, Grid and the top-left subtitle show all photos, while `SimilarityBar` stays open with stale group and photo counts and the `Similar Photos` toolbar toggle remains ON.
- **Repro:**
  1. Open a folder with RAW+JPEG pairs and run Similar Photos (`⌥⌘S`).
  2. Open Settings → General and toggle RAW+JPEG pairing.
  3. Observe `SimilarityBar` remains visible with outdated counts.
- **Recommended fix:** Call `self.similarity.exit()` before `self.folder.reload()` in the `UserDefaults` observer (matching the manual reload command at [SessionModel.swift](../App/Oxys/SessionModel.swift#L1320-L1321)).

### BUG-05 · Filter changes during Similarity desync UI state and Grid
- **Severity:** Medium
- **Location:** [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L1907-L1916), [SessionModel.swift](../App/Oxys/SessionModel.swift#L1201-L1205), [SessionModel.swift](../App/Oxys/SessionModel.swift#L1243-L1249)
- **Root cause:** `FolderModel.updateFilter` mutates `folder.filter` and returns early when `isSimilarityActive` is `true`. `SessionModel.setFilter` still calls `announceFilter`, which mixes `folder.visible.count` (from the frozen similarity snapshot) with `folder.filter.summary` (from the new filter).
- **User impact:** Clicking a filter star, label, or media type fills the toolbar filter icon and highlights the criterion in `FilterBar`, while Grid, Loupe, Compare, and the subtitle stay on the old similarity snapshot.
- **Repro:**
  1. Activate Similar Photos (`⌥⌘S`).
  2. Open Filter Bar (`\`) and select a star filter (for example `5 stars`).
  3. Observe the UI highlights the new filter while shown photos do not change.
- **Decided fix:** Re-run Similarity automatically when filter criteria change while Similarity is active.
  - Note the interaction with `FolderModel.updateFilter`: allow `updateFilter` to update `filter` and apply it, then trigger a debounced Similarity rebuild in `SessionModel` / `SimilarityController` (keeping the cached `FeaturePrintCache` so re-clustering is fast).
  - Avoid calling `announceFilter` with stale `folder.visible.count` before the new Similarity snapshot finishes; announce `"Updating similar photos…"` or wait until the snapshot finishes.
  - Verify whether sort-only changes (`sortKey` / `ascending`) need a re-run or can keep the current similarity group order (recommended: re-run only when `hasCriteria` / `isOn` changes the filtered input set).

### BUG-06 · Top canvas edge jumps between Grid and Loupe in Similarity mode
- **Severity:** Medium
- **Location:** [SessionModel.swift](../App/Oxys/SessionModel.swift#L141), [FolderView.swift](../App/Oxys/FolderView.swift#L81-L91)
- **Root cause:** `similarityBarVisible` is `similarity.isActive && commands.mode == .grid`. In `FolderView`, `.ignoresSafeArea(.container, edges: ...)` turns `.top` on when `toolbarVisible`, `filterBarVisible`, `similarityBarVisible`, and `isTabBarVisible` are all `false`.
- **User impact:** In full screen with the toolbar hidden or Focus Mode on, pressing `Space` to open Loupe unmounts `SimilarityBar` and snaps the canvas upward. Returning to Grid remounts `SimilarityBar` and shifts the top edge back down. In Loupe/Compare, the toolbar `Similar Photos` toggle stays ON with no bar to show context or exit.
- **Repro:**
  1. Enter full screen and hide the toolbar (`⌥⌘T`).
  2. Run Similar Photos (`⌥⌘S`).
  3. Press `Space` to enter Loupe, then `G` or `Esc` to return to Grid.
- **Decided fix:** Keep `SimilarityBar` visible in Loupe and Compare whenever `similarity.isActive` is `true` (`var similarityBarVisible: Bool { similarity.isActive }`).
  - Verify `SimilarityBar` actions in Loupe and Compare: `Refresh`, `Exit`, `Hide Resolved`, `Threshold`, and `Match Mode` all update `folder.activeSimilarityGroups` and `folder.visible`, so call `compare.listChanged()` when Compare is active and the projected list changes.
  - Keep `ignoresSafeArea(.top)` consistent across Grid, Loupe, and Compare so the canvas top edge never jumps on mode switches.

### BUG-07 · Subtitle omits `"X of Y shown"` when all photos are grouped
- **Severity:** Medium
- **Location:** [TimelineSubtitle.swift](../Packages/Library/Sources/Library/TimelineSubtitle.swift#L32-L42), [FolderView.swift](../App/Oxys/FolderView.swift#L162-L163)
- **Root cause:** `TimelineSubtitle.format` checks `counts.isNarrowing && counts.shownCount < counts.totalCount`.
- **User impact:** When Similarity is active and every photo belongs to a group (for example, 4 photos forming 2 pairs), the top-left subtitle displays `"4 photos"` instead of indicating Similarity projection (`"4 of 4 shown"` or `"2 groups · 4 photos"`).
- **Recommended fix:** Pass an explicit projection context or show a similarity-aware label when `folder.isSimilarityActive` is `true`.

### BUG-08 · Subtitle reverts to pre-similarity counts while indexing or failed
- **Severity:** Medium
- **Location:** [SimilarityController.swift](../App/Oxys/SimilarityController.swift#L368-L369), [FolderView.swift](../App/Oxys/FolderView.swift#L162-L163)
- **Root cause:** `SimilarityController.start()` clears `folder.setSimilarityGroups(nil)` immediately when entering `.indexing`. While `similarity.isActive` is `true`, `folder.isSimilarityActive` is `false`.
- **User impact:** While indexing runs (or if indexing fails), `SimilarityBar` is visible, yet the top-left subtitle shows unfiltered or full-folder counts and then flips once `.ready` arrives.
- **Recommended fix:** Keep the subtitle label consistent during `.indexing` and `.failed` states (for example, reflect `folder.filter.isNarrowing` or append `" · Indexing similar…"`).

### BUG-09 · `SimilarityBar` slider tooltip disagrees with actual range
- **Severity:** Low
- **Location:** [SimilarityBar.swift](../App/Oxys/SimilarityBar.swift#L10), [SimilarityBar.swift](../App/Oxys/SimilarityBar.swift#L96)
- **Root cause:** `sliderRange` is `0.72...0.96`, while `.help(...)` states `Loose (78%) to Tight (90%)`.
- **Recommended fix:** Update the help text to `72%` and `96%` (or derive it from `Self.sliderRange`).

### BUG-10 · Subtitle count differs from Grid tile count and shifts across modes
- **Severity:** Low
- **Location:** [FolderView.swift](../App/Oxys/FolderView.swift#L158-L173), [SessionModel.swift](../App/Oxys/SessionModel.swift#L957-L963)
- **Root cause:**
  - `folder.visible.count` counts every frame inside collapsed burst stacks, not visible Grid cells (`folder.gridProjection.entries.count`).
  - `activeSelectionCount` returns `folder.selection.count` in Grid, `folder.loupeSelection.count` in Loupe only when Film Strip is visible, and `0` in Loupe (no strip) or Compare.
- **User impact:** Photographers comparing visible Grid thumbnails to the top-left number see more photos than tiles when bursts are collapsed. Switching from Grid to Loupe drops `· N selected`, shrinking the subtitle and amplifying **BUG-01**.
- **Decided fix:** Keep the frame count as the primary subtitle number because culling, selection, and sidecars act on frames. When `activeSelectionCount` changes across modes, `BUG-01`'s `.principal` placement stops the mode picker from shifting. Optionally revisit a secondary collapsed-stack hint (`"N stacks"`) only if testing shows confusion after `BUG-02`, `BUG-07`, and `BUG-08` are fixed.

### BUG-11 · `Esc` cannot exit Similarity from Loupe or Compare
- **Severity:** Low
- **Location:** [CommandCenter.swift](../App/Oxys/CommandCenter.swift#L279-L290)
- **Root cause:** `gridEscapeFallback()` runs only when `mode == .grid`.
- **User impact:** In Loupe or Compare, Similarity remains active with no `SimilarityBar` and no `Esc` path out until returning to Grid.
- **Decided fix:** Keep `Esc` layered across modes: in Loupe/Compare, `Esc` returns to Grid first; in Grid, `Esc` clears selection, then exits Similarity. With `SimilarityBar` visible in Loupe and Compare (`BUG-06`), users also always have the `Exit` button and `⌥⌘S` / `view.exitSimilar`.

---

## Cognitive Walkthrough Matrix (Full Screen)

| Step | Mode / State | Expected | Actual (Code Trace) | Bug |
|---|---|---|---|---|
| 1 | Enter full screen, Grid, 1 folder | Balanced toolbar; stable title and count | Mode picker hugs left beside title/subtitle | BUG-01 |
| 2 | Merge 2nd folder | Title shows `A + B` and combined photo count | `titleVisibility = .hidden`; title and count disappear | BUG-02 |
| 3 | Press `⌥⌘T` or `⇥`, hover top edge | Smooth toolbar collapse and reveal | SwiftUI and async AppKit write compete; no full-screen resync | BUG-03 |
| 4 | Press `⌥⌘S` (indexing) | Consistent top-left status | `SimilarityBar` shows indexing; subtitle reverts to pre-similarity count | BUG-08 |
| 5 | Similarity ready (all photos grouped) | Subtitle confirms Similarity view | Subtitle drops `"X of Y shown"` and prints `"Y photos"` | BUG-07 |
| 6 | Change filter while Similarity active | Filtered groups update or filter is disabled | UI highlights new filter; photos stay frozen | BUG-05 |
| 7 | Toggle `pairRawJpeg` in Settings | Similarity exits cleanly on reload | `SimilarityBar` stays open with stale counts | BUG-04 |
| 8 | Press `Space` (Grid → Loupe) in Similarity | Stable chrome; clear Similarity state | `SimilarityBar` disappears; canvas jumps up; toggle stays ON | BUG-06, BUG-11 |
| 9 | Select photos in Grid → switch to Loupe | Stable toolbar position | `· N selected` disappears; subtitle shrinks; toolbar shifts left | BUG-01, BUG-10 |
| 10 | Hover Similarity slider | Accurate threshold range hint | Tooltip says `78%–90%` for `72%–96%` slider | BUG-09 |

---

## Recommended Fix Order (Vertical Slices)

1. [x] **Slice 1 — Toolbar stability & titlebar counts (`BUG-01`, `BUG-02`, `BUG-03`, `BUG-09`) — Done (`1e45cf5`):**
   - Place `mode` in `.principal` and separate tool toggles with a leading `ToolbarSpacer(.flexible)` in [FolderView.swift](../App/Oxys/FolderView.swift).
   - Separate `showsTitle: folder.content == .photos` from `representedURL` in `WindowToolbarCollapser`.
   - Reconcile toolbar visibility writes and re-apply `titleVisibility` on full-screen enter/exit notifications.
   - Update `SimilarityBar` tooltip range to match `0.72...0.96`.
2. [x] **Slice 2 — Similarity state consistency (`BUG-04`, `BUG-07`, `BUG-08`) — Done (`ed6d825`):**
   - Call `similarity.exit()` before `folder.reload()` in the `pairRawJpeg` observer.
   - Update `TimelineSubtitle` / `FolderView.subtitle` for Similarity indexing, failure, and all-matched states.
3. [x] **Slice 3 — Cross-mode Similarity UX (`BUG-05`, `BUG-06`, `BUG-10`, `BUG-11`) — Done:**
   - Change `similarityBarVisible` to `similarity.isActive` so `SimilarityBar` remains visible in Grid, Loupe, and Compare.
   - Keep `EmptySimilarityView` available in Loupe and keep `Refresh`/`Retry` in the current mode.
   - Call `compare.listChanged()` when Similarity groups change while Compare is active.
   - Re-run Similarity automatically (debounced, using cached feature prints) when filter criteria or `isOn` change during Similarity, and fix `announceFilter` to avoid stale counts.
   - Keep frame count primary in the subtitle and preserve layered `Esc` behavior.

---

## Finalized Decisions

| Bug | Decision |
|---|---|
| **BUG-01** | Center `Grid \| Loupe \| Compare` with `.principal` placement (recommended). |
| **BUG-05** | Re-run Similarity automatically when filter criteria or `isOn` change (user-selected). |
| **BUG-06** | Keep `SimilarityBar` visible in Loupe and Compare, not Grid-only (user-selected). |
| **BUG-10** | Keep total frame count primary in the subtitle; defer any secondary stack hint (recommended). |
| **BUG-11** | Keep layered `Esc` (Loupe/Compare → Grid → clear selection → exit Similarity) (recommended). |
