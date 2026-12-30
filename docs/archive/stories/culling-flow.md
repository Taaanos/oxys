# Culling flow and navigation polish

Prioritized stories from the culling-flow review. Each story keeps open questions so we can challenge assumptions before implementation.

### B-37 · Empty filter state across Grid, Loupe, and Compare

**Depends on:** M-20, V-08, V-35

> As a user, I want a clear empty-filter state with a reset action when no photos match, so that stale photos never stay on screen.

**Scope**
- Clear `LoupeController.presented` when `currentPhoto` is `nil` so stale photos never remain on screen.
- Show an empty-filter state with a Clear Filter action in Grid and Loupe.
- Handle fewer than two matching photos in Compare without leaving stale panes frozen.

**Open questions**
- `B-37/Q1`: When a filter leaves 1 matching photo in Compare, should Compare show an inline notice with "Open in Loupe" and "Clear Filter", or exit to Loupe automatically? *Decided:* Exit to Loupe automatically.
- `B-37/Q2`: Should Grid and Loupe use native `ContentUnavailableView` (per V-35) or a glass overlay plate? *Decided:* Use native `ContentUnavailableView` with a Clear Filter button.

**Acceptance criteria**
- [x] Filtering to zero photos clears the active photo in Loupe.
- [x] Grid and Loupe show a clear message and a Clear Filter action when zero photos match.
- [x] Compare handles zero or one matching photo without stale panes or silent cull failures.

---

### B-38 · Mode-scoped file actions and Loupe thumbnail multi-selection

**Depends on:** M-19, V-12, V-20, V-21

> As a user, I want file actions to target the photos I see in the active mode, and I want to select multiple thumbnails in Loupe for quick export.

**Scope**
- Make `file.edit`, `file.editIn`, `file.extract`, `file.reveal`, and `file.copyPath` target the active mode consistently (matching `copyTargetPhotos`).
- Prevent a hidden Grid selection from hijacking file actions in Loupe or Compare.
- Support explicit multi-selection in Loupe via Film Strip thumbnails so a user can pick starred photos and export them quickly.

**Open questions**
- `B-38/Q1`: Should Film Strip multi-selection in Loupe share `FolderModel.selection` with Grid, or stay separate so prior Grid selections never carry over unexpectedly? *Decided:* Keep Loupe Film Strip selection separate (`loupeSelection`) so hidden Grid selections never carry over into Loupe or Compare.
- `B-38/Q2`: When the Film Strip is hidden in Loupe, should file actions target only the active photo, or show a selection badge? *Decided:* Target only the active photo when the Film Strip is hidden.
- `B-38/Q3`: Should `⌘`-click on a Film Strip thumbnail toggle selection without changing the active Loupe photo? *Decided:* Toggle selection without jumping the active photo.

**Acceptance criteria**
- [x] File actions in Loupe and Compare never act on an invisible Grid selection.
- [x] Users can select multiple thumbnails in Loupe's Film Strip and export, edit, copy, or reveal them.
- [x] Film Strip selection state is visible and reachable by VoiceOver.

---

### B-39 · Compare mode defaults to Candidate active

**Depends on:** V-08

> As a user, I want Compare mode to lock my starting photo as Select and activate Candidate on the right, so that arrow keys step through candidates immediately.

**Scope**
- Update `ComparePair.start` so entering Compare from a single photo (in Loupe or Grid) locks that photo as `Select` and activates `Candidate`.
- Keep the active side on the photo matching `current` when entering Compare from two selected Grid photos.

**Open questions**
- `B-39/Q1`: After `↑` (`compare.advance`) promotes Candidate to Select, should `active` always become `.candidate` so `→` continues stepping candidates? *Decided:* Set `active` to `.candidate` after `↑`.

**Acceptance criteria**
- [x] Entering Compare from Loupe or a single Grid photo sets `Candidate` as the active side.
- [x] Pressing `→` immediately after entering Compare steps `Candidate` while `Select` stays locked.
- [x] Entering Compare with two selected Grid photos keeps `current` as the active side.

---

### B-40 · Collapsed stack cover sync between Loupe and Grid

