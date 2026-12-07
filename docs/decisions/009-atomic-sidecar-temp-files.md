# ADR-009: Atomic sidecar temporary files

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-9
- **Area:** sidecar
- **Affects:** M-08

## Context

An atomic rename requires the temporary file to sit on the same volume as the target sidecar.

## Decision

Allow a temporary file under a hidden name in the photo folder during an atomic write. Clean up leftover temporary files from a crash when the folder opens next.

## Consequences

- This is the one exception to "nothing but sidecars in the photographer's folders".
- Original photo files are never touched.
