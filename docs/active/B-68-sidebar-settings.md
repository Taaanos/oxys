# B-68 · Sidebar Settings window and complete user preferences

**Status:** Parked.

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
