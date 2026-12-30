# Oxys Agent Instructions

**Context:** Oxys is a keyboard-first RAW culler for macOS.
**Tech Stack:** Swift 6, arm64 only, macOS 27+, no sandbox.
**References:** `PRD.md` holds product definitions. `docs/NOW.md` holds current status and workflow. `docs/BACKLOG.md` holds unstarted ideas. `docs/decisions.md` holds the ADR index. Read them only when needed (large files).

- Never modify original photo files. Write photo metadata to XMP sidecars and use atomic temporary files when needed.

## Incremental Adoption (Boy Scout Rule)
- Apply every rule in this file to all new code.
- When you modify existing code, bring the touched function or type into compliance.
- Do not refactor untouched files in the same change. Log larger cleanups as follow-up items in `docs/BACKLOG.md`.

## Project Tracking
- Read `docs/NOW.md` first when you start a session.
- Use folder location as status: `docs/active/` for active or parked specs, `docs/BACKLOG.md` for ideas, and `docs/archive/` for completed work.
- Log new bugs in `docs/NOW.md`. Do not create loose bug-report files in `docs/`.
- Create a spec in `docs/active/<id>-<slug>.md` only when implementation starts.
- Move finished specs to `docs/archive/stories/` and update `docs/NOW.md` in the same commit.

## Architecture and Boundaries
- Use **Functional Core, Imperative Shell**.
- Put pure domain logic, parsing, and state transitions in `Packages/<Module>/`.
- Keep `App/Oxys/` thin. Build app UI with SwiftUI and use `NSViewRepresentable` for AppKit views.
- Freeze growth in large shell files (`SessionModel.swift`, `FolderModel.swift`, `LoupeController.swift`, `GridScreen.swift`). Put every new state machine or pure rule in `Packages/` first, then wire a thin call in `App/Oxys/`.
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
- **Verify Before Done:** Run the lowest gate tier that covers your change. Keep passing command output quiet.
  - **Tier 0 (Inner Loop):** Run `make check-boundaries` and `make test-pkg PKG=<Module>` after edits (< 4 s, < 100 tokens).
  - **Tier 1 (Commit Gate):** Run `make verify` (`check-boundaries`, `test-fast`, `build-debug`) before every commit (< 15 s, < 300 tokens).
  - **Tier 2 (Subsystem / PR Gate):** Run `make build` (Release), `make test-corpus`, and scoped gates when touching `App/`, RAW, Sidecar, keys, or perf paths. Use `keys-selftest`, `sidecar-gate`, or `PERF_GATE_WARM=1 PERF_GATE_RUNS=1 PERF_GATE_ONLY="<scenarios>" make perf-gate`.
  - **Tier 3 (Release / Nightly Gate):** Run full `make build`, `make check-arch`, `make test`, `make sidecar-gate`, `make sidecar-stress`, `make keys-selftest`, and `make perf-gate`. Run `ui-walk` and `contrast` manually.

## Agentic CI Budget
- Keep total verification output at 3,000 tokens or less per task.
- Run at most 5 Tier-0 checks per task.
- Run at most 2 Tier-1 checks per task.
- Run at most 1 Tier-2 build per task.
- Keep cumulative verification wall time at 2 minutes or less per task.
- Do not run GUI, Accessibility, Screen Recording, or `sudo` gates (`ui-walk`, `contrast`, cold `perf-gate`) without explicit user approval.

## Kill Criteria
- **Two-strike rule:** Stop after 2 consecutive failed fix attempts on the same error. Report what you found.
- **Flake rule:** Re-run one failing test with `make test-pkg PKG=<Module> FILTER=<Test>`. If it passes, record a flake and stop.
- **Budget rule:** Stop when any Agentic CI Budget limit is reached. Ask the user how to proceed.
- **Output rule:** Stop and fix the runner if a passing command prints more than 50 lines.
- **Environment rule:** Stop on missing `TestData/`, TCC permission errors, `sudo` prompts, or sandbox blocks.
- **Perf noise rule:** Stop on a perf-gate miss under 5% or a failure in an unchanged subsystem.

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
