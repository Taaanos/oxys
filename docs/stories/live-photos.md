# Live Photo pairs

Architecture decision: [ADR-018](../decisions/018-live-photo-pairs.md).

Test fixtures: `IMG_9353.HEIC/.MOV` and `IMG_9355.HEIC/.MOV`. Each pair shares one Content Identifier.

### B-34 · Live Photo pair model and cross-folder pairing

**Depends on:** B-31

> As a user, I want Oxys to pair each Live Photo still with its MOV across folders, so that I see one item for each Live Photo.

**Scope**
- Add `ContentIdentifier` and `LivePhotoPair` in `Packages/Library`.
- Group by filename stem across the opened tree. Verify the QuickTime Content Identifier.
- Apply rating, label, and flag to the pair. Write one sidecar next to the still.
- Add unit tests and a seeded property test for stem collisions. Print the failing seed.

**Acceptance criteria**
- [x] A still and a MOV in different folders pair when the IDs match.
- [x] A stem collision with different IDs does not pair.
- [x] A still with no matching MOV is a plain photo. An unmatched MOV is a plain video.
- [x] No original file changes.

---

### B-35 · Grid badge, expand setting, and Loupe autoplay

**Depends on:** B-34, B-32, B-33

> As a user, I want a Live badge, an expand option, and a silent autoplay, so that I review Live Photos like in Photos.

**Scope**
- Show one Grid cell with a Live badge. Support expand and collapse. Add a default setting.
- Autoplay the MOV once, silent, on Loupe open. Press and hold replays it. Add a setting to turn autoplay off.
- Follow ADR-016 for new commands and settings.

**Acceptance criteria**
- [x] The Grid shows one cell for each pair by default.
- [x] Autoplay runs once and is silent. The setting disables it.
- [x] Press and hold replays the video.

---

### B-36 · Delete dialog, Split, and Rejoin

**Depends on:** B-34, B-35

> As a user, I want to choose what happens to the video when I delete, and to split or rejoin a pair.

**Scope**
- Add a delete dialog: "Move Both to Trash", "Move Photo Only to Trash", "Cancel". Add "Don't ask again" that sets the global default. Follow the HIG.
- Add Split and Rejoin commands. Split copies metadata to both sidecars. Split state lives in the session only.
- "Move Photo Only to Trash" keeps the MOV as a plain video item.

**Acceptance criteria**
- [x] Both files never separate by accident.
- [x] Split and Rejoin change no file content.
- [x] The dialog default follows the saved setting.
