# ADR-019: Unified Logging Without Disk Overhead

- **Date:** 2026-12-09
- **Status:** Accepted
- **Area:** architecture, diagnostics
- **Affects:** B-48, Diagnostics, Canvas, Imaging, Sidecar, Library, App/Oxys

## Context

Runtime bugs across Metal rendering, mode switches, frame prefetching, and sidecar writes are hard to diagnose without traces.
Custom log files add disk I/O and risk writing to user storage.
Two modules already created ad-hoc `os.Logger` instances with inconsistent category casing.

## Decision

1. **Centralized loggers:** Define `OxysLog` and `OxysLogCategory` in `Packages/Diagnostics` alongside `Perf`. Use subsystem `com.thanosam.Oxys`.
2. **Categories:** Expose seven lowercase categories: `canvas`, `loupe`, `navigation`, `pipeline`, `sidecar`, `commands`, and `export`.
3. **Zero custom disk logs:** Use Apple Unified Logging (`os.Logger`) only. Do not write custom log files during normal app use.
4. **Log levels:** Use `.debug` for high-frequency render and load events. Use `.info` for state transitions and cache misses. Use `.error` for real failures.
5. **Hot-path exclusion:** Do not log inside per-cell Grid loops or continuous pointer-drag streams.
6. **Privacy:** Keep user file names at default `os.Logger` privacy. Mark enums, dimensions, and counts `.public`.
7. **Bench hook separation:** Keep `FrameLog` (`OXYS_FRAME_LOG`) separate for automated stale-frame verification.

## Consequences

- `Packages/Diagnostics` owns all `Logger` definitions and verifies category names in unit tests.
- `KeymapStore` and `ExportSizeEstimator` use `OxysLog` instead of local loggers.
- Developers capture live traces with `log stream` and `log show` as documented in `docs/logging.md`.
- Exporting in-memory logs from a Help menu (`OSLogStore`) stays deferred to a follow-up story.
