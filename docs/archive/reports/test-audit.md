# Oxys Test Audit & Fix Plan

Audit of all **738 `@Test` functions across 66 Swift test files** in `Packages/*` (0 unwired tests missing `@Test`), plus `App/Oxys/KeysSelfTest.swift` and script self-tests.

- **Clean suites (no action needed):** `Containers` (25 tests), `Sidecar` (39 tests), `Diagnostics` (23 tests; one minor compiler-enforced line noted in Batch 7), and app/script self-tests.
- **Production bug surfaced by this audit:** `Packages/Library/Sources/Library/ExternalEditor.swift:81-84` (`EditorList.remove(id:)` clears `defaultID` even when `id` is a preset that cannot be removed; masked by `ExternalEditorTests.presetsCannotBeRemoved`).

---

## Agent Execution & Parallelization Guide

Batches are grouped by Swift package so each worker edits disjoint files and runs a fast local `swift test` loop.

| Worker | Batch | Package | Verify Command |
| :--- | :--- | :--- | :--- |
| Worker A | Batch 1 | `Imaging` | `cd Packages/Imaging && swift test` |
| Worker B | Batch 2 | `Canvas` | `cd Packages/Canvas && swift test` |
| Worker C | Batch 3 | `Commands` | `cd Packages/Commands && swift test` |
| Worker D | Batch 4 → Batch 5 | `Library` | `cd Packages/Library && swift test` |
| Worker E | Batch 6 | `Metadata` | `cd Packages/Metadata && swift test` |

- **Parallel safety:** Workers A, B, C, D, and E touch completely disjoint packages and can run in parallel.
- **Sequential constraint:** Run Batch 4 and Batch 5 sequentially in Worker D because both edit `Packages/Library/Tests/LibraryTests/FolderModelSimulationTests.swift`.
- **Severity tags:**
  - `[P0 Vacuous]` — Proves nothing about what it claims; deleting the feature still passes.
  - `[P1 Stub-Blind]` — Property/simulation test whose assertions live in loops/`if` blocks and pass with 0 checks if the SUT returns `[]`, `[:]`, `nil`, or `self`.
  - `[P2 Broken/Unexercised]` — Exercises some code, but the specific condition or invariant named by the test is dead or never triggered.
  - `[Bug]` — Masks an actual production bug.
- **Final gate after all batches:** `make test` from repo root.

---

## Batch 1 — `Imaging`

Verify: `cd Packages/Imaging && swift test`

### 1.1 Dead scaffolding
- [x] **`[P0 Vacuous]` `Packages/Imaging/Tests/ImagingTests/ImagingTests.swift:4-6` — `moduleIsNamed`**
  - **Problem:** Only checks `ImagingModule.name == "Imaging"` on a dead scaffolding enum (`Packages/Imaging/Sources/Imaging/Imaging.swift:2-4`) referenced nowhere else.
  - **Fix:** Delete `ImagingTests.swift` and `Imaging.swift` (check for any references first; none found).

### 1.2 Glass lens & pixel checks
- [x] **`[P0 Vacuous]` `Packages/Imaging/Tests/ImagingTests/GlassLensTests.swift:59-68` — `overlayNearTheEdgeIsBentByTheRim`**
  - **Problem:** Checks `!(there.r > 240 && there.g < 20)` at `(80, 150)`. Rim shading alone (`GlassLens.swift:173-205`) darkens pure red `255 → 236`, so `bend = 0` or deleting `overlay?(ctx)` both pass.
  - **Fix:** Compare against a flat/unbent reference or assert the stripe actually shifts outward toward the edge (e.g., check that a pixel *outside* the drawn stripe near the edge turns red, or that `(80, 150)` samples the gray interior rather than dark red: `there.g > 60 && abs(Int(there.r) - Int(there.g)) < 20`, plus assert an unbent pixel inside the stripe stays red so deleting `overlay?(ctx)` fails).

### 1.3 Frame pipeline & shared memory budget
- [x] **`[P0 Vacuous]` `Packages/Imaging/Tests/ImagingTests/PipelineTests.swift:334-344` — `loadsInFlightTakeTheirWorkingMemoryOutOfTheCache`**
  - **Problem:** Sleeps 100 ms until all loads finish and only checks `cachedBytes <= 100`. Never inspects cache/budget while loads are running; setting `reserve = 0` (`FramePipeline.swift:136`) passes.
  - **Fix:** Hold loads open with a gate/continuation (like `aCancelledLoadKeepsItsReservationUntilItEnds` right below it), assert `await pipeline.budgetForCache == 50` (and `cachedBytes <= 50`) *while* 3 loads are in flight, then release and assert `budgetForCache == 100`.
- [x] **`[P0 Vacuous]` `Packages/Imaging/Tests/ImagingTests/PipelineTests.swift:461-471` — `whenTheFramesFillUpTheDevelopedRawsGiveBack`**
  - **Problem:** RAWs hold `800/1000`, `share(of: .frames)` is `250`, 100-byte frames cap at `200`. Total peaks at `800 + 200 = 1000` (never `> 1000`), so `MemoryBudget.enforce()` (`MemoryBudget.swift:78`) never triggers and `raws.count` stays 8.
  - **Fix:** Choose frame cost/budget so `frames + raw > total` actually occurs (e.g., `total: 1_000`, RAWs hold `900`, frames of cost `100` take their `250` floor → `200`, making `900 + 200 = 1_100 > 1_000`), and assert `raws.count < 9` (specifically `raws.count == 8` or `raws.totalCost <= 800`) as well as `memory.used <= 1_000`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/PipelineTests.swift:384-395` — `theFrameCacheGivesWayToDevelopedRaws`**
  - **Problem:** Line 394 asserts `cachedBytes <= 300` (an upper bound) to test a 250-byte *floor*; setting `MemoryBudget.floor` to `0` still passes.
  - **Fix:** Assert `await pipeline.cachedBytes == 200` (two 100-byte frames fit in the 250-byte floor, proving frames are neither dropped to 0 nor allowed above the floor).

### 1.4 RAW frame cache
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/RawFrameCacheTests.swift:21-25` — `rawCacheKeepsTheNewestEvenWhenOverTheByteCap`**
  - **Problem:** `maxBytes: 25, cost: 20` — no entry exceeds `maxBytes`. Deleting `s.entries.count > 1` (`RawFrameCache.swift:154`) still passes.
  - **Fix:** Use `cost: 30` (or `maxBytes: 15`) so a single entry exceeds `maxBytes`, and assert `cache.count == 1 && cache.contains(key(3))`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/RawFrameCacheTests.swift:34-51` — `cancelledDevelopIsDroppedNotCached`**
  - **Problem:** Comment claims a non-cancellable decode that finishes after cancel, then calls cancellable `Task.sleep`, so it hits `catch CancellationError` instead of the `guard s.inflight?.id == id` drop path (`RawFrameCache.swift:105`).
  - **Fix:** Use an uncancelled wait (e.g., `await Task.detached { ... }.value` or a continuation resumed after `cancelInflight()`) so `load` returns normally after cancellation and proves `s.inflight?.id == id` drops it.

### 1.5 Export metadata & preview source
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/ExportMetadataTests.swift:199-226` — `theSwitchKeepsGPSAndSerialNumbersOutOfTheEncoderProperties`**
  - **Problem:** Loops over production's own `ExportMetadata.privateExifKeys` and `privateIPTCKeys` (lines 221, 224); emptying both arrays passes both loops vacuously.
  - **Fix:** Assert explicitly against the concrete keys populated in lines 202–209 (`BodySerialNumber`, `LensSerialNumber`, `CameraOwnerName`, `ImageUniqueID`, `City`, `SubLocation`, `ProvinceState`, `CountryPrimaryLocationName`, `CreatorContactInfo`).
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/ExportMetadataTests.swift:150-154` — `theFormatsHaveTheirExtensionsAndTheSystemWritesBoth`**
  - **Problem:** Never asserts `DevelopedRenderer.isSupported(.heic)`.
  - **Fix:** Add `#expect(DevelopedRenderer.isSupported(.heic))` (or rename if HEIC support is optional).
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/ExportMetadataTests.swift:228-234` — `aHEICWrittenWithTheSwitchHasNoGPS`**
  - **Problem:** Uses silent `guard DevelopedRenderer.isSupported(.heic) else { return }`, and `properties(of: data)` returns `[:]` on invalid/empty data.
  - **Fix:** Use `try #require(DevelopedRenderer.isSupported(.heic))` (or Swift Testing `.enabled(if:)`), and assert `props[kCGImagePropertyExifDictionary] != nil` alongside `props[kCGImagePropertyGPSDictionary] == nil`.
- [x] **`[P0 Vacuous]` `Packages/Imaging/Tests/ImagingTests/PreviewSourceTests.swift:117-125` — `truncatedRawNeverCrashes`**
  - **Problem:** Zero assertions; swallows all errors with `try?`.
  - **Fix:** Verify at least that full length succeeds and short prefixes throw expected `PreviewError` (not crash), or fold into a property test with non-empty success witness.
- [x] **`[P2 Broken/Unexercised]` `Packages/Imaging/Tests/ImagingTests/PreviewSourceTests.swift:127-133` — `corruptJPEGBytesThrowCorrupt`**
  - **Problem:** Overwriting from byte 20 wipes the SOF0 header, so `PreviewSource.open` throws `.noPreview` and `decodeLoupe()` is never reached (masked by `#expect(throws: (any Error).self)`).
  - **Fix:** Corrupt bytes *after* the SOS marker (`0xFF 0xDA`) so `PreviewSource.open` succeeds, then assert `#expect(throws: PreviewError.corrupt) { try source.decodeLoupe() }`. Also tighten `missingFileThrowsUnreadable` (line 135–138) to match `PreviewError.unreadable`.

---

## Batch 2 — `Canvas`

