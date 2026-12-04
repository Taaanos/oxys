# Phase 2c: Design (Liquid Glass)

**Goal:** the app looks and feels made for macOS 27, so that it can be a candidate for an Apple Design Award (Visuals and Graphics, Interaction, Inclusivity). Liquid Glass is the main tool. The photo stays the most important thing on the screen. When v1.0 waits for this phase is G-14.

**The rule for glass.** Glass is for small controls and labels that float above the content. It is not for the content, and not for full-width panels of data. Glass blurs and bends what is under it. Use it only where the user does not need to see that part of the photo.

**Already on glass before this phase:** the rating corner (`⌥I`, M-06 "Changed later") and the truth badge when the info strip is off (V-05, commit `f81ab77`). Both use `.regular.tint(.black.opacity(0.35))` in a capsule, with a dark color scheme. No story measured their contrast, so D-01 measures them too.

**Not on glass, and why.** Do not propose these again without new facts.
- The canvas, and the grid cells with their badge strip. They are content. The canvas stays neutral gray (PRD). The grid has up to 10,000 cells, drawn as layers.
- `backgroundExtensionEffect` next to the inspector. It puts a blurred copy of the photo beside the canvas. Then the surround is not neutral, and it can bias exposure judgments.
- The empty state. Only the window background is behind it, so glass shows a flat gray shape.
- Glass buttons (`.buttonStyle(.glass)`) inside a glass panel. Apple advises against glass on glass.
- The toolbar, the inspector, popovers, menus and the Settings window. The system draws them on glass already. D-05 checks only the toolbar groups.

**Definition of done for a design story** (in addition to the general one):
- Contrast: text on the photo keeps 4.5:1, and marks keep 3:1, on every D-01 test frame. The D-01 report shows the values.
- Accessibility settings: check with Reduce Transparency, Increase Contrast and Reduce Motion on. With Reduce Motion on, no glass morph or materialize transition runs.
- Light and dark system appearance. Labels on the photo stay dark in both, because they sit on the neutral canvas. Window chrome follows the system.
- Speed: the window server composites glass, outside our process, so our signposts do not see its cost. Run `make perf-gate` before and after. No scenario can be worse than the run-to-run noise. Record `scrub`, `zoom` and `nav-held` once in Instruments (Animation Hitches). Idle CPU stays at the P-09 value.
- Everything on the cull loop is a cut, not an animation: cull keys, `←`/`→` and the overlay toggles (`F`, `H`, `S`, `I`). This is the PRD's "Instant means instant" and V-05.
- Screenshots before and after in `docs/design/`, on the D-01 test frames only, never on camera files.

**Order:** D-01 first, because each later story needs its measurement. D-11 and D-12 are spikes: each ends with a decision, and the code can be removed.

### D-01 · Contrast probe for labels on the photo

**Progress:** measured in dark appearance only; the Reduce Transparency, Increase Contrast and light runs are open

**Depends on:** M-18, V-05, P-01

> As the team, we want a measured contrast value for every label on the photo, so that we can change its material and know that it is still readable.

**Why:** M-18 computed 6.7:1 for a black plate at 70%. That calculation works only for a plate with a fixed opacity. Glass changes with the pixels under it, and it adapts its look to bright and dark content. So we must measure it on the screen.

**Scope**
- Test frames, made by a script into `TestData/design/` (git-ignored, no camera files): pure white, pure black, 18% gray, saturated yellow (the star color), saturated red, a fine black-and-white checker (the worst case for blur), and a frame that is half white and half black, with the edge under the corner labels.
- A bench scenario `contrast` in `PerfBench`. It opens each frame in Loupe and in Compare, turns on each label (info strip, rating corner, truth badge, auto-advance, peaking, clipping, EXIF panel, histogram, pane titles) and captures the window.
- A bench flag hides the text and the symbols of the labels, but keeps their background. Then the capture shows only the plate or the glass. The scenario writes the frame of each label, in window points, to a JSON file.
- `scripts/contrast-report.py`. For each label, it takes the brightest 1% of the plate pixels (the worst case for white text). It computes the contrast ratio against white, `Plate.secondary` and the mark colors (yellow star, `Plate.warning`, `Plate.reject`, the accent color). It writes `docs/design/contrast.md`: label, material, frame, worst plate luminance, ratio for each foreground, pass or fail.
- `make contrast` runs it. Run it with Reduce Transparency and Increase Contrast, each on and off.

