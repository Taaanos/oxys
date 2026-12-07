# ADR-005: Multi-selection cull keys scope

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-5
- **Area:** culling
- **Affects:** M-06, M-09, M-19

## Context

In Grid view, several photos can be selected at once. We needed to decide which photos receive a cull key action.

## Decision

Apply cull keys to all selected photos in Grid view (matching Lightroom's Grid). Apply cull keys only to the active photo in Loupe and Compare views.

## Consequences

- A group cull action in Grid creates one undo step for the whole group.
