# ADR-007: Disk cache location

- **Date:** 2026-09-30
- **Status:** Accepted
- **Legacy ID:** G-7
- **Area:** storage
- **Affects:** M-04

## Context

The PRD placed the disk cache in Application Support. The macOS convention for regenerable data is `~/Library/Caches/`.

## Decision

Store the disk cache at `~/Library/Caches/<bundle id>/`.

## Consequences

- Time Machine skips the cache directory automatically.
- macOS can purge the cache directory when disk space is low.
