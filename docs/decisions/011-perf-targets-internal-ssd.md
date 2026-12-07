# ADR-011: Performance targets on internal SSD only

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-11
- **Area:** perf
- **Affects:** M-26, P-01

## Context

No SD card or SMB network share is available for automated performance testing.

## Decision

Apply performance targets on the internal SSD only.

## Consequences

- Request tokens that drop stale frames are the only protection on slow media.
- `P-01` tests stale-frame cancellation by injecting a delay into the loader rather than testing on real slow media.
