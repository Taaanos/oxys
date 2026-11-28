# Compare two photos

Compare view displays two photos side by side so you can pick the sharper or stronger frame.

- The left photo is the **select** (your best frame so far).
- The right photo is the **candidate**.
- One side is **active**, marked by a ring. Every rating, label, and reject key applies to the active side.

![Compare view with the select on the left and the candidate on the right](../screenshots/compare-fit.png)

## Open and navigate Compare

Press `C` in Grid or Loupe to enter Compare:

- With two photos selected, Compare opens those two photos.
- Otherwise, Compare pairs the active photo with the next photo (or the previous photo if you are on the last frame).

Use these keys to work through candidates (see [Keyboard shortcuts](shortcuts.md#compare) for the full list):

- Press `⌥⇥` to switch the active side.
- Press `←` or `→` to step the active side to another photo, automatically skipping the photo shown on the other side.
- Press `↓` to swap the select and candidate (the active ring stays on the same side).
- Press `↑` to promote the candidate to select and load the next photo as the new candidate.
- Hold `⇧` with a cull key (for example, `⇧X`) to rate or reject the active side and advance that side to the next photo.
- Press `E`, `Return`, or `Space` to open the active photo in Loupe, or `G` / `Esc` to return to Grid.

**Typical workflow:** Inspect both frames, press `X` to reject the weaker one, then press `↑` or `→` to pull in the next candidate.

## Compare sharpness and metadata at 1:1

Zoom, RAW development, and analysis overlays work across both panes together:

- Press `Z` to zoom both sides to 1:1 at the same relative point. Panning moves both panes together while linked.
- Press `⇧Z` to unlink zoom and pan so you can align a shifted subject on one side. Press `⇧Z` again to re-link while preserving the offset.
- Press `R` to develop the full RAW on both sides, and use `F`, `H`, `S`, and `P` for focus peaking, clipping, and AF points on both panes.

Each pane displays its own RAW badge and info strip. Oxys highlights EXIF values that differ between the two photos so changes in shutter speed, aperture, or ISO stand out immediately.
