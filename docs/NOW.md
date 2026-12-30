# Oxys — Now

## Active

None. Pick an item from Up Next or [BACKLOG.md](BACKLOG.md).

## Up Next

- **Next release Slice 4 · Polish and pre-release verification gates** — `BUG-33`–`BUG-37` and `BUG-39` fixed; `keys-selftest`, `sidecar-stress`, `contrast` (126/126 rows), and `ui-walk` pass. Warm 1-run `perf-gate` baseline (`build/perf-gate/20261230-173404/gate.txt`) passed `21/24` gated rows (including `develop@real-zv1-1111` at `387.13 ms` and `develop@real-drone-840` at `385.41 ms`). Targeted warm reruns passed all 3 `scrub` rows (`build/perf-gate/20261230-184002/gate.txt`: `24mp-1000` peak `2631.97 MB / 2648 MB`, excess `349.12 MB / 600 MB`, `hires-1000` peak `2620.75 MB / 2648 MB`) and reduced `BUG-38` (`build/perf-gate/20261230-184848/gate.txt`: `info.histogram` p95 `49.79 -> 24.49 ms`, `info.cycle` p95 `66.95 -> 44.32 ms`, `runloop-busy-ms` `n = 125 -> 58`). Remaining: re-run cold 3-run `perf-gate` on an idle machine.

## Parked

- [B-24 · Export RAWs as JXL](active/B-24-jxl-export.md) — Blocked because macOS 27.2.1 has no system JXL encoder.
- [B-68 · Sidebar Settings window](active/B-68-sidebar-settings.md) — Parked by choice.

## Open Bugs

- **BUG-38 · `overlays` perf-gate residual (`info.histogram` and `info.cycle`)** — After `FocusMode` mutation guards, hidden-inspector gating, scoped `.overlay(...)` subviews, and empty Light Table lookup fast-path, `build/perf-gate/20261230-184848/gate.txt` measured `info.histogram` p95 `24.49 ms` (p50 `16.42 ms`, down from `49.79 ms`) and `info.cycle` p95 `44.32 ms` (p50 `33.13 ms`, down from `66.95 ms`) against the `16.7 ms` limit. `runloop-busy-ms` logged `n = 58`, `p50 = 25.61 ms`, `p95 = 46.58 ms` (down from `n = 125`). Remaining cost matches Liquid Glass toggle overhead accepted in `D-11` (`25–34 ms` for `info.histogram`). Repro: `PERF_GATE_WARM=1 PERF_GATE_RUNS=1 PERF_GATE_ONLY="overlays" make perf-gate`.

## Workflow

- `docs/NOW.md` is the live dashboard.
- `docs/active/` holds specs in progress or parked.
- `docs/BACKLOG.md` holds unstarted ideas.
- `docs/archive/` holds completed specs and closed reports.
