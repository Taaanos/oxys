# Oxys: implementation stories

Derived from [PRD](../../PRD.md) (Sep 30, 2026). "Oxys" is a working name taken from the repo folder (see G-1).

## How to use this document

- Stories are listed in the suggested build order. Each one is a thin increment you can run and check before moving on.
- IDs: `F-` foundation and spikes, `M-` MVP, `V-` v1.0, `P-` performance (Phase 2b, before the v1.0 gate), `D-` design (Phase 2c, Liquid Glass), `B-` / `L-` backlog (v1.x / Later).
- Open questions are numbered per story, so we can refer to them as `M-08/Q1`. Every question has a *Proposed* default, so an unanswered question never blocks work: we build the default and revisit later. When one is settled, change *Proposed* to **Decided** where it stands.
- Cross-cutting decisions live in [docs/decisions.md](../decisions.md) (`ADR-N`; legacy `G-1`..`G-14` map to `ADR-001`..`ADR-014`).
- Status lives in the [Story index](#story-index): `todo`, `in progress`, `done`, `parked`.

### How we work through a story

1. Pick the next story in index order (or agree to jump).
2. Read its open questions. Answer the ones that change the design; accept the proposals for the rest.
3. Build it, check every acceptance criterion, record decisions in the story, and update its status.

### Definition of done (applies to every story)

- Builds in Swift 6 language mode with strict concurrency and no warnings; arm64 only.
- Logic that lives in a package has unit tests. UI behavior has the manual or UI-test check its acceptance criteria list.
- New commands are in the command table (so they appear in the menu bar and the cheat sheet), with the PRD's default key.
- Code on a performance-sensitive path emits signposts (F-02).
- Reachable by keyboard. Anything that shows state has a VoiceOver label.
- Nothing is written into the photographer's folders except sidecars (and their temporary files during an atomic write, see G-9). Originals are never written.

## Story index

Use this table to choose a story. Read its phase or backlog file for scope and acceptance criteria.


| ID | Story | Depends on | Status |
| --- | --- | --- | --- |
| **Phase 0** | **Foundations and spikes** | | |
| F-01 | Project skeleton | none | done |
| F-02 | Test corpus and performance harness | F-01 | done |
| F-03 | Spike: locating embedded previews | F-01 | done |
| F-04 | Spike: XMP interoperability | none | done |
| F-05 | Spike: keyboard routing | F-01 | done |
| F-06 | Spike: honest RAW decode | F-01 | done |
| **Phase 1** | **MVP** | | |
| M-01 | Open a folder | F-01 | done |
| M-02 | Embedded preview reader | F-03, M-01 | done |
| M-03 | Loupe canvas | M-02 | done |
| M-04 | Image pipeline: prefetch, cancellation, caches | M-03, F-02 | done |
| M-05 | Command table, keymap and menu bar | F-05 | done |
| M-06 | Cull decisions and feedback | M-03, M-05 | done |
| M-07 | Read existing sidecars | M-01, F-04 | done |
| M-08 | Write sidecars safely | M-06, M-07 | done |
| M-09 | Undo and redo | M-08 | done |
| M-10 | React to outside sidecar changes | M-08 | done |
| M-11 | Write failures and read-only folders | M-08 | done |
| M-12 | Grid view | M-04, M-06 | done |
| M-13 | Modes and window chrome | M-12 | done |
| M-14 | Zoom: Fit and 1:1 | M-03, F-05 | done |
| M-15 | Zoom steps, panning and sticky zoom | M-14 | done |
| M-16 | EXIF | M-01 | done |
| M-17 | Histogram | M-03 | done |
| M-18 | Info overlay and inspector | M-16, M-17 | done |
| M-19 | Selection | M-12 | done |
| M-20 | Filter and sort bar | M-19 | done |
| M-21 | Reveal in Finder | M-19 | done |
| M-22 | Settings window | M-05 | done |
| M-23 | Cheat sheet and menu audit | M-05 and all MVP commands | done |
| M-24 | Keyboard-only and accessibility pass | all MVP UI | done |
| M-25 | MVP gate: interoperability and data safety | M-07 to M-11 | done (automated; manual matrix descoped) |
| M-26 | MVP gate: performance | all MVP | done |
| **Phase 2** | **v1.0** | | |
| V-01 | Maker notes: lens and AF point | M-16, F-03 | done |
| V-02 | Develop the RAW on demand | F-06, M-04, M-14 | done |
| V-03 | RAW modes and automatic RAW at 1:1 | V-02 | done |
| V-04 | LibRaw fallback | F-06, V-02, G-2 | closed (not needed) |
| V-05 | Truth badge | V-02 | done |
| V-06 | Focus peaking | M-15 | done |
| V-07 | Highlight and shadow clipping | M-17 | done |
| V-08 | Compare: layout and culling | M-13, M-19 | done |
| V-09 | Compare: linked zoom and EXIF differences | V-08, M-15, M-16 | done |
| V-10 | RAW+JPEG pairs | M-08, M-21 | done |
| V-11 | Auto-advance | M-06 | done |
| V-12 | External editors | M-19, M-22 | done |
| V-13 | Extract embedded JPEGs | M-02, M-19 | done |
| V-14 | Key remapping and presets | M-22, M-23 | done |
| V-15 | Session resume | M-20 | done |
| V-16 | Interop guidance | M-22, F-04 | done |
| V-17 | Distribution | G-2 | done |
| V-19 | Optional lens correction for RAW | V-02, M-22 | done |
| V-20 | Film strip in Loupe | M-12, M-13, M-04 | done |
| V-21 | Export developed JPEG and HEIC | V-13, V-02 | done |
| V-22 | Remove location and serial numbers on export | V-13, V-21 | done |
| V-23 | Clear the thumbnail cache | M-22, P-02 | done |
| V-24 | Focus mode | M-13, M-18, V-20 | done |
| V-18 | v1.0 gate | all v1.0, P-11 | done |
| **Phase 2b** | **Performance** (build before V-18) | | |
| P-01 | Performance gate tool and a real shoot | M-26 | done |
| P-02 | Decode once, into GPU memory | P-01 | done |
| P-03 | Screen-size frame first (cold next image) | P-02 | done |
| P-04 | One memory budget | P-02 | done |
| P-05 | Keys within one display frame while frames load | P-01 | closed, won't fix (1:1 scale cached; cull and zoom p95 about 50 ms, not noticeable; gate rows now report only)|
| P-06 | Overlay toggles without new allocations | P-01 | done |
| P-07 | Capture times in under 3 s | P-01 | closed, won't fix (accepted on 4 Oct 2026: 3.7 s against 3 s on 5,000 files is not noticeable; the re-open cache is not built)|
| P-08 | Grid first pass without dropped frames | P-01 | done |
| P-09 | Zero idle CPU in Loupe | P-01 | done |
| P-10 | RAW develop and extraction on real files | P-01 | done |
| P-11 | Performance gate | P-02 to P-10 | done |
| **Phase 2c** | **Design (Liquid Glass)** (see G-14) | | |
| D-01 | Contrast probe for labels on the photo | M-18, V-05, P-01 | done |
| D-02 | Glass for the badges on the photo | D-01 | done |
| D-03 | Glass for the floating panels | D-02 | done |
| D-04 | The write banner as a floating glass notice | D-03 | done |
| D-05 | The toolbar on macOS 27 | M-13 | done |
| D-06 | The filter bar under the toolbar | D-05, M-20 | done |
| D-07 | Glass for the EXIF panel and the histogram | D-02 | done |
| D-08 | Corners concentric with the window | D-02, V-08 | done |
| D-09 | The app icon in every appearance | none | done |
| D-10 | Symbols in the menus | M-05, M-23 | done |
| D-11 | Spike: the info strip as a floating glass bar | D-01, D-02 | done |
| D-12 | Spike: a glass HUD for commands with no visible result | D-02 | done |
| D-13 | Glass lens and capsule marks in Grid | V-20, M-12, M-19 | done |
| **Phase 2d** | **Usage fixes & polish** | | |
| V-25 | Reset filters when opening a new folder (I6) | M-20, V-15 | done |
| V-26 | Standard text editing and defocus in filter search (I7) | M-20, M-05 | done |
| V-27 | Rename "Keep Zoom Between Photos" to "Sticky Zoom" (I19) | M-15 | done |
| V-28 | Spike + fix: ZV-1 ARW edge distortion with lens correction (Bug 1) | V-19 | done |
| V-29 | Shortcut for lens correction (I11) | V-19, M-05 | done |
| V-30 | Export format labels and JPEG/HEIC quality sliders (I12, I13) | V-21 | done |
| V-31 | Spotlight-style searchable and executable shortcut panel (I14) | M-23, D-03 | done |
| V-32 | Photo context menu, Copy Path, and AirDrop (I5, I10, I3) | M-19, M-21, V-12, V-21 | done |
| V-33 | Clean color label circles respecting Differentiate Without Color (I16) | M-06, D-13 | done |
| V-34 | Trackpad swipe and pinch navigation (I18) | M-12, M-15 | done |
| V-35 | HIG window chrome, empty states, and quit alert | M-01, M-11, M-13 | done |
| V-36 | HIG menu bar naming, submenus, Command Bar `?` alias, and context menu Share | M-05, M-23, D-10, V-32 | done |
| V-37 | HIG Settings tabs, grouped forms, and native default-editor picker | M-22, V-06, V-07, V-12 | done |
| V-38 | HIG inline search fields, transient clipping popover, and glass Select-By overlay | M-19, M-20, M-22, D-03, V-07 | done |
| V-39 | Export file size estimation and max-file-size cap (JPEG/HEIC) | V-21, V-30 | done |
| **Phase 3** | **Backlog: JPEG XL** | | |
| B-21 | Spike: native JXL decode, metadata, and encode capabilities | M-02, V-21 | done |
| B-22 | Basic JXL viewing | B-21, M-01, M-02 | done |
| B-23 | Complete JXL photo workflow | B-22, M-04, M-16, M-17, V-01, V-07 | done |
| B-24 | Export RAWs as JXL | B-21, B-23, V-21, V-22, V-30, V-39 | parked |
| **Phase 3** | **Multi-directory, tabs, and merged views** | | |
| B-25 | Core multi-folder model, shared live source, and diff-token labels | M-01, M-08, M-10, M-20 | done |
| B-26 | Multi-window architecture, native macOS tabs, and memory management | B-25, M-05, M-13, P-04 | done |
| B-27 | Merge, separate, and merged-view UI | B-26, M-12, M-18, M-20 | done |
| B-28 | Safe nested-directory selector | B-26, B-27 | done |
| B-29 | Merged-view export options and multi-session restore prompt | B-27, V-15, V-21 | done |
| **Phase 3** | **Command & shortcut search** | | |
| B-30 | Hybrid intent search for commands and shortcuts | V-14, V-31 | done |
| **Phase 3** | **Video culling and mixed-media timeline** | | |
| B-31 | Spike + core media model, video indexing, and capture-time normalization | B-25, M-07, M-08, M-20 | done |
| B-32 | Grid video thumbnails, duration badge, and timeline media filter | B-31, M-12, M-20, D-06 | done |
| B-33 | Loupe video playback, scrub controls, and photo-only action guards | B-32, M-03, M-05, M-06 | done |
| **Phase 3** | **Live Photo pairs** | | |
| B-34 | Live Photo pair model and cross-folder pairing | B-31 | done |
| B-35 | Grid badge, expand setting, and Loupe autoplay | B-34, B-32, B-33 | done |
| B-36 | Delete dialog, Split, and Rejoin | B-34, B-35 | done |
| **Phase 3** | **Culling flow and navigation polish** | | |
| B-37 | Empty filter state across Grid, Loupe, and Compare | M-20, V-08, V-35 | done |
| B-38 | Mode-scoped file actions and Loupe thumbnail multi-selection | M-19, V-12, V-20, V-21 | done |
| B-39 | Compare mode defaults to Candidate active | V-08 | done |
| B-40 | Collapsed stack cover sync between Loupe and Grid | M-12, V-20 | done |
| B-41 | Return to previous mode on Esc from Compare | M-13, V-08 | done |
| B-42 | HIG-aligned Undo and Redo feedback | M-09, D-12 | done |
| B-43 | Single-stack expand and collapse shortcut in Grid | M-05, M-12 | done |
| B-44 | Photo position counter in Loupe | M-18, D-11, V-24 | done |
| B-45 | Esc clears EXIF field focus before leaving Loupe | M-16, M-18 | done |
| B-46 | Grid Auto-Advance respects collapsed stacks and selection | M-12, V-11 | done |
| B-47 | Post-stack navigation after Reject Rest of Stack | M-12, V-11 | done |
| **Phase 3** | **Diagnostics & observability** | | |
| B-48 | Unified logging (`os.Logger`) without disk overhead | F-02, M-03, M-04 | done |
| **Phase 3** | **Light Table** | | |
| B-49 | Light Table core model and session persistence | B-25, B-31, B-34, M-09 | done |
| B-50 | Light Table window, sequence preview, and hand-off | B-49, B-26, B-32, B-33, V-21, D-12, D-13 | done |
| **Phase 3** | **Merged-view & Grid performance** | | |
| B-51 | Merged-view observability and Grid navigation benchmark | F-02, M-12, P-01, B-25 | done |
| B-52 | Cache `folderLabels` and remove eager label evaluation | B-51, B-25, M-20, M-18 | done |
| B-53 | Cache `gridEntries`, index lookup, and Live Photo summary | B-51, M-12, B-25, B-35, B-40 | done |
| B-54 | Scalable folder filter control in `FilterBar` | B-51, M-20, B-25, B-27 | done |
| B-55 | Grid thumbnail tiering and `ByteBudgetCache` eviction | B-51, M-12, P-04, P-08 | done |
| B-56 | Memory budget telemetry, Grid return policy, and Settings guidance | B-51, P-04, M-22, B-25 | done |
| B-57 | Coalesce `grid-entries` and `live-photo-pairing` rebuilds on merged-view open | B-51, B-53, B-25, B-34 | done |
| **Phase 3** | **Visual similarity grouping** | | |
| B-58 | Spike: Vision FeaturePrint throughput, accuracy, and threshold calibration | M-04, P-01, ADR-020 | done |
| B-59 | Feature vector format, binary disk cache, and tiled Accelerate similarity matrix | B-58 | done |
| B-60 | Pure similarity clustering, session state machine, and generalized Grid sections | B-59 | done |
| B-61 | Vision extractor, `SimilarityController`, and Similar Photos Grid view | B-60 | done |
| B-62 | Sibling group actions, Settings cache clear, and performance gate benchmark | B-61 | done |
| **Phase 3** | **Large-file refactoring** | | |
| B-63 | Split cell and badge views out of `GridScreen.swift` | M-12, D-13, B-32, B-35 | done |
| B-64 | Extract command wiring and pure overlay rules from `SessionModel.swift` | M-05, B-26, B-62 | done |
| B-65 | Encapsulate derived caches and split extensions in `FolderModel.swift` | B-52, B-53, B-57, B-60 | done |
| B-66 | Extract pure overlay state and labels from `LoupeController.swift` | V-06, V-07, M-18 | done |
| **Phase 3** | **Direct sharing** | | |
| B-67 | Direct AirDrop sharing with session cache | V-21, V-22, ADR-016, ADR-022 | done |
| **Phase 3** | **Settings** | | |
| B-68 | Sidebar Settings window and complete user preferences | M-22, V-37, B-35, B-61, B-67 | parked |
| **Phase 3** | **Tooling & release automation** | | |
| B-69 | Automated screenshot capture harness (`make screenshots`) | D-01, B-27, B-50, B-61 | done (live capture pending) |
| **Phase 3** | **Codebase deduplication** | | |
| B-70 | Fix divergence bugs and remove dead key monitor | V-09, B-49, B-50, B-62, B-64, B-66 | done |
| B-71 | Unify ISO-BMFF, JPEG, TIFF, and XMP parsers in `Containers`, `Metadata`, and `Sidecar` | F-03, M-16, V-01, V-13, V-21 | done |
| B-72 | Consolidate Library sidecar, transfer, geometry, selection, and store primitives | B-25, B-49, B-65 | done |
| B-73 | Unify Grid and Light Table UI shells, context menus, pills, and thumbnail batching | B-70, B-72, B-50, B-63 | done |
| B-74 | Deduplicate Canvas GPU overlay pyramids, gesture routing, and video playback helpers | B-70, V-06, V-07, V-08, B-33, B-35 | done |
| B-75 | Consolidate export pipelines, typed settings namespaces, and imaging caches | B-70, V-21, B-55, B-61, B-67 | done |



## References

- [Architecture and dependency map](architecture.md)
- [Architecture Decision Records (ADRs)](../decisions.md)
- [Phase 0: Foundations and spikes](phase-0.md)
- [Phase 1: MVP](phase-1.md)
- [Phase 2: v1.0](phase-2-v1.md)
- [Phase 2b: Performance](phase-2b-performance.md)
- [Phase 2c: Design](phase-2c-design.md)
- [Phase 2d: Usage fixes and polish](phase-2d-polish.md)
- [Backlog: v1.x and later](backlog.md)
- [Multi-directory, tabs, and merged views](multi-directory.md)
- [Video culling and mixed-media timeline](video-culling.md)
- [Live Photo pairs](live-photos.md)
- [Culling flow and navigation polish](culling-flow.md)
- [Light Table](light-table.md)
- [Merged-view and Grid navigation performance](merged-view-performance.md)
- [Visual similarity grouping](similar-photos.md)
- [Large-file refactoring](large-file-refactoring.md)
- [Automated screenshot capture harness](screenshot-harness.md)
- [Codebase deduplication](duplicate-logic-cleanup.md)
- [Duplicate logic audit](../duplicate-logic-audit.md)
