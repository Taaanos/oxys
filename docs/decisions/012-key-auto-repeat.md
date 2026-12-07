# ADR-012: Auto-repeat behavior for keys

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-12
- **Area:** input
- **Affects:** F-05, M-06

## Context

Holding a cull key such as `Shift+3` would rate and advance through many frames unintentionally if key auto-repeat fired.

## Decision

Ignore key auto-repeat for cull keys and overlay toggles. Allow auto-repeat only for navigation, zoom, and pan.

## Consequences

- Holding a cull key applies only once per physical key press.