**Depends on:** M-12, V-20

> As a user, I want the Grid thumbnail and the active photo target to match when I return from Loupe to a collapsed stack.

**Scope**
- Keep the displayed Grid thumbnail and `currentURL` / action target synchronized when returning from Loupe to a collapsed stack in Grid.

**Open questions**
- `B-40/Q1`: On returning to Grid from a non-cover frame of a collapsed stack, should Oxys normalize `currentURL` to the stack cover, display the last-viewed frame as temporary cover, or expand that stack? *Decided:* Normalize `currentURL` to the stack cover on Grid entry.

**Acceptance criteria**
- [x] Returning to Grid from any frame in a collapsed stack leaves `currentURL` and the displayed cell thumbnail in sync.
- [x] Pressing `Return` or `⌘C` on the focused collapsed stack acts on the photo shown on that cell.

---

### B-41 · Return to previous mode on Esc from Compare

**Depends on:** M-13, V-08

> As a user, I want Esc in Compare mode to return to the view I came from, while G always opens Grid.

**Scope**
- Record the originating mode (`.grid` or `.loupe`) when entering Compare.
- Make `Esc` return to that mode, while `G` always switches to Grid.

**Open questions**
- `B-41/Q1`: Should `Esc` in Compare use a dedicated `compare.exit` command in `CommandTable` (per ADR-016) so menus and the Command Bar show "Exit Compare"? *Decided:* Add `compare.exit` bound to `Esc` in Compare mode.

**Acceptance criteria**
- [x] Pressing `Esc` in Compare returns to Loupe when Compare opened from Loupe.
- [x] Pressing `Esc` in Compare returns to Grid when Compare opened from Grid.
- [x] Pressing `G` in Compare always switches to Grid.

---

### B-42 · HIG-aligned Undo and Redo feedback

**Depends on:** M-09, D-12

> As a user, I want subtle, native visual confirmation when I undo or redo a decision, without noisy HUD text.

**Scope**
- Give clear, restrained macOS HIG-aligned visual confirmation when `⌘Z` or `⇧⌘Z` restores decisions across Grid, Loupe, and Compare.
- Avoid verbose or noisy HUD prints.

**Open questions**
- `B-42/Q1`: What is the cleanest HIG presentation — a minimal confirmation cue, a brief highlight on the restored Grid cell / Loupe rating glyphs, or subtle status feedback? *Decided:* Use a brief accent highlight on restored Grid cells and a restrained pulse on Loupe/Compare decision glyphs. Show a short icon-and-phrase HUD capsule only when the glyphs alone do not confirm the restore.
- `B-42/Q2`: Should single-photo undo in Loupe rely on the existing rating glyph pulse when the Info Strip is visible, and show extra feedback only in Grid or when the Info Strip is hidden? *Decided:* Single-photo restores on the active frame in Loupe or Compare suppress the HUD when decisions are visible and Reduce Motion is off. Grid, batch restores, jumps, hidden decisions, and Reduce Motion show the HUD capsule.

**Acceptance criteria**
- [x] Undoing or redoing a decision produces clear, restrained visual feedback in Grid, Loupe, and Compare.
- [x] VoiceOver announces the restored photo and decision.
- [x] The feedback follows macOS HIG and avoids verbose HUD clutter.

---

### B-43 · Single-stack expand and collapse shortcut in Grid

**Depends on:** M-05, M-12

> As a user, I want a keyboard shortcut to expand or collapse only the focused stack in Grid, so that I do not have to reach for the mouse or expand all stacks.

**Scope**
- Add a `view.burstToggle` command in Grid to expand or collapse only the focused stack.
- Complement `view.burstCollapseAll` (`⌥⌘⇧B`) and register the command in `CommandTable` per ADR-016.

**Open questions**
- `B-43/Q1`: Which default shortcut avoids conflicts with `⌥B` (`view.stackingOptions`) and `Space` (`view.loupe`)? *Decided:* Use `⌥↩` (`Option-Return`) in Grid mode only.

