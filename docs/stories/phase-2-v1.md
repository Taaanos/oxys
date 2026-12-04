# Phase 2: v1.0

**Gate to leave the phase (PRD):** every "Done when" in Core features holds; the success metrics are met.

### V-01 · Maker notes: lens and AF point

**Progress:** Sony, Canon CR2 and DNG, Fujifilm match the reference on the corpus; Nikon and CR3 only on built files; the live `Z` check is pending

**Depends on:** M-16, F-03

> As a photographer, I want to see the exact lens and where the camera focused, and have Z zoom there when the pointer isn't on the image, so that I check focus where the camera actually focused.

**Scope**
- Parse maker notes for the lens name and the AF point(s): Sony, Canon, Nikon and Fujifilm first, other brands where the data is documented.
- Map the AF point to image coordinates, respecting orientation, for both preview and RAW geometry.
- `Z` anchor order: pointer, then AF point, then center.
- The inspector shows the AF information. (Drawing the AF point as an overlay is v1.x.)

**Acceptance criteria**
- [ ] AF coordinates match a reference tool's values on corpus files from the four brands.
- [ ] With the pointer off the image, `Z` lands on the AF point.

**Implementation notes**
- Existing open-source metadata tools' tag tables are the best documentation of maker notes. Reading them is fine; copying their code or tables verbatim would tie us to their licenses (G-2), so write our own from the documentation.

**Open questions**
1. Which brands are required for v1.0? *Proposed:* Sony, Canon, Nikon and Fujifilm (the test-matrix brands); others show "AF data not available".

