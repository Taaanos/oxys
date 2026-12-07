# ADR-010: Manual Lightroom Classic interoperability testing

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-10
- **Area:** testing
- **Affects:** F-04, M-25

## Context

No Lightroom Classic license is available during the spikes (only RawTherapee and ART).

## Decision

Run GUI test steps from a written checklist and analyze the output files. Test Lightroom Classic later with users against the real app in `M-25`.

## Consequences

- Early spike verification (`F-04`) covers RawTherapee and ART.
- Real Lightroom Classic verification happens in `M-25`.
