# Backlog: v1.x and later

These are not broken into stories yet. The right column shows what each one builds on, so the v1.0 design leaves room for it.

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
| L-01 | Sharpness score badge | Later | V-06 | Reuses the peaking kernels |
| L-02 | RAW-level histogram and clipping stats | Later | V-02, V-04 | Needs sensor data before white balance |
| L-03 | Waveform, RGB parade, vectorscope | Later | M-17 | |
| L-04 | Shadow boost preview | Later | M-03 | |
| L-05 | Second-display Loupe | Later | M-13 | Breaks the "one window" principle; revisit then |