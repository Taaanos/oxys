# ADR-014: Design phase vs v1.0 release gate

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-14
- **Area:** release
- **Affects:** D-01 to D-12, V-18

## Context

We needed to decide whether the v1.0 gate (`V-18`) waits for the Liquid Glass design phase (Phase 2c, `D-01` to `D-12`).

## Decision

Complete `D-01` to `D-10` before `V-18`, because the Apple Design Award entry is the v1.0 app. Do not block `V-18` on spikes `D-11` and `D-12`.

## Consequences

- If `D-11` or `D-12` is unfinished at `V-18`, move it to `v1.x`.
