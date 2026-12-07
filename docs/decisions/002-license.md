# ADR-002: Software license and third-party dependencies

- **Date:** 2026-10-04
- **Status:** Accepted
- **Legacy ID:** G-2
- **Area:** licensing
- **Affects:** F-03, V-04, V-17

## Context

The PRD deferred the license choice. The license decides whether LibRaw or GPL code is usable, and it must be settled before third-party code lands. `F-06` found that LibRaw is not needed for v1.0.

## Decision

License Oxys under `GPL-3.0-or-later`. Do not license the name or icon for reuse.

## Consequences

- Anyone can use and change Oxys, and modified versions must stay open under the GPL.
- GPL-3.0 prevents a closed copy on the Mac App Store.
- The owner keeps the right to sell on the App Store later.
- Do not add GPL-only, AGPL, or LGPL dependencies without the owner's approval.
- Require a Contributor License Agreement (not only a DCO) before merging the first outside contribution.
- See `docs/license-audit.md` for the dependency record.
