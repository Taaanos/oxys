# Oxys — Now

## Active

None. Pick an item from Up Next or [BACKLOG.md](BACKLOG.md).

## Up Next

- **Next release Slice 4 · Polish and pre-release verification gates** — Fix `BUG-33`–`BUG-36`, then run `make keys-selftest`, `make perf-gate`, `make sidecar-stress`, `ui-walk`, and `contrast`.

## Parked

- [B-24 · Export RAWs as JXL](active/B-24-jxl-export.md) — Blocked because macOS 27.2.1 has no system JXL encoder.
- [B-68 · Sidebar Settings window](active/B-68-sidebar-settings.md) — Parked by choice.

## Open Bugs

### Low

- **BUG-33 · `FolderModel.transferURLs` runs `O(|targets| × |photos|)` `realpath` calls** — `Packages/Library/Sources/Library/FolderModel.swift:1004-1035`. Resolve targets once via `photo(for:)` and call batched `OriginalTransfer.urls(for: [TransferItem], ...)`.
- **BUG-34 · Post-stack advance (`B-47`) diverges on non-capture-time sorts** — `Packages/Library/Sources/Library/FolderModel+Bursts.swift:201-218` and `App/Oxys/CompareController.swift:454-460`. Align the sort-key guard across Grid, Loupe, and Compare.
- **BUG-35 · `CellPillBadgeView.onPress.didSet` rebuilds tracking areas on every reconfigure** — `App/Oxys/CellPillBadgeView.swift:198-206`. Run tracking-area and display updates only when `(oldValue != nil) != (onPress != nil)`.
- **BUG-36 · `ScreenshotHarness.openSessions` traps if `spec.tabs` lists only missing paths** — `App/Oxys/ScreenshotHarness.swift:127-156` (Bench-only). Fall back to `[rootURL]` when filtered explicit tabs are empty.

## Workflow

- `docs/NOW.md` is the live dashboard.
- `docs/active/` holds specs in progress or parked.
- `docs/BACKLOG.md` holds unstarted ideas.
- `docs/archive/` holds completed specs and closed reports.
