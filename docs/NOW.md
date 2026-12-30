# Oxys — Now

## Active

None. Pick an item from Up Next or [BACKLOG.md](BACKLOG.md).

## Up Next

- **Next release Slice 4 · Polish and pre-release verification gates** — `BUG-33`–`BUG-37` fixed; `keys-selftest`, `sidecar-stress`, `contrast` (126/126 rows), and `ui-walk` pass. Warm 1-run `perf-gate` (`build/perf-gate/20261230-173404/gate.txt`) passed `21/24` gated rows (including `develop@real-zv1-1111` at `387.13 ms` and `develop@real-drone-840` at `385.41 ms`) and failed 3 rows (`BUG-38`, `BUG-39`). Remaining after fixes: re-run cold 3-run `perf-gate` on an idle machine.

## Parked

- [B-24 · Export RAWs as JXL](active/B-24-jxl-export.md) — Blocked because macOS 27.2.1 has no system JXL encoder.
- [B-68 · Sidebar Settings window](active/B-68-sidebar-settings.md) — Parked by choice.

## Open Bugs

- **BUG-38 · `overlays` perf-gate failure (`info.histogram` and `info.cycle`)** — `info.histogram` p95 measured `49.79 ms` (earlier `42.68 ms`) and `info.cycle` p95 measured `66.95 ms` (earlier `64.28 ms`) against the `16.7 ms` limit. `runloop-busy-ms` logged `n = 125`, `p50 = 41.06 ms`, `p95 = 53.06 ms` across 120 toggles (`60` histogram + `60` cycle). Each toggle stalls the main thread. Repro: `PERF_GATE_WARM=1 PERF_GATE_RUNS=1 PERF_GATE_ONLY="overlays" make perf-gate`.
- **BUG-39 · `scrub` peak memory overshoot on `24mp-1000`** — `footprint-peak-mb` measured `3246.77 MB` (earlier `2705.80 MB`) against the `2648 MB` limit. `footprint-excess-after-scrub-mb` passed (`393.48 MB` / `600 MB`) and `total-cache-mb` settled at `1905 MB` (under the `2048 MB` budget). The overshoot is transient during scrubbing. Repro: `PERF_GATE_WARM=1 PERF_GATE_RUNS=1 PERF_GATE_ONLY="scrub" make perf-gate`.

## Workflow

- `docs/NOW.md` is the live dashboard.
- `docs/active/` holds specs in progress or parked.
- `docs/BACKLOG.md` holds unstarted ideas.
- `docs/archive/` holds completed specs and closed reports.