**Acceptance criteria**
- [x] `make contrast` writes the report for every label on every test frame, in Loupe and in Compare. A label that the layout must show and that does not report itself is a `missing` row, and a fail.
- [x] The report has today's values: the black plates (6.7:1 for secondary text over white, as M-18 calculated) and the two glass capsules that already shipped (rating corner, truth badge).
- [x] A label that fails shows as a fail, and `make contrast` exits 1.
- [x] `scripts/contrast-report.py --selftest` checks the WCAG luminance math against known pairs (white on black is 21:1, `#767676` on white is 4.54:1, and M-18's 6.72:1), the shape mask and the 1% cut.
- [x] The probe writes nothing into the photo folders. The captures and the JSON go to `build/contrast/<time>/`. `scripts/contrast.sh` compares the names, sizes and dates of the frame folder before and after, and exits 1 on a change.

**Open questions**
1. How do we capture the window? The window server composites the glass and the Metal canvas, so `NSView.cacheDisplay` does not show them. **Decided:** `screencapture -l <window id> -o` from the script. The app and the script use a handshake in the output folder: the app writes `req-<n>.json` (window ID, image name) and waits for the image. The script captures. The terminal needs the Screen Recording permission once, as `make ui-walk` needs Accessibility. The app does not capture itself: an ad hoc signed app gets a new code hash at each build, so it would ask for the permission again after each build. Note: `screencapture` does not write a file whose name starts with a dot.
2. Which part of the plate counts? **Decided:** the brightest 1% of the pixels inside the shape, inset by 2 pt. The mask follows the shape (capsule, rounded rectangle, rectangle), so the corners of the box are not counted. Check on the white frame: inside the glass capsules, the median is L 0.181 and the brightest 1% is L 0.20, so the 1% value is the inside of the glass, not the rim.
3. Is the probe also a gate for later stories? **Decided:** yes. Each design story runs `make contrast` and puts the changed rows in its result.

**Decisions and checks**
- Test frames: `scripts/make-contrast-frames.py` writes seven sRGB TIFFs (deflate) of 6000 × 4000 px into `TestData/design/`: white, black, 18% gray (sRGB 118), the star yellow (`#FFD60A`), red, a checker of 2 px squares and a split frame (white left, black right). They carry Make, Model and DateTime, so the EXIF panel has rows. At 1:1 a frame fills the whole canvas, also each Compare pane, so every label sits on the frame and not on the gray surround.
- The split frame: the bench pans the edge under each label that is not on the middle of its canvas, and captures again. The strip is on the middle, so the first capture has the edge under it.
- Layouts: the strip at its last level (strip, EXIF panel, histogram), and the strip off (rating corner, truth badge). Peaking, highlight and shadow clipping and Auto-advance are on in both. The EXIF panel is a level of the strip, so it is not in the second layout. Grid's Auto-advance mark is not measured: Grid shows thumbnails, not a test frame.
- The overlays are analyzed (their labels need the numbers) but not painted: `LoupeView.paintsOverlays = false`. Otherwise the clipping overlay paints the white frame red, and no label is measured over white.
- Two captures per position: the plate capture (`ContrastProbe.blank`: each label's text and symbols at opacity 0) and the text capture, as the user sees it. The text captures can be the before and after screenshots of later stories. Compare's active ring is hidden in the plate capture: it covers the outer 4 pt of the strip, where no text sits.
- Each label reports its frame with `onGeometryChange` in the global space, its shape, its material and the inks drawn on it (`.contrastProbe(...)` after the plate, `.probeContent()` on the content). The scope (`loupe`, `select`, `candidate`, `inspector`) keeps two copies of a view apart: the inspector's histogram once removed Loupe's record. A view removes only its own record. With the probe off, both modifiers return the view as it is.
- The app resolves each ink in sRGB in the dark appearance (the high-contrast dark appearance when Increase Contrast is on), so the report uses the colors of this system and this accent color. The script blends an ink with alpha (secondary is white at 85%) over the plate in sRGB values, as the window server composites. That gives M-18's 6.7:1.
- The capture carries the display's profile; `sips -m` converts it to sRGB before the measurement.
- Text keeps 4.5:1, a mark 3:1. The inks of each label say which is which (for example the truth badge: white text, a warning triangle as a mark). The histogram's clipped percents are text. Compare's differing EXIF values in the warning tint are text; in Loupe the strip uses that tint only for icons.
- Each combination of appearance, Reduce Transparency and Increase Contrast writes its rows to `docs/design/contrast/<combination>.tsv`; `docs/design/contrast.md` is made from all of them. A run replaces only its own combination.
- The probe changes view settings that the app remembers (info level, histogram, rating corner, Auto-advance, inspector). `scripts/contrast.sh` saves them first and puts them back on exit, also when the run is stopped.
- One run: 58 positions, 116 captures, about 5 minutes. Two runs gave the same values to two decimals.

**Result (3 Oct 2026, Apple M4, window 1470 × 923 pt at 2x, dark appearance, Reduce Transparency and Increase Contrast off).** 31 of 105 rows fail. The full table is in [docs/design/contrast.md](../design/contrast.md).
- Black plates (70%): the worst plate is `#4C4C4C` (L 0.072) on the white frame. Secondary text 6.7:1, white 8.5:1, star 6.0:1, reject 3.0:1. They pass on every frame.
- Glass capsules (`.regular`, black 35%): the worst plate is about `#7C7C7C` (L 0.20) on the white frame, almost three times as bright as a black plate. Truth badge: white text 4.1:1, warning triangle 1.8:1. Rating corner: secondary text (the word "Rejected") 3.5:1, star 2.9:1 (3.0:1 in Compare), reject mark 1.5:1. The reject mark fails even on the 18% gray frame (2.6:1). These are the inputs for D-02/Q1.
- Older fails that the probe found, not from glass: the histogram's clipped highlight percent in orange is text at 3.8:1 (D-04); Compare's differing EXIF values in the warning tint are text at 3.8:1 (D-11); the active dot of the Compare pane title in the accent color is a mark at 2.1:1 (D-02/Q4).
- Open: runs with Reduce Transparency on, with Increase Contrast on, and in the light appearance. Each one needs a change in System Settings, then `make contrast`.

### D-02 · Glass for the badges on the photo

**Progress:** built; contrast passes in the dark appearance; the perf gate and the accessibility-setting runs are open

**Depends on:** D-01

> As a photographer, I want all small labels on the photo to look like one family, so that the screen looks calm and finished.

**Why:** two labels are glass now, and the others are black plates. The truth badge (glass) sits directly above the Auto-advance plate (black), so one stack has two materials. That looks like a mistake.

**Scope**
- One modifier, `glassPlate(in:)`, in `InfoPlate.swift`. It sets the glass, the tint, the white foreground and the dark color scheme in one place. `RatingCorner` and `TruthBadgeView` use it instead of their own copies.
- Move to `glassPlate`: `AutoAdvanceBadge` (Loupe, Compare and Grid), `PeakingBadgeView`, `ClippingReadout` and Compare's `PaneTitle`.
- Shapes: a capsule for a label of one line. A rounded rectangle for the clipping readout (two or three lines).
- A `GlassEffectContainer` around each group of labels that sit near each other: bottom right (truth badge, auto-advance) and bottom left (rating corner, peaking, clipping). Then the system draws each group in one pass, and blends shapes that touch.
- A label appears and disappears with a cut (`.glassEffectTransition(.identity)`), because its toggle is on the cull loop.
- `infoPlate()` stays for the info strip, the EXIF panel, the histogram, the extract panel and the grid badge strip, until their stories.

**Acceptance criteria**
- [ ] Every label that moved passes D-01 on every test frame, with the accessibility settings on and off. (Dark appearance, both settings off: all 105 rows pass. The other combinations are open.)
- [x] The tint has one value in the code (`glassPlate`), and every glass label uses it.
- [x] In Loupe, Compare and Grid, the auto-advance mark and the truth badge have the same material. (Grid by code; the probe does not measure Grid.)
- [ ] `F`, `S` and `⇧I` show and hide their labels in the next frame, with no materialize animation. `peaking-still`, `clipping-still` and `overlays` are not slower than before.
- [ ] With every label on: no new hitches in `scrub`, `zoom` and `nav-held`.
- [x] The VoiceOver labels do not change. (Same strings, by code review.)

Still open: the cut check for `F`, `S` and `⇧I` (the code uses `.glassEffectTransition(.identity)`, not yet seen on screen), the `perf-gate` comparison and the Instruments hitch recording. A first warm gate run on `real-drone-840` was stopped before the "after" half finished, so there is no comparison yet.

**Open questions**
1. Tint strength? *Proposed:* keep black at 35% if D-01 passes. If not, use the smallest value that passes on the white frame, the same for every label.
2. `.regular` or `.clear` glass? Apple suggests `.clear` over media, with a dimming layer under it. *Proposed:* `.regular`, because it gives more contrast with no extra layer. Measure `.clear` once with D-01 and record the values.
3. Peaking and clipping stack at the bottom left with fixed offsets (`padding(.bottom, 34)` and `74`), and the rating corner uses the same corner when the strip is off. *Proposed:* one `VStack` in the container, with no fixed offsets. That also keeps the stack correct when the strip height changes.
4. The Compare pane title is the only label at the top. Glass or plate? *Proposed:* glass, so that all labels are one family.

**Decisions and checks**
- Q1 **Decided:** black at 50%, not 35%. At 35% the moved labels fail on the white frame (worst plate L 0.205: secondary text 3.4:1, star 2.9:1, warning triangle 1.8:1, reject mark 1.4:1). At 50% the worst plate is L 0.119 (secondary 5.0:1, star 4.3:1 in Loupe, reject 3.1:1). The reject mark is the limit: about 48% is the least that passes. One value for every glass label: `Plate.glassOpacity`.
- Q2 **Decided:** `.regular`. `.clear` with the same 50% tint measured on the white frame: worst plate L 0.305, secondary text 2.5:1, star 2.0:1, reject 1.4:1, so every label fails.
- Two colors changed so that the marks keep 3:1 on glass: `Plate.reject` from `(1, 0.42, 0.40)` to `(1, 0.62, 0.60)`, and `Plate.warning` from system orange to `(1, 0.68, 0.20)`. They are shared with the info strip, the histogram and Compare's EXIF line, so the two D-01 fails that were not glass are gone too (the histogram's clipped percent 3.8 to 4.6:1; the Compare EXIF value 3.8 to 4.6:1). D-04 and D-11 need no color change for them.
- Q3 **Decided:** `PhotoLabels` (new file) is a column with the info strip: two `GlassEffectContainer`s above the strip, left (clipping, peaking, rating corner) and right (truth badge, auto-advance). No fixed offsets. The `⌥H` popover anchor is the bottom-left of that area. `ClippingLabel.stackedOverPeaking` is removed.
- Q4 **Decided:** glass capsule for the Compare pane title. Its active dot was the accent color, a mark at 1.0:1 on glass (2.1:1 on the old plate); it is now white, and the filled or empty circle already says which pane is active.
- `glassPlate(in:)` sets white foreground, dark color scheme, `.regular.tint(Plate.glassTint)` and `.glassEffectTransition(.identity)`. The clipping readout uses a rounded rectangle (12 pt); the others use a capsule. `TruthBadgeView` no longer knows the strip: the caller shows it only when the strip is off.
- `ContrastProbe.Material` now writes its label from `Plate.opacity` and `Plate.glassOpacity`, so the report names the real tint.
- Result: `docs/design/contrast.md`, all 105 rows pass (dark appearance, Reduce Transparency and Increase Contrast off). Screenshots before and after on the test frames: `docs/design/d-02/`.
- A Library test (`aFolderThatVanishesMidSessionKeepsEveryDecisionInMemory`) failed once in a full `make test` and passed alone, three times, and on the previous commit. Not related to this change; it looks like a timing flake under load. (Found later: a real race in the folder-watcher path, fixed. See M-10, Decisions.)


### D-03 · Glass for the floating panels

**Progress:** , checks open

**Depends on:** D-02

> As a photographer, I want the cheat sheet, the editor chooser and the extract panel to look like the system's own popovers.

**Why:** macOS 26 and later draw popovers, menus and sheets on glass. Our three panels use `.regularMaterial` or the black plate, with a custom shadow. Next to the `⌥H` popover, which the system draws, they look one release old.

**Scope**
- `CheatSheetView` and `EditorChooserView`: `.glassEffect(.regular, in: .rect(cornerRadius: 12))` instead of `.regularMaterial`. Remove `.shadow(radius: 24)`, because glass draws its own edge and depth. They follow the system appearance, as window chrome does.
- Keep the dim backdrop (black at 35%). It shows that the panel is modal, and a click outside still closes it.
- `ExtractPlate`: `glassPlate` in a rounded rectangle. It stays dark, because it sits on the canvas. Its Cancel and Done buttons keep their standard style (no glass on glass).
- The panels appear and disappear with `.glassEffectTransition(.materialize)`. With Reduce Motion on, they use a cut. These panels are not on the cull loop.
- The highlighted row in the chooser keeps its accent background.

**Acceptance criteria**
- [ ] `?`, `⌥⌘E` and `⇧⌘E` open the panels, and their keys work as before (the `CommandCenter` routing does not change).
- [ ] The cheat sheet and chooser text keeps 4.5:1 in light and dark appearance: over Grid thumbnails, and over the white and checker frames in Loupe.
- [ ] With Reduce Motion on, the panels appear and disappear with a cut.
- [ ] With Reduce Transparency on, the panels are opaque (the system does this; check it).
- [ ] VoiceOver: the panels are still modal containers with the same labels. (VoiceOver: not checked, by decision 4 Oct 2026)

**Open questions**
1. Keep the dim backdrop? Apple's popovers do not dim. *Proposed:* yes. These panels take all the keys, so the screen must show that the photo is not active.
2. Should the extract panel follow the system appearance, as chrome does? *Proposed:* no. It sits on the canvas, with the other labels.

**Decisions and checks**
- Q1 **Decided:** keep the dim backdrop (black at 35%), as proposed.
- Q2 **Decided:** the extract panel stays dark, as proposed. It uses `glassPlate(in: .rect(cornerRadius: 10), transition:)`; `glassPlate` has a new `transition` parameter that defaults to `.identity`, so the badges still cut.
- `CheatSheetView` and `EditorChooserView`: `.glassEffect(.regular, in: .rect(cornerRadius: 12))` inside a `GlassEffectContainer`; `.shadow(radius: 24)` removed. The key routing is not touched.
- Transition: `.materialize`, or `.identity` with Reduce Motion on. `FolderView` animates the three show flags with `.smooth(duration: 0.25)`, or with no animation under Reduce Motion, because a glass transition runs only inside an animation.
- Checked: `make build` has no warnings; `make test` passes, except `aFolderThatVanishesMidSessionKeepsEveryDecisionInMemory` (the known timing flake from D-02; fixed later, see M-10, Decisions).
- Not checked yet (quick run only): the opening and closing on screen, `make contrast` for the three panels in light and dark, Reduce Motion, Reduce Transparency and VoiceOver. (VoiceOver: not checked, by decision 4 Oct 2026)

### D-04 · The write banner as a floating glass notice

**Progress:** , not checked on screen

**Depends on:** D-03

> As a photographer, I want a write problem to show as a clear notice below the toolbar, so that I see it at once and it does not look like a broken toolbar.

**Why:** the banner is a full-width strip of material, with a line under it, directly below the toolbar. In macOS 26 and later the toolbar floats. A solid strip under it is the old design, and it looks like a part of the toolbar.

**Scope**
- `WriteBanner` (`FolderView.swift`) becomes a glass panel: inset from the window edges, centered at the top, below the toolbar. When `⇥` hides the toolbar, it sits at the top edge with the same inset. Maximum width about 640 pt. The message wraps to two lines.
- The warning triangle uses multicolor rendering (yellow with a black mark), so it is not color alone. The check mark for a saved copy stays.
- Retry, Save Decisions To… and Dismiss are standard buttons inside the panel.
- It never takes focus and never blocks a key (M-11).
- It appears with materialize, and with a cut when Reduce Motion is on.

**Acceptance criteria**
- [ ] Each case (read-only folder, write failed, saved copy) shows the new panel with the correct buttons.
- [ ] The panel never covers the toolbar or the subtitle (the photo count).
- [ ] With the chrome hidden (`⇥`), the panel sits at the top edge with the same inset.
- [ ] VoiceOver announces the message as before. (VoiceOver: not checked, by decision 4 Oct 2026)
- [ ] The text keeps 4.5:1 in light and dark appearance, over Grid thumbnails and over the white frame in Loupe.

**Open questions**
1. Should a "saved copy" notice (good news) close by itself after some seconds? *Proposed:* no. M-11 decided that the banner stays until Dismiss. This story changes only how it looks.

**Decisions and checks**
- Q1 **Decided:** no auto-close, as proposed.
- `WriteBanner` is a `GlassEffectContainer` with `glassPlate(in: .rect(cornerRadius: 14))`: the same dark glass as the other notices, so the text keeps its contrast over any frame (D-01). Not the system appearance, because it sits on the photo. Max width 640 pt, 12 pt inset from the sides and the top. The overlay sits in the safe area, so it is below the toolbar; with `⇥` the safe area is empty and the inset is the same.
- Layout: icon, then the message (up to three lines) with the buttons in a row under it, so the message has the full width. Buttons are standard.
- The warning triangle is palette-rendered: black mark on `Plate.warning` (yellow). The saved-copy check mark stays.
- Transition: `.materialize`, or `.identity` with Reduce Motion on. `FolderView` animates on `banner != nil` with `.smooth(duration: 0.25)`, or with no animation under Reduce Motion.
- The VoiceOver label, the announcement and the focus behavior are not changed.
- Checked: `make build` has no warnings. Not checked yet: the three cases on screen, the position with `⇥`, `make contrast` for the panel, Reduce Motion and VoiceOver. (VoiceOver: not checked, by decision 4 Oct 2026)

### D-05 · The toolbar on macOS 27

**Progress:** , not checked on screen

**Depends on:** M-13

> As a photographer, I want each group in the toolbar to be one idea, so that I understand it at a glance.

**Why:** macOS 26 and later put adjacent toolbar items on one shared glass shape. Unrelated items on one shape look like one control. The filter and inspector buttons also show their state only with a filled symbol and a VoiceOver value.

**Scope**
- Look at the toolbar in the live app (light, dark, full screen, `⇥`), and record what the system groups.
- Use `ToolbarSpacer` to separate unrelated items: the mode picker; the filter-bar toggle; the inspector toggle at the trailing edge, where Mac apps put it.
- The filter-bar and inspector buttons become `Toggle`s with the button style, so the system draws the on state on the glass. They still run the command through `model.commands.perform`, so the menus and the keys do not change.
- Check `WindowToolbarCollapser` and `toolbarVisibility` with the glass toolbar: no flash and no gap when `⇥` hides it.
- The title and subtitle stay: the folder name and the count (PRD).

**Acceptance criteria**
- [ ] Each glass group holds one idea: mode, filter, inspector.
- [ ] The filter-bar and inspector toggles show the on state the system way, and VoiceOver reads it. (VoiceOver: not checked, by decision 4 Oct 2026)
- [ ] Toolbar customization (Customize Toolbar…) still works, and the default set does not change.
- [ ] `⇥` hides and shows the toolbar with no gap or flash, in a window and in full screen.

**Open questions**
1. Put the inspector toggle in the inspector's own toolbar section, as some system apps do? *Proposed:* no. It must work while the inspector is closed, so it stays in the window toolbar, at the trailing edge.
2. Show a count on the filter toggle when the filter narrows? *Proposed:* no. The subtitle already says "312 of 1,204 shown", and the filled symbol shows that a filter is on.

**Decisions and checks**
- Q1 **Decided:** no, as proposed. The inspector toggle stays in the window toolbar, at the trailing edge (`placement: .primaryAction`).
- Q2 **Decided:** no count, as proposed.
- Order is now: mode picker, `ToolbarSpacer(.fixed)`, filter toggle, `ToolbarSpacer(.flexible)`, inspector toggle. Each glass group holds one idea. The default set of items does not change.
- The filter and inspector items are `Toggle`s with `.toggleStyle(.button)`. `isOn` reads `model.showFilterBar` and `model.showInspector`; the setter runs `model.commands.perform`, so the menus and keys are unchanged. The filter symbol still fills when the filter narrows. The manual `accessibilityValue` is removed, because the toggle gives the on/off value itself.
- `WindowToolbarCollapser` and `toolbarVisibility` are not changed.
- Checked: `make build` has no warnings. Not checked yet: the groups on screen (light, dark, full screen), the on state, VoiceOver, Customize Toolbar…, and `⇥` with no gap or flash. (VoiceOver: not checked, by decision 4 Oct 2026)

### D-06 · The filter bar under the toolbar

**Progress:** , partly checked

**Depends on:** D-05, M-20

> As a photographer, I want the filter bar to be a part of the toolbar, so that Grid scrolls under it, as Finder does.

**Why:** the bar paints `.background(.bar)` and a divider: a solid strip under a floating glass toolbar. The macOS 26 way is a bar that shares the toolbar's scroll edge effect. Content scrolls under it and becomes soft at the edge.

**Scope**
- Spike first (about an hour): `.safeAreaBar(edge: .top)` with the bar, and no background or divider. Check that the scroll edge effect reaches Grid, which is an AppKit `NSScrollView` inside an `NSViewRepresentable`. If it does not, try the AppKit way: an `NSTitlebarAccessoryViewController` with `preferredScrollEdgeEffectStyle` (macOS 26.1).
- Loupe and Compare: the photo must not go under the bar. Today the bar is layout (the `VStack` in `FolderView`), so the canvas becomes smaller and Fit uses the area under the bar. Keep that, as V-20 does for the film strip.
- The dim when the filter is off (opacity 0.6) stays.
- `⌘F` into the search field and `Esc` back to the image do not change.

**Acceptance criteria**
- [ ] In Grid, the thumbnails scroll under the bar with a soft edge, in light and dark appearance.
- [ ] In Loupe and Compare at Fit, no pixel of the photo is under the bar.
- [ ] The search field, the toggles and the pickers keep their keyboard and VoiceOver behavior (M-20). (VoiceOver: not checked, by decision 4 Oct 2026)
- [ ] `\` and `⇥` still hide and show the bar. With the chrome hidden, an open bar still keeps the titlebar strip (the `FolderView` comment).
- [ ] The `grid` scenario is not slower.

**Open questions**
1. What if neither way reaches the AppKit grid? *Proposed:* keep today's bar, but remove the divider and use the window background, so that the bar and the toolbar look like one surface. Record the result.
2. Soft or hard edge? *Proposed:* the system's automatic style.

**Decisions and checks**
- Q2 **Decided:** the automatic edge style, as proposed.
- The bar is `.safeAreaBar(edge: .top, spacing: 0)` on the Grid/Loupe/Compare stack in `FolderView`, with no background and no divider in `FilterBar`. The photo area is still inset by the bar, so Fit uses the space under it.
- Checked on screen: in Loupe at Fit the photo starts right under the bar, with no pixel under it.
- Side fix: the Grid's right section inset is 18 pt (was 8), so the scroller knob does not sit on the last column.
- Checked on screen: Grid looks right with the bar and the new inset. Q1 (fallback) is not needed.
- `perf-bench grid` on 24mp-1000: `grid-frame-ms` p50 16.67, p95 16.67, max 34.3 (one frame). No before run was made, so this is not a comparison; the full `perf-gate` is still to run.
- Not checked yet: Compare, light vs dark edge, VoiceOver and keys in the bar, `\` and `⇥` with the chrome hidden. (VoiceOver: not checked, by decision 4 Oct 2026)

### D-07 · Glass for the EXIF panel and the histogram

**Progress:** , not measured (D-01 gives no valid numbers in this session; see the story)

**Depends on:** D-02

> As a photographer, I want the EXIF panel and the histogram to match the other labels, with no loss in how accurately I read them.

**Why:** after D-02, these two and the info strip are the last black plates on the photo. They are larger and they hold data. The histogram is an instrument: its gray fill (white at 35%) is drawn relative to the plate. If the plate changes with the photo, the same data can look different.

**Scope**
- The EXIF panel (`ExifPanel` in `LoupeScreen.swift`): `glassPlate` in a rounded rectangle. The focused row keeps its accent highlight.
- The histogram in the Loupe corner (`HistogramView`; the inspector copy does not change): `glassPlate` in a rounded rectangle.
- Measure each one with D-01 and decide each one alone. If one fails, it keeps `infoPlate()`, and the story records the values.

**Acceptance criteria**
- [ ] D-01 passes for the EXIF text and for the histogram text (clipped percents, source).
- [ ] The histogram fill and the three channel lines have 3:1 against the brightest plate pixel on the white, black and checker frames.
- [ ] The focused EXIF row is still clear (accent at 60%), and `⌘C` still copies it.
- [ ] The corner histogram updates with no new hitches in `scrub`.

**Open questions**
1. Is a histogram on glass a good idea at all? *Proposed:* try it. Keep the plate if the fill does not get 3:1 on the checker frame.
2. The same tint as the badges, or a darker one for these larger panels? *Proposed:* the same, unless D-01 fails. A second tint is a second rule to remember.

**Decisions and checks**
- Q1 **Decided:** try it, as proposed. Keep the plate for a panel if D-01 or the 3:1 fill check fails.
- Q2 **Decided:** the same tint as the badges (`Plate.glassTint`), as proposed.
- `ExifPanel` uses `glassPlate(in: .rect(cornerRadius: 12))`; the focused-row accent highlight is not changed. The Loupe corner histogram is `HistogramView(onPhoto: true)`, glass with the same shape. The inspector copy keeps `infoPlate()` (the default, `onPhoto: false`). The probe entries are now `.glass` with a 12 pt corner.
- Checked: `make build` has no warnings.
- **Not measured.** `make contrast-quick` fails every label with about the same low values (secondary 1.66 on white), and it fails the same way on the code before this change, including the D-02 badges that passed before. So the probe gives no valid numbers in this session. Do not read the D-07 rows as results. Find out why the capture is wrong (display, permission or appearance), then run D-01 for `exif-panel` and `histogram` and decide each panel alone.
- Not checked yet: the 3:1 fill and line check on the white, black and checker frames, the focused EXIF row, `⌘C`, and `scrub`.

### D-08 · Corners concentric with the window

**Progress:** , partly checked (window and inspector checked by eye; full screen and the glass labels see the story)

**Depends on:** D-02, V-08

> As a photographer, I want shapes near the window corners to follow the window's curve, so that the window looks made as one piece.

**Why:** in macOS 26 and later, windows have larger corner radii. A shape with a small fixed radius near a large window corner looks wrong there. `ConcentricRectangle` and `.rect(corners: .concentric)` get the radius from the container: the container's radius less the inset.

**Scope**
- Compare panes: the clip shape and the active ring (today `RoundedRectangle(cornerRadius: 4)`, 6 pt from the window edge). The outer corners are concentric with the window. The inner corners, between the panes, stay small.
- The glass labels in the window corners (D-02): rounded rectangles become concentric. Capsules stay capsules.
- In full screen the window corners are square. Set a `minimum`, so that the shapes do not become sharp.

**Acceptance criteria**
- [ ] In a window, the outer corners of the Compare panes and the ring follow the window curve, with the same gap all around.
- [ ] In full screen, the corners use the minimum radius.
- [ ] With the inspector open, a pane corner next to the inspector is not at a window corner, and does not use the window radius.
- [ ] Screenshots before and after in `docs/design/`.

**Open questions**
1. Does `ConcentricRectangle` find the window's corner on macOS 27 with no help? *Proposed:* check this first. If it does not, set `.containerShape` on the root view with a radius measured from a screenshot, and record it. I know of no public API for the window's corner radius.

**Decisions and checks**
- Q1 **Decided:** no. `ConcentricRectangle` does not find the window's corner on macOS 27: with no help the pane corners stayed at the minimum, and with a `.containerShape` on the Compare view the ring was still not concentric. So the radii are set by hand. `Plate.windowRadius` is 26 pt, about what a window with a toolbar shows in a screenshot (not measured with a tool). A pane corner at a window corner takes 26 less the 6 pt gap, so 20 pt. Every other corner keeps `Plate.paneRadius`, 4 pt.
- `CompareScreen` builds one `UnevenRoundedRectangle` for each pane (clip and ring, `strokeBorder` as before). The select's bottom leading corner and the candidate's bottom trailing corner are at the window corners. The top corners join them only when the chrome is hidden (`⇥`), because the toolbar is above them otherwise. With the inspector open the candidate's trailing corners keep 4 pt. In full screen, tracked with the full-screen notifications, all corners keep 4 pt.
- Checked by eye, windowed, on a 3-photo folder: the ring follows the window curve at the bottom leading corner with an even gap (`docs/design/d-08/after-corner-bottom-left.png`). With the inspector open, the bottom trailing corner of the candidate stays small (`after-corner-bottom-right-inspector.png`). In full screen all four corners are 4 pt and none is sharp.
- **Glass labels: not changed.** The labels sit 12 pt inside a pane that is 6 pt inside the window, so a concentric radius is 8 pt for the bottom label and 14 pt in Loupe. The labels use 12 pt now; the difference is under 4 pt and a second radius is a second rule. Say if you want them to follow the corner exactly.
- Not done: "before" screenshots (the 4 pt radius is in the git history), and the full-screen and chrome-hidden cases have no screenshot.

### D-09 · The app icon in every appearance

**Progress:** , partly checked (build and sheets done; your eye on 16 px and on the Dock, Finder and Spotlight is open; see the story)

**Depends on:** none

> As a Mac user who chooses Dark, Clear or Tinted icons, I want the Oxys icon to look designed for my choice.

**Why:** the icon is one flat bird layer on black (`AppIcon.icon`, made by `scripts/export-app-icon.py`). The system puts glass on that one layer, so the eye, the beak and the feather marks get no depth of their own. Icon Composer uses separate layers for depth and highlights, and it can hold a variant for each appearance. The icon is the first thing a judge sees.

**Scope**
- `export-app-icon.py` writes several layers from the SVG parts in `make-icon-moods.py`: body, feather marks, eye (with its highlight), beak. Each layer has its own glass setting.
- Look at the icon in Default, Dark, Clear (light and dark) and Tinted (System Settings > Appearance > Icon and widget style), in the Dock, in Finder and in Spotlight. Add a variant for an appearance only where the default does not work.
- `scripts/icon-size-sheet.py` makes a sheet at 16 to 128 px for each appearance.

**Acceptance criteria**
- [x] `make build` builds the icon with no asset catalog warning.
- [ ] The eye stays the focus at 16 px and 32 px in every appearance.
- [ ] In Clear and Tinted, the bird shape is clear, and the black fill does not become a gray blob.
- [x] `docs/design/icon.md` holds the sheets and the choices.

**Open questions**
1. Who decides the look? *Proposed:* I export the layers and the sheets, and you judge them by eye. Icon Composer shows each appearance before a build.
2. How many layers? *Proposed:* four (body, feather marks, eye, beak). More layers make the 16 px icon busy.

**Decisions and checks**
- Q1 **Decided:** as proposed. `scripts/icon-appearance-sheet.py` renders the six appearances at 128 to 16 px with `ictool` (Icon Composer's command-line renderer), so the sheets need no screen capture.
- Q2 **Decided:** four layers, as proposed, each in its own group. Glass on body and eye; marks and beak stay matte.
- One variant only: in Clear, the eye and the beak blend with multiply and the eye has no glass, because the pupil went mid-grey on a mid-grey tile. Details in `docs/design/icon.md`.
- Checked: the black fill does not become a gray blob in Clear (the tile is mid-grey, the bird is clear).
- **Open:** "the eye stays the focus at 16 px and 32 px". At 32 px it holds in all six. At 16 px it is a speck even in Default, and weak in Clear light. This is your call by eye. Also not looked at: the Dock, Finder and Spotlight with the real System Settings choices.


### D-10 · Symbols in the menus

**Depends on:** M-05, M-23

> As a photographer, I want the menu items I use most to show the same symbol as the screen, so that I learn the app faster.

**Why:** this is macOS 27 design, not glass. macOS 26 and later show symbols next to many standard menu items. Our own menus (Photo, Filter and our View items) show none, so they look less finished next to the system items. The command table is the one source for the menus, the keys and the cheat sheet, so one field can give a command its symbol everywhere.

**Scope**
- An optional `symbol` field in the command table (`Commands`). `TableItems` uses `Button(title, systemImage:)` when it is set.
- Use the symbol that the screen already shows: `xmark.circle` for reject, `scope` for peaking, `sidebar.trailing` for the inspector, `line.3.horizontal.decrease.circle` for the filter bar, and so on. A command with no clear symbol gets none.
- The toolbar items read the same field, so each symbol is defined once.

**Acceptance criteria**
- [ ] Every command with a symbol shows it in its menu. The others show none. No item loses its key equivalent.
- [ ] A unit test checks that every symbol name in the table exists (`NSImage(systemSymbolName:accessibilityDescription:)` is not nil).
- [ ] The cheat sheet does not change (text only).
- [ ] VoiceOver reads the menu items as before. (VoiceOver: not checked, by decision 4 Oct 2026)

**Open questions**
1. Which items get a symbol? *Proposed:* only items whose symbol already shows on the screen or in the toolbar. A symbol on every row is noise.
2. The five rating items ("1 Star" to "5 Stars") would all show the same star. *Proposed:* no symbol on them; reject, the labels and the overlays get one. Check how the system menus look next to them before the build.

**Decisions (built)**
- `Command.symbol` is an optional field. `TableItems` shows it through `MenuTitle` (a `Label`, or plain text when nil). The toolbar Filter Bar and Inspector items read it from the table; the filled Filter Bar symbol (a filter is narrowing) is the table symbol plus `.fill`.
- Eight commands have a symbol: Reject and Clear Filter (`xmark.circle`), Focus Peaking (`scope`), Highlight and Shadow Clipping (`sun.max.fill`, `moon.fill`), Show Inspector (`sidebar.trailing`), Show Filter Bar (`line.3.horizontal.decrease.circle`), Auto-Advance (`forward.end.fill`). Open question 1: as proposed. Open question 2: the rating items get none (a test checks this).
- Tests: every symbol name resolves to an SF Symbol. The cheat sheet reads titles only, so it is unchanged.
- Not checked by eye: how the menu draws a symbol on a toggle item next to its checkmark, and VoiceOver on the menu. Check both on the next UI pass. (VoiceOver: not checked, by decision 4 Oct 2026)


### D-11 · Spike: the info strip as a floating glass bar

**Progress:** glass kept; `⇧I` toggle 9 ms slower, full `make contrast`, the morph and the 20-frame comparison not done

**Depends on:** D-01, D-02

> As a photographer, I want to know if a floating glass strip shows more of the photo and still reads well, before we change the label I see most.

**Why:** the strip is a full-width black band over the bottom of the photo. Today I think that it should stay a plate: it holds dense data, and a full-width sheet of glass is a pattern Apple moved away from. But a floating, inset bar, like QuickTime Player's controls, shows more of the photo's edges and matches the other labels. It is worth a try, with a clear gate.

**Scope**
- Behind a debug default (`OxysInfoStripStyle=glass`): the strip is a glass bar, inset 12 pt from the window edges, with the same height and content as today. In Compare, one bar for each pane.
- Try a morph with `glassEffectID` when `I` turns the strip off and the rating corner takes its place. `I` is not a cull key, so a short morph can be acceptable. With Reduce Motion on, it is a cut.
- Measure with D-01 and the perf gate. Use it for one real culling session.

**Acceptance criteria** (the gate)
- [ ] D-01 passes for all text in the strip on every frame, including the warning tint and Compare's EXIF differences (bold, underlined, warning tint).
- [ ] `cull` (`cull-feedback` p95) and `overlays` are not worse. No new hitches in `scrub`.
- [ ] You compare it with the plate, side by side, on 20 real frames, bright and dark.
- [ ] The story records the decision: keep the plate and remove the flag, or make glass the default and remove the flag.

**Built so far**
- `defaults write dev.oxys.Oxys OxysInfoStripStyle glass` makes `InfoStrip` a glass bar (`glassPlate`, 12 pt corner radius, 12 pt inset on all three sides). Same height and content; Compare uses the same view, so each pane has its own bar. Default is still the plate. Open question 1: as proposed (full width less the inset). The D-01 probe name `info-strip` is kept, with the `.glass` material.
- `OxysInfoStripStyle=glass-split` (tried after the first look at the full-width bar): two capsules in one `GlassEffectContainer`, the state (name, pair, decision, note, zoom) at the leading edge and the truth badge at the trailing edge, so only the inner edges move on `→`. Probes: `info-strip` and `info-strip-truth`. Compare's EXIF line sits in the left capsule and may need to truncate in a narrow pane; not checked.
- First look at `glass-split`: with a rating the left capsule grew and the filename moved. Fix, from the user's proposal: with the strip on, the stars lead the left capsule, always drawn (empty at 0), in a slot as wide as five stars. With the strip off, `⌥I` (`info.rating`) keeps the rating in the corner, as before. A reject ("Rejected") or a color label can still be wider than five stars and move the filename; not checked by eye.
- Preference after a first look (3 Oct): for the `I` strip, the split capsule with the stars first is preferred to the plate and to the full-width bar. This is not the gate decision: D-01, the perf gate and the 20-frame comparison are still open.
- Gate, measured 3 Oct on `real-drone-840` (`make perf-bench`, 3 runs): `cull` is the same (`cull-feedback` p95 43.0 plate, 44.3 split; both over the 16.7 ms limit, so that limit already failed before D-11). `scrub` `key-to-frame` p95 51.6 plate, 42.8 split, no new hitch. `overlays` is worse: `info.histogram` p95 about 25 ms plate, 34 ms split, 28 ms for the full-width bar (also over 16.7 before). Removing the `GlassEffectContainer` did not change it, so the cost is the glass layers on the toggle. `make contrast-quick` first failed Compare's differing EXIF text in amber on glass (3.38:1); new ink `Plate.warningText` (1, 0.86, 0.50) for that text, and the probe passes on white and yellow. The full `make contrast` has not run.
- Not done: the `glassEffectID` morph on `I` (open question 2), the D-01 run, `cull` and `overlays` perf gates, the 20-frame side-by-side and the real session. The decision (keep the plate or make glass the default) is not made.

**Decision (3 Oct)**
- Glass is the default and the only style; the `OxysInfoStripStyle` flag, the plate strip and the full-width bar are removed. The strip is two capsules in one `GlassEffectContainer`: the stars first (always drawn, in a slot as wide as five stars), the filename, the note and the zoom at the leading edge, and the truth badge at the trailing edge. `⌥I` still shows the rating in the corner while the strip is off. Open question 1: the user chose content-width capsules over a full-width bar, because they show more of the photo. Open question 2: no morph. The strip appears and disappears with a cut, as the other glass labels do.
- Accepted cost: `overlays` `info.histogram` p95 about 25 to 34 ms. It was over 16.7 ms before D-11, and the toggle is not on the cull loop. If P-xx work reduces glass layers later, this is the first place to look.
- Not done: the full `make contrast` (only `contrast-quick` on white and yellow), the 20-frame comparison, one real session, and the check that a reject or a color label does not move the filename.

**Open questions**
1. Width: the full width less the inset, or only as wide as the content? *Proposed:* the full width less the inset, so that the truth badge text keeps its place at the right end.
2. Morph on `I`? *Proposed:* try it. Remove it if the change starts later than the next frame.

### D-12 · Spike: a glass HUD for commands with no visible result

**Progress:** ; gate open (nothing run or seen on screen yet: contrast, Reduce Motion, idle CPU, one-session decision)

**Depends on:** D-02

> As a photographer with the chrome and the strip hidden, I want a short sign that a key worked when nothing else on the screen changes.

**Why:** with the chrome hidden, some commands change nothing on the screen: `⌘C` on an EXIF row, `⌘L` (filter on or off) with the filter bar and the subtitle hidden, a zoom step with the strip off. VoiceOver users already hear an announcement for most of them. A short HUD shows the same phrase to every user. That is Inclusivity: the same feedback for all.

**Scope**
- One HUD view: a glass capsule at the top center of the canvas, with the announcement text. It shows for about 1.2 s, then fades out. It appears with a cut, never takes focus and never blocks a key. A new HUD replaces the old one at once.
- It uses the existing announcement phrases (`AppModel.announce`, `CompareController.announce`), only for a fixed list of commands with no visible result. Never for cull keys or `←`/`→`, because their result is already on the screen.

**Acceptance criteria** (the gate)
- [ ] Each command on the list shows the HUD. Cull keys and navigation never show it.
- [ ] With Reduce Motion on, there is no fade: the HUD disappears with a cut.
- [ ] D-01 passes for the HUD text.
- [ ] After the HUD is gone, idle CPU is at the P-09 value again (the fade timer stops).
- [ ] You use it for one session, and the story records the decision: keep it or remove it.

**Open questions**
1. Do we want it at all? The PRD says "Feedback without interruption", and a HUD that shows too often is an interruption. *Proposed:* try it for one session, then decide.
2. Which commands? *Proposed:* `⌘C` copy, filter on, off and clear, a sort change, zoom steps when the strip is off, and Compare's linked zoom (`⇧Z`).
3. A setting to turn it off? *Proposed:* not at first. Add one only if the spike keeps the HUD.

**Build notes (not yet verified on screen)**
- `HUD.swift`: one shared `HUD` state and `HUDView`, an overlay on `FolderView`. A glass capsule at the top center, 1.2 s, appears with a cut, fades out in 0.3 s (cut with Reduce Motion), hit testing off, hidden from VoiceOver (it already hears the phrase). One timer task, cancelled by a new phrase, so nothing runs after it ends.
- Q2 list as built: `⌘C` copy ("Copied", Loupe EXIF and inspector), filter on, off and clear, the three sort commands, zoom steps when the info strip is off (`LoupeController.sayZoom`; the phrase is also announced, because zoom had none), Compare's linked zoom. The HUD shows the filter phrase `announceFilter` already speaks.
- Open: the five gate items. The contrast probe has a `hud` label (`make contrast-quick` not run).

### D-13 · Glass lens and capsule marks in Grid

**Progress:** checked on screen at all five sizes; you used the arrow keys, no lag; contrast on pure white accepted by you; the R+J chip, a 10,000-photo folder and VoiceOver not checked

**Depends on:** V-20, M-12, M-19

> As a photographer who moves through Grid with the arrow keys, I want the active photo to look like a piece of glass on the thumbnail, so that I see where I am and no ring covers the picture.

**Why:** V-20 gave the film strip a glass lens on the active cell and one small capsule for the decision marks. The same look is wanted in Grid, so that Grid and the strip are one language.

**Scope**
- The active cell in Grid is a glass lens (`GlassLens`, V-20) and not a 3 pt accent ring. There is no ring at all.
- The marks (stars, label, reject, "R+J") are one small dark capsule at the bottom of every cell. The full-width black bar is gone. On the active cell the capsule is drawn into the lens bitmap, under the glass, as in the strip.
- A selected cell keeps its accent tint and its check mark (M-19, it never relies on color alone). On the active cell the tint is drawn under the glass.
- All five cell sizes (120, 160, 240, 320, 480 pt). The lens bitmap has the pixel size of the cell.
- Not in this story: a lens on selected cells or on every cell (decided no), Compare, a setting.

**Acceptance criteria**
- [x] At every cell size the active cell is a lens with its marks under the glass, and no other cell is. (Checked on screen at all five sizes.)
- [x] The marks look the same on a cell before and after it becomes active: one height, one capsule, nothing moves. (Checked: the strip and Grid use one drawing and one lift.)
- [x] Scroll stays at 60 fps: `make perf-bench SCENARIO=grid` on `24mp-1000`, 609 frames, p95 16.67 ms against the 25 ms limit. (Not on `grid-10000`.)
- [x] Idle CPU in Grid is 0.01%, limit 0.02% (P-09). The lens is a bitmap, so nothing runs when nothing changes.
- [x] A lens costs under 5 ms at every size, the first one at a new size included, with a signpost (`glass-lens`).
- [x] The lens follows the arrow keys with no visible lag. (Checked by you by hand, 4 Oct 2026. This session cannot send keys.)
- [x] D-01 contrast for the capsule on bright pictures. (Measured by hand, see the notes: 2.8:1 on pure white. **Accepted by you, 4 Oct 2026**: the capsule stays at 50% black.)
- [ ] VoiceOver. (Not checked, by decision 4 Oct 2026.)

**Decisions (design interview)**
- Which cells: the **active cell only**. Selected cells and every cell were offered and not chosen: a selection of 500 photos would be hundreds of bitmaps, and the whole Grid as glass is a bitmap for each new cell while you scroll 10,000 photos.
- Marks: **one capsule on every cell**, 20 pt at every cell size (a capsule that grows with the cell was offered and not chosen). The black bar is removed from `GridBadgeView`, with its `plate` switch.
- Active cue: **glass only**, no ring. At 120 pt the lens is still easy to find among the other cells (checked on screen).

**Decisions (found while building)**
- **The lens engine is faster.** The bend and the light of a pixel depend on the size and the style, not on the picture. `GlassLens` now works them out once per size (the plan, kept for 8 sizes), copies the flat middle in one go and spreads the pixels of the rim over the cores. Same pixels as before (largest difference 1 of 255 against the old code at six sizes). A 960 px lens (480 pt at 2x) took 161 ms before and takes 2.1 ms now, 0.2 ms at 160 px. The first lens at a new size also builds its plan: 4.3 ms at 960 px. In the app the signpost reads 0.93 ms median. So the lens runs on the main thread at every size and there is no flash between a plain cell and a lens.
- **The bevel is 12 pt on every cell size** (rim 12 pt, pull 7.2 pt, corner 12.8 pt, the strip's look). A rim that grows with the cell (15 pt at 240 pt) sank the capsule deeper into the bend and melted the stars on screen. A bigger cell gets a wider flat middle, like a bigger pane of the same glass.
- **The tint of a selected active cell is in the bitmap**, under the glass and under the marks. On top of the glass it hid the light edge and turned the red reject chip purple.
- A cell whose thumbnail has not loaded shows the lens over its tile, so the active cell is marked from the first frame. A photo with no preview keeps "No preview" in the badge view, and its lens has no marks.
- Grid and the strip share one `GlassCellLens` (App/Oxys/GlassCell.swift): the cache of the one lens, the veil of a reject, the tint and the marks. In the strip the picture did not change on screen. One change: an active strip cell without a thumbnail shows the glass over the canvas gray and not a plain tile.
- Not handled: a window moved between a 1x and a 2x screen keeps the old lens bitmap until the cell is next refreshed (it is scaled, a little soft).

**Checked**
- Unit tests: `Imaging` 108 (new: a lens without a picture, the same size twice gives the same lens, the bevel keeps its width in points at 80 and 480 pt, a lens made in several chunks has no seam). All packages pass. Release and Bench builds clean.
- On screen, own Bench instance on a cloned folder (RAW, DNG, TIFF, portrait and landscape, ratings 1 to 5, labels, rejects, white, yellow and gray frames, a selection): all five cell sizes, an active reject that is selected, the film strip after the change.
- A test instance takes the cell size from `-gridThumbnailStep "<integer>N</integer>"` without touching the saved setting (the plain `-gridThumbnailStep 3` is a string and the app reads an integer).
- **Contrast, by hand:** the capsule is 50% black. On a pure white picture the stars (255, 214, 0) are 2.8:1 against it (3:1 is the least for a graphic), on the yellow frame 3.7:1. The old black bar at 70% gave 6:1 on white. Raising the capsule to 60% black gives 4.1:1 on white. You chose 50% by eye in the strip and accepted this for Grid (4 Oct 2026), so it stays.
- Not checked: `key-to-frame` in Grid, the "R+J" chip on a lens, a folder of 10,000 photos, the Reduce Transparency and Increase Contrast settings (a bitmap, so no change expected), VoiceOver.

---

