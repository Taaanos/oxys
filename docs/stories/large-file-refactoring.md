# Large-File Refactoring

These stories reduce multi-turn read size and improve correctness in the four largest production Swift files.

---

### B-63 · Split cell and badge views out of `GridScreen.swift`

**Depends on:** M-12, D-13, B-32, B-35

> As a developer, I want independent Grid view types in separate files, so that Grid controller edits read less context and keep tighter visibility.

**Scope**
- Move `Photo.cellLabel`, `GridItem`, `GridCellView`, and `BurstStackBadgeView` to `App/Oxys/GridCellView.swift`.
- Move `GridBadgeView` and `ColorLabel.nsColor` to `App/Oxys/GridBadgeView.swift`.
- Remove `GridCellView.configure(from:index:)` so `GridCellView` does not reference `GridController`.
- Add `configureCell(_:at:)` on `GridController` and update its three call sites.
- Tighten the five `fileprivate` helpers on `GridController` to `private`.
- Keep `GridScroller` in `App/Oxys/GridScreen.swift`.

**Acceptance criteria**
- [x] `GridScreen.swift` contains no `extension Photo`, `GridItem`, `GridCellView`, `GridBadgeView`, or `BurstStackBadgeView` declarations.
- [x] `GridCellView` and `GridBadgeView` keep identical rendering, pointer tracking, accessibility labels, and comments.
- [x] `App/Oxys.xcodeproj/project.pbxproj` is unchanged because `App/Oxys/` auto-syncs.
- [x] `make verify` and `make build` pass with zero warnings.

---

### B-64 · Extract command wiring and pure overlay rules from `SessionModel.swift`

**Depends on:** M-05, B-26, B-62

> As a developer, I want pure command availability rules and modal key transitions in `Packages/`, so that upcoming culling flow stories can unit-test them directly.

**Scope**
- Move pure command availability predicates, dynamic titles, and modal key transitions into `Packages/` with unit tests.
- Move `registerCommands()` into `App/Oxys/SessionModel+Commands.swift`.
- Keep `SessionModel` private stored properties un-widened.

**Acceptance criteria**
- [ ] Pure availability predicates and modal key transitions have unit tests in `Packages/`.
- [ ] `SessionModel.swift` does not contain the inline `registerCommands()` body.
- [ ] `make verify` and `make build` pass with zero warnings.

---

### B-65 · Encapsulate derived caches and split extensions in `FolderModel.swift`

**Depends on:** B-52, B-53, B-57, B-60

> As a developer, I want coupled derived caches inside value types with explicit invalidation, so that domain extensions can split cleanly without weakening invariants.

**Scope**
- Group coupled derived caches inside `FolderModel` into small value structs with explicit invalidation methods.
- Do not widen `private` cache properties to `internal` across extension files.
- Extract focused extensions for bursts, Live Photos, and similarity actions after isolating cache state.
- Prove cache invariants with existing `FolderModelSimulationTests`.

**Acceptance criteria**
- [ ] Cache invalidation happens through explicit methods on the cache value types.
- [ ] Burst, Live Photo, and similarity action methods live in focused extensions.
- [ ] `make verify` and `FolderModelSimulationTests` pass with zero warnings.

---

### B-66 · Extract pure overlay state and labels from `LoupeController.swift`

**Depends on:** V-06, V-07, M-18

> As a developer, I want Loupe overlay state and label builders in a pure value type, so that overlay logic is testable without touching frame loading or RAW development.

**Scope**
- Move peaking, clipping, and info-level presentation state and label builders into a pure value type in `Packages/`.
- Add unit tests for the extracted label builders and state transitions.
- Leave frame loading, RAW development, and canvas lifecycle code intact.

**Acceptance criteria**
- [ ] Peaking, clipping, and info-level label builders live in `Packages/` with unit tests.
- [ ] `LoupeController` delegates overlay state formatting to the new value type.
- [ ] `make verify` and `make build` pass with zero warnings.
