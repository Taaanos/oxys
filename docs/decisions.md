# Oxys Architecture Decision Records (ADRs)

One file per decision in `docs/decisions/NNN-slug.md`. Numbers increase in order and never change.
Read this index first; open an ADR file only when full context is needed.

| ID | Summary | Area | Status | Legacy | Affects |
| --- | --- | --- | --- | --- | --- |
| [ADR-001](decisions/001-product-name-and-bundle-id.md) | Product name `Oxys`, bundle ID `com.thanosam.Oxys` (never change again) | product | Accepted | G-1 | F-01, V-17 |
| [ADR-002](decisions/002-license.md) | `GPL-3.0-or-later`; no GPL-only/AGPL/LGPL deps; CLA before outside PRs | licensing | Accepted | G-2 | F-03, V-04, V-17 |
| [ADR-003](decisions/003-reference-mac.md) | Reference Mac is dev Apple M4, 24 GB, internal SSD | perf | Accepted | G-3 | F-02, M-04, M-26, P-01, P-11 |
| [ADR-004](decisions/004-non-recursive-folder-scan.md) | Non-recursive folder scan in MVP; show hint when subfolders hold photos | library | Superseded by ADR-015 | G-4 | M-01 |
| [ADR-005](decisions/005-multi-selection-cull-scope.md) | Cull keys apply to all selected in Grid, active photo in Loupe/Compare | culling | Accepted | G-5 | M-06, M-09, M-19 |
| [ADR-006](decisions/006-filtered-view-stability.md) | Filtered photo stays visible after cull until user moves away | culling | Accepted | G-6 | M-06, M-20 |
| [ADR-007](decisions/007-disk-cache-location.md) | Disk cache lives at `~/Library/Caches/<bundle id>/` | storage | Accepted | G-7 | M-04 |
| [ADR-008](decisions/008-embedded-metadata-fallback.md) | Read embedded ratings as fallback for DNG/JPEG/TIFF; never write originals | sidecar | Accepted | G-8 | F-04, M-07, V-16 |
| [ADR-009](decisions/009-atomic-sidecar-temp-files.md) | Hidden temp file allowed in photo folder during atomic write; clean on open | sidecar | Accepted | G-9 | M-08 |
| [ADR-010](decisions/010-lightroom-interop-testing.md) | Manual GUI checklist for Lightroom Classic interop in M-25; RT/ART in F-04 | testing | Accepted | G-10 | F-04, M-25 |
| [ADR-011](decisions/011-perf-targets-internal-ssd.md) | Performance targets apply on internal SSD only; request tokens guard slow media | perf | Accepted | G-11 | M-26, P-01 |
| [ADR-012](decisions/012-key-auto-repeat.md) | Ignore auto-repeat on cull keys and overlay toggles; repeat nav/zoom/pan | input | Accepted | G-12 | F-05, M-06 |
| [ADR-013](decisions/013-esc-key-layering.md) | First `Esc` exits field/popover/cheat sheet; next `Esc` goes to Grid | input | Accepted | G-13 | M-05, M-13 |
| [ADR-014](decisions/014-design-phase-v1-gate.md) | `D-01`–`D-10` block `V-18`; spikes `D-11`–`D-12` move to v1.x if unfinished | release | Accepted | G-14 | D-01..D-12, V-18 |
| [ADR-015](decisions/015-multi-directory-tabs-and-merged-views.md) | Multi-directory tabs, tear-out windows, shared live folder sources, merged views, and safe subfolder selector | architecture | Accepted | — | B-25..B-29, Library, App/Oxys |
| [ADR-016](decisions/016-command-discoverability-and-menu-surfaces.md) | Five-part surface model for command discoverability without menu bloat | ux | Accepted | — | App/Oxys, Menus, Shortcuts, System Integration |
| [ADR-017](decisions/017-video-culling-and-mixed-timeline.md) | Quick video culling, XMP sidecars, poster-first Loupe playback, and mixed-media timeline | architecture, ux | Accepted | — | B-31..B-33, Library, App/Oxys, PRD |
| [ADR-018](decisions/018-live-photo-pairs.md) | Live Photo pairs: cross-folder pairing by stem and Content Identifier, one sidecar, silent autoplay, delete dialog, Split and Rejoin | architecture, ux | Accepted | — | B-34..B-36, Library, App/Oxys |
| [ADR-019](decisions/019-unified-logging.md) | Unified logging (`os.Logger`) centralized in `Diagnostics.OxysLog` with zero custom disk log files | architecture, diagnostics | Accepted | — | B-48, Diagnostics, Canvas, Imaging, Sidecar, Library, App/Oxys |
| [ADR-020](decisions/020-visual-similarity-grouping.md) | On-device Vision feature-print similarity view: snapshot-scoped groups, tiled BLAS matching, binary disk cache | architecture, ux, perf | Accepted | — | B-58..B-62, Diagnostics, Imaging, Library, Commands, App/Oxys |
| [ADR-021](decisions/021-named-selection-sets.md) | Named selection sets with active target key (`B`/`T`), persisted as hierarchical XMP keywords (`Selection\|<name>`) | culling, sidecar, ux | Accepted | — | Sidecar, Library, Commands, App/Oxys |
| [ADR-022](decisions/022-airdrop-developed-sharing.md) | Direct AirDrop sharing of developed HEIC/JPEG or embedded JPEG with session cache and delayed cleanup | sharing, storage, ux | Accepted | — | Library, Commands, App/Oxys |
| [ADR-023](decisions/023-localsend-direct-sharing.md) | Direct LocalSend sharing via Launch Services reusing the session cache, hidden when uninstalled | sharing, storage, ux | Accepted | — | Library, Commands, App/Oxys |
| [ADR-024](decisions/024-light-table.md) | Single app-wide Light Table (`T`/`Y` toggle, `⇧⌘L` open), dedicated table undo, APFS-clone sequence export, lightweight preview | culling, storage, ux | Accepted | — | B-49, B-50, Library, Commands, App/Oxys |
| [ADR-025](decisions/025-hot-folder-live-ingestion.md) | Stabilized automatic live ingestion of incoming photos, late pairing, and dropped-event rescan | architecture, library, sidecar, ux | Accepted | — | B-08, Sidecar, Library, App/Oxys |
