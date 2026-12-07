# ADR-004: Non-recursive folder scan

- **Date:** 2026-09-30
- **Status:** Superseded by ADR-015
- **Legacy ID:** G-4
- **Area:** library
- **Affects:** M-01

## Context

Camera cards often store photos inside nested folders such as `DCIM/100XXXXX/`. We needed to decide if opening a folder scans subfolders.

## Decision

Do not scan subfolders recursively in the MVP.

## Consequences

- Opening a folder reads only top-level photo files.
- When a folder has no photos but its subfolders do, the app shows a hint.
