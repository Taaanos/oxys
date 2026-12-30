# Bug Report: B-63 to B-66 Refactoring and Key Routing Audit

**Date:** 2026-12-21  
**Scope:** B-63 through B-66 refactorings, pure key and command transitions, Grid / Loupe / Compare key routing, and derived caches.  
**Source:** Code-trace audit and cognitive walkthrough against `cd16568` (`main`). `python3 scripts/check-boundaries.py` passed (234 files checked). `make verify` stopped on a sandbox block writing `/var/folders/.../C/clang/ModuleCache`.

> [!NOTE]
> Live `make keys-selftest` verification passed outside the sandbox (`build-bench: OK`, `done failures=0`, `PASS`, 2026-12-29), including all BUG-01 through BUG-07 checks. Run `make verify` outside the sandbox to complete unit test and Debug build verification.

---

## Prior Audit Findings (`cd16568`)

| Finding | Story | Status | Notes |
|---|---|---|---|
| Clipping VoiceOver regression | B-66 | Fixed (`cd16568`) | [LoupeController.swift](../App/Oxys/LoupeController.swift#L346-L363) now calls `applyClipping(token:)` before building the spoken phrase. |
| Stale active `InspectorFocus` in Compare and with Shift | B-64 | Fixed (`0baedab`, `9f7b4af`) | [InspectorFocus.swift](../Packages/Commands/Sources/Commands/InspectorFocus.swift) guards `isVisible`, `mode != .compare`, and `!shift`, and syncs active focus against current rows (`BUG-02`, `BUG-03`). |
| `FolderLabelCache` self-validation | B-65 | Fixed (`712d74f`) | [FolderModelCaches.swift](../Packages/Library/Sources/Library/FolderModelCaches.swift) validates `entry.ids` in both `labels(for:)` and `registerScannedFolderAliases(for:)` (`BUG-06`). |

---

## Summary of Findings

| ID | Severity | Area | Symptom | Status |
|---|---|---|---|---|
| **BUG-01** | High | Modal key routing | `⌘` shortcuts leak through open modals to canvas commands and strand `KeyRouter.held` | Fixed |
| **BUG-02** | High | Inspector focus (Compare) | Clicking an Inspector row in Compare traps focus, hijacks `⌘C`, and leaks on exit | Fixed |
| **BUG-03** | Medium | Inspector focus (Empty filter) | Empty filter leaves invisible active Inspector focus that eats the first `Esc` | Fixed |
| **BUG-04** | Medium | `ModalKeyRules` | Modal rules skip modifier checks and omit keypad digits in choice lists | Fixed |
| **BUG-05** | Medium | Grid collapsed stacks | Bulk selection selects hidden stack frames and Grid auto-advance steps over `visible` | Fixed |
| **BUG-06** | Low | `FolderLabelCache` | `registerScannedFolderAliases(for:)` mutates cache without checking `entry.ids` | Fixed |
| **BUG-07** | Low | Inspector / Loupe UX | `⌥↑` and `⌥↓` block Loupe vertical panning; `info.copy` omits VoiceOver announcement | Fixed |

---

## Detailed Bugs

### BUG-01 · `⌘` shortcuts leak through open modals and strand `KeyRouter.held`
- **Severity:** High
- **Location:** [CommandCenter.swift](../App/Oxys/CommandCenter.swift#L230-L242), [ModalKeyRules.swift](../Packages/Commands/Sources/Commands/ModalKeyRules.swift#L67-L83), [ModalKeyRules.swift](../Packages/Commands/Sources/Commands/ModalKeyRules.swift#L91), [ModalKeyRules.swift](../Packages/Commands/Sources/Commands/ModalKeyRules.swift#L126)
- **Root cause:** `cheatSheetAction`, `choiceListAction`, and `selectByAction` return `.passThrough` for `⌘` shortcuts (and `?` in Command Bar with non-empty search). In `CommandCenter.route(_:)`, when `modalActive()` is `true` and `modalKey(input)` returns `false`, execution does not return `false`. It falls through to `inspectorKey`, `contextualCopy`, and `router.handle`. On key-up, line 240 consumes the event when `!isEditing`, which strands that key code in `KeyRouter.held`.
- **User impact:** Pressing `⌘⌫`, `⌘Z`, `⌘A`, `⌘C`, `⌘R`, `⌘L`, or `⌘K` while Editor Chooser, Open Choice, Select By, or unfocused Command Bar is open runs live session commands behind the modal. Pressing `?` in an unfocused Command Bar with non-empty search closes the bar.
- **Repro:**
  1. Open a folder with photos in Grid or Loupe.
  2. Open Editor Chooser (`⌥⌘E`), Open Choice, or Select By (`⌥⌘A`).
  3. Press `⌘⌫` or `⌘Z`.
  4. Observe the command executes behind the open modal overlay.
- **Recommended fix:** Return `false` inside `if modalActive()` whenever `modalKey(input)` returns `false`. Pass-through events then go directly to the focused text field or AppKit menu bar. Decide whether app-scoped `⌘` menu items should also disable while a modal is active.

### BUG-02 · Clicking an Inspector row in Compare traps focus and leaks on exit
- **Severity:** High
- **Location:** [SessionModel.swift](../App/Oxys/SessionModel.swift#L619-L626), [SessionModel.swift](../App/Oxys/SessionModel.swift#L1316-L1320), [InspectorView.swift](../App/Oxys/InspectorView.swift#L240), [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L601-L607)
- **Root cause:** `InspectorView` stays mounted in Compare mode and calls `model.activateInspector(at:)` on row tap. `activateInspector` does not check `commands.mode != .compare` or `inspectorVisible`. `InspectorFocus.handleKey` ignores keys in Compare. `contextualCopy` checks `inspectorValue != nil` without checking mode or visibility. `handleModeChange` calls `deactivateInspector()` only when `to == .compare`, not when leaving it.
- **User impact:** Clicking an Inspector row in Compare shows a stuck focus ring that `Esc` cannot clear. `⌘C` copies the inspector row instead of `file.copyOriginals`. Exiting Compare carries active inspector focus into Grid or Loupe, where it intercepts `↑`, `↓`, and `Esc`.
- **Repro:**
  1. Open the Inspector (`⌥⌘I`) and enter Compare (`C`).
  2. Click any row in the Inspector sidebar.
  3. Press `Esc` and observe the focus ring stays stuck.
  4. Press `⌘C` and observe it copies the row value instead of the original file.
  5. Exit Compare and observe active focus remains in Grid or Loupe.
- **Recommended fix:** Guard `activateInspector(at:)` on `inspectorVisible && commands.mode != .compare` (or move the guard into `InspectorFocus.activate`). Guard `inspectorValue` and `contextualCopy` on `inspectorVisible && commands.mode != .compare`. Call `deactivateInspector()` when leaving Compare too.

### BUG-03 · Empty filter leaves invisible active Inspector focus that eats `Esc`
- **Severity:** Medium
- **Location:** [InspectorView.swift](../App/Oxys/InspectorView.swift#L97), [InspectorFocus.swift](../Packages/Commands/Sources/Commands/InspectorFocus.swift#L68-L95), [CommandCenter.swift](../App/Oxys/CommandCenter.swift#L266-L268)
- **Root cause:** When a filter matches zero photos, `InspectorView` sets `model.inspectorRows = []` without deactivating `inspectorFocus`. `inspectorFocus` remains `.active(rowID:)` with no rendered row or focus ring. `InspectorFocus.handleKey` still consumes `Esc` (`.deactivated`) and `↑`/`↓` (`.consumedEmpty`).
- **User impact:** With an empty filter, the first `Esc` in Loupe does not return to Grid. The first `Esc` in Grid does not exit Similar Photos.
- **Repro:**
  1. Open the Inspector (`⌥⌘I`) and focus any row.
  2. Apply a filter that matches zero photos.
  3. Press `Esc` in Loupe or Grid with Similar Photos active.
  4. Observe the first `Esc` clears invisible inspector focus instead of navigating out.
- **Recommended fix:** Call `deactivateInspector()` when `inspectorRows` becomes empty. Prefer a pure `InspectorFocus.sync(rowIDs:)` method that reconciles active focus against the updated row list.

### BUG-04 · `ModalKeyRules` skips modifier checks and omits keypad digits
- **Severity:** Medium
- **Location:** [ModalKeyRules.swift](../Packages/Commands/Sources/Commands/ModalKeyRules.swift#L71-L150)
- **Root cause:** `cheatSheetAction` matches `Esc`, `↑`, `↓`, `Return`, and `KeypadEnter` without checking modifiers. `choiceListAction` matches `Esc`, arrows, `Return`, and `1`–`9` without checking `option`, `control`, or `shift`, and omits `.keypad1`–`.keypad9`. `selectByAction` checks `Esc`, `Return`, and `KeypadEnter` before `.command`, and accepts `.control` on rating and label keys.
- **User impact:** Modified chords (`⌥1`, `⌃1`, `⇧1`, `⌘Return`, `⌃X`) trigger modal actions unexpectedly. Numeric keypad digits do not select items in Editor Chooser or Open Choice.
- **Repro:**
  1. Open Editor Chooser (`⌥⌘E`) and press a numeric keypad digit (`1`–`9`).
  2. Open Select By (`⌥⌘A`) and press `⌘Return` or `⌃X`.
  3. Observe keypad digits do nothing and modified chords trigger modal actions.
- **Recommended fix:** Enforce explicit modifier guards for each rule in `ModalKeyRules`. Move the `.command` pass-through check ahead of bare `Esc`/`Return` in `selectByAction` (keeping `mappedCommand == "select.by"` first). Add `.keypad1`–`.keypad9` to `choiceListAction`.

### BUG-05 · Collapsed-stack boundaries break Grid bulk selection and auto-advance
- **Severity:** Medium
- **Location:** [FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift#L1261-L1288), [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L566-L579), [LoupeController.swift](../App/Oxys/LoupeController.swift#L1165-L1170), [LoupeController.swift](../App/Oxys/LoupeController.swift#L1257), [BurstGrouping.swift](../Packages/Library/Sources/Library/BurstGrouping.swift#L540-L580)
- **Root cause:** `FolderModel.selectAll()`, `invertSelection()`, and `select(matching:)` operate on `visible` instead of `gridEntries`. `cullTargets` also iterates `visible` when Live Photos are not expanded. In Grid, `loupe.cull` advances with `folder.move(.next)` over `visible` instead of `folder.moveInGrid(.next)` over `gridEntries`.
- **User impact:** In Grid, `⌘A`, `⇧⌘I`, and Select By select hidden frames inside collapsed stacks. Subsequent file commands (`⌘⌫`, `⌘C`, `⌘E`, `⇧⌘E`) include those hidden frames. Grid auto-advance or `⇧`-cull can land `currentURL` on a hidden frame when a collapsed stack cover is a starred non-first frame. Advancing over `visible` also skips expanded Live Photo video cells.
- **Repro:**
  1. Collapse a multi-frame burst stack in Grid.
  2. Press `⌘A` to select all, then inspect selection count or invoke `⌘C` / `⌘⌫`.
  3. Select the photo immediately before a collapsed stack whose cover is a starred non-first frame.
  4. Press `⇧3` (or rate with Auto-Advance enabled) and observe `currentURL` lands on a hidden stack frame.
- **Recommended fix:** Scope Grid `selectAll()`, `invertSelection()`, `select(matching:)`, and `cullTargets` to `gridEntries.map(\.photo)`. Advance Grid culling with `grid.step(.next)` or `folder.moveInGrid(.next)`.

### BUG-06 · `FolderLabelCache.registerScannedFolderAliases(for:)` skips key validation
- **Severity:** Low
- **Location:** [FolderModelCaches.swift](../Packages/Library/Sources/Library/FolderModelCaches.swift#L136-L154)
- **Root cause:** `FolderLabelCache.registerScannedFolderAliases(for:)` mutates `cached` without checking `Self.matches(entry.ids, sources: sources)`.
- **User impact:** `FolderModel.sources.didSet` currently masks this gap. Any caller that skips manual invalidation corrupts a cached entry with mismatched source IDs.
- **Repro:**
  1. Populate `FolderLabelCache` for one source list.
  2. Call `registerScannedFolderAliases(for:)` with a different source list without calling `invalidateIfSourcesChanged`.
  3. Observe aliases are written into the mismatched cache entry.
- **Recommended fix:** Guard `registerScannedFolderAliases(for:)` with `guard var entry = cached, Self.matches(entry.ids, sources: sources) else { return }`.

### BUG-07 · Inspector `⌥↑`/`⌥↓` blocks Loupe vertical panning and `info.copy` omits VoiceOver
- **Severity:** Low
- **Location:** [CommandTable.swift](../Packages/Commands/Sources/Commands/CommandTable.swift#L259-L262), [CommandCenter.swift](../App/Oxys/CommandCenter.swift#L266-L268), [InspectorFocus.swift](../Packages/Commands/Sources/Commands/InspectorFocus.swift#L68-L76), [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L429-L431), [SessionModel+Commands.swift](../App/Oxys/SessionModel+Commands.swift#L601-L607)
- **Root cause:** `CommandTable` binds `⌥↑` and `⌥↓` to `pan.up` and `pan.down` in Loupe. `CommandCenter.route(_:)` calls `inspectorKey` first and consumes `⌥↑`/`⌥↓` whenever `inspectorVisible` is `true`, even when `inspectorRows` is empty. Separately, `info.copy` omits `announce("Copied")` when copying `inspectorValue`, unlike `contextualCopy` at line 605.
- **User impact:** Vertical keyboard panning (`⌥↑`, `⌥↓`) never works in Loupe while the Inspector is open. VoiceOver users hear no confirmation after running `info.copy` on an inspector value.
- **Repro:**
  1. Open Loupe, zoom to 1:1 (`Z`), and open the Inspector (`⌥⌘I`).
  2. Press `⌥↓` and observe the inspector activates instead of panning the image.
  3. Run `info.copy` with an active inspector row and VoiceOver enabled.
  4. Observe no `"Copied"` announcement is posted.
- **Recommended fix:** Resolve `⌥↑`/`⌥↓` precedence in Loupe (let `pan.up`/`pan.down` win when zoomed past Fit and the inspector is inactive, or assign a separate shortcut). Add `announce("Copied")` to `info.copy`.

---

## Cognitive Walkthrough Matrix (Grid, Loupe, Compare)

| Step | Mode / State | Expected | Actual (Code Trace) | Bug |
|---|---|---|---|---|
| 1 | Open modal + press `⌘⌫` | Modal ignores or blocks background trash | Event falls through to `router.handle`; runs `file.moveToTrash` and strands key-up | BUG-01 |
| 2 | Command Bar unfocused + non-empty search + `?` | Key does not close bar unexpectedly | Returns `.passThrough`, hits `router.handle`, closes bar | BUG-01 |
| 3 | Compare + click Inspector row + `Esc` | Row does not take focus or `Esc` clears it | Focus ring sticks; `handleKey` ignores `Esc` in Compare | BUG-02 |
| 4 | Compare + click Inspector row + `⌘C` | Copies original photo or active Compare file | `contextualCopy` copies `inspectorValue` instead | BUG-02 |
| 5 | Empty filter + active Inspector + `Esc` | First `Esc` leaves Loupe or exits Similar Photos | First `Esc` clears invisible `.active(rowID:)` focus | BUG-03 |
| 6 | Grid collapsed stacks + `⌘A` + `⌘⌫` | Acts only on visible Grid stack cells | Selects and targets hidden frames inside collapsed stacks | BUG-05 |
| 7 | Grid collapsed stack (starred non-first cover) + `⇧3` | Advances to next visible Grid cell | `folder.move(.next)` lands `currentURL` on a hidden frame | BUG-05 |
| 8 | Loupe 1:1 + Inspector open + `⌥↓` | Pans image downward | `inspectorKey` intercepts `⌥↓` and never pans | BUG-07 |

---

## Clean Areas Verified

- **B-63 ([GridScreen.swift](../App/Oxys/GridScreen.swift), [GridCellView.swift](../App/Oxys/GridCellView.swift), [GridBadgeView.swift](../App/Oxys/GridBadgeView.swift)):** No regressions found in cell configuration, pointer handling, or badge rendering.
- **B-65 ([FolderModel.swift](../Packages/Library/Sources/Library/FolderModel.swift), [FolderModel+Bursts.swift](../Packages/Library/Sources/Library/FolderModel+Bursts.swift), [FolderModel+LivePhotos.swift](../Packages/Library/Sources/Library/FolderModel+LivePhotos.swift), [FolderModel+Similarity.swift](../Packages/Library/Sources/Library/FolderModel+Similarity.swift)):** Cache invalidation across `PhotoCatalogCache`, `ActiveSimilarityGroupsCache`, `VisiblePhotosCache`, `GridProjectionCache`, and `LivePhotoDerivedCache` matches pre-refactor invariants.
- **B-66 ([LoupeOverlayState.swift](../Packages/Canvas/Sources/Canvas/LoupeOverlayState.swift), [LoupeController.swift](../App/Oxys/LoupeController.swift)):** Overlay state transitions, labels, and clipping stats cleanup on Loupe exit work as expected.
- **[SessionCommandRules.swift](../Packages/Commands/Sources/Commands/SessionCommandRules.swift):** All availability predicates, dynamic titles, and auto-advance rules match pre-refactor behavior.

---

## Recommended Fix Order (Vertical Slices)

1. [x] **Slice 1 — Modal key containment & `ModalKeyRules` hardening (`BUG-01`, `BUG-04`):**
   - Return `false` in `CommandCenter.route(_:)` when `modalActive()` is `true` and `modalKey(input)` returns `false`.
   - Add explicit modifier guards, reorder `.command` ahead of `Esc`/`Return` in `selectByAction`, and support `.keypad1`–`.keypad9` in `choiceListAction`.
   - Add unit tests in `ModalKeyRulesTests`.
2. [x] **Slice 2 — Inspector focus lifecycle & empty/Compare guards (`BUG-02`, `BUG-03`, `BUG-07`):**
   - Guard `activateInspector`, `inspectorValue`, and `contextualCopy` on `inspectorVisible && commands.mode != .compare`, and deactivate inspector focus when leaving Compare.
   - Add pure `InspectorFocus.sync(rowIDs:)` and deactivate when `inspectorRows` becomes empty.
   - Resolve `⌥↑`/`⌥↓` precedence in Loupe and add `announce("Copied")` to `info.copy`.
   - Add unit tests in `ModalKeyRulesTests`.
3. [x] **Slice 3 — Grid collapsed-stack selection/auto-advance & `FolderLabelCache` invariant (`BUG-05`, `BUG-06`):**
   - Scope Grid `selectAll()`, `invertSelection()`, `select(matching:)`, and `cullTargets` to `gridEntries.map(\.photo)`.
   - Advance Grid culling via `grid.step(.next)` or `folder.moveInGrid(.next)`.
   - Guard `FolderLabelCache.registerScannedFolderAliases(for:)` with `Self.matches(entry.ids, sources: sources)`.
   - Add unit tests in `LibraryTests`.