Verify: `cd Packages/Canvas && swift test`

### 2.1 Peaking GPU tests
- [x] **`[P0 Vacuous]` `Packages/Canvas/Tests/CanvasTests/PeakingTests.swift:278-289` — `changingTheThresholdRebuildsTheCountsAndKeepsTheMask`**
  - **Problem:** Sole assertion is `#expect(mask.pyramidThreshold == 0.2)` *before* `buffer.commit()` and `buffer.waitUntilCompleted()`. Never reads back the pyramid or level 0; deleting `encodePyramid` in `PeakingGPU.swift:128-134` passes.
  - **Fix:** After `buffer.waitUntilCompleted()`, read back level 0 (assert it is unchanged vs before `rebuildPyramid`) and read back a pyramid level > 0 (or render zoomed-out) to assert counts actually increased when lowering threshold from `0.9` to `0.2`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Canvas/Tests/CanvasTests/PeakingTests.swift:268-276` — `zoomedOutNoiseAloneIsNotPainted`**
  - **Problem:** On `0.08`-range noise at default sensitivity `0.5`, 3×3 binomial smoothing makes 0 pixels pass level 0, so the zoomed-out count filter (`needed = max(3.0, ...)`, `PeakingGPU.swift:317`) never runs. Changing `needed = 1.0` still passes.
  - **Fix:** Use noise/sensitivity (or sparse 1-pixel impulses) where isolated pixels *do* pass level 0 (assert `peakingDensity > 0` at 1:1!), then assert zoomed-out 8× rendering paints `< 2%` (or 0) of pixels.

### 2.2 Focus overlay & simulation tests
- [x] **`[P1 Stub-Blind]` `Packages/Canvas/Tests/CanvasTests/FocusOverlayTests.swift:170-230` — `focusOverlayGeometryInvariants`**
  - **Problem:** Every `#expect` is inside `for` loops over `rects`. Returning `[]` executes 0 assertions across 1,000 steps.
  - **Fix:** Whenever `count > 0` and at least one mark's projected center lies well inside `clip`, assert `!rects.isEmpty` (and track a total non-empty hit counter across the 250 steps).
- [x] **`[P1 Stub-Blind]` `Packages/Canvas/Tests/CanvasTests/CanvasSimulationTests.swift:36-63` — `fitGeometryCentersPreservesAspectAndStaysInBounds`**
  - **Problem:** Never checks aspect ratio; returning `CGRect(origin: .zero, size: viewSize)` passes all 1,800 steps.
  - **Fix:** Assert `abs((rect.width / rect.height) - (img.width / img.height))` is within snapping tolerance (derived from `tol` and `rect.width`/`rect.height`), and check device-pixel snapping `(v * bs).rounded() == v * bs`.
- [x] **`[P1 Stub-Blind]` `Packages/Canvas/Tests/CanvasTests/CanvasSimulationTests.swift:167-169` — `viewLinkReversibilityAndClamping`**
  - **Problem:** Only checks `link.reversed.reversed.offset == link.offset`; `ViewLink.reversed` returning `self` passes.
  - **Fix:** Assert `link.reversed.offset == CGPoint(x: -link.offset.x, y: -link.offset.y)` and `link.reversed.follower(of: follower).center ≈ leader.center`.
- [x] **`[P1 Stub-Blind]` `Packages/Canvas/Tests/CanvasTests/CanvasSimulationTests.swift:234-246` — `swipeAndPinchTrackersFireAtMostOncePerGestureAndIgnoreMomentum`** (Pinch half)
  - **Problem:** No oracle for `PinchNavigationTracker`; returning `nil` always passes.
  - **Fix:** Add an independent running-magnification oracle (matching the Swipe half above) and assert both exact fire direction and total fires > 0 across the 100 gestures.

### 2.3 Cancellation & snapping tests
- [x] **`[P2 Broken/Unexercised]` `Packages/Canvas/Tests/CanvasTests/DevelopedTextureTests.swift:42-50` — `cancelledDevelopStopsBeforeRendering`**
  - **Problem:** Only asserts `CancellationError` is thrown; moving `Task.checkCancellation()` *after* `ciContext.startTask(...).waitUntilCompleted()` (`LoupeGPU.swift:217-223`) still passes.
  - **Fix:** Either observe render work (e.g., a custom `CIImage` / filter provider or timing/invalid-extent image that would fail if rendered) or rename to `cancelledDevelopThrowsCancellationError` if pre-render cannot be observed cleanly without hooks.
- [x] **`[P2 Broken/Unexercised]` `Packages/Canvas/Tests/CanvasTests/StagedUploadTests.swift:57-64` — `stagedUploadOfACancelledTaskThrowsBeforeTheCopy`**
  - **Problem:** Passes `{ _ in 0 }` and never asserts that the `analyze` closure was not invoked; moving `checkCancellation()` after copy + analyze still passes.
  - **Fix:** Record a flag inside the `analyze` closure (`Issue.record("analyze ran on cancelled task")`) so running past the pre-copy check fails immediately.
