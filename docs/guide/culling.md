# Cull photos

Switch between views, apply ratings, labels, and rejects, cull capture bursts, and work with selections. All shortcuts on this page use the Default key set; see [Keyboard shortcuts](shortcuts.md) for the complete key table.

## Views and window layout

Oxys has three views, available from the toolbar picker or the keyboard:

- **Grid (`G` or `Esc`):** Browse thumbnails, adjust thumbnail size (`-` and `=`), and select multiple photos. Double-click or pinch out on a thumbnail to open Loupe.
- **Loupe (`E`, `Return`, or `Space`):** Review one photo at full window size. Swipe left or right with two fingers on a trackpad to move between photos, or pinch in at Fit to return to Grid. Press `⌥⌘F` to toggle the **film strip** beneath the photo.
- **Compare (`C`):** Review two photos side by side. See [Compare two photos](compare.md).

Use these window controls in any view:

- **Title and subtitle:** Shows the folder name, visible photo count (for example, `312 of 1,204 shown`), selection count, and reload notices.
- **Focus mode (`⇥`):** Hides the toolbar and all panels except the RAW badge and current decision. Press `⇥` again to restore the previous layout. Moving the pointer does not reveal hidden panels.
- **Toolbar (`⌥⌘T`) and Full Screen (`⌃⌘F`):** Toggle the toolbar independently or enter macOS full screen.

## Rate, label, and reject

Use `1`–`5` for stars, `0` to clear stars, `[` / `]` to step stars down or up, `6`–`9` for red, yellow, green, and blue labels, and `X` to reject. Numeric keypad digits work identically. Purple has no default shortcut; apply it from the **Photo** menu or assign a key in **Settings > Keys**.

Decision rules:

- Pressing a photo's current star rating does nothing.
- Pressing a photo's current color label removes that label.
- Pressing `X` on a rejected photo clears the reject and leaves the photo unrated (previous stars are not restored).
- Pressing `]` on a rejected photo sets it to 1 star; pressing `[` does nothing.
- Cull keys ignore key repeat, so holding `⇧3` modifies only one photo.
- Color labels render as colored circles. When macOS **Differentiate Without Color** is enabled, each circle also displays its initial letter.
- Rejected photos stay on disk. Rejecting only writes an XMP mark; Oxys never moves or deletes files.

### Auto-advance

Hold `⇧` with any rating, label, or reject key (for example, `⇧3` or `⇧X`) to apply the decision and step to the next photo. In Compare view, `⇧` advances only the active side.

Press `A` (or enable **Advance after rating, label, or reject** in **Settings > General**) to advance automatically after every cull key. While auto-advance is on, hold `⇧` to apply a decision and stay on the current photo.

### Undo and redo

Press `⌘Z` to undo and `⇧⌘Z` to redo the last cull action, including the `.xmp` sidecar write on disk. Batch edits (such as rating a Grid selection or rejecting the rest of a burst) count as one undo step. The **Edit** menu names the exact action (for example, **Undo Set Rating**).

## Cull capture bursts

Oxys automatically groups consecutive photos taken within a configurable EXIF capture-time gap into bursts. Photos without an EXIF capture time are never grouped (file modification times are ignored).

- **Visual cues:** When sorted by capture time, connecting bands link adjacent burst frames in Grid and the film strip. The Loupe and Compare info strip shows `Burst 3/7`, and the inspector shows `Burst 3 of 7`.
- **Jump between bursts:** Press `⌥⌘→` (**Next Burst**) or `⌥⌘←` (**Previous Burst**) in Grid, Loupe, or Compare when burst grouping is enabled and the folder is sorted by capture time.
- **Reject Rest of Burst (`⌥X`):** Keeps your chosen photo (the current photo in Loupe, the active side in Compare, or all selected photos in Grid) plus any burst siblings that already have 1–5 stars, and rejects every other unstarred frame in that burst in one undo step. Also available in the **Photo** menu and the right-click menu.
- **Configure the gap:** Choose **Off**, **0.5 s**, **1 s** (default), or **2 s** in **Settings > General > Burst grouping**, or toggle grouping on and off with `⌥⌘B` (**View > Group Bursts**).

## Select multiple photos

In **Grid** view, cull keys apply to all selected photos. In **Loupe** and **Compare** views, cull keys apply only to the displayed photo (or active side).

- Extend a Grid selection with `⇧` + arrow keys.
- Press `⌘A` to select all visible photos (respecting any active filter), `⇧⌘A` (or `Esc` in Grid) to clear the selection, `⇧⌘I` to invert it, and `/` to deselect the active photo.
- Press `⌥⌘A` to open the **Select by Rating or Label** overlay. Click icons or press keys (`1`–`5` exact stars, `⇧1`–`⇧5` at most, `⌥1`–`⌥5` at least, `0` unrated, `X` rejected, `6`–`9` color labels, `-` no label), then press `Return` or `Esc` to close.

## Right-click context menu

Right-click any photo in Grid, Loupe, Compare, or the film strip to access **Rate**, **Reject**, **Reject Rest of Burst**, **Label**, **Reveal in Finder**, **Copy Path** (`⌥⌘C`), **Share** (macOS Share menu, including AirDrop), **Edit in External Editor** / **Edit In**, and **Export**. In Grid, right-clicking inside your current selection keeps the selection; right-clicking outside it selects only the clicked photo.

## Accessibility

Every control is reachable from the keyboard, and VoiceOver announces each photo's state as one phrase (for example, "3 stars, red label"). When macOS Full Keyboard Access is enabled, `⇥` moves focus between controls; use `⌥⌘T` to hide the toolbar instead.
