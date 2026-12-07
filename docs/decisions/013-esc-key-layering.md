# ADR-013: Esc key layering

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-13
- **Area:** input
- **Affects:** M-05, M-13

## Context

`Esc` has two meanings in the app: leave a text field or overlay, and return to Grid view.

## Decision

First `Esc` leaves the active text field or closes a popover or cheat sheet. The next `Esc` switches to Grid view.

## Consequences

- Pressing `Esc` while typing or inspecting an overlay never exits Loupe view unexpectedly.
