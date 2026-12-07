# ADR-008: Embedded metadata fallback for DNG and TIFF

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-8
- **Area:** sidecar
- **Affects:** F-04, M-07, V-16

## Context

Lightroom Classic writes metadata inside DNG, JPEG, and TIFF files instead of XMP sidecars. It likely ignores external sidecars for DNG and TIFF too, not only JPEG as the PRD stated. DNG is in the supported set.

## Decision

Verify interoperability in `F-04`. Read embedded ratings as a fallback (`M-07/Q3`), and explain this behavior in the app (`V-16`).

## Consequences

- Oxys never writes to original DNG, JPEG, or TIFF files.
- Oxys reads embedded ratings when no XMP sidecar exists.
