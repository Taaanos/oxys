# ADR-003: Reference Mac for performance targets

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-3
- **Area:** perf
- **Affects:** F-02, M-04, M-26, P-01, P-11

## Context

Every performance target in the PRD is measured against a reference machine.

## Decision

Use the development Mac (Apple M4, 24 GB, internal SSD) as the reference machine.

## Consequences

- Every performance target is measured on the Apple M4 development Mac.
- No slower Mac is available, so the PRD's "slowest supported Mac" stays unmeasured.
- The v1.0 gate (`V-18`, `P-11`) states this limit explicitly.
