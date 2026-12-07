# ADR-001: Product name and bundle ID

- **Date:** 2026-10-04
- **Status:** Accepted
- **Legacy ID:** G-1
- **Area:** product
- **Affects:** F-01, V-17

## Context

The product name sets the bundle ID, the Application Support folder, and the Homebrew cask name.

## Decision

Use `Oxys` as the product name and `com.thanosam.Oxys` as the bundle ID.

## Consequences

- `com.thanosam.Oxys` replaced the `0.1.0` placeholder `dev.oxys.Oxys` in `V-17`.
- Users upgrading from `0.1.0` start with default settings once.
- Do not change the bundle ID again, because changing it resets user settings and caches.