- [x] **`[P2 Broken/Unexercised]` `Packages/Canvas/Tests/CanvasTests/OrientationMapTests.swift:60-64` — `fitSnapsToDevicePixels`**
  - **Problem:** Passes if `fitRect` returns `.zero` or ignores `backingScale` and rounds to whole points.
  - **Fix:** Assert `rect.width > 0 && rect.height > 0` and choose inputs where `backingScale: 2` produces a genuine `.5`-pt coordinate that differs from whole-point rounding.

---

## Batch 3 — `Commands`

Verify: `cd Packages/Commands && swift test`

### 3.1 Non-Latin routing tests
- [x] **`[P0 Vacuous]` `Packages/Commands/Tests/CommandsTests/NonLatinCullLoopTests.swift:32-49` — `everyPositionalDefaultKeyRoutesTheSameOnANonLatinLayout`** (and lines 51–72 `aFullCullLoopRunsOnANonLatinLayout`, plus `KeyRouterTests.swift:199-207` `syntheticGreekEventRoutes`)
  - **Problem:** `event(...)` passes `nsEvent` into `KeyInput(event: nsEvent, layout: ascii)`, which never reads `nsEvent.characters` (`KeyLayout.swift:99-111`). Both sides produce identical `KeyInput`s (`f(x) == f(x)`), and line 39 skips all `.character` bindings.
  - **Fix:**
    1. Include `.character` bindings (`[`, `]`, `-`, `=`, `?`) in `everyPositionalDefaultKeyRoutesTheSameOnANonLatinLayout` (or a dedicated test) so `KeyInput(event:layout: ascii)` vs `nsEvent.characters` actually diverges if someone breaks `KeyInput` to read `event.characters`!
    2. Assert concrete expected `CommandID`s (not just `actual == expected`) so a broken router returning `.consumed(.perform("wrong"))` cannot pass.
    3. In `aFullCullLoopRunsOnANonLatinLayout`, also press `?` (cheat sheet) and `G`/`Esc` (Grid) as the comment on line 62 claims.

### 3.2 Simulation tests
- [x] **`[P1 Stub-Blind]` `Packages/Commands/Tests/CommandsTests/CommandsSimulationTests.swift:49-165` — `keyRouterRespectsHoldThresholdFocusAndCancelInvariants`**
  - **Problem:** Canvas key-downs branch on `else if result.consumed` (line 156) with no keymap oracle; returning `.passThrough` for all `.canvas` events passes every canvas press, hold, repeat, and `cancelAll` check.
  - **Fix:** Query `resolved.keymap.match(keyCode:modifiers:character:mode:)` as the oracle on fresh `.canvas` key-downs: assert `result.consumed == (binding != nil)` and verify the emitted action matches `binding.behavior`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Commands/Tests/CommandsTests/CommandsSimulationTests.swift:292-295` — `focusModeNeverMutatesSavedStateAndRestoresCleanly`**
  - **Problem:** `#expect(saved == savedBefore)` checks a test-local value-type dictionary never passed to `focus.toggle()`.
  - **Fix:** Remove the tautological `savedBefore`/`#expect(saved == savedBefore)` lines; lines 296–308 already test `focus.isVisible(p, saved:)` restoration.

### 3.3 Keymap editor, presets, and command bar
- [x] **`[P2 Broken/Unexercised]` `Packages/Commands/Tests/CommandsTests/KeymapEditorTests.swift:207-216` — `aFileFromTheEditorSurvivesARelaunch`**
  - **Problem:** Line 209 `editor.assign(Shortcut(.character("=")), to: "overlay.peakingMode")` silently conflicts with `"zoom.in"` and discards `.conflicts`; line 214 compares untouched defaults (`[⇧F] == [⇧F]`).
  - **Fix:** Assert `editor.assign(...) == .ok` on every setup step (using a free character or `reassign: true`) and assert concrete expected shortcut lists on `relaunched`, not just `relaunched == editor`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Commands/Tests/CommandsTests/KeymapPresetTests.swift:123-139` — `yourChangesSitOnTopOfThePresetAndResetGoesBackToIt`**
  - **Problem:** Line 132 appends `q` to the end, then line 134 checks `.first == ⌃1` (already `.first`). Deleting `KeymapEditor.reset(_:)` still passes.
  - **Fix:** Assert full equality `#expect(editor.shortcuts(for: "cull.rate.1") == [k(.digit1, [.control]), k(.digit1), k(.keypad1)])` and `#expect(!editor.isCustomized("cull.rate.1"))` after `reset("cull.rate.1")`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Commands/Tests/CommandsTests/KeymapPresetTests.swift:114-121` — `theDefaultKeysComeBackWithNil`**
  - **Problem:** Discards both `selectPreset` return values with no intermediate check; making `selectPreset` a no-op passes.
  - **Fix:** `#expect(editor.selectPreset("photomechanic"))`, `#expect(editor.presetID == "photomechanic")`, then `#expect(editor.selectPreset(nil))`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Commands/Tests/CommandsTests/CommandTableTests.swift:422-438` — `commandBarSearchRanksMatchesAndEnabledFirst`**
  - **Problem:** Never checks disabled vs enabled position, and `"Zoom to Fit or 1:1"` is already first in unsorted order; deleting the sort passes.
  - **Fix:** Assert enabled `"cull.rejectBurstRest"` appears *before* disabled `"cull.reject"` in `rejectResults`, and test a query where a prefix/exact match appears *after* a substring match in unsorted `CheatSheet.sections` order.
- [x] **`[P2 Broken/Unexercised]` `Packages/Commands/Tests/CommandsTests/CommandTableTests.swift:107-120` — `badEntriesAreSkippedAndReportedWhileTheRestApplies`**
  - **Problem:** Contains zero valid entries, so discarding all valid overrides on any error still passes.
  - **Fix:** Add at least one valid override in the same JSON and assert it applied alongside the 6 reported problems.
- [x] **`[P2 Broken/Unexercised]` Unguarded `for` loops (5 tests):**
  - `Packages/Commands/Tests/CommandsTests/KeymapPresetTests.swift:22-50` (3 tests)
  - `Packages/Commands/Tests/CommandsTests/KeymapFileWriteTests.swift:93-98`
  - `Packages/Commands/Tests/CommandsTests/CommandTableTests.swift:534-538` (`ratingItemsCarryNoSymbol`)
  - **Fix:** Add `#expect(!KeymapPreset.bundled.isEmpty)` (and `#expect(checked > 0)` / `#expect(!ratingCommands.isEmpty)`) so empty lists fail instead of passing vacuously.