**Acceptance criteria**
- [x] Pressing the shortcut in Grid toggles only the stack under `currentURL`.
- [x] The command appears in the menu bar, Command Bar, and Keymap settings per ADR-016.
- [x] VoiceOver announces whether the stack expanded or collapsed.

---

### B-44 · Photo position counter in Loupe

**Depends on:** M-18, D-11, V-24

> As a user, I want to see my current position in the folder inside Loupe's info strip, so that I know my culling progress at a glance.

**Scope**
- Show the current index and visible total (for example, `42 / 318`) in Loupe's `InfoStrip`.

**Open questions**
- `B-44/Q1`: Should the counter appear only in `InfoStrip`, or also in the corner overlay during Focus Mode (`⇥`)? *Decided:* Show in `InfoStrip` only so Focus Mode stays minimal.

**Acceptance criteria**
- [x] Loupe's `InfoStrip` shows the 1-based position and visible count using monospaced digits.
- [x] The counter updates immediately when stepping, filtering, or deleting photos.
- [x] Contrast probe and VoiceOver labels remain clean and accurate.

---

### B-45 · Esc clears EXIF field focus before leaving Loupe

**Depends on:** M-16, M-18

> As a user, I want Esc to clear EXIF field focus first when an EXIF row is selected in Loupe, so that I do not leave Loupe by accident.

**Scope**
- In Loupe, when `loupe.focusedExifField` is non-nil, pressing `Esc` clears EXIF field focus instead of exiting to Grid.
- Pressing `Esc` a second time exits to Grid.

**Open questions**
- `B-45/Q1`: Should stepping to another photo (`←` / `→`) also clear `focusedExifField` so `⌘C` does not unexpectedly copy EXIF on the next frame? *Decided:* Clear `focusedExifField` on photo change, when EXIF hides, on Focus Mode, on reset, and when leaving Loupe.

**Acceptance criteria**
- [x] With an EXIF row focused in Loupe, pressing `Esc` clears the focus and stays in Loupe.
- [x] Pressing `Esc` again with no EXIF row focused exits to Grid.
- [x] `⌘C` copies the photo again once EXIF field focus is cleared.

---

### B-46 · Grid Auto-Advance respects collapsed stacks and selection

**Depends on:** M-12, V-11

> As a user, I want Auto-Advance in Grid to step to the next visible cell, so that it never lands inside a collapsed stack.

**Scope**
- Route Grid Auto-Advance through `folder.moveInGrid(.next)` instead of `folder.move(.next)`.
- Define how Auto-Advance behaves when multiple Grid cells are selected.

**Open questions**
- `B-46/Q1`: When multiple Grid cells are selected and Auto-Advance is on, should Auto-Advance stay disabled or advance past the last selected cell? *Decided:* Disable Auto-Advance for multi-cell Grid actions (`targetCount != 1`).

**Acceptance criteria**
- [x] Rating or rejecting a photo before a collapsed stack with Auto-Advance on lands on the stack cover cell.
- [x] Auto-Advance in Grid never moves `currentURL` onto a hidden frame inside a collapsed stack.
- [x] Multi-cell Grid culling follows the decided Auto-Advance rule.

---

### B-47 · Post-stack navigation after Reject Rest of Stack

**Depends on:** M-12, V-11

> As a user, I want a clean step to the next item after rejecting the rest of a stack with `⌥X`, so that I do not step through frames I just rejected.

**Scope**
- Review how `⌥X` ("Reject Rest of Stack") and `⌥⌘→` ("Next Stack") interact with single photos between stacks when "Hide Rejected" is off.

**Open questions**
- `B-47/Q1`: Should `⌥X` with Auto-Advance enabled jump to the first frame after the stack, or should `⌥⌘→` stop at the next non-rejected photo? *Decided:* Make `cull.rejectBurstRest` (`⌥X`) shift-advancing so Auto-Advance and `⇧⌥X` move to the first item after the stack without skipping singletons. Keep `⌥⌘→` focused on stack-to-stack jumps.

**Acceptance criteria**
- [x] After `⌥X`, the user can move past the rejected stack frames in one step even when "Hide Rejected" is off.
- [x] Single non-stacked photos after a stack are not skipped unexpectedly.
