# Oxys — Now

## Active

None. Pick an item from Up Next or [BACKLOG.md](BACKLOG.md).

## Up Next

- **Next release Slice 4 · Polish and pre-release verification gates** — `BUG-33`–`BUG-36` fixed; `keys-selftest` and `sidecar-stress` pass. Remaining gates: fix `BUG-37` and re-run `contrast`, re-run `ui-walk` with Accessibility permission, and re-run `perf-gate` on an idle machine with `TestData/bench/real-zv1-1111`.

## Parked

- [B-24 · Export RAWs as JXL](active/B-24-jxl-export.md) — Blocked because macOS 27.2.1 has no system JXL encoder.
- [B-68 · Sidebar Settings window](active/B-68-sidebar-settings.md) — Parked by choice.

## Open Bugs

### Medium

- **BUG-37 · Loupe HUD fails contrast gate on white frame** — `make contrast` reported `loupe hud on white: white 1.00 (text)` (119/120 rows passed; see [docs/design/contrast.md](design/contrast.md)).

## Workflow

- `docs/NOW.md` is the live dashboard.
- `docs/active/` holds specs in progress or parked.
- `docs/BACKLOG.md` holds unstarted ideas.
- `docs/archive/` holds completed specs and closed reports.