---

## Batch 4 — `Library` Part A: Session, Outside Changes, Sidecars, Undo, & `FolderModel`

Verify: `cd Packages/Library && swift test --filter "Session|OutsideChange|SidecarRead|Undo|Decision|FolderScanner|FolderModel"`

- [x] **`[P0 Vacuous]` `Packages/Library/Tests/LibraryTests/SessionTests.swift:203-211` — `nothingIsSavedWhileARestoreIsStillPending`**
  - **Problem:** Calls `sessionState` synchronously on line 207 when `content == .opening`, so `guard content == .photos` short-circuits before `pendingSession == nil`. Deleting `pendingSession` passes.
  - **Fix:** Wait until `model.content == .photos` *while* sidecar/capture-time reading is still running (e.g., use enough files or a deterministic hook so `pendingSession != nil && content == .photos` is observed), assert `model.sessionState(mode: "grid") == nil`, then wait for restore completion and assert `!= nil`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/SessionTests.swift:194-201` — `aSidecarEditedElsewhereSinceTheSaveWins`**
  - **Problem:** Writes malformed XML (`"<x:xmpmeta .../>"`, no `<rdf:RDF>`) and asserts optional `?.decision.rating != 4`.
  - **Fix:** Write valid XMP with e.g. `xmp:Rating="2"`, unwrap the photo with `try #require`, and assert `photo.decision.rating == 2`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/SessionTests.swift:101-109` — `aCorruptOrNewerFileIsIgnored`**
  - **Problem:** Never tests a newer version file (`version: 2`).
  - **Fix:** Add a second assertion writing valid JSON with `"version": SessionState.currentVersion + 1` and verify `store.read(...) == nil`.
