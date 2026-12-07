# ADR-006: Filtered view stability on cull

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-6
- **Area:** culling
- **Affects:** M-06, M-20

## Context

When a filter is active (for example, showing 3 stars or higher), a cull action (such as pressing `2`) can make the current photo fail the filter.

## Decision

Keep the current photo visible until the user moves away.

## Consequences

- The view never jumps under the user's fingers immediately after a cull key press.