**Result (built)**
- **Decided**: V-01/Q1 as proposed. `MakerNoteReader` (Metadata package, which now depends on Containers for `ByteReader`) reads ARW, CR2, NEF and DNG through the Exif IFD, DNG through Adobe's `MakN` copy in DNGPrivateData, CR3 through its `CMT1` to `CMT3` boxes, and RAF through the Exif of its embedded JPEG. It runs inside `ExifReader.read`, so it shares the cache and the prefetch warm-up.
- **Lens**: EXIF `LensModel` first, then the maker note's own name (Canon `0x0095`), then a name composed from `LensInfo` (Nikon `0x0084` also). We have no lens-ID tables: a body that records only a numeric lens ID shows the composed text, for example "9.4-25.7mm f/1.8-2.8".
- **AF point**: Sony `0x2027` FocusLocation; Canon AFInfo2 `0x0026` (points in focus, else selected; y counts up, which a marked preview of the corpus EOS 7D file confirmed); Nikon AFInfo2 `0x00B7` version 01xx; Fujifilm `0x1023` FocusPixel against the Exif image size. Points are fractions of the camera's own frame in sensor orientation, so they do not depend on the size of the preview or the RAW. `AFPoint.upright(orientation:)` maps them to the upright picture (all eight orientations tested). With several points, `Z` uses their middle.
- **Not read**: Canon's older `AFInfo` (`0x0012`), Nikon AFInfo2 version 03xx (Z bodies), Sony bodies without `0x2027`, and every other brand. They show "AF data not available" and `Z` falls back to the middle of the view.
- **`Z` anchor**: `ZoomAnchor.resolve` in Canvas: the pointer when it is over the image, else (only when leaving Fit) the AF point brought to the middle of the view, else the middle stays. Zooming in steps with `=` and `−` does not jump to the AF point. `LoupeController.setExif` hands the anchor to the canvas with the EXIF.
- **Inspector**: "AF mode" (Canon) and "AF point" rows follow the EXIF rows, with percent from the top left and the camera's pixel position.
- **Checked**: `ExifCheck` with `PREVIEW_ORACLE` compares the AF point with the reference on the corpus: both Sony ARW files, the Sony DNG, the Canon EOS 7D CR2, the Canon 5D Mark III DNG and the Fujifilm X-M1 RAF all match (the Sony DNG and Canon DNG only after reading the `MakN` copy). 45 Metadata tests (built Sony, Canon, Nikon, Fujifilm, RAF, CR3 and DNG files, a fuzz pass over damaged files) and 6 `ZoomAnchor` tests pass.
- **Not checked**: no Nikon NEF and no CR3 in `TestData/`, so those two decoders are tested on built files only, from the format documentation (Nikon's offsets in particular are unverified). Fetching `Canon EOS R6 Mark III` (already in `scripts/corpus.tsv`) and a Nikon sample would close this. The live `Z` check with the pointer outside the image has not been run in the app. The Fujifilm point is read against the Exif size of the embedded JPEG (1920 × 1280 on the X-M1), as the reference does.

### V-02 · Develop the RAW on demand

**Depends on:** F-06, M-04, M-14

> As a photographer, I want R to replace the embedded preview with a real RAW development while the preview stays on screen, so that I can trust what I see at 1:1.

**Scope**
- Decode with F-06's neutral settings into a GPU texture; the badge reads "Developing", then "RAW".
- `R` toggles back to the embedded preview.
- The preview stays on screen and the RAW replaces it in place, at the same zoom position (mapping preview geometry to RAW geometry).
- Moving on cancels the decode; at most 5 full-resolution decodes are held in memory.
- The histogram (and later the overlays) switches its source label to "RAW".

**Acceptance criteria**
- [x] Decode under 1 s at 24 MP and under 2 s at 45–61 MP on the reference Mac.
- [x] At 1:1 in RAW mode, each screen pixel is one (demosaiced) sensor pixel, checked with a test chart.
- [x] Moving away mid-decode cancels it; the signposts show no wasted completion.

**Open questions**
1. Does a frame stay in RAW mode when you come back to it? *Proposed:* yes, while it is still in the memory cache.
2. Show the RAW's default crop or the full sensor area? *Proposed:* the default crop, which matches what editors show.

**Result (built)**
- **Decided**: both open questions as proposed. A photo comes back as RAW while its decode is in the cache; one that was evicted comes back as the preview and the mode lapses. The RAW keeps the decoder's default crop (the output is the full `nativeSize`; the corpus has no cropped file).
- **Lens correction is off** in RAW mode (the open point from F-06). It resamples, and 1:1 must show sensor pixels. The embedded preview has the camera's correction in it, so the two differ slightly toward the corners; the mapping between them is by fraction of the picture, which is exact at the centre.
- **`R`** (`zoom.raw`, "Show RAW" in View, Loupe only): preview → "Developing…" (the preview stays up) → RAW in place. `R` while developing cancels. `R` on a RAW goes back to the preview. A file that is not a RAW says so to VoiceOver. A RAW that cannot be developed keeps the preview and says so.
- **Imaging**: `RawDeveloper.neutralFilter` sets every detail control to 0 and lens correction off. A `.tif`/`.tiff` file is also tried with the DNG, NEF and PEF type hints (F-06's "sniff the container"); a decode smaller than the largest embedded preview counts as "only the thumbnail" and tries the next hint. `RawFrameCache` holds at most 5 developed frames (and no more than the frame budget, the newest always stays), runs one decode at a time, and drops a result that lands after a cancel. 10 new tests.
- **Canvas**: `LoupeGPU.prepare(developed:)` renders the `CIImage` straight into a private, mipmapped `bgra8Unorm` texture at its own size, encoded as Display P3 (the layer is tagged the same way). Nothing is resampled, and the nearest-neighbor sampler at 1:1 does the rest. A test renders a known pattern and reads the texels back: exact pixels, upright. `.shaderWrite` is needed on the texture or Core Image refuses it ("destination is nil").
- **Zoom**: the swap keeps the same part of the picture under the same screen pixels, so the percentage changes (a view at 100% of a 1,620 px preview becomes 27% of a 6,000 px RAW). Fit stays Fit. Moving to another photo keeps the percentage as before (M-15), it is not converted.
- **Histogram** reads a small mip level of the finished texture (no second decode) and says "RAW". The info strip says "RAW W × H px" and drops the "preview pixels" warning. A badge ("Developing…", "RAW") shows even when the info strip is off; VoiceOver hears the same words as announcements.
- **Measured** (`make perf-bench SCENARIO=develop`, release build, interval `raw-develop`: filter, render, mips, histogram): 48.8 MP DNG, 20 runs: p50 311 ms, max 377 ms. Six corpus RAWs of 17 to 48.8 MP, first run of each: p50 190 ms, max 505 ms (the 48.8 MP file, cold). The limit is 1 s at 24 MP and 2 s at 45 to 61 MP. 61 MP itself is not measured (no file).
- **Cancel**: `develop-cancel` presses `R` and moves on 30 ms later, 30 times; no `raw-wasted` mark appears. A render that has started cannot be stopped (Core Image has no cancel), so a move that comes mid-render lets that render end, and its result is dropped at once (the code checks after the render, before the mips); `raw-wasted` would show only if a result reached the cache after a cancel.
- **Memory**: 5 developed frames of 48.8 MP are about 1.3 GB beside the preview cache. The two caches each keep to the frame budget, not to one budget together; the bench footprint peaked at 2.7 GB.
- **Not checked**: `make ui-walk` (needs the Accessibility permission, this session has none); the live `R` swap by eye on a screen; a test chart on a real RAW (the exact-pixel test uses a built pattern); 61 MP.
- **Bench**: scenarios `develop` and `develop-cancel` in `PerfBench`. The bench folders sort the TIFF scans in long runs, so the scenarios step to the next RAW first.


### V-03 · RAW modes and automatic RAW at 1:1

**Depends on:** V-02

> As a photographer, I want to choose whether RAWs develop never, on demand or always, and have 1:1 develop the RAW automatically when the preview is too small, so that sharpness checks are honest without extra keys.

**Scope**
- A General setting: Never, On demand (default), Always.
- A setting "Automatic RAW at 1:1", on by default: zooming to 1:1 develops the RAW when the preview has fewer pixels than the view needs.
- `⇧R` switches the session to Always; pressing it again returns to On demand.
- In Always mode, neighbors decode in the background within the memory cap.

**Acceptance criteria**
- [x] Every "Done when" of the PRD's RAW decode option holds.
- [x] Always mode keeps up with key-repeat browsing (embedded previews show while neighbors develop).

**Open questions**
1. In Never mode, do `R` and `⇧R` still work for a single frame, or are they disabled? *Proposed:* disabled, and the menu item says why.
2. How many neighbors decode in Always mode? *Proposed:* one ahead and one behind; the 5-decode memory cap has the last word.

**Result (built)**
- **Decided**: both open questions as proposed. In Never mode `R` and `⇧R` do nothing, and their menu items are disabled with the reason in the title ("RAW decode is Never in Settings"). In Always mode one neighbor ahead (in the direction of travel) and one behind develop; the 5-decode cap has the last word.
- **Setting**: General has "RAW decode" (Never, On demand, Always; key `rawMode`, default On demand) and "Automatic RAW at 1:1" (key `rawAutoActual`, default on, disabled in Never). Changing the setting to Never at run time puts the photo back on its preview and ends the `⇧R` session.
- **Automatic RAW at 1:1**: when a RAW shows its preview and the zoom is past Fit and at 100% or more of the preview's pixels, the RAW develops if the preview's long side is shorter than the sensor's (the EXIF dimensions). An unknown sensor size counts as "shorter". A RAW sent back to the preview with `R` stays there, so the zoom does not develop it again.
- **`⇧R`** (`zoom.rawAlways`, "Always Show RAW" in View): the session is Always, and again returns to On demand. It is not saved. In Always mode `R` sends the photo on screen back to its preview and `R` again develops it.
- **Neighbors**: they start only after the photo on screen has finished (the cache runs one decode at a time) and stop when the cursor moves, so the previews never wait on them. Imaging has `RawMode` and `RawPolicy` (pure rules, 5 tests).
- **Measured** (`develop-always` on `hires-1000`, all DNG, release build): 300 held steps at 33 ms: `key-to-frame` p50 11 ms, p95 41 ms, max 71 ms, so previews keep up while neighbors develop (324 `raw-develop` marks, p50 29 ms, p95 287 ms). After a step with a pause, the RAW is on screen in p50 0.7 ms (`raw-ready`, 20 steps, none timed out): the neighbor ahead was ready. Footprint peak 3.9 GB, above the 2.7 GB seen in V-02's bench because two caches each hold their own budget; recorded, not fixed here.
- **Not checked**: `make ui-walk` (no Accessibility permission here); the live `⇧R` and 1:1 behavior by eye; Settings with VoiceOver. (VoiceOver: not checked, by decision 4 Oct 2026)
- **Bench**: scenario `develop-always` (`⇧R`, 300 held steps at 33 ms, then 20 steps with a pause; `raw-ready` is step to RAW on screen).


### V-04 · LibRaw fallback

**Progress:** closed: not needed for v1.0

**Parked after F-06:** CIRAWFilter can be made neutral on every camera it decodes, so v1.0 ships without LibRaw. Reopen if a real camera returns no image from CIRAWFilter.

**Depends on:** F-06, V-02, G-2

> As a photographer with a camera newer than my macOS, I want RAWs to develop anyway, so that a new body doesn't break my workflow.

**Scope**
- Build LibRaw for arm64 as a package dependency. Use it, without sharpening or noise reduction, when CIRAWFilter doesn't support the camera or fails, and for bodies where F-06 found CIRAWFilter can't be made neutral.
- The inspector shows which decoder was used.

**Acceptance criteria**
- [ ] A camera missing from `CIRAWFilter.supportedCameraModels` develops through LibRaw.
- [ ] A license review is done and recorded.

**Open questions**
1. Is it needed at all? *Proposed:* decide after F-06. **Decided (closed, not needed for v1.0):** F-06 made every decodable corpus RAW neutral with CIRAWFilter, and its output was never sharper than LibRaw's. V-02 and V-03 have shipped on CIRAWFilter alone and no camera has returned an empty decode. LibRaw would add a native dependency, a license duty and a second decode path for no known camera. Nothing was built.
2. LibRaw's LGPL-2.1 or CDDL-1.0 terms against the chosen app license: see G-2. **Not needed:** no LibRaw code is used, so G-2 does not depend on it.

**Reopen if** a real camera returns no image, or a wrong `nativeSize`, from CIRAWFilter. Then build the Scope above.

### V-05 · Truth badge

**Depends on:** V-02

> As a photographer, I want an always-visible badge saying whether I'm seeing a small preview, an enlarged preview, or real RAW pixels at 1:1, so that I never mistake a preview for the truth.

**Scope**
- Badge states such as "Preview 1616 px", "Preview enlarged 2.4×", "Developing", "RAW", "RAW 1:1".
- The warning style uses text and shape, not color alone.
- Shown in Loupe and on each Compare pane.

**Acceptance criteria**
- [x] Whenever the zoom needs more pixels than the preview has, the badge says so.

**Open questions**
1. Exact wording and states. *Proposed:* as above, refined while building. **Decided:** see the table below.

**Implementation notes**
- `Imaging.TruthBadge` (pure, 6 tests) turns the source (preview, developing, RAW, plain file), the zoom percent, the picture's long edge and the sensor's long edge into text plus a warning flag. `TruthBadgeView` draws it bottom right on the info plate; it replaces V-02's "Developing/RAW" badge and the info strip's size text and orange flag. It shows even when the info strip is hidden.
- `percent` is of the pixels on screen, so "enlarged" means more than 100%, also at Fit when a small preview is stretched.

| State | Text | Warning |
| --- | --- | --- |
| Preview, Fit or below 1:1 | `Preview 1616 px` | no |
| Preview, over 100% | `Preview enlarged 2.4×` | yes |
| Preview at 1:1, smaller than the sensor or sensor unknown | `Preview 1:1, not sensor pixels` | yes |
| RAW decode running | `Developing` | yes |
| Developed RAW | `RAW`, `RAW 1:1`, `RAW enlarged 2×` | no |
| JPEG or other file | `Full file`, `1:1`, `Enlarged 2×` | only when enlarged |

- A warning has a triangle icon and words; a plain state has a seal icon. VoiceOver reads "warning, …" before the text, and the info strip's spoken label includes the badge.
- **Compare:** V-08 does not exist yet. `TruthBadgeView` takes a `TruthBadge` value, so each pane can own one.
- **Not checked:** the badge by eye in the running app; VoiceOver; `make ui-walk` (no Accessibility permission here). (VoiceOver: not checked, by decision 4 Oct 2026)

### V-06 · Focus peaking

**Depends on:** M-15

> As a photographer, I want F to paint in-focus edges in a color I choose, so that I see at once whether the subject is sharp.

**Scope**
- A Metal compute pass: luma, edge magnitude, threshold, then a colored overlay composited over the image.
- `F` tap toggles, holding it is momentary; `⇧F` switches between Edges and Fine detail.
- At Fit, compute on source pixels and reduce the result to display size, so small in-focus areas aren't lost to downsampling; at 1:1, work on source pixels directly.
- Analysis settings: color and sensitivity.
- Works on the preview or the RAW, with the source labeled.

**Acceptance criteria**
- [ ] Toggles within one display frame on a 24 MP image (Metal frame capture).
- [ ] Works in Loupe, in Compare (V-08) and at 1:1.
- [ ] On a focus-bracket test series, peaking density ranks the frames in the expected order.

**Open questions**
1. The algorithms for the two modes. **Decided** as proposed, with one change (see below): Edges is a gradient magnitude (Sobel) on lightly smoothed luma; Fine detail is a high-pass (Laplacian) at full resolution with a lower threshold. Tune them against FastRawViewer.
2. Default color and sensitivity. **Decided** as proposed: a saturated color that rarely occurs in photos (magenta), medium sensitivity.

**Built (decisions and results)**
- `Canvas`: `PeakingStyle` (mode, color, sensitivity) and `PeakingThreshold` (pure, tested) turn the slider into a luma step: 0.30 at Strict to 0.02 at Loose on a geometric scale; Fine detail uses 0.6 of that. Default is magenta at 0.5 (a step of about 0.08, i.e. 20 of 255 levels). Tuned by eye on one ISO 6400 Sony ARW (preview and RAW, rendered offscreen): Edges at 0.5 outlines the food, plate rim and plant and leaves a little speckle in dark shadow; at 0.2 it marks almost nothing.
- Compute (`PeakingGPU`): one pass writes an 8-bit edge strength for every source pixel (luma with the histogram's Rec. 709 weights on encoded values; the byte is the square root of a luma step, where a clean step of d reads d in Edges). **Edges** is Sobel on luma that a 3x3 binomial smoothed first, which is the "lightly smoothed" of the proposal. **Fine detail** is an 8-neighbor Laplacian of the same smoothed luma, scaled so that the same amount of sensor noise passes in both modes at one slider position (a Laplacian is about 3 times as noisy as the Sobel for the same response to an edge). Both modes use one threshold scale; Fine detail is not "more sensitive" (the proposal said lower threshold; that lit a whole ISO 6400 frame). Each 16x16 group loads its luma once into threadgroup memory.
- **First version was wrong, and the first screenshot showed it:** the pyramid kept the maximum over the pixels under a screen pixel, and Fine detail used an unsmoothed Laplacian. At Fit, 36 or more source pixels sit under one screen pixel, so one noisy pixel in them was enough, and an ISO 6400 photo turned magenta from edge to edge, in the preview and worse in the RAW. Now the pyramid above level 0 holds a *count* of source pixels that passed the threshold (up to 255), and a zoomed-out screen pixel is painted only when at least max(3, 1/10 of the block) of them passed. A real edge or small sharp patch crossing the block clears that; isolated noise does not. The counts depend on the threshold, so a change of sensitivity rebuilds the counts (levels 1 and up, a fraction of a millisecond), not the strength map. Zoomed in, and zoomed out by less than 2x, the screen pixel still reads the source pixel strengths (largest of 9 taps).
- The overlay is a second draw of the picture's quad. It works in stored-image space, so orientation needs nothing extra.
- The analysis is encoded in the same command buffer as the frame, before the render pass: a toggle is one frame. The mask texture is reused when the next picture has the same size, and dropped when peaking is off.
- Commands: `overlay.peaking` (`F`, tap toggles, hold shows while held, same router as `Z`) and `overlay.peakingMode` (`⇧F`). `⇧F` also turns the overlay on if it is off, so the change is visible. Loupe only until V-08 gives Compare its keys. New cheat-sheet group "Overlays" (V-07 will use it).
- On or off is not remembered across launches; mode, color and sensitivity are (Settings → Analysis, new pane; V-07's thresholds belong there too).
- The label "Peaking: Edges · Preview" (or RAW, or File for a JPEG) sits bottom left, with an icon and words. VoiceOver reads "Focus peaking, Edges, on the preview" and each toggle is announced. When `R` swaps the preview for the RAW, the analysis runs again on the RAW and the label changes.
- A thumbnail stand-in gets no overlay (it is not the picture); the real frame does.
- Signpost `peaking`: command to presented frame. Bench scenarios `peaking` (toggles while browsing, then key-repeat browsing with the overlay on), `peaking-still` (100 toggles on one photo) and `peaking-view` (overlay held on for a screenshot).

**Checked**
- Unit tests: `Canvas` 47 (new: threshold mapping, flat picture marks nothing, a clean step is marked at the edge only, both modes, density falls with more blur in both modes, density rises with sensitivity, a small area survives the pyramid, odd sizes, overlay rendered offscreen at 1:1, zoomed in 4x and zoomed out 8x, no marks on a picture without edges), `Commands` 51 (new: `F` tap and hold, `⇧F`, `⌘F` still searches, not in Grid). Release build clean, arm64.
- GPU time of the analysis for 24 MP: 2.2 ms steady (3.5 to 4 ms before the threadgroup tile; the smoothing added 0.3 ms). The toggle numbers below were measured with the first version, before smoothing and counts; the compute is 0.3 ms longer now, measured with the command buffer's GPU timestamps.
- `make perf-bench SCENARIO=peaking-still` (24 MP, 100 toggles): the first 45 toggles on took 3.0 to 5.0 ms (p50 about 4.2) and off about 1.0 ms. Then a 156 ms stall, and every later toggle ran about 2.5x slower (on 6 to 12 ms, off 2 ms). The same step happened at the same time in two runs. The `overlays` scenario (no GPU work) did not show it. Cause not found; it looks like a GPU or power state change. So: well inside one frame at 120 Hz before the step, inside one 60 Hz frame after it.
- **Criterion "peaking density ranks a focus bracket":** only shown on synthetic blur series (`peakingDensity` is public for a later tool). No real bracket is in `TestData/`.
- **Not checked:** a Metal frame capture; the overlay in the live window (this session captures a black screen; the offscreen renders use the same shaders), so the look in the window is judged only from offscreen renders of one photo; the thresholds are untuned against other photos or FastRawViewer, and only one high-ISO frame was tried; `F` held and `⇧F` in the live app; VoiceOver; Compare (V-08 does not exist; the pass lives in `LoupeView`, which Compare can reuse); `make ui-walk`.

### V-07 · Highlight and shadow clipping

**Depends on:** M-17

> As a photographer, I want H and S to mark blown highlights and blocked shadows at thresholds I set, with the clipped percentage, so that exposure calls are objective.

**Scope**
- A Metal shader compares pixel levels with the thresholds (defaults 98% and 2%, in 1% steps).
- `H` and `S` tap toggles; holding them is momentary.
- `⌥H` opens a popover with a highlight % field and a shadow % field, operable by keyboard; the values persist.
- A readout of the percentage of the frame clipped at each end.
- The source (Preview or RAW) is labeled on screen.

**Acceptance criteria**
- [x] The readout equals an independent pixel count on synthetic test images.
- [x] Toggles within one frame at 24 MP. (Measured by bench, not a Metal frame capture.)
- [ ] Thresholds survive a relaunch. (Stored as user defaults; relaunch not run.)

**Open questions**
1. What counts as clipped: any channel past the threshold, all channels, or luminance? **Decided** as proposed: any channel for highlights, all channels for shadows. Not yet compared with the reference tools.
2. Overlay colors. **Decided** as proposed: red for highlights, blue for shadows, with a stripes option (the two kinds slant in opposite directions, so color is not the only sign).
3. A percentage of the whole frame or of the visible part when zoomed? **Decided** as proposed: the whole frame, counted on source pixels.

**Built (decisions and results)**
- `Canvas`: `ClippingThresholds` (whole percents, highlight 50...100 and shadow 0...50 so they cannot cross; defaults 98 and 2), `ClippingMarks`, `ClippingStyle`, `ClippingStats` (counts, percents, text such as "0.4%", "12%", "<0.1%"). Thresholds are compared as 8-bit values: 98% is a channel of 250 or more (249.9 rounded up), 2% is 5 or less (5.1 rounded down). The shader compares half a level inside the cut, so an 8-bit and a 16-bit float texture agree.
- `ClippingGPU`: one compute pass writes a two-channel map (red 1 = highlight, green 1 = shadow) for every source pixel and counts both kinds (SIMD sum, then threadgroup atomic, then one global atomic per group). A second pass builds levels with the *maximum* of each block: unlike peaking, one clipped pixel is what the photographer wants to see, so a small blown spot survives zooming out. The overlay is a third draw of the quad, in the same command buffer as the frame, so a toggle is one frame. The map does not depend on which of H and S is on, so switching them needs no new analysis; only new thresholds or a new picture do.
- The count comes back through the command buffer's completion handler and is kept only if the mask is still current (no stale numbers after a fast move). A thumbnail stand-in gets no overlay and no readout.
- Commands: `overlay.highlights` (`H`) and `overlay.shadows` (`S`), both tap toggles and show only while held; `overlay.clippingThresholds` (`⌥H`). Loupe only, as for peaking. Neither is on in Grid. On or off is not remembered across launches; thresholds and stripes are.
- Readout bottom left, one row per overlay that is on ("Highlights 0.4%", "Shadows 12%") and the source (Preview, RAW or File) under it, above the peaking label when both show. Icon and words. VoiceOver reads "Clipping, Highlights 0.4%, on the preview"; each toggle is announced with the number.
- `⌥H` popover: two whole-percent fields (typing, ↑ and ↓ by 1, a stepper), a stripes toggle, Defaults, Done (Return) and Esc to close. Focus starts in the highlight field. The same values are in Settings → Analysis.
- Signpost `clipping` (command to presented frame). Bench scenarios `clipping` and `clipping-still`.

**Checked**
- Unit tests: `Canvas` 61 (new 14: default and extreme thresholds, range and no crossing, percent text, **readout equals an independent per-pixel count** on random images at four odd sizes and four threshold pairs, any-channel and all-channel rules, flat gray and all-white frames, overlay rendered offscreen at 1:1, each mark alone, a one-pixel blown spot kept at 8x zoomed out, stripes leave gaps), `Commands` 52 (new: H and S tap and hold, `⌥H`, none in Grid). Release build clean, arm64.
- `make perf-bench SCENARIO=clipping-still` (24 MP, 100 toggles): on p50 8.5 ms, p95 32.6 ms; off p50 8.3 ms. The same run of `peaking-still` gives 11.5 ms on and 8.1 ms off, so on this machine a toggle costs about one display frame, and the 8 ms floor is the display, not the analysis. The p95 has the same slow tail as V-06 (the step after about 45 toggles).
- **Not checked:** a Metal frame capture; the overlay in the live window (this session captures a black screen; the offscreen renders use the same shaders); that the thresholds survive a relaunch (they are plain user defaults read when the overlay is built, but I did not quit and restart the app); the `⌥H` popover with the keyboard and VoiceOver in the live app; the readout against FastRawViewer or another reference tool on real photos (the 20-image trust check in the PRD is still open); `make ui-walk`.

### V-08 · Compare: layout and culling

**Depends on:** M-13, M-19

> As a photographer, I want two similar frames side by side, rating whichever side is active and stepping through candidates, so that I can settle doubts between near-duplicates.

**Scope**
- `C` enters Compare: two selected photos compare those two; one selected (or none) compares the active photo with the next; from Loupe, the current photo with the next.
- The left pane is the select, the right pane the candidate; a ring marks the active side, which receives every cull key (including the `⇧` variants).
- `←` / `→` step the active side; `⇥` switches the active side (here it doesn't hide panels); `↓` swaps select and candidate; `↑` advances to the next pair; `⇧X` rejects the active side and advances.
- `E` opens the active photo in Loupe; `G` or `Esc` goes to Grid.
- Each pane has its own truth badge and info.

**Acceptance criteria**
- [ ] Every Compare key in the PRD works, by keyboard alone.
- [ ] Both sides can be rated separately, and their sidecars are correct.

**Open questions**
1. `↑` "advance both to the next pair": does the candidate become the new select and the next frame the new candidate (the keeper stays in play), or do both sides jump to two new frames? *Proposed:* the candidate becomes the select and the next frame becomes the candidate, which suits "winner stays" culling.
2. After `⇧X`, does the rejected side show the next frame while the other side stays? *Proposed:* yes.
3. Stepping the active side onto the photo shown on the other side? *Proposed:* skip over it.
4. Auto-advance (V-11) in Compare? *Proposed:* behaves like `⇧`: the active side moves on.

**Decisions** (V-08)
- Questions 1 to 4 **decided** as proposed. `↑`: the candidate becomes the select and the next frame the candidate; at the end of the folder it does nothing and says "Last pair". `⇧X` and every `⇧` cull key act on the active side, then that side moves to the next frame (the destination is chosen before the decision, so hiding rejects does not lose it). A side never steps onto the other side's photo.
- Entry: exactly two selected photos in Grid compare those two (the later one starts active if it was the active photo); any other selection, or Loupe, compares the active photo with the next; on the last photo the candidate is the previous one. Fewer than two photos: no Compare, and VoiceOver says why.
- The folder's current photo is always the active side's photo, so undo, the inspector, `E` and `G` need no Compare code. Undo puts the restored photo on its own side, or on the active side.
- `⇥` is Compare's switch key. The bare `⇥` became its own command `view.chromeTab` (Grid and Loupe only); `⌥⌘T` hides the toolbar in every mode. The old test that said `⇥` hides the toolbar everywhere now says so for Grid and Loupe.
- Logic is `ComparePair` in `Library` (21 tests). `CompareController` loads both panes through Loupe's frame pipeline, so a photo is decoded and cached once. The toolbar picker has a third segment. The cheat sheet has a Compare group.
- A click on a pane makes it the active side (same as `⇥`); a click on the active pane does nothing, and dragging a zoomed pane still pans. Checked by unit test only, not by hand in the app.
- Each pane has its own truth badge, decision, name, zoom and (when info is at EXIF level) a short EXIF line. `I` still sets the info level for both; it is Loupe-only for now.

**Checked** (V-08)
- Unit tests: `Library` 116 (new 21: entry rules, stepping and skipping, ends, swap, advance, hidden photos), `Commands` 53 (Compare keys by mode, `⇥` per mode). Release build clean, arm64.
- `make perf-bench SCENARIO=compare FOLDER=TestData/bench/24mp-1000`: 11 checks pass in the real app (enter from Loupe and from a two-photo selection, skip, switch, swap, rate the active side only, `⇧`-reject advances that side, `↑`, to Loupe on the active photo, to Grid). `key-to-frame` over 505 Compare steps: p50 41 ms, p95 54 ms (many of them cold swaps and advances).
- **Not checked:** the sidecars of both sides on disk (the bench removes its clone; the sidecar writes ran and `cull-feedback` was logged); `make ui-walk-compare` (new, key events only: the terminal has no Accessibility permission here, so it did not run); how the screen looks (ring, titles, badges), no usable screenshot was taken; VoiceOver; pointer clicks on a pane (keyboard only for now); the thumbnail stand-in while a pane loads (Loupe has it, Compare does not); `R`, `Z`, `F`, `H`, `S` in Compare (V-09).

### V-09 · Compare: linked zoom and EXIF differences

**Progress:** screen not looked at, pointer drags unchecked

**Depends on:** V-08, M-15, M-16

> As a photographer, I want both frames zoomed to 1:1 at the same spot and moving together, with differing settings highlighted, so that I compare like with like.

**Scope**
- `Z` zooms both sides to 1:1 at the same relative point; while linked, pan and zoom move both; `⇧Z` links and unlinks.
- Overlays (`F`, `H`, `S`) apply to both panes.
- Differing EXIF values (shutter, aperture, ISO, focal length and so on) are highlighted in the info strip.

**Acceptance criteria**
- [ ] Both sides show the same relative point at 1:1 and move together.
- [ ] Unlinked, each side pans on its own.

**Open questions**
1. Relinking after panning separately: snap together or keep the offset? *Proposed:* keep the offset, which lets you line up slightly shifted handheld frames.
2. Does `R` develop only the active side? *Proposed:* both, since comparing sharpness is the point.

**Decisions** (V-09)
- Questions 1 and 2 **decided** as proposed. Relinking keeps the offset the separate panning left (`ViewLink` in `Canvas`, 6 tests); if the zooms differ, or either side is at Fit, no offset is kept and the other side takes the active side's zoom. `R` develops both RAW panes, one after the other (the RAW cache decodes one at a time), active side first; a second `R` returns both to the previews.
- Linked from the start; `⇧Z` (`zoom.link`, Compare only) toggles it for the session. Zoom, steps, `Z`, `⌘1`, `⌘0` and the pan keys act on the active pane and the other follows; a scroll, pinch or drag on either pane leads too. Unlinked, they act on the active pane only. Zoom is the same scale on both panes (1:1 is 1:1 for each), the spot the same relative point.
- The panes now follow Loupe's sticky-zoom setting (V-08 turned it off), so stepping a side keeps the zoom and the spot.
- `F`, `⇧F`, `H`, `S`, `⌥H` and `I` work in Compare. The overlays paint on both panes; each pane has its own peaking label and clipping readout (its own numbers). The popover is anchored between the panes.
- EXIF: each pane's strip shows focal length, aperture, shutter and ISO, plus any other setting (exposure compensation, white balance, metering, flash, lens, camera) that differs. A differing value is named, bold, underlined and in the warning tint. Time, size and place are never compared. Nothing is marked until both panes have their EXIF. Logic is `ExifInfo.compareFields(against:)` in `Metadata` (6 tests).
- The pane title no longer says "Active": the ring shows it, and VoiceOver still hears "Active" as the pane's value.
- Not done in Compare: `⇧R` (always develop), and the automatic RAW develop at 1:1 (V-03). Each pane's RAW state resets when its photo changes.
- **Changed later (Compare = RAW):** Compare shows the developed RAW and nothing else. Each RAW pane develops by itself as soon as its preview is up (active side first, one decode at a time, `FrameLoader.compareKey`), and a RAW+JPEG pair shows the RAW file, not the camera JPEG. `R` in Compare only says so. A RAW that cannot be developed, or RAW decode off in Settings, keeps the preview and its truth badge says so.

**Checked** (V-09)
- Unit tests: `Canvas` 67, `Metadata` 51, `Commands` 54 (new: Compare takes the zoom, pan, RAW and overlay keys; `⇧Z` is Compare's alone). Release build clean, arm64.
- `make perf-bench SCENARIO=compare-link FOLDER=TestData/bench/24mp-1000`: 14 checks pass in the real app (`Z` puts both at 1:1 at the same relative point; linked pan and zoom move both; unlinked pans alone; relinking keeps the offset; the candidate leads as well as the select; peaking and clipping on both and off). On `raw-mix`, `R` develops both panes in 0.4 s and goes back; its pan and same-point checks fail there only because its previews are smaller than the view and come from different cameras.
- **Not checked:** how the screen looks (highlighted values, labels, the popover anchor); VoiceOver; pointer drags and pinch on a pane (the code path is the one that calls `onViewChange`, as the keys do); two photos of different pixel sizes at once with one side developed (their scales differ, so the link then shows different magnifications); `make ui-walk-compare`. (VoiceOver: not checked, by decision 4 Oct 2026)

### V-10 · RAW+JPEG pairs

**Progress:** , needs visual check (pairs shown in a live window, Lightroom reading the rating)

**Depends on:** M-08, M-21

> As a photographer who shoots RAW+JPEG, I want each pair to appear once and take one decision, so that I don't see every frame twice.

**Scope**
- A RAW and a JPEG with the same base name (any case) in the same folder become one frame with a "RAW+JPEG" badge.
- The decision is written for the pair (rules below).
- Reveal, Edit and Extract follow the pair rules decided below.

**Acceptance criteria**
- [ ] A RAW+JPEG folder shows N frames, not 2N.
- [ ] A pair's rating shows up in Lightroom, following the sidecar rule we choose.

**Open questions**
1. Sidecars: with `name.xmp` naming both files share one sidecar name; with `name.ext.xmp` there are two. *Proposed:* write the RAW's sidecar, and with `name.ext.xmp` write the JPEG's as well.
2. Which image to show: the RAW's embedded preview or the camera JPEG, which is often full-size and better, giving a faster 1:1 check? *Proposed:* the camera JPEG, with the truth badge saying so.
3. RAW+HEIC pairs as well? *Proposed:* yes, same rule.
4. A setting to switch pairing off? *Proposed:* yes, in General.
5. Hand-off. *Proposed:* Reveal selects both files, Edit sends the RAW, Extract uses the RAW.

**Status:** built, needs visual check

**Decisions**
- Q1 to Q5 accepted. A frame is the RAW's `Photo`; the JPEG or HEIC hangs off it as `Photo.companion`, so the frame's URL, sidecar, selection and undo stay the RAW's. `RawJpegPairing` (Library) merges a pair in the scan: one RAW and one JPEG or HEIC with the same base name in any case. It does not pair two RAWs with one name, a TIFF, or a JPEG beside a HEIC (the JPEG wins and the HEIC stays its own frame).
- Sidecars: the decision always goes to the RAW's sidecar. With `name.ext.xmp` naming the JPEG's `name.jpg.xmp` gets the same write, and undo to "nothing" removes both sidecars we made. With `name.xmp` naming the two files share the RAW's sidecar.
- Display: Loupe, Compare and Grid show the camera JPEG (`shownURL`). Because the pixels are then not a RAW's, `R` does not develop a pair, and the truth badge says "Camera JPEG" (new `TruthBadge.Source.cameraJPEG`). To see the RAW's own pixels, switch pairing off.
- A "RAW+JPEG" mark in Loupe's info strip and the inspector, an "R+J" chip in Grid, and "RAW and JPEG" in the VoiceOver labels.
- Reveal selects both files (`FolderModel.revealURLs`). Edit (V-12) and Extract (V-13) will take the frame's own URL, the RAW.
- Settings → General: "Show a RAW and its JPEG as one photo" (on by default). Changing it flushes pending writes and reads the open folder again.
- Outside changes: a JPEG that disappears leaves the RAW alone as its frame; the JPEG of a pair never counts as a new file.

**Checked**
- Unit tests: `Library` 129 (new: pair rules and case, HEIC, JPEG over HEIC, unclear cases, pairing off, `name.xmp` and `name.ext.xmp` writes, undo removing both, Reveal list, JPEG vanishing), `Imaging` 58 (new: Camera JPEG badge). Release build clean, arm64.
- **Not checked:** a pair in a live window (Grid chip, Loupe mark, which image shows); VoiceOver wording; the rating in Lightroom Classic (needs you, G-10); a real RAW+JPEG shoot; the Settings toggle reloading the open folder; `ui-walk`. (VoiceOver: not checked, by decision 4 Oct 2026)

### V-11 · Auto-advance

**Depends on:** M-06

> As a photographer, I want an option that advances after every rating, so that I don't have to hold ⇧.

**Scope**
- A General setting and the `A` toggle, off by default.
- An indicator in the info strip or toolbar while it's on.
- Applies to rating, label and reject keys.

**Acceptance criteria**
- [x] `A` toggles it, its state is always visible, and it persists.

**Open questions**
1. With auto-advance on, what does `⇧` do? *Proposed:* the opposite: apply without advancing.

**Decisions** (V-11)
- Question 1 **decided** as proposed. The cull handler in `AppModel` computes `advance = autoAdvance != (⇧ held)`, so one rule covers Grid, Loupe and Compare. In Compare the active side moves on (V-08/Q4).
- `A` is the command `cull.autoAdvance` (Photo menu, toggle, a physical key, every mode). It is not a `⇧` twin command. VoiceOver says "Auto-advance on" or "Auto-advance off".
- State: `AppModel.autoAdvance`, stored in the `autoAdvance` default (off at first launch). Settings → General has the same switch; the model follows changes made there.
- Indicator: an "Auto-advance" plate at the bottom right of the picture, under the truth badge (V-05), in Loupe and in each Compare pane; the truth badge moves up to make room. In Grid, which has no truth badge, the plate sits bottom right on the info strip row. It is in the window, not the toolbar, so it stays visible when `⇥` hides the toolbar. Icon and text, with a VoiceOver label that also says what `⇧` does.
- Applies to rating, label and reject keys, and to the `[` and `]` rating steps, as `⇧` does today.

**Checked**
- Unit tests: `Commands` (new: `A` toggles in Grid, Loupe and Compare; `⇧A` is no twin). Release build clean, arm64.
- **Not checked:** the toggle and the plate in a live window; Settings switch and `A` staying in step; VoiceOver wording; `⇧` inversion in Grid, Loupe and Compare by hand; `ui-walk`. (VoiceOver: not checked, by decision 4 Oct 2026)

### V-12 · External editors

**Progress:** , needs a live check (ART first; RawTherapee and Lightroom Classic untested)

**Depends on:** M-19, M-22

> As a photographer, I want ⌘E to open my selection in Lightroom Classic, RawTherapee or ART, so that the keepers flow straight into editing.

**Scope**
- Settings → Editors: Lightroom Classic, RawTherapee and ART preconfigured; any other app can be added; one is the default.
- `⌘E` opens the selection in the default editor; `⌥⌘E` picks another (an "Edit In" submenu and a keyboard chooser).
- Installed apps are detected; items for missing apps are disabled.
- All files open in one call (`NSWorkspace.open(_:withApplicationAt:configuration:)`).
- Pending sidecar writes are flushed first, so the editor reads the newest values.
- Spike Lightroom Classic's behavior: if it only launches or shows an Import dialog, label the command "Open with" and explain.

**Acceptance criteria**
- [ ] 100 files open in one call.
- [ ] Menu items for missing editors are disabled, not hidden.

**Open questions**
1. Do RawTherapee and ART do something useful with 100 files at once? *Proposed:* test it in the spike; if an editor only takes one file, send the active photo and say so.

**Decisions and checks (built for ART first)**
- `⌘E` opens the selection (or the active photo) in the default editor; `⌥⌘E` opens a keyboard chooser (`↑` `↓` `⏎`, or `1` to `9`, `Esc`). The Photo menu has an "Edit In" submenu. Missing apps are listed and disabled, never hidden.
- The editor list is `EditorList` in `Library` (tested); `EditorStore` in the app finds apps by bundle ID, then by the preset's usual path, and saves the list as JSON in user defaults. Settings → Editors sets the default and adds or removes other apps. With no chosen default, the first installed editor is used.
- Pending sidecar writes are flushed before the call (`FolderModel.flushSidecarWrites`). All files go in one `NSWorkspace.open(_:withApplicationAt:configuration:)` call. A RAW+JPEG pair opens its RAW.
- Q1 (many files), spike with ART: through `NSWorkspace.open` ART gets `file://` URIs and reads them as a relative folder (`/file:/Users/.../ZV1%20Photos`), so nothing opens. ART and RawTherapee (both GTK) therefore start with the app's own executable and the plain file paths as arguments (`ExternalEditor.Launch.arguments`); other editors use `NSWorkspace.open` in one call. Checked by hand with ART: the file browser opens on the folder and all files go to its Queue. ART does not forward to a running instance, so a second ⌘E opens a second ART. **Not checked:** the same from Oxys itself; 100 files by this route; RawTherapee in the Oxys window (see next point); Lightroom Classic (Settings says it may only start or show Import).
- RawTherapee aborted at start (GTK icon assertion) when started directly, because its GTK paths live in the bundle's `LSEnvironment`, which only Launch Services applies. `EditorStore` now merges `LSEnvironment` into the child's environment. Checked from a script: it stays running after 10 s (the crash came within 1 s). **Not checked:** that its window shows the files.
- ART reads `.arp` files, not XMP. Oxys sidecars carry ratings for other apps, so ART shows the files but not Oxys ratings.
- Unit tests: `EditorList` (presets, default fallback, add, remove, JSON), key table entries for `⌘E` and `⌥⌘E`.

### V-13 · Extract embedded JPEGs

**Progress:** , needs a live check (the ⇧⌘E panel and plate not clicked through; cold-cache time over the limit)

*V-21 adds developed JPEG and HEIC to the same ⇧⌘E panel and shares this story's write, summary and job code.*

**Depends on:** M-02, M-19

> As a photographer, I want ⇧⌘E to save each selected RAW's largest embedded JPEG to a folder, so that I can share previews without converting anything.

**Scope**
- Choose a destination folder; a background job with progress and cancel, never modal.
- Copy each file's largest embedded JPEG byte-for-byte as `name.jpg`.
- A summary lists files with no embedded JPEG, and any failures.

**Acceptance criteria**
- [ ] The image data is identical to the embedded stream (a reference extractor as the oracle).
- [ ] 500 files finish within 20% of the time Finder takes to copy the same number of bytes.
- [ ] Cancel stops promptly and leaves no partial file.

**Open questions**
1. The PRD asks for both "byte for byte" and "keep its EXIF", but embedded JPEGs often carry no EXIF or orientation. Copy them bare, or add the RAW's EXIF (which is no longer byte-for-byte)? *Proposed:* add the RAW's EXIF and orientation when the preview has none, leaving the image data untouched, since a sideways JPEG without a date is of little use; offer "exact bytes" as an option.
2. Name collisions (an existing `name.jpg`, the camera JPEG of a pair, two cameras with the same file numbers)? *Proposed:* never overwrite; add a suffix (`name-1.jpg`) and list renamed files in the summary.
3. JPEG and HEIC originals in the selection? *Proposed:* skip them and list them in the summary.

**Decisions and checks**
- `⇧⌘E` asks for a folder (the panel remembers the last one), then `ExtractJob` runs `EmbeddedJPEGExtractor.run` (in `Library`, tested) on a utility-priority task. A plate at the bottom left shows progress with Cancel, then the summary. It is not modal. `⌘.` (`file.extractCancel`) cancels a running job or closes the summary. Esc is not used, because the key router needs it.
- Q1 **Decided, widened by you ("persist everything"):** the JPEG keeps all the RAW's metadata, and exact bytes is a Settings option. In the default mode:
  - **Exif:** `ExifTransplant` (in `Metadata`, tested) copies the RAW's descriptive IFD0 tags, the whole Exif IFD, the GPS and interoperability IFDs and the maker note, as bytes in the RAW's byte order. It replaces the preview's own Exif; the preview's orientation wins, and the pixel size is the preview's. Tags that describe the RAW (size, strips, compression, CFA, DNG tags) and the thumbnail IFD are left out. Sony and Canon maker notes (and any brand whose IFD starts the note and whose offsets count from the TIFF header) are moved by the distance they move, with Canon's footer fixed; Nikon type 3 and Fujifilm notes carry their own base. A note that does not fit is left out and the file is listed. IFD0 gets `YCbCrPositioning` when missing, because a JPEG needs it. If the segment is over 64 KB the note, then the user comment, are dropped.
  - **Sources:** TIFF-based RAWs (ARW, CR2, NEF, DNG, ORF-like TIFFs, PEF) and CR3 (`CMT1` to `CMT4`). RAF and anything else keep the preview's own Exif; if it has none, a few fields (make, model, orientation, date) are added.
  - **XMP:** the Oxys sidecar's packet (rating, label), else a DNG's own XMP (tag 0x02BC), in an XMP APP1 segment; a preview's own XMP is kept. A packet over 64 KB is skipped.
  - **File attributes** (both modes): extended attributes by `copyfile(COPYFILE_XATTR)`, then permissions, creation date and modification date. Owner and file flags are not copied. A failure is listed in the summary.
  - Exact bytes (the `extractExactBytes` default, no switch since the Settings change): the embedded stream, nothing added.
- **Compared with a reference reader** (`-a -G1` tag lists of the RAW and the JPEG): a Sony ARW, a Canon CR2 and a DJI DNG lose only structural tags (size, strips, compression, preview offsets), Sony's SR2 private blocks and the DNG-specific tags. The Canon note has no footer warning. DJI's debug blocks sit in DNG private data and are not copied; its XMP is. `JPEGSegments` (in `Containers`, tested) does the segment rewriting; the scan data is untouched.
- **Not checked:** a CR3 file (the corpus has none; the code follows the box layout `MakerNoteReader` reads), Nikon, Fujifilm and other brands' notes, GPS in a file that has it (the Canon file had only the version), a preview with an Exif without orientation, and every Finder-visible attribute except provenance (tested with a made-up attribute).
- The date used in the RAF/other fallback comes from ImageIO; TIFF-based files read it in memory (`CaptureTime.dateTimeOriginalString`).
- Q2 **Decided as proposed:** never overwrite. The file is written to a hidden temp file in the folder, then renamed with `RENAME_EXCL`; a taken name gets `-1`, `-2`. Renamed files are listed.
- Q3 **Decided as proposed:** JPEG, HEIC and TIFF originals are skipped and listed ("Not a RAW file").
- RAW+JPEG pairs extract from the RAW (the frame's own URL). Files with no JPEG and read failures are listed, never skipped quietly.
- Cancel is checked between files, and each file is written whole, so there is never a partial `.jpg` (test). A kill leaves at most a hidden `.oxys-partial` file.
- Signpost: `extract-file` per file.
- **Byte identity:** `make extract-bench EXTRA=--verify` with the reference extractor in `PREVIEW_ORACLE`: 10 of 10 DNG files from `hires-1000` identical in exact mode. Not run on other formats here.
- **Speed with all metadata**, after the job was split over up to 4 threads (files with the same name stem stay in one thread, so `-1`, `-2` do not depend on timing): 500 files, default mode, 0.10–0.16 s against 0.21 s for `cp -R` of the same bytes (ratio 0.46–0.79); exact bytes 0.09 s. Before the threads, default mode was 2.0 times the copy.
- **Speed**, one thread, exact bytes, before attributes were copied: 500 files of `hires-1000` (98 MB DNG, 334 MB of JPEGs), exact bytes, against `cp -R` of the same output: ratio 1.04 and 1.07 with warm caches. The first run after a cold cache was 1.26 and 1.72, over the 20% limit: `cp` reads data that was just written, while extraction reads the RAWs from disk. With EXIF added it is 1.07 warm. The criterion is **met warm, not met cold**; a Finder copy of a cold source would also read from disk, so a fair cold check is still to do on a real card.
- Unit tests: `ExifSegment` (round trip through `JPEGHeader`, JFIF placement, limits), `CaptureTime.dateTimeOriginalString`, the extractor (exact bytes, added Exif, own Exif kept, name collisions, summary lists, cancel), key table entries.
- Docs: guide pages `filtering.md`, `shortcuts.md`, `settings.md`, `troubleshooting.md` updated (and V-12's editors, which the guide lacked).

### V-14 · Key remapping and presets

**Progress:** in two commits (4 Oct 2026; remapping, then the Photo Mechanic key set; no FastRawViewer preset by your decision; the live checks are yours and not yet reported)

**Depends on:** M-22, M-23

> As a photographer coming from another tool, I want to remap any key or pick a Photo Mechanic preset, so that my muscle memory still works.

**Scope**
- Settings → Keys: a searchable command list; record a shortcut by pressing it; clear; reset.
- Conflict detection across modes that overlap, with an offer to reassign.
- Presets as data files: Default (Lightroom-style) and Photo Mechanic. The FastRawViewer preset was dropped (see the status).
- Menus and the cheat sheet update immediately.
- Purple can be given a key.

**Acceptance criteria**
- [ ] Remapping needs no code change; switching presets changes the menu shortcuts live.
- [ ] Every conflict is reported before it is saved.

**Status:** built, in two commits (the live checks are yours). It moved to v1.x as B-19 on 4 Oct 2026, and you asked to build it the same day, in **two commits**. **Part 1 (remapping) and part 2 (the Photo Mechanic key set) are built.** You approved the key table on 4 Oct 2026 (`docs/keymap-presets.md`, decisions D1 to D7 as proposed). **Decided by you (4 Oct 2026):** no FastRawViewer preset. The Default keys already match FastRawViewer for the cull loop (ratings, labels, `X`, `Z`, `G`, 1:1, Fit), so a preset adds little; and one third-party name is less to explain than two. The review page keeps no FastRawViewer table. The preset file format and the loader came with part 1.

**Open questions**
1. The Photo Mechanic preset needs research: its default keys for each of our commands. *Proposed:* I compile the table from its documentation for you to review before we build. **Decided** as proposed. The table is in `docs/keymap-presets.md` with a source for each row, "not in that app" where it fits, and "not verified" where I cannot confirm. You reviewed that file before the data file was written.
2. Import and export keymap files? **Decided** as proposed: yes, the same JSON file.
3. Can `Esc` be recorded? *Proposed:* **Decided** as proposed. A bare `Esc` stops recording, so it cannot be a new key. `⌫` can. To take `Esc` away from a command (it is on Show Grid and Cancel Selection), use Remove Key.
4. A key that another command has in the same modes: *Proposed:* **Decided** as proposed. Oxys reports it before it saves. Reassign writes both commands, so the file says what happened. A clash with the `⇧` twin of a cull key is not offered: the twin comes from that command's own key, so the user changes that key first.
5. Reserved keys. *Proposed:* **Decided** as proposed: `⌘Q`, `⌘W`, `⌘H`, `⌥⌘H`, `⌘M`, `⌘,`, `⇧⌘/`, ``⌘` ``, and `Space` for a command that works in Loupe (holding it pans).
6. Save and reload. *Proposed:* **Decided** as proposed. Every edit writes the file at once (no Save button). The file is read again before each edit and when the app becomes active. There is no file watcher. A file that does not parse, or has another version, blocks editing: the app runs on the Default keys, the pane says why, and Start Over moves the file to `Keymap.json.bak`.
7. The Keys pane scrolls (110 rows cannot fit; `EditorsPane` already breaks the no-scroll rule of M-22). A row names its modes only when the command works in some modes.
8. Keys the table could not name. *Proposed:* **Decided** as proposed. `PhysicalKey` gained `F1` to `F12`, `Page Up`, `Page Down` and forward delete. The keypad digits now print as "Keypad 3", so they differ from the digit row in menus, the cheat sheet and this pane.
9. Hints that name keys (tooltips, the new-files banner, the empty state, Settings notes, the cheat sheet header). *Proposed:* **Decided** as proposed. They read the live keymap (`CommandCenter.keyText`, `hint`, `keyPhrase`). A command with no key shows where to find it in the menus.
10. Switching a key set removes your own changes after a confirmation that shows the count and offers Export first. **Decided** as proposed (D5 of the review page). The key set stays when you choose Reset All; only your own changes go.
11. The naming. **Decided** as proposed (D7). The picker says "Photo Mechanic" in plain text. The guide has one line: Photo Mechanic is a trademark of Camera Bits, Inc., and Oxys is not affiliated with Camera Bits. No logo and no text of theirs is copied; the file holds only command names and keys.

**Built, part 1 (decisions and results)**
- `Commands`: `KeymapFile` writes (`encoded()` with sorted keys, `Entry(_ shortcut:)`, `Entry.shortcut()`, optional `preset` and `name`; the version stays 1). `Keymap.resolve(table:userFile:presets:)` and `resolve(table:file:presets:)` layer Default, then the named preset, then the file; old calls work. `KeymapPreset` loads `Presets/*.json` from the package resources (the folder holds only `.gitkeep` until part 2). `KeymapEditor` is a value type: `assign`, `remove`, `reset`, `resetAll`, `check`. The file holds only commands that differ from the layer below, and entries the editor does not know survive an edit. `KeyConflict` and `KeyCheck` carry the other command, the modes both answer in, and whether the clash is a `⇧` twin. `Shortcut.capture(_:)` turns a key-down into the stored form: position for letters, digits, arrows and the rest; the typed character for bare punctuation; position for punctuation with `⌘ ⌃ ⌥`. `ReservedShortcuts`. `USLayout.press(of:)` compares keys by the press they match, so `.character("/")` and `.position(.slash)` clash. `Keymap.command(for:mode:)`.
- App: `KeymapStore` owns the file and the editor and calls `CommandCenter.applyKeymap`, which lets go of held keys, then sets the keymap and the router's copy. `KeysModel` and `KeysPane` are the Keys tab (after General): a search field, a list in the cheat sheet's groups, one control per key (a menu: Change Key, Remove Key), `+`, a reset arrow on a changed row, notes on the row that caused them, a Keymap file menu (Import, Export, Show File in Finder, Reset All) and a banner for file problems. `CommandCenter.keyCapture` is checked right after the window guard and takes every key while a key is recorded.
- **Found and fixed:** the key monitor routed the keys of the Settings window. With nothing focused there, a bare `3` rated the open photo. The command center now knows the Settings window and ignores the keys that the keymap owns there, unless a text field or control has the keyboard.
- The cheat sheet closes on `Esc` or the key bound to Keyboard Shortcuts (it was a fixed `?`). `CommandCenter.keyEquivalent` builds the menu key for F-keys, `Page Up`, `Page Down` and forward delete; a label longer than one character ("Keypad 3") no longer makes a wrong menu key.
- `OXYS_KEYMAP=<file>` (Bench only, through `DevHooks`) moves the keymap file.

**Built, part 2 (the Photo Mechanic key set)**
- `Presets/photomechanic.json` in the `Commands` package (the `.gitkeep` is gone). It lists 15 commands, keys from Photo Mechanic's macOS page first and the Default keys after them (stars `⌃0`–`⌃5` then the bare digits; `+` for Zoom In; `B` and `N` for the overlays; `V` for Compare; `L` for Link Zoom; `D` for Deselect Active; `⌘D` and `⇧⌘O` for Select None and Invert; `F5` for Reload). No Default key moves away, and the draft ran through the real keymap code with no problems and no clashes. Not mapped: color classes (their numbers and colors are not documented), `Delete`, tags, `F`, and others; the review page says why.
- `KeymapEditor.selectPreset(_:)` sets the key set and removes the user's changes; `resetAll` keeps the key set. The Keys tab has a "Key set" picker above the search field (Default, Photo Mechanic). With changes in the file it asks first, with the count. `KeymapStore.selectPreset` writes the file with `"preset"`; a file with a key set and no changes is kept, a file with neither is removed.
- Tests: 123 `Commands` tests in all. The new ones check that every bundled preset uses known commands and keys, puts no two commands on one press (`.character` and `.position` of one key count as one press), takes no reserved key and leaves every command it does not list on its Default keys; that `⌃3` and `3` both rate, with the `⇧` twins; that `+` zooms in; that choosing a key set removes your changes, keeps the key set on Reset All, and survives a relaunch; and that a key the preset took is a conflict like any other.
- `make keys-selftest` has 6 more checks: the key set is in the app bundle, the file names it, `⌃3` rates through the real monitor, `3` still rates, and nil gives back the Default keys and removes the file. 43 checks in all.
- **Self-test and focus:** the test failed at random when other apps had the focus (other sessions open their apps on this Mac), because the monitor ignores a window that is not key and macOS does not give a background app the focus. In the Bench build only, `CommandCenter.selfTestTakesAnyWindowAsKey` lets the monitor take the window an event names as the key window. It passed 3 of 3 runs after that. In Release the property does not exist.

**Checked**
- `make test` after part 1: 109 `Commands` tests (66 before; the 34 older keymap tests pass unchanged), all other packages pass. `make build`: no warnings; `make check-arch`: `arm64`. The resource bundle is in the Release app.
- `make keys-selftest` (new): the Bench app builds key events in code and sends them through `NSApp.sendEvent`, so the real monitor sees them; it needs no Accessibility permission. 37 checks passed in part 1: the Default `X` rejects; a remap reaches the keymap, the file and the menu (SwiftUI fills a menu in when it opens, so the check asks the menu to update first); the old key does nothing; the recorder gets every key including `⌘Z` and `Esc`, and nothing runs; the Settings window opens and its keys change nothing; through the pane's own model: change a key, `⌘Q` is refused and the app keeps running, `Esc` stops, `⇧W` is named as a twin, `E` is offered for reassignment and moves; Reset All removes the file; a hand edit is read when the app becomes active; an unreadable file blocks editing and is not touched; Start Over keeps a `.bak`. With the Settings gate switched off the self-test fails (a bare key rated the photo), so the check is real.
- A picture of the pane was made in-process (no screen capture): the search, a row with a conflict note and its Reassign and Cancel buttons render as intended.

**Not checked**
- **Confirmed by you (4 Oct 2026):** bare `X` and `3` with Settings → Keys open do not change the photo. You check the rest by using the app, and will report what you find.
- **By you, in the live app** (keys and eyes), not yet reported: press bare `X` and `3` with Settings focused; record `Q` for Reject; record `E` (Reassign); record `⇧X` (twin note); record `⌘Q` (reserved note); `Esc` while recording; open Settings with the cheat sheet up; Reset, Reset All, Export, edit, Import, relaunch; a Greek or Russian layout; the `Space` that starts recording does not leave a key behind.
- Whether a bare-key menu equivalent can fire before the Keys search field sees a typed letter (the M-05 risk). The self-test cannot type into a field editor.
- F-keys as the first key of a command in the menu bar (SwiftUI may not draw them; the cheat sheet and this pane do).
- Import and Export panels (the self-test calls the store, not the panels).
- The Key set picker and its confirmation dialog: the self-test calls the store, and the picture shows the picker with the Default set; the dialog was not seen. `F5` (Reload Folder under Photo Mechanic) may not be drawn in the menu bar.
- Recording on a Greek or Russian layout: unit-tested (the same shortcut as ABC), not tried live.
- VoiceOver: not checked, by decision. Each row is a container with a label and each key is a menu button with a label and a hint.

### V-15 · Session resume

**Progress:** checked in the live app on a read-only disk image; filter and selection restore not clicked through

**Depends on:** M-20

> As a photographer, I want reopening a folder to bring back my last frame, filter, sort and selection, so that I can stop and continue at any time.

**Scope**
- Per-folder state in Application Support, never in the photo folder: active photo, mode, filter, sort, selection, and decisions not yet saved (M-11).
- Restored when the folder is reopened; photos that have disappeared are skipped.
- Reopen the last folder at launch.

**Acceptance criteria**
- [ ] Quit mid-session, relaunch: the same photo, sort and selection come back (the filter does not: see Decisions).

**Open questions**
1. How do we recognize "the same folder" after a card is reinserted or a folder is moved? *Proposed:* volume UUID plus path, falling back to the path alone.
2. Reopen the last folder automatically at launch? *Proposed:* yes, unless its volume is gone.
3. How long to keep state for folders never reopened? *Proposed:* 90 days or 500 folders, whichever comes first.

**Status:** built (live check done on a read-only disk image; filter and selection restore not clicked through)

**Decisions**
- Q1 **decided** as proposed, with one detail: the file is found by path first, then by volume UUID plus the place on the volume (a renamed card). A reformatted card at the same path keeps its session. A moved folder on one volume is a new folder.
- Q2 **decided** as proposed: the last folder reopens at launch if it still exists. Settings → General has a switch (on by default). Scripted runs (`OXYS_OPEN`, `OXYS_REPORT_LAUNCH`) neither read nor write sessions, so benches stay repeatable; `OXYS_SESSION_DIR=<dir>` turns sessions on with a scratch directory.
- Q3 **decided** as proposed: 90 days or 500 folders, pruned at launch and when a save passes 500.
- One JSON file per folder in `~/Library/Application Support/Oxys/Sessions` (`SessionStore`, `SessionState` in Library). Photos are named by file name.
- Saved: when another folder opens, when the app loses focus, every 15 s if something changed, and at quit. Compare is saved as Loupe.
- On reopen the current photo and mode return at once. Filter, sort and selection are applied after the sidecars are read, because the filter needs the ratings. A selection the filter hides is dropped. Photos that are gone are skipped.
- Unsaved decisions (M-11/Q2) are written again when the folder reopens, unless another program changed that sidecar after the session was saved. The quit alert now says Oxys keeps them (button "Quit Anyway" is now "Quit").
- A session is never saved while a restore is still being applied, so a quick quit cannot erase it.
- Reload (the new-files banner) keeps the current photo and selection.
- Live check: a read-only `hdiutil` image with a session holding one unsaved decision. The app reopened in Loupe on the saved photo, the write failed, the decision stayed unsaved, and the 15 s save kept it in the session file. Quitting showed the M-11 alert; choosing "Save Decisions To…" wrote the sidecar elsewhere and emptied the list, as designed.
- Not restored: zoom, Compare pair, scroll position in Grid.
- **Decided by you (4 Oct 2026):** the filter is not restored. A saved filter could hide every photo, and an empty folder on reopen confuses the user. Only the sort key and direction come back; the filter starts clear on every open. The scope line and criterion above say "filter": read them without it. `FolderModel.restoreLate` applies the sort alone. A selection the filter hid is no longer dropped on reopen, because no filter is active then.

### V-16 · Interop guidance

**Progress:** documentation only, no in-app guidance; ART preference wording and the Lightroom and RawTherapee results stay open with F-04 and M-25

**Depends on:** M-22, F-04

> As a photographer, I want the app to tell me exactly what to switch on in RawTherapee and Lightroom, and which files they can't read sidecars for, so that missing stars are never a mystery.

**Scope**
- A non-blocking first-run help panel plus help pages: RawTherapee's preference and sidecar style, Lightroom's "Read Metadata from Files", ART's settings.
- Settings → Sidecars: the one-line hint about matching RawTherapee's sidecar style.
- Inspector notes for file types an editor reads no sidecars for (JPEG, plus whatever F-04 finds for DNG, TIFF and HEIC; see G-8).

**Acceptance criteria**
- [x] Every caveat found in F-04 has a message in the user guide (changed from "in the app": see Decisions).

**Status:** done, as documentation only (4 Oct 2026).

**Decisions**
- **Decided by you:** no first-run panel, no hint in Settings → Sidecars and no inspector notes. Help text in the interface would crowd the interface. The guidance lives in the user guide: `docs/guide/sidecars.md` ("Use Oxys with other programs": Lightroom Classic, RawTherapee, ART, and the JPEG, HEIC, TIFF and DNG caveat) and `docs/guide/troubleshooting.md` ("My ratings do not show in…"). The scope above is replaced by this.
- The criterion is met by the guide: every caveat F-04 found has a section. Open in the guide, as in F-04: ART's preference wording is general ("check the metadata settings"), and the Lightroom and RawTherapee rows come from their documentation until M-25.
- The VoiceOver and keyboard rules do not apply: there is no new UI.

**Open questions**
1. The PRD decides that embedding XMP into JPEGs is opt-in and off by default, but places it in no phase, and it writes to originals, against the principle that originals are never touched. *Proposed:* defer it to v1.x unless the Lightroom tests show that JPEG ratings matter to you.

### V-17 · Distribution

**Progress:** license, audit, bundle ID, changelog and cask script done; waiting for you: release key, tap repository, screenshots, clean-Mac test, next release

**Depends on:** G-2

> As a photographer, I want to download and install an unsigned build, or build it myself, with clear instructions, so that I can use the app despite Gatekeeper.

**Scope**
- License chosen and applied; license audit of every dependency.
- Release build: arm64, ad-hoc signed, zip or dmg, published on GitHub Releases.
- Install notes with screenshots of System Settings → Privacy & Security → Open Anyway; a build-from-source guide.
- A project-owned Homebrew tap with a cask.
- Version numbering and a changelog.

**Acceptance criteria**
- [ ] On a clean Mac, the release installs by following the notes alone.
- [ ] Installing through the tap works.

**Open questions**
1. An update mechanism? (Sparkle signs updates with its own key and doesn't need Apple signing.) *Proposed:* not in v1.0; Homebrew handles upgrades.
2. The GitHub organization and repository name (see G-1). **Decided:** stay on `Taaanos/oxys`; bundle ID `com.thanosam.Oxys`.

**Result so far (2026-10-04)**
- License: GPL-3.0-or-later (G-2). `LICENSE`, README section with the name and icon rule, and `docs/license-audit.md` (no third-party code; rules for new dependencies).
- Bundle ID `com.thanosam.Oxys` in the Xcode project, signpost subsystem, queue labels, cache folder, scripts and guide. Build, arm64 check and all package tests pass.
- Already done in earlier commits: release script, signing, install guide, 0.1.0 on GitHub Releases.
- `CHANGELOG.md` (Keep a Changelog, Semantic Versioning). Open question 1: as proposed, no update mechanism in v1.0; Homebrew upgrades.
- `scripts/make-cask.sh <version> <tap-checkout>` writes `Casks/oxys.rb` (sha256 from the release, macOS 27 and arm64 only, removes the quarantine mark in `postflight`).

**Waiting for you**
- [ ] Make the release key and commit `docs/release-signers` (steps in `docs/release-signing.md`); publish its fingerprint in the README and two places outside the repository. Until then no signed release is possible.
- [ ] Create the public repository `Taaanos/homebrew-tap`; then run `scripts/make-cask.sh` into it and push.
- [ ] Screenshots of System Settings → Privacy & Security → Open Anyway for `docs/guide/install.md`.
- [ ] Publish the next release (it carries the new bundle ID), then the two acceptance checks: install on a clean Mac from the notes, and `brew install --cask taaanos/tap/oxys`.

### V-19 · Optional lens correction for RAW

**Progress:** tests and timing pass; the live switch with a RAW on screen and the inspector row not checked in the running app; VoiceOver skipped by decision

**Depends on:** V-02, M-22

> As a photographer with a wide-angle camera, I want to switch on the lens correction that the system RAW decoder applies, so that the developed RAW has the same geometry as my editor and the camera's preview.

**Why:** V-02 switches lens correction off, so that 1:1 shows sensor pixels. The spike (`docs/spikes/lens-correction.md`) shows that the decoder corrects the DJI FC8482 DNG from data inside the file, and that the correction moves the picture toward the corners. ART cannot do this for this camera, because its correction depends on a lens database. Some photographers want the corrected picture, and some want sensor pixels. The default stays sensor pixels.

**Scope**
- A toggle in Settings → General (`⌘,`): "Lens correction for RAW". Off by default. Key: `rawLensCorrection`.
- `RawDeveloper.neutralize` takes the setting. It sets `isLensCorrectionEnabled` only when `isLensCorrectionSupported` is true. When the camera does not support it, the setting has no effect.
- When the setting changes, `RawFrameCache` drops its frames. A RAW on screen develops again with the new setting, and the preview stays on screen until the new frame is ready (as in V-02). Frames in the background develop again on demand.
- The toggle is silent. The Settings text and `docs/guide/settings.md` carry one fixed sentence: "Applies only to cameras that the system decoder supports. Other cameras are not changed." There is no message and no VoiceOver announcement.
- The inspector shows a row "Lens correction" for the shown photo: **Applied** (setting on and camera supported), **Off** (setting off), **Not supported** (setting on, camera not supported), or **Camera preview** when only the embedded preview is shown. `LoupeFrame` gets one field with the state that `develop` read from the `CIRAWFilter`.
- The histogram, peaking and clipping overlays use the developed frame, so they follow the setting with no other change.
- Not in this story: a lens database, a manual lens profile, or any correction that the decoder does not offer (G-2 stays closed).

**Acceptance criteria**
- [x] With the setting off, the developed RAW is the same as before this story: a test compares the pixels of a corpus RAW before and after. (`settingOffDevelopsTheSamePixelsAsBefore`: Sony 20 MP ARW, which supports correction, rendered to RGBA8 through the new `neutralFilter(lensCorrection: false)` and through the V-02 recipe; the bytes are the same.)
- [x] With the setting on, a camera with `isLensCorrectionSupported` gives a developed RAW that differs from the setting-off RAW, and the extent is the same as `nativeSize` after orientation. The DJI FC8482 file from the spike is the check. (`settingOnCorrectsASupportedCameraAndKeepsTheExtent` on the corpus DJI FC8482 DNG, 8064×6048, upright. The spike's file was a different one from the same camera.)
- [x] A camera without support gives the same frame with the setting on or off. (`settingOnLeavesAnUnsupportedCameraAsItWas`: Canon EOS 7D CR2, same bytes, state "Not supported".)
- [ ] The inspector row shows Applied, Off, Not supported and Camera preview in the right cases, and VoiceOver reads it. (Built; the mapping has a unit test. Not looked at in the running app. VoiceOver is not checked, by your decision on 4 Oct 2026; the row uses the inspector's combined label "Lens correction, Applied".)
- [ ] Switching the setting while a RAW is on screen develops it again with no relaunch. A frame cached under the old setting is never shown. (Built, see below. Not checked in the running app: this session cannot send key events, because macOS refused Apple events to System Events.)
- [x] A decode with correction on stays inside the V-02 time limits (1 s at 24 MP, 2 s at 45 to 61 MP), measured with `make perf-bench SCENARIO=develop`. (Bench build, `BENCH_LENS=1`, interval `raw-develop`, p50 / p95 / max: `real-drone-840` (48.8 MP DJI DNG, supported), 20 runs: 317 / 362 / 429 ms, off 300 / 329 / 336 ms. `raw-mix` (the six corpus RAWs, 12 to 48.8 MP), 5 develops: 194 / 380 / 380 ms, off 172 / 266 / 266 ms.)
- [ ] The toggle is reachable by keyboard and has a VoiceOver label. `docs/guide/settings.md` describes it and says that 1:1 with correction on is resampled and is not sensor pixels. (The guide part is done. The toggle is a standard SwiftUI `Toggle` in a grouped `Form`, labelled by its title, like "Automatic RAW at 1:1" above it; not walked through by keyboard in the running app.)
- [x] `docs/spikes/lens-correction.md` states the edge error of the preview-to-RAW zoom mapping (see Decided). (New "Edge error, stated" item: exact at the centre, up to a few percent of the long edge at the corners, not measured in pixels.)

**Decided (before the build)**
- **Supported cameras only, silently.** The setting applies when `isLensCorrectionSupported` is true. Other cameras ignore it, and the toggle gives no message. The inspector row is the only place that shows the state.
- **Zoom mapping does not change.** V-02 maps a zoom position between the preview and the RAW by fraction of the picture. It stays that way. With correction off, the preview (corrected by the camera) and the RAW differ toward the corners, so the mapped position is off there. With correction on, both are corrected and the mapping should be closer, but this is not measured. The decoder does not give us its correction model, so an exact mapping is not possible. The AF point (V-01) uses the same fractions and has the same error. This is written in the spike document and not in the UI, because the error is small and only visible at the edge of the picture.
- **The truth badge does not change.** V-05's badge keeps "RAW" with the setting on or off. The inspector row has the detail.
- **The performance gate keeps the default.** `make perf-gate` runs with the setting off. One `develop` run with the setting on goes in this story's result.
- **The cache is dropped when the setting changes.** The setting is read when a frame is developed. `FrameKey` does not change.

**Open questions**
None. Support is read from `isLensCorrectionSupported` when each file is developed, so we keep no list of cameras.

**Decisions and checks**

- **The toggle is in Settings → RAW, not General.** The RAW tab did not exist when the story was written (V-03 made it). It now holds every RAW decode setting, so the toggle sits under "Automatic RAW at 1:1". It is dimmed in Never mode, like that toggle.
- **`neutralFilter(for:minLongEdge:lensCorrection:)` takes the setting, not `neutralize`.** `neutralize` still switches everything off; `neutralFilter` switches the correction back on when the setting asks for it and the camera supports it. Export (V-21) uses `defaultFilter` and is not changed.
- **The setting is read on the main actor when a develop is asked for**, and handed to `FrameLoader.develop` as a value. Loupe, its neighbor develops in Always mode, and Compare all read it the same way (`LoupeController.lensCorrection`). `LensCorrection` (`applied`, `off`, `notSupported`) is in Imaging, read back from the filter after the setup; `LoupeFrame.lensCorrection` carries it, nil for a preview.
- **A change of the setting** (`LoupeController.applyLensCorrection`, on `UserDefaults.didChangeNotification`): the develop in flight is stopped and `RawFrameCache.removeAll()` empties the cache. `removeAll` also clears the in-flight entry, so a develop that started under the old setting cannot put its result in the cache. If a RAW is on screen in Loupe, its preview comes back first, and then it develops again with the new setting. Compare does the same for both panes (`CompareController.lensCorrectionChanged`). Both are silent: no "Preview", "Developing" or "RAW" announcement.
- **On demand mode after a change:** a photo you developed earlier and come back to shows its preview, because its RAW is no longer cached. This is the V-02/Q1 rule ("the mode lapses when the decode is gone"). Always mode develops it again.
- **Inspector:** a section "RAW" with the row "Lens correction", above EXIF, for a RAW or a RAW+JPEG pair. In Loupe and Compare it shows the state of the developed RAW on screen; otherwise, and in Grid, "Camera preview". The row is in the inspector's key walk (`⌃⌘I`, `↑`/`↓`, `⌘C`).
- **Perf bench:** `scripts/perf-bench.sh` now pins `-rawLensCorrection NO`, so the gate keeps the default whatever the user chose. `BENCH_LENS=1` switches it on.
- **Found by the corpus run:** supported: the DJI FC8482 DNG, Sony 20 MP ARW and its DNG conversion, Fujifilm X-M1 RAF. Not supported: Canon EOS 7D CR2, Sony 33 MP ARW, iPhone DNG, and the small pixls TIFF-named files. The list is in the spike document.
- **Not checked:** the setting switched with a RAW on screen, the inspector row and the toggle in the running app (this session cannot send key events). VoiceOver, by your decision.
- Unit tests: `LensCorrectionTests` (the state mapping; the three corpus pixel checks above, skipped when `TestData` is absent).
- Docs: `docs/guide/settings.md` (RAW section), `docs/guide/inspecting.md` (the inspector row), `docs/spikes/lens-correction.md` (edge error, decode time, the corpus list).

### V-20 · Film strip in Loupe

**Progress:** , checked in the live app (open: idle CPU row, which fails with the strip off too, see P-09; VoiceOver not checked by decision)

**Depends on:** M-12, M-13, M-04

> As a photographer who judges one frame at a time in Loupe, I want a row of small thumbnails under the picture, so that I can see where I am in a burst and which neighbors I already rated, without going back to Grid.

**Why:** Loupe shows one frame. To see context, the user must press `G` and leave the frame. The film strip gives position and decision state in one glance. It is an indicator, not a second Grid.

**Scope**
- A single horizontal row of thumbnails under the picture in Loupe, centered on the active photo. It shows the filtered list (`FolderModel.visible`) in the current sort order.
- The strip never overlays the photo. It has its own band of fixed height below the picture, and the picture area is the window minus the toolbar, the filter bar, the inspector and this band. Fit uses the smaller area, so the whole photo stays visible. The peaking and clipping overlays, the histogram, the info plate and the badges (truth badge, auto-advance) sit inside the picture area, above the band.
- Each cell shows the thumbnail and the Grid badge strip (stars, label letter, reject mark, "R+J" for a pair). The active cell has a ring. A cell never relies on color alone.
- Thumbnails come from a `GridThumbnailLoader` of its own and the shared disk cache (M-12), at a 160 px edge (about 80 pt at 2x). The loader for the strip runs at lower priority than the frame load (M-04, P-05).
- A click on a cell makes it the active photo. Nothing else is clickable: no selection, no drag, no context menu, no filter bar.
- The strip never takes keyboard focus. Arrow keys and all cull keys work as before.
- The command `view.filmstrip` (View menu, toggle, Loupe only) shows and hides it. The state is remembered across launches. Off at first launch.
- `⇥` hides the strip with the other panels (M-13) and restores it. Moving the pointer does not show it.
- When the active photo changes, the strip moves with a cut, not an animation.
- The pure function that gives the index range to show around the active photo lives in `Library`, with unit tests.
- Not in this story: Compare, Grid, multi-row strips, a vertical strip, drag to reorder, selection from the strip, a size setting.

**Acceptance criteria**
- [x] `view.filmstrip` is in the command table with the proposed key, in the View menu and in the cheat sheet. It toggles the strip, and the state persists.
- [x] The active cell is centered, or at the start or end of the list when there are not enough neighbors. The ring is always on the active photo.
- [x] A rating, label or reject key press changes the badge on the active cell in the same frame as the Loupe badge.
- [x] A click on a cell opens that photo in Loupe. Arrow keys still move the image after the click.
- [x] With the strip on, `make perf-gate FOLDER=TestData/bench/24mp-1000` for `nav-cold` and `nav-warm` is not worse than with the strip off (same limits as P-03 and P-05). Thumbnail loads are cancelled when the active photo changes.
- [x] A signpost covers a strip refresh (the want-list change to the first cell drawn).
- [ ] Idle CPU is zero with the strip on (P-09).
- [x] With the strip on, no pixel of the photo is under the strip: the picture area ends at the strip's top edge, and Fit shows the whole photo in that area. Turning the strip on or off while at Fit refits at once. At 1:1 or another zoom, the point at the center of the picture area stays at the center, and no key press is needed.
- [x] The info plate, badges and histogram are never under the strip, at every window size down to the minimum.
- [x] `⇥` hides and restores the strip. Hiding the strip leaves the picture size correct.
- [ ] Each cell has a VoiceOver label with the Grid phrase ("name, 3 stars, red label"), the active cell says so, and the strip is one container labeled "Film strip".
- [x] Reduce Motion needs no special case, because the strip never animates.
- [x] A folder with one photo, with a filter that hides all but one photo, and a folder that is still loading all show a correct strip (no crash, no empty gap).
- [x] Nothing is written into the photo folders.

**Open questions**
1. Default on or off? *Proposed:* off. The PRD says "content first" and a bright strip beside the photo can bias exposure judgments.
2. Position? *Proposed:* bottom, one row. A side strip takes width from the picture, which is the short side on most monitors for landscape frames.
3. Key? *Proposed:* `⌥⌘F`. It is free in the command table (`⌘F` is find by filename). Check the keymap and the Lightroom default map before the build.
4. Show it in Compare? *Proposed:* no. Compare has two panes and its own pair logic (V-08).
5. Thumbnail size? *Proposed:* 64 pt high at 2x (128 px edge), fixed. Grid's disk cache holds only 512 px and 1024 px edges (`GridThumbnailLoader` picks one by cell size), so a strip needs an edge of its own or must reuse 512.
6. Does the strip scroll with a cut or follow the pointer wheel? *Proposed:* it follows the active photo only. A wheel or trackpad scroll moves the strip without changing the active photo, and the strip returns to the active photo on the next key press.
7. Does it show photos filtered out? *Proposed:* no. It shows `visible` only, as Loupe's arrow keys do.

**Decisions** (V-20)
- Question 1 **decided** as proposed: off at first launch, and the state is remembered after that.
- Question 2 **decided** as proposed: bottom, one row.
- Question 3 **accepted** as proposed: `⌥⌘F`. It is not in the command table today. The check of the keymap files and the Lightroom default map is **not part of this story (user decision)**. It is independent of the film strip and can be done later.
- Question 4 **accepted** as proposed: Loupe only, not Compare.
- Question 5 **decided**: a new 160 px edge, not the 512 px Grid edge. It is small in memory and on disk. A folder not yet seen in Grid decodes each preview once, at low priority. The strip has its own loader, so it does not share the Grid's 256 MB cache budget.
- Question 6 **accepted** as proposed: the strip follows the active photo. A wheel or trackpad scroll moves the strip only, and the next key press brings it back.
- Question 7 **accepted** as proposed: it shows `visible` only.
- **No overlay (user decision).** The strip is layout, not a layer: it sits in the `VStack` in `FolderView` under the mode `ZStack`, so the Loupe view's bounds shrink. The Loupe view must handle the resize (refit, keep the zoom center) without a flash of a stale frame. Grid and Compare do not show the strip, so their space does not change.
- Risk to check first: the thumbnail loader uses `.userInitiated` priority. With a held arrow key the strip must not compete with the frame load. Give the strip's loader a lower priority from the start. If the perf gate still shows a loss, pause strip loads while keys repeat.
- **Cell shape (design interview) decided**: square cells, 80 pt, 160 px edge. The thumbnail fits inside the cell (side bars for portrait frames, no crop). Every cell has the same width, so the index-range function in `Library` needs only a cell count. This replaces the 64 pt height in question 5.
- **Load policy decided**: the strip loader runs at `.utility` and also pauses while keys repeat. It resumes about 100 ms after the last key press. This replaces the "pause only if the gate shows a loss" step in the risk note above.
- **Placeholder decided**: a cell without a thumbnail is a neutral gray cell and still shows its badges, because decision state comes from the sidecar. No spinner (idle CPU stays zero).
- **Free scroll decided**: a wheel or trackpad scroll is clamped to the ends of `visible`. The strip loads the cells that scroll into view. The next key press returns it to the active photo. There is no idle timer.
- **Click and zoom decided**: a click on a cell uses the same path as an arrow key, so the zoom rule is the one Loupe already has for next and previous.
- **Band surface decided**: the same neutral as the Loupe canvas, with a 1 px hairline on top that marks the end of the picture area.
- **Badges decided**: the strip reuses the Grid badge view, scaled for the cell, along the bottom edge. One source for the look and the VoiceOver text. Check it with `make contrast` over the bright test frames (D-01).
- **Source of the thumbnail (found on screen)**: a 160 px request would pick the camera's 160×120 EXIF thumbnail, and Sony pads it with black to 4:3. The strip scales down a preview of at least 512 px (`decodeGrid(longEdge:sourceAtLeast:)`) and keeps these in the disk cache under their own key (`variant`), so Grid's entries are unchanged. Cost not measured yet: the perf gate decides.
- **Active cell (user decision, changes the ring in the scope)**: a glass lens on the thumbnail, not a ring. `NSGlassEffectView` was tried first, as a plate behind (a black tint is invisible on the dark band) and as a lens on top (it blurs the whole 80 pt tile, because the lens rim scales with the shape). The lens is now our own: `GlassLens` in `Imaging` bends a rim of about 15% of the cell like the bevel of thick glass, keeps the middle flat, and adds a light edge on the top left and a shade on the bottom right. About 1 ms on the main thread, once per photo that becomes active, and again when its decision changes. No view sits on top, so clicks are unchanged. A Reduce Transparency or Increase Contrast setting does not change it, because it is a bitmap and not system glass.
- **Decision marks (user decision)**: no full-width black bar in the strip. The marks sit in one small dark capsule with a faint light edge, centered at the bottom of the cell, 3 pt above the cell's bottom edge. **One height for every cell** (the same on the active cell, in landscape, portrait and square), measured in a capture of the window: the centers of all capsules match to the pixel. An earlier rule, "3 pt inside the bottom of each picture", put a landscape capsule higher than a portrait one, and the user rejected it. On the active cell the marks are drawn into the lens bitmap *under* the glass, so the rim bends them. Bending samples from further in, so a capsule this close to the edge is smeared into a dark tapered shape down to the edge (it would need 12 pt of clearance to avoid it). The user accepted that and preferred it to lifting the capsules; a version that laid the marks over the bent picture was built and dropped. When the marks do not fit in 76 pt the stars and chips shrink in two steps (12, 10.5, 9 pt), so a rating stays a pattern of stars; only a rating with both the "R+J" and a label chip turns into a star and a number ("★5"). VoiceOver is unchanged.
- **Checked on screen (own test instance, bench clones, OXYS_SESSION_DIR)**: the strip, the lens and the capsules; idle CPU 0.0% over 10 s in Loupe with the strip on. Not yet: the perf gate, Fit refit and zoom center, click then arrow keys, VoiceOver (not checked by decision).
- **Perf gate (4 Oct 2026, `BENCH_FILMSTRIP=1 make perf-gate`, `PERF_GATE_ONLY="nav-prefetched nav-cold nav-held nav-held-slow idle"`, 24mp-1000, 3 runs, warm)**: strip off / on, median. `nav-prefetched` p95 40.9 / 42.9 ms (limit 50); `nav-cold` p95 90.5 / 85.5 ms (limit 100); stale frames 0 / 0 in `nav-held` and in `nav-held-slow`; frames shown 408 / 407. The strip costs nothing measurable, so the "pause loads while keys repeat" rule is enough and no further step is needed. `scripts/perf-bench.sh` now pins `-showFilmStrip` (NO by default, YES with `BENCH_FILMSTRIP=1`), so no run depends on the user's own setting.
- **Idle CPU in Loupe is not met, with the strip off as well**: `idle-cpu-percent-loupe` medians 0.04, 0.09, 0.02 (strip off) and 0.08, 0.09, 0.06 (strip on) against 0.02, with single runs up to 0.49. The values overlap, so the strip adds no idle wake-ups that I can measure, but the gate row fails on this Mac at the moment either way. P-09 owns that; the criterion stays open until the baseline passes. The earlier on-screen reading was 0.0% over 10 s.
- **Checked in the live app (reported by you, 4 Oct 2026: "everything works")**: Fit refit and zoom center when the strip is turned on or off, click then arrow keys, and the other criteria that need eyes. VoiceOver is not checked, by your decision. By code: `LoupeView` redraws at every size change and keeps its zoom center in image coordinates; the strip and its scroll view and collection view all refuse first responder.

### V-21 · Export developed JPEG and HEIC

**Progress:** checked on six brands and 20 drone files with the bench tool; live panel used by you on 4 Oct 2026

**Depends on:** V-13, V-02

> As a photographer, I want ⇧⌘E to also save each selected RAW developed to a JPEG or a HEIC, with its EXIF and file attributes, so that I can share a finished picture and not only the camera's own preview.

**Scope**
- The ⇧⌘E folder panel gets a Format menu: Embedded JPEG (V-13, the default), Developed JPEG, Developed HEIC. HEIC is offered only if the system can write it.
- The RAW is developed at full size by the system decoder and encoded to the chosen format. The job, progress, cancel, summary and name rules are those of V-13.
- The file keeps the RAW's EXIF, GPS and XMP, and its dates, permissions and extended attributes.

**Acceptance criteria**
- [x] The files have the RAW's camera, lens, exposure, ISO, date and GPS values, orientation 1, and the developed size (`make extract-bench EXTRA=--developed=jpeg` and `=heic`: Sony ARW and DNG, Canon CR2, Fujifilm RAF, DJI DNG, iPhone DNG; then 20 DJI DNG files in each format).
- [x] The dates, permissions and extended attributes are those of the RAW (same run).
- [x] The JPEG is 8-bit sRGB, with the profile in the file. The HEIC is 10-bit Display P3.
- [x] A name that is taken gets a suffix, nothing is overwritten, and cancel leaves no partial file (tests).
- [x] The Format menu, the folder guard and the plate are used in the live app, by keyboard and with VoiceOver. You used the panel fully and it works (reported 4 Oct 2026); VoiceOver is not checked, by your decision on 4 Oct 2026: you will not run VoiceOver checks, and someone else does them if they become relevant.

**Open questions**
1. Which look? *Proposed:* the decoder's defaults. The viewer's R mode is neutral (no sharpening, no noise reduction, no lens correction) so that 1:1 checks are honest; a file made to be shared should look finished.
2. Which color space? *Proposed:* JPEG sRGB 8-bit, HEIC Display P3 10-bit.
3. Which entry point? *Proposed:* the same ⇧⌘E panel with a format choice, not a second command.
4. A HEIC cannot hold a maker note through ImageIO. Accept the loss and say so?
5. A sidecar or DNG packet can hold the develop settings of an editor (`crs:`). Copy them?
6. May the folder be one that holds the photos?

**Decisions and checks**
- Q1 **Decided by you:** the decoder's defaults. `RawDeveloper.defaultFilter` is `neutralFilter` without `neutralize`; both share one candidate loop (the TIFF hints).
- Q2 **Decided by you:** JPEG sRGB 8-bit (RGBA8 pixels), HEIC Display P3 10-bit (RGBA16 pixels, which makes the encoder write 10-bit samples). Qualities: JPEG 0.92 and HEIC 0.8, not tuned. They can be set with `defaults write dev.oxys.Oxys exportJPEGQuality -float 0.9` (and `exportHEICQuality`); there is no switch.
- Q3 **Decided by you:** the same panel. `file.extract` keeps its id and key; its title is now "Export…" and `file.extractCancel` is "Cancel or Close Export". The panel remembers the last format (`exportFormat`).
- **Render:** `DevelopedRenderer` (in `Imaging`) has its own `CIContext`. It never uses the viewer's GPU context or the one-frame develop slot of `RawFrameCache`, so an export does not cancel a develop in the window. Output of `CIRAWFilter` is already upright, so orientation is 1. A decode smaller than the largest embedded preview counts as "thumbnail only" and is refused, as in V-02; the file is listed under "Could not be developed".
- **Metadata**, by format:
  - **JPEG:** ImageIO writes the pixels with the Exif, GPS and IPTC that `ExportMetadata.properties` keeps (descriptive TIFF tags only: no tile size or photometric interpretation; no Exif ColorSpace). Then `JPEGSegments.rewriting` replaces that Exif with the one `ExifTransplant` builds from the RAW, as in V-13, with orientation 1 and the developed size. So the maker note travels (Sony ARW, Canon CR2 and Fujifilm RAF checked). If the container is not read, ImageIO's Exif stays. A maker note that cannot be moved is left out and listed (DJI and iPhone DNG: 20 of 20 DJI files, as in V-13). An sRGB ICC segment is added (`JPEGSegments.iccSegment`), because ImageIO writes none for sRGB and a RAW's own Exif ColorSpace tag can say 65535.
  - **HEIC:** ImageIO writes Exif, GPS, IPTC and the descriptive TIFF tags through the same properties, and the XMP through `CGImageDestinationAddImageAndMetadata`. Q4 **Decided:** a HEIC has no maker note. ImageIO cannot write one, and a HEIF box edit is out of scope. The summary says so once for the whole job and does not list every file. GPS is written as degrees, minutes and seconds, so a value can move by about 1e-6 degrees (0.1 m).
  - **XMP:** the Oxys sidecar's packet, else a DNG's own. Q5 **Decided:** the camera-raw develop settings (`crs:`) are removed, because an editor would apply them a second time to a file that is already developed. `tiff:Orientation`, the image size and the Exif pixel size are removed because they describe the RAW. Rating, label, keywords and title stay. ImageIO's parser refuses single-quoted attributes (Sony writes them) and a tag count that runs past `<?xpacket end?>`; `ExportMetadata` fixes both before parsing. A packet that still cannot be read is listed ("XMP not copied") and the file has no XMP.
  - **File attributes:** `FileAttributes.copy`, as in V-13, through the shared `SafeWrite.place` (hidden temp file, then `RENAME_EXCL`; `-1`, `-2` for a taken name).
- **V-13 changes:** the write, summary and job code is shared (`ExportCommon.swift`; `EmbeddedJPEGExtractor.Summary` is now `ExportSummary`, an alias). The panel now calls `flushSidecarWrites()` before it reads the sidecars; before, a rating still in the write queue could be missing from the XMP of the extracted file.
- Q6 **Decided, for all three formats:** the panel refuses a folder that holds any of the chosen photos ("Choose another folder"). The rule is that Oxys writes only sidecars into a photographer's folders. Before this story the guide only asked users not to do it.
- **Concurrency:** one file at a time. A develop of a 61 MP RAW holds about half a gigabyte of pixels, and the decoder already uses every core. Cancel is checked before each file and after the render (a render that has started cannot be stopped; its result is dropped).
- **Memory lesson:** without an `autoreleasepool` per file the job kept the pixels of every file until the end: 2.7 GB peak for 20 files. With it: 0.77 GB (JPEG) and 1.3 GB (HEIC).
- **Speed** (`make extract-bench EXTRA=--developed=...`, 20 DJI DNG files of 48.8 MP, one at a time, warm): JPEG 0.32 s per file, HEIC 0.43 s per file. Peak resident size 0.77 GB (JPEG) and 1.3 GB (HEIC). Size at the default qualities: 15.1 MB per JPEG and 15.4 MB per HEIC, so HEIC is not smaller here; a lower HEIC quality is the way to save space. Signposts: `export-develop` (decode and render) and `export-encode` (encode, metadata, no file write) per file. No limit in the PRD; the numbers are the baseline for P-10.
- **Not checked:** VoiceOver (not planned, see the criterion above); the HEIC in other readers (Photos, Lightroom); a CR3, Nikon or Pentax file; 61 MP files; a cold cache; the JPEG and HEIC quality defaults against file size and look.
- Unit tests: `ExportMetadata` (properties, XMP clean-up, quote and tail repair, JPEG 8-bit and HEIC 10-bit P3 round trips with Exif, GPS and the XMP rating), `JPEGSegments.iccSegment`, `SafeWrite` (suffix, no overwrite, no temp file left, dates, permissions and xattr), `DevelopedExporter` (JPEG original is "not RAW", a broken RAW is "could not be developed", cancel), the command title. A developed file needs a real RAW, so it is checked by the bench tool and not by a unit test.
- Docs: guide `filtering.md` and `shortcuts.md`, PRD hand-off lines, `CLAUDE.md`.

### V-22 · Remove location and serial numbers on export

**Progress:** opt-in switch in the ⇧⌘E panel; checked on seven real files in all three formats; panel not looked at on screen, VoiceOver skipped by decision

**Depends on:** V-13, V-21

> As a photographer who shares exported pictures on the web, I want to remove the GPS position and the camera and lens serial numbers when I export, so that I never publish where I was or what gear I own without choosing to.

From security audit S-7 (`docs/security-audit.md`, git-ignored). Every export format keeps the GPS position today (`ExifTransplant` keeps the GPS IFD and tags `0xA430`, `0xA431`; `ExportMetadata` keeps GPS and IPTC in a developed HEIC). The captions for Developed JPEG and HEIC say so, but the Embedded JPEG caption does not. You asked to think this through before building, so this story is design first.

**Scope (to settle first)**
- An option in the ⇧⌘E panel, off or on by default (Q1), remembered per user (Q2).
- What it removes (Q3): at least the GPS IFD, owner name `0xA430`, body serial `0xA431` and lens serial `0xA435`; maybe more.
- It must work the same in all three formats, including the Exif that `ExifTransplant` moves from the RAW and the XMP and IPTC that `ExportMetadata` keeps.
- Correct the Embedded JPEG caption so it says that location is kept (do this even if the option is late).

**Acceptance criteria**
- [x] With the option on, no export format holds a GPS value or a serial number, checked on files that have them (a DJI DNG for GPS; a Sony or Canon file for serials), by reading the output with the bench tool and with an independent reader. (`ExtractBench --private`, with `--exact`, `--developed=jpeg` and `--developed=heic`: DJI DNG, iPhone DNG, Canon CR2, Sony ARW x2, Sony-converted DNG, Fujifilm RAF; ImageIO and the reference reader of `PREVIEW_ORACLE` find nothing left. The same check finds 7 and 18 matching lines in a normal export of the Canon and iPhone files, so it can see them.)
- [x] With the option off, the files are as before (the V-13 and V-21 checks still pass). (All new parameters default to off; the existing tests pass unchanged; the bench without `--private` writes the same files. The Fujifilm RAF developed JPEG without Exif is not new: it fails the same way on the code before this story.)
- [x] The panel caption for every format says what is kept. (All three captions now say "GPS location"; the Embedded JPEG caption did not before.)
- [x] Unit tests for each removed tag in Exif, XMP and IPTC; keyboard and VoiceOver for the new control. (Tests for every tag below. The control is a standard `NSButton` checkbox in the key-view loop with an accessibility help text; Space toggles it. Not looked at in the running app. VoiceOver is not checked, by your decision on 4 Oct 2026.)

**Open questions**
1. On or off by default? *Proposed:* off, so the default stays "a faithful copy", with the caption saying what is kept. A privacy-first default is the other choice; it would surprise someone who relies on GPS in their editor.
2. Where is the choice kept? *Proposed:* one remembered setting for all formats, in the same defaults as `exportFormat`.
3. Which fields? *Proposed:* GPS (all tags), owner name, body serial, lens serial. Open: the maker note can also hold a serial number; the camera's own unique ID, the XMP `aux:SerialNumber`, and the IPTC contact fields. Does the option drop the whole maker note (which also loses the camera's own settings)?
4. Does it also apply to the sidecar? *Proposed:* no. The sidecar is written next to the original and is not an export.
5. A separate "Remove location only" choice? *Proposed:* no, one switch, to keep the panel simple.

**Decisions and checks**

- Q1 **Decided by you:** opt-in. The switch is off the first time.
- Q2 **Decided:** remembered in `exportRemovePrivate`, next to `exportFormat`. Once you turn it on it stays on, which is the safe direction.
- Q3 **Decided, wider than proposed:** GPS (the whole IFD and the XMP and drone-maker GPS values), camera owner name `0xA430`, body serial `0xA431`, lens serial `0xA435`, image unique ID `0xA420`, DNG camera serial `0xC62F`; XMP `exifEX:` and `aux:` serials and owner, the whole `drone-dji` block (position, absolute altitude, drone serial), `photoshop:` city, state and country, and the IPTC location and contact fields (`Iptc4xmpCore:CreatorContactInfo`, `Location`, `Iptc4xmpExt:LocationShown` and `LocationCreated`, and the IPTC dictionary's city, state, country, sub-location and contact keys). **The whole maker note goes**, because it holds serial numbers in a form that differs from brand to brand (a Sony file has `InternalSerialNumber`, a Canon file `InternalSerialNumber` and `LensSerialNumber` there) and the app cannot list every brand's field. The cost is that the camera's own focus data is lost. Artist and Copyright stay: they are the credit the photographer chose to publish.
- Q4 **Decided:** the sidecar is not changed. It is not an export.
- Q5 **Decided:** one switch, as proposed.
- **Where it is done** (the same rule in every format):
  - `ExifTransplant.segment(..., removePrivate:)` leaves out the GPS IFD, the private tags and the maker note. A new `segment(fromExifSegment:...)` applies the same clean-up to a JPEG's own Exif when the RAW's container is not read (RAF).
  - `ExportMetadata.properties(..., removePrivate:)` is the ImageIO side (developed JPEG and HEIC): no GPS dictionary, no private Exif keys, no IPTC location and contact keys. `ExportMetadata.scrubbedPacket` and `developedXMP(from:removePrivate:)` clean an XMP packet. A packet that cannot be read is left out and the file is listed under "XMP not copied", so nothing uncleaned is copied.
  - `JPEGSegments.rewriting(..., droppingXMPAndIPTC:)` takes out the preview's own XMP and its APP13 (IPTC) segment.
  - **Embedded JPEG:** with the switch on, a file is rewritten even in the exact-bytes mode. The picture data is unchanged; the preview's Exif is cleaned, and its XMP and IPTC are dropped. In exact mode the rating and label are not added (exact mode never added them). When neither the RAW nor the preview Exif can be read, the file gets only make, model, orientation and capture time.
  - The summary says "Location, owner name, serial numbers and the maker note were removed." and does not list every file as "maker note not copied".
- **Panel:** a checkbox under the caption, titled "Remove location and serial numbers". The captions of all three formats say that GPS location is kept.
- **Bench tool:** `ExtractBench <files> --private [--exact | --developed=jpeg|heic]` (see the top of `main.swift`).
- **Not checked:** the panel on screen (layout of the new row, the Space key on the checkbox); a Nikon, Pentax or CR3 file (the corpus has none with GPS or serials); HEIC in other readers; IPTC and XMP location in a file that really has them (covered by unit tests only, because no corpus file carries them); the camera's own unique ID inside other private blocks (for example the DNG `RawDataUniqueID`, a hash of the raw data, which is not copied by V-13 or V-21 and so is not in the files).
- **Found on the way, not part of this story:** the developed JPEG of the Fujifilm RAF corpus file has no Exif at all, with or without the switch. It fails the same way on the commit before this story. A separate task was suggested for it.
- Unit tests: `ExifTransplantTests` (private tags and maker note gone, the rest and the credit kept, bytes hold no private text, the JPEG's own Exif is cleaned), `ExportMetadataTests` (XMP, developed XMP, unreadable packet, encoder properties, HEIC without GPS), `ContainersTests` (XMP and APP13 dropped, scan untouched), `EmbeddedJPEGExtractorTests` (sidecar location gone and rating kept, unreadable sidecar left out, exact bytes cleaned, the runner flag).
- Docs: the guide `filtering.md` has a section "Remove location and serial numbers".


### V-23 · Clear the thumbnail cache

**Progress:** unit test and build pass; live click-through pending

**Depends on:** M-22, P-02

> As a photographer who culls private or client work, I want a button that clears the thumbnails Oxys keeps, so that removing a card or a job can also remove its pictures from my Mac.

From security audit S-8. `DiskThumbnailCache` keeps up to 2 GB of small JPEGs in `~/Library/Caches/dev.oxys.Oxys/thumbnails` after the photos are gone, and Settings has no control for it. The thumbnails carry no metadata.

**Scope**
- A "Clear Thumbnail Cache" button in Settings → Memory, next to the cache limits, with the current size shown.
- Optional: an age limit (Q2).

**Acceptance criteria**
- [ ] The button removes every thumbnail file and the size reads 0; the grid still works and fills the cache again.
- [ ] Clearing while a folder is open does not crash or leave a blank thumbnail.
- [ ] Nothing outside the cache folder is touched (test with a decoy file beside it).
- [ ] Keyboard and VoiceOver; unit test for the clear. (VoiceOver: not checked, by decision 4 Oct 2026)

**Open questions**
1. Does the button also clear the per-folder session state in Application Support? *Proposed:* no, that is state the photographer wants. A separate "Forget recent folders" is a different story if it is asked for.
2. An age limit (for example 30 days) with no button press? *Proposed:* not now; the 2 GB cap already removes the oldest.
3. Ask before clearing? *Proposed:* no; the cache rebuilds, so it is not data loss.

**Decisions and checks**

Open questions 1 to 3 took the proposals: no session state cleared, no age limit, no confirmation.
- `DiskThumbnailCache.clear()` deletes only `.jpg` files directly in the cache folder and returns the bytes freed. A read of a removed file is a miss, so an open grid or loupe builds the thumbnail again; nothing is held open.
- Settings → Memory has a "Thumbnail cache" section: size (measured off the main thread when the pane appears), the "Clear Thumbnail Cache" button (disabled at 0, a normal tab stop), and a VoiceOver announcement when done.
- Unit test `diskCacheClearRemovesOnlyThumbnailsAndKeepsWorking`: size reads 0, a decoy `.jpg` beside the folder stays, the cache fills again, clearing a missing folder is harmless.
- Live check (2026-10-04, by the owner): Clear works in the running app; the size reads Zero kB and the button turns off. Not checked yet: VoiceOver reading. (VoiceOver: not checked, by decision 4 Oct 2026)


### V-24 · Focus mode

**Progress:** tests, Release build and arm64 pass; not yet checked on screen, VoiceOver skipped by decision

**Depends on:** M-13, M-18, V-20

> As a photographer, I want `⇥` to clear the window down to the photo, the RAW badge and my decision, and every other part of the window to have a key of its own, so that I can judge a frame with nothing else in the way and still call up one panel when I need it.

Before this story `⇥` flipped one flag (`chromeHidden`) that hid the toolbar, the inspector and the film strip, but not the filter bar, the info strip, the EXIF panel or the histogram. The toolbar had no key of its own, and the RAW badge had no switch at all.

**Scope**
- Panels: toolbar, inspector, filter bar, film strip, info (strip and EXIF panel), histogram. Each has its own key and works alone: `⌥⌘T`, `⌥⌘I`, `\`, `⌥⌘F`, `I`, `⇧I`.
- `⇥` is focus mode, a flag on top of the saved toggles. It hides every panel and leaves the RAW badge and the decision. `⇥` again restores the layout, in every mode. Compare's switch of the active side moves to `⌥⇥`, so `⇥` reacts the same everywhere.
- `⌥I` shows or hides the decision, `⌥P` the RAW badge. Both are on by default and focus mode does not touch them.
- The inspector no longer has a key that moves focus into it; a click on a row does that.

**Acceptance criteria**
- [x] `FocusMode` has unit tests for every rule below.
- [x] The command table has the new keys; no default key conflicts.
- [ ] On screen: with every panel on, `⇥` leaves only the decision and the RAW badge; `⇥` again returns the same layout.
- [ ] On screen: in focus mode `⇧I` shows only the histogram, `\` only the filter bar; `⇥` then restores the saved layout.
- [ ] On screen: `⌥I` and `⌥P` hide the decision and the badge in the strip, in the corner and in Compare, and they survive `⇥`.
- [ ] The pointer at the top edge brings nothing back in focus mode.

**Decisions**
- Rule: a panel is on screen when it is saved on and either focus mode is off or the user called it up since focus began. Entering or leaving focus clears the called-up set.
- A panel key in focus mode shows that panel and leaves the rest hidden. If the panel was saved off, the key turns it on, and it stays on after `⇥`. `I` in focus mode first shows the info (off becomes the name level), then cycles as before. `⌘F` shows the filter bar in focus mode.
- Focus mode is not remembered across launches; the saved toggles are.
- The peaking and clipping readouts and the auto-advance badge stay visible in focus mode: they describe an overlay or setting that is still active.
- The decision and the RAW badge each have a saved switch (`showDecision`, `showTruthBadge`, default on). With the strip on, they are in the strip; with the strip off or hidden by focus mode, they are in the corners (the old `ratingCorner` setting is gone, and the corner now shows by default). Grid's cell badges are the decision there and are not touched.
- `⌥⌘T` is now the toolbar alone (the standard macOS key). `⌃⌘I` (Move Focus to Inspector) and the `⇥` walk through inspector rows are removed; click, `↑` `↓`, `⌥↑` `⌥↓`, `Esc` and `⌘C` stay.
- With Full Keyboard Access on the system keeps `⇥` (M-13 decision); focus mode is then in the View menu. Compare's `⌥⇥` still reaches the app.
- Logic is in `Packages/Commands` (`FocusMode`), so it is tested without the app.

**Checked**
- `make test` passes (Commands 66 tests, 7 new in `FocusModeTests`; the table tests cover `⇥` in every mode, Compare's `⌥⇥`, `⌥P`, `⌥I` and the removed `⌃⌘I`). `make build` clean, `make check-arch` prints arm64.
- Not checked: the acceptance criteria marked open (the window was not driven by key events in this session), the contrast of the corner decision and badge, VoiceOver (skipped by decision).


### V-18 · v1.0 gate

**Depends on:** all v1.0, P-11

> As the team, we ship v1.0 only when every "Done when" holds and the success metrics are met.

**Scope**
- A checklist of every "Done when" in the PRD's Core features.
- The P-11 report is the performance part of this gate. It is measured on the reference Mac only (G-3, G-11).
- The success metrics: benchmark cull speed (timed sessions against the photographer's current tool), keyboard-only completion (100%), all performance targets including RAW decode, the interop matrix, data safety, learnability (5 new users) and trust in checks (20 images against FastRawViewer or RawTherapee).

**Open questions**
1. Who are the five learnability testers and the benchmark photographers? *Proposed:* you recruit them; I prepare the scripts and the timing sheet.
2. What tolerance counts as agreement in "trust in checks"? *Proposed:* clipped percentages within 0.5 percentage points, histogram shapes matching visually, peaking judged side by side.

---