- [x] **`[P0 Vacuous]` `Packages/Library/Tests/LibraryTests/OutsideChangeTests.swift:111-120` — `ourOwnWriteEchoIsNotReadBack`**
  - **Problem:** `model.apply(.setRating(4))` submits a pending write of `4`, so deleting `!writer.isOwnWrite(url)` (`FolderModel.swift:453`) — or making `handleChanges` a no-op — still passes.
  - **Fix:** Write rating `3` and flush, then verify echo suppression directly: e.g., test that `handleChanges(["a.xmp"])` on our own write does NOT trigger `reloadSidecars` / does NOT set `sidecar.overwrittenOutsideChange`, AND test a control case where an external atomic rename *does* reload (so a no-op `handleChanges` fails).
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/OutsideChangeTests.swift:86-95` — `aMalformedRewriteKeepsTheDecisionAndBlocksWrites`**
  - **Problem:** Never attempts a write after the malformed rewrite.
  - **Fix:** Call `model.apply(.setRating(5)); model.flushSidecarWrites()` and assert the malformed file bytes on disk are untouched.
- [x] **`[P0 Vacuous]` `Packages/Library/Tests/LibraryTests/SidecarReadTests.swift:75-85` — `aDecisionMadeBeforeTheReadFinishesIsKept`**
  - **Problem:** Polls `content == .photos` in 5 ms sleeps on 1 tiny file without asserting `sidecar.isRead == false` before `apply(.setRating(5))`. The read finishes before `apply` runs.
  - **Fix:** Use a tighter poll (`await Task.yield()`) on a folder with enough sidecars that `isRead == false` is guaranteed (and assert `try #require(model.photos.first?.sidecar.isRead == false)` before `apply(.setRating(5))`), or test `applySidecarResults` directly with a pre-decided photo.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/UndoTests.swift:141-172` — `aMixedHistoryUndoesAndRedoesInOrder`**
  - **Problem:** After all 7 actions, both `a` and `b` end in `Decision.none`, so line 169 `if photo.decision == .none { continue }` skips every photo — line 170 executes **0 times**.
  - **Fix:** End the action sequence with non-`.none` decisions on `a` and `b` (or verify both non-`.none` ratings on disk and `.none` sidecar removal), and assert at least one disk check executed.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/DecisionTests.swift:65-78` — `folderAppliesToCurrentAndSurvivesTheCaptureTimeResort`**
  - **Problem:** Passes `to: a` explicitly (never tests `currentURL`), and uses 1-byte files with no EXIF so no resort occurs.
  - **Fix:** Use two minimal valid JPEGs/TIFFs with reversed EXIF `DateTimeOriginal` so capture-time sorting actually swaps their order, call `model.apply(.setRating(4))` without `to:` (testing `currentURL`), and verify the decision stays attached to the right photo URL after the resort.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/FolderScannerTests.swift:116-122` — `captureTimesKeepInputOrderAndTolerateUnreadableFiles`**
  - **Problem:** All 30 files return `nil`, so reordering/reversing `times` is undetectable.
  - **Fix:** Mix unreadable files with minimal valid files carrying distinct EXIF `DateTimeOriginal` timestamps, and assert `times` matches the exact expected `[Date?]` array in input order.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/FolderModelSimulationTests.swift:683-763` — `outsideDeletesArrivalsAndEditsMaintainConsistency`**
  - **Problem:** `case 1` rewrites a sidecar and sleeps 30 ms, but never asserts that `model` loaded the new rating; ignoring `.xmp` in `handleChanges` passes all 4 seeds. Also line 705 silently breaks if loading fails.
  - **Fix:** `try #require(model.content == .photos)` before the loop, and in `case 1` wait for and assert the photo's decision reflects the external XMP rating.

---

## Batch 5 — `Library` Part B: Burst Grouping, Geometry, Filter, Export, Gate, & External Editors

*(Run after Batch 4 because both edit `FolderModelSimulationTests.swift`.)*
Verify: `cd Packages/Library && swift test`

### 5.1 Production bug + test fix
- [x] **`[Bug]` `Packages/Library/Sources/Library/ExternalEditor.swift:81-84` & `Packages/Library/Tests/LibraryTests/ExternalEditorTests.swift:40-45` — `presetsCannotBeRemoved`**
  - **Problem:** `remove(id:)` unconditionally executes `if defaultID == id { defaultID = nil }` even when `id` is a preset. The test masked this by setting `defaultID: "art"` and removing `"rawtherapee"`.
  - **Fix:** In `ExternalEditor.swift:81-84`, only clear `defaultID` when an entry was actually removed from `added` (or `guard added.contains(where: { $0.id == id }) else { return }`). In `ExternalEditorTests.swift:40-45`, call `list.remove(id: "art")` and assert `list.all.count == 3 && list.defaultID == "art"`.

### 5.2 Burst grouping
- [x] **`[P1 Stub-Blind]` `Packages/Library/Tests/LibraryTests/BurstGroupingTests.swift:313-413` — `seededBurstGroupingAndRejectRestSimulationInvariants`**
  - **Problem:** Returning `[:]` from `BurstGrouping.members` passes all 3 invariants across 80 trials; returning `current` from `BurstGrouping.step` passes Invariant 3.
  - **Fix:** Add an independent maximality/completeness oracle checking that every adjacent pair with `delta <= gap` shares a burst, assert `byBurst` is non-empty across trials, and assert `step` moves whenever another burst exists in the requested direction.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/BurstGroupingTests.swift:174-193` — `exactFloatingPointBoundaryAtModernEpochStaysGrouped`**
  - **Problem:** At 2026 epoch, `+0.1`, `+1.1`, `+1.6` have zero ULP drift (exact binary64 differences `1.0` and `0.5`). Setting `timeEpsilon = 0` passes.
  - **Fix:** Use non-dyadic gap/offsets that actually produce `> gap` in binary64 at 2026 epoch (e.g., `(epoch + 0.5) - (epoch + 0.2) > 0.3` with `gapSeconds: 0.3`, or verify in the test with `#expect(t1.timeIntervalSince(t0) > gap)` before calling `BurstGrouping.members`).

### 5.3 Simulation tests (`FolderModelSimulationTests.swift`)
- [x] **`[P1 Stub-Blind]` `Packages/Library/Tests/LibraryTests/FolderModelSimulationTests.swift:1012-1100` — `exportRunnerNeverOverwritesOrLeaksPartialsUnderCollisionsAndCancellation`**
  - **Problem:** Line 1092 gates completeness on production's own `summary.cancelled`. Returning `ExportSummary(cancelled: true)` without calling `perFile` passes all 4 seeds.
  - **Fix:** Assert `summary.cancelled == (cancelAfter != nil)` (when `cancelAfter == nil`, assert `!summary.cancelled && accounted == sources.count && summary.written > 0`; when `cancelAfter != nil`, assert `summary.cancelled && accounted >= cancelAfter!`).
