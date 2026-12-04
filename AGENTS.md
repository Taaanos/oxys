# Oxys Agent Instructions

**Context:** Oxys is a keyboard-first RAW culler for macOS.
**Tech Stack:** Swift 6, arm64 only, macOS 27+, no sandbox.
**References:**`PRD.md` holds the product description and `docs/stories/STORIES.md` (workflow and index); `docs/stories/decisions.md` (cross-story decisions). Read them only when needed (large files).

- Never modify original photo files; write photo metadata to XMP sidecars and use atomic temporary files when needed.

## Architecture and Code
- Put testable logic in `Packages/<Module>/`.
- Build app UI with SwiftUI. Use `NSViewRepresentable` to host AppKit views when needed. Keep `App/Oxys/` thin.
- Make every state machine explicit. Define valid states and transitions in code. Do not use implicit boolean flags.
- Read `OXYS_*` environment variables only through `DevHooks.environment` (`App/Oxys/DevHooks.swift`). Do not read them in `Packages/`.
- Auto-sync new Swift files in `App/Oxys/`. Only edit `project.pbxproj` when Xcode is closed. Run `plutil -lint` and build after you edit it.

## Testing and Build
- Run `make build-debug` for the fast loop. Run `make build` (Release) before a commit. Run `make test` to verify. Refer to `Makefile` for other targets.
- Make every test prove a behavior. Do not assert trivial defaults.
- Write 2 to 3 sharp unit tests for new package logic.
- For new package logic with varied inputs, add a seeded property, differential, or simulation test. Print the failing seed.

## UI Design
- Follow the Apple macOS Human Interface Guidelines (HIG).
- Use native macOS controls, window patterns, and menu conventions. Do not use iOS patterns.
- Apply Liquid Glass restraint, ensure accessibility, and keep a neutral photo canvas.

## Git Workflow
- Make one commit per ticket or logical change on `main`. Stage only changed files.
- Use conventional commit prefixes (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `chore:`) with scope and intent.
- Do not add `Co-Authored-By` or other attribution lines.

## Documentation and Comments
- Write all new or edited documentation and chat replies in ASD-STE100 style.
- Keep step sentences to 20 words or less. Keep description sentences to 25 words or less.
- Put one idea in each sentence. Use active voice and imperative verbs.
- Use one word for one meaning. Do not use idioms.
- Explain why code exists, not what it does.
- Comment only on: invariant guards (`I-1` to `I-10`), hardware or OS workarounds (e.g., `F_NOCACHE`, `fsync`, sandboxing, API bugs), binary layout rules (byte offsets, box types, endianness), and non-obvious edge cases.