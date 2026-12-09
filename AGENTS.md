# Oxys Agent Instructions

**Context:** Oxys is a keyboard-first RAW culler for macOS.
**Tech Stack:** Swift 6, arm64 only, macOS 27+, no sandbox.
**References:** `PRD.md` holds product definitions. `docs/stories/STORIES.md` holds the workflow and index. `docs/decisions.md` holds the ADR index. Read them only when needed (large files).

- Never modify original photo files. Write photo metadata to XMP sidecars and use atomic temporary files when needed.

## Incremental Adoption (Boy Scout Rule)
- Apply every rule in this file to all new code.
- When you modify existing code, bring the touched function or type into compliance.
- Do not refactor untouched files in the same change. Log larger cleanups as follow-up stories in `docs/stories/STORIES.md`.

## Architecture and Boundaries
- Use **Functional Core, Imperative Shell**.
- Put pure domain logic, parsing, and state transitions in `Packages/<Module>/`.
- Keep `App/Oxys/` thin. Build app UI with SwiftUI and use `NSViewRepresentable` for AppKit views.
- Freeze growth in large shell files (`AppModel.swift`, `LoupeController.swift`, `GridScreen.swift`). Put every new state machine or pure rule in `Packages/` first, then wire a thin call in `App/Oxys/`.
- Isolate side effects (disk I/O, clocks, environment, UI) at the shell boundary.
- Introduce a protocol only when a boundary needs test doubles or multiple implementations.
- Read `OXYS_*` environment variables only through `DevHooks.environment` (`App/Oxys/DevHooks.swift`). Never read them in `Packages/`.
- Auto-sync new Swift files in `App/Oxys/`. Edit `project.pbxproj` only when Xcode is closed. Run `plutil -lint` and build after you edit it.

## Domain Modeling and Swift Strictness
- Prefer immutable `struct` and `enum` value types with `let` properties and `Sendable` conformance.
- Model every state machine and lifecycle as an explicit `enum` (Algebraic Data Type). Never use boolean flags to track state.
- Express state changes as pure transitions (`(State, Event) -> State`, or a `mutating` method returning effects).
- Wrap constrained primitives (ratings, color labels, IDs, bounds, byte offsets) in validated Value Object `struct` types.
- Use ubiquitous domain terms from `PRD.md`.
- Keep `switch` statements exhaustive on internal enums. Do not add a `default:` branch that hides new cases.
- Do not use `!`, `as!`, or `try!` in production targets.
- Do not add `@unchecked Sendable` or `nonisolated(unsafe)` without a `// SAFETY:` comment explaining why the usage is thread-safe.

## Agent Execution Protocol
- **Contract and Plan First:** For non-trivial changes, propose the affected boundaries, public types or enums, and verification steps before editing code. Wait for approval on architectural or boundary changes.
- **Vertical Slices:** Complete one story or vertical slice per session to prevent context drift.
- **Verify Before Done:** Run `make check-boundaries`, `make build-debug`, `make test`, and `make build` (Release) before every commit. Refer to `Makefile` for gate targets (`sidecar-gate`, `perf-gate`, `keys-selftest`).

## Testing
- Make every test prove a behavior. Do not assert trivial defaults.
- Write 2 to 3 sharp unit or boundary tests for new package logic.
- For pure core logic with varied inputs, add a seeded property, differential, or simulation test. Print the failing seed.

## UI Design
- Follow the Apple macOS Human Interface Guidelines (HIG).
- Use native macOS controls, window patterns, and menu conventions. Do not use iOS patterns.
- Apply Liquid Glass restraint, ensure accessibility, and keep a neutral photo canvas.
- Follow `ADR-016` when adding commands, menu items, or shortcuts.
- Run a **Cognitive Walkthrough** when you design or review a user flow. Trace real key routing and state transitions across Grid, Loupe, and Compare, and check boundaries (empty filters, collapsed stacks, active selections, and `Esc` focus) against user expectations.

## Architecture Decision Records (ADRs)
- Read `docs/decisions.md` before architectural or cross-cutting changes. Open `docs/decisions/NNN-slug.md` only when full context is needed.
- Record every new architectural, boundary, or cross-cutting product decision in `docs/decisions/NNN-slug.md` (`ADR-N`).
- Add one compact row to `docs/decisions.md` with ID, summary, area, status, and affected stories or packages.
- Never renumber old ADRs. Mark superseded ADRs in place with `Superseded by ADR-M`.

## Git Workflow
- Make one commit per ticket or logical change on `main`. Stage only changed files.
- Use conventional commit prefixes (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `chore:`) with scope and intent.
- Do not add `Co-Authored-By` or other attribution lines.
- When finishing a complete piece of work, suggest a commit message

## Documentation and Comments
- Write all new or edited documentation and chat replies in ASD-STE100 style.
- Keep step sentences to 20 words or less. Keep description sentences to 25 words or less.
- Put one idea in each sentence. Use active voice and imperative verbs.
- Use one word for one meaning. Do not use idioms.
- Explain why code exists, not what it does.
- Comment only on: `// SAFETY:` proofs, invariant guards (`I-1` to `I-10`), hardware or OS workarounds (e.g., `F_NOCACHE`, `fsync`, sandboxing, API bugs), binary layout rules (byte offsets, box types, endianness), and non-obvious edge cases.