- [x] **`[P1 Stub-Blind]` `Packages/Library/Tests/LibraryTests/FolderModelSimulationTests.swift:769-876` — `gridGeometryMatchesBruteForceCellOverlapOracle` & `filmStripGeometryMatchesBruteForceOracleAndCentersTarget`**
  - **Problem:** One-sided overlap checks + unguarded `zip` loops allow `visibleRange` returning `0..<count`, `GridGeometry.moved` returning `index`, `FilmStripGeometry.offset` returning `0`, and `FilmStripGeometry.order` returning `[]` to pass.
  - **Fix:** Check exact iff overlap (non-intersecting cells excluded, or bounded by row granularity), assert exact expected `moved` target index, assert `order` contains all of `vis` and starts with `target` (when `count > 0`), and assert `offset(centering:)` actually centers `target` when unclamped.

### 5.4 Gate, extractor, and filter tests
- [x] **`[P0 Vacuous]` `Packages/Library/Tests/LibraryTests/ImageIOGateTests.swift:93-97` — `onlyFormatsReadByRawCameraAreGated`**
  - **Problem:** Literal mirror of `PhotoFormat.readsThroughRawCamera` without touching `ImageIOGate`.
  - **Fix:** Delete or replace with a test against explicit known formats (`.jpeg`, `.heic` ungated; `.arw`, `.cr3`, `.nef`, `.dng`, `.raf`, `.tiff` gated).
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/ImageIOGateTests.swift:68-85` — `aWaiterTakesTheSlotWhenItIsReleased`**
  - **Problem:** Never checks that `waiter` blocked before `release.signal()`; removing all gating (`return body()`) passes.
  - **Fix:** Track an atomic/mutex `waiterEntered` flag inside `waiter`'s `gate.run` block, assert `!waiterEntered` after the 50 ms sleep *before* `release.signal()`, then signal and assert `await waiter.value == "ran"`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/EmbeddedJPEGExtractorTests.swift:69-81` — `aPreviewsOwnOrientationWinsAndItsExifIsReplacedByTheRAWs`**
  - **Problem:** Never proves the preview's EXIF was replaced by the RAW's (preview already had orientation 8 and 1 Exif segment).
  - **Fix:** Include a RAW-only EXIF tag (e.g., `Make` / `Model` / `DateTimeOriginal`) in `fakeRaw` and assert it appears in the extracted JPEG's EXIF while orientation remains `.left` (8).
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/EmbeddedJPEGExtractorTests.swift:243-250` — `theRunnerRemembersThatThePrivateFieldsWereRemoved`**
  - **Problem:** Only checks boolean flag pass-through; changing `removePrivate: false` inside `EmbeddedJPEGExtractor.run` passes.
  - **Fix:** Put a private field (e.g., GPS or XMP with location) in the source file and verify the extracted file on disk actually had it stripped when `removePrivate: true` and kept when `false`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Library/Tests/LibraryTests/PhotoFilterTests.swift:46-81` — `criteriaCombine`, `searchIgnoresCaseAndDiacritics`, `sortsByNameNumericallyAndDescending`**
  - **Problem:** `criteriaCombine` passes if `stars` and `rejects` checks are deleted; `searchIgnoresCaseAndDiacritics` has no diacritics; `sortsByNameNumericallyAndDescending` starts with `sample` already sorted ascending.
  - **Fix:** Add a red-rejected and red-0-star photo for `criteriaCombine`; add a filename with a diacritic (e.g., `"Café_1.ARW"`) searched as `"cafe"` for `searchIgnoresCaseAndDiacritics`; shuffle/reverse `sample` before sorting ascending by filename.

---

## Batch 6 — `Metadata`

Verify: `cd Packages/Metadata && swift test`

- [x] **`[P0 Vacuous]` `Packages/Metadata/Tests/MetadataTests/MakerNoteTests.swift:484-500` — `damagedFilesNeverTrap`**
  - **Problem:** Zero assertions; redundant with `MetadataFuzzTests`.
  - **Fix:** Remove or merge into `MetadataFuzzTests` once its fixture bugs below are fixed.
- [x] **`[P1 Stub-Blind]` `Packages/Metadata/Tests/MetadataTests/MetadataFuzzTests.swift:130-205` — `mutatedMetadataNeverTrapsAndPreservesInvariants`**
  - **Problem:** All assertions are inside `if let` (two APIs have zero assertions), and `buildRandomBrandTIFF` builds broken Canon (`0x0038` instead of `0x0026`) and Fuji (missing `0xA002`/`0xA003`) inputs so neither AF decoder runs. Returning `nil` from all four APIs executes 0 assertions.
  - **Fix:** Fix Canon tag (`0x0026`) and add Fuji `0xA002`/`0xA003` in `buildRandomBrandTIFF`, verify unmutated brand fixtures decode non-nil per brand, and assert non-zero hit counts across the fuzz loop for `MakerNoteReader.read` and `ExifTransplant.segment`.
- [x] **`[P1 Stub-Blind]` `Packages/Metadata/Tests/MetadataTests/MetadataFuzzTests.swift:371-414` — `exifCompareFieldsAreSymmetricAndReflexive`**
  - **Problem:** Only uses `.allSatisfy` and `Set == Set`; returning `[]` or hardcoding `differs = false` passes all 1,200 steps.
  - **Fix:** Assert `selfFields.count >= 4` (for populated core fields) and assert `!abDiff.isEmpty` whenever any core/extra field differs between `a` and `b`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Metadata/Tests/MetadataTests/MetadataFuzzTests.swift:289-368` — `exifTransplantRemovePrivateStripsAllSensitiveTags`**
  - **Problem:** Claims to test GPS IFD stripping (`ifd0.entry(0x8825) == nil`), but never creates a GPS IFD; line 342 also disables the maker-note control check via `|| secret == "PRIVATE_NOTE_SN"`.
  - **Fix:** Actually append a GPS IFD + tag `0x8825` (and assert `kept` contains it while `stripped` removes it), and build valid Nikon Type 3 maker notes when `make == "NIKON CORPORATION"` so the maker-note control check runs for every brand without the `|| secret == "PRIVATE_NOTE_SN"` escape hatch.
- [x] **`[P2 Broken/Unexercised]` `Packages/Metadata/Tests/MetadataTests/ExifTransplantTests.swift:66-105` — `withoutTheSwitchTheLocationAndTheSerialNumbersTravel` & `theSwitchTakesOutEveryPrivateTagAndTheMakerNoteAndKeepsTheRest`**
  - **Problem:** `rawWithPrivateFields()` builds the Sony maker note with `origin: 0`, so `ExifTransplant.rebase` drops it even when `removePrivate: false` (masked by `r.makerNote != .absent` on line 87).
  - **Fix:** Build the Sony maker note using its actual file offset (like `MakerNoteTests` / `TIFFFixture.file`), and change line 87 to `#expect(r.makerNote == .copied)` and `#expect(exif.entry(0x927C) != nil)`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Metadata/Tests/MetadataTests/ExifTests.swift:171-180` — `timeSizeAndPlaceAreNeverSettings`**
  - **Problem:** Never sets `a.gps` or `b.gps`.
  - **Fix:** Set distinct `a.gps` and `b.gps` values, and assert `fields.count == 4` (not empty) with `allSatisfy { !$0.differs }`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Metadata/Tests/MetadataTests/MetadataFuzzTests.swift:416-484` — `sonyAFDecodingInvariants`**
  - **Problem:** Line 457 calls production `MakerNoteReader.isExcludedSonyDSC(model)` itself as its oracle instead of checking against `excludedDSCs`.
  - **Fix:** Replace line 457 with `let isExcludedDSC = model.map { excludedDSCs.contains($0) } ?? false`.
- [x] **`[P2 Broken/Unexercised]` `Packages/Metadata/Tests/MetadataTests/CaptureTimeTests.swift:38-46` & `ExifTests.swift:113-127`**
  - **Problem:** `CaptureTime.read(from: URL)` and `ExifReader.read(from: URL)` are never tested on an actual file on disk (only `/nonexistent/...`), and `badOffsetFallsBackToTheGivenZone` uses `"+99:00"` (rejected by Foundation before `hours <= 14` runs).
  - **Fix:** Add one real temp-file test each for `CaptureTime.read(from:)` and `ExifReader.read(from:)`, and test `"+15:00"` / `"+02:70"` in `badOffsetFallsBackToTheGivenZone`.

---

## Batch 7 — Optional Low-Value / Constant-Pinning Cleanup

These tests are not broken — they just pin static constants or check compiler-guaranteed enum invariants. Leave them alone unless you want to trim noise:

- [x] `Packages/Commands/Tests/CommandsTests/CommandTableTests.swift:137-139` (`physicalKeyNamesRoundTrip`)
- [x] `Packages/Diagnostics/Tests/DiagnosticsTests/DiagnosticsTests.swift:37-41` (`namesAreUniqueAndKebabCase` — line 39 uniqueness is compiler-enforced on a `String` enum; line 40 is live)
- [x] `Packages/Library/Tests/LibraryTests/FilmStripGeometryTests.swift:7-10` (`bandHoldsTheCellAndItsSpace`)
- [x] `Packages/Library/Tests/LibraryTests/ExternalEditorTests.swift:5-8, 54-59` (`presetsAreLightroomRawTherapeeAndArt`, `gtkEditorsTakePathArguments`)
- [x] `Packages/Library/Tests/LibraryTests/DevelopedExporterTests.swift:91-94` (`theFormatsKnowTheirExtensionAndWhichAreDeveloped`)
