# Filter, sort, and export

Narrow your folder across multiple culling passes, hand off keepers to Finder or an external editor, or export JPEG and HEIC copies.

## Filter photos

Press `\` to show or hide the filter bar, or use the **Filter** menu and shortcuts directly (see [Keyboard shortcuts](shortcuts.md#filter-and-sort)). Filters apply across Grid, Loupe, and Compare, and the window subtitle displays the visible count (for example, `312 of 1,204 shown`).

- **Toggle filter (`⌘L`):** Turn filtering off and back on without losing your criteria.
- **Find by filename (`⌘F`):** Focus the filename search field. Press `Esc` to return keyboard focus to the photo.
- **Quick star filters (`⌥⌘1`–`⌥⌘5`, `⌥⌘0`):** Filter by minimum star rating, or reset to any rating.
- **Rejected photos (`⌥⌘X`):** Cycle through **Show Rejected**, **Hide Rejected**, and **Only Rejected**.
- **Filter bar star modifiers:** Click a star for that exact rating, `⌘`-click to toggle individual ratings, `⇧`-click for a range, or `⌥`-click for that rating or higher.

**Multi-pass culling workflow:**

1. Press `⌥⌘3` to show photos with 3 stars or more.
2. Review the remaining frames in Loupe or Compare and refine their ratings.
3. Raise the threshold to `⌥⌘4`, or press `⌘L` to temporarily view the full folder.

If a new rating or reject causes the active photo to stop matching the current filter, the photo stays on screen until you step away so the view does not jump.

## Sort and reload

Sort by **Capture Time** (default) or **Filename** in ascending or descending order using the filter bar or **Filter** menu. Opening a new folder starts unfiltered in ascending capture-time order; reopening a previously viewed folder restores its sort order and active photo, with no active filter.

Oxys removes deleted photos from the view automatically. If new photos are added while a folder is open, the window subtitle prompts you to press `⌥⌘R` to reload.

## Hand off to Finder or an editor

Select the photos you want (for example, `⌘A` after filtering), or leave nothing selected to act on the active photo:

- **Reveal in Finder (`⌘R`):** Opens one Finder window with those files selected. `.xmp` sidecars remain next to the photos.
- **Copy Path (`⌥⌘C`):** Copies the selected file paths, one per line.
- **Share:** Right-click any photo and choose **Share** to send originals via the macOS Share menu (including AirDrop).
- **Open in an editor (`⌘E` / `⌥⌘E`):** Press `⌘E` to open in your default editor, or `⌥⌘E` to choose an installed editor (`↑`/`↓` and `Return`, or a number key). Oxys writes any pending sidecar updates first so the editor reads your latest decisions. For RAW+JPEG pairs, Oxys opens the RAW file. Manage editors in [Settings > Editors](settings.md#editors).

## Export JPEG or HEIC files

Export selected RAW files (or the active RAW) as shareable JPEG or HEIC files without opening a separate RAW converter.

| Format | Output | Metadata kept | Best for |
| --- | --- | --- | --- |
| **Embedded JPEG (camera preview, fastest)** | Largest embedded JPEG inside the RAW, not recompressed | EXIF, GPS, maker note (when valid), XMP rating/label, file dates and attributes | Instant proofs and quick previews |
| **Developed JPEG (best compatibility)** | Full-size 8-bit sRGB JPEG developed by macOS | EXIF, GPS, maker note, XMP rating/label, file dates and attributes | Universal sharing and web compatibility |
| **Developed HEIC (best compression)** | Full-size 10-bit Display P3 HEIC developed by macOS (shown only if supported by your Mac) | EXIF, GPS, XMP rating/label, file dates and attributes (HEIC does not store maker notes) | Wide-gamut color and smaller file size |

### Export steps

1. Select the photos to export (or leave nothing selected to export the active photo).
2. Press `⇧⌘E` and choose a destination folder. Oxys refuses any folder that holds the source photos.
3. Choose an output **Format**. For developed formats, adjust the **Quality** slider (50%–100%; defaults are 92% for JPEG and 80% for HEIC). Oxys remembers your format and quality per format.
4. Optional: select **Remove location and serial numbers**.
5. Click **Export**.

Exports run in the background while you continue culling. Press `⌘.` (or click **Cancel**) to stop after the current file finishes, leaving no partial files behind. When finished, the summary lists skipped non-RAW files, files without an embedded JPEG, failures, and renamed files. Click **Show in Finder**, or press `⌘.` to dismiss.

### Export details

- **Naming:** Output files use the RAW stem (`name.jpg` or `name.heic`). Oxys never overwrites existing files; conflicts append `-1`, `-2`, and so on.
- **Rendering:** Developed exports use macOS default RAW rendering (as-shot white balance, default tone, sharpening, noise reduction, and lens correction), not the neutral decode shown by `R` in Loupe.
- **Metadata:** RAW-specific tags (such as color matrices and DNG private blocks) and external editor adjustment settings are excluded. Creation/modification dates, permissions, and extended attributes (such as Finder tags) are preserved.
- **Untouched embedded bytes (advanced):** To export the exact embedded JPEG bytes without transplanting EXIF or XMP from the RAW, quit Oxys and run `defaults write com.thanosam.Oxys extractExactBytes -bool YES`. File dates and attributes are still copied.

### Remove location and serial numbers

Exports preserve GPS coordinates and device identifiers by default. Enable **Remove location and serial numbers** in the Export panel (remembered across exports) to strip sensitive metadata across all three formats:

- **Removed:** EXIF GPS block, camera owner name, camera and lens serial numbers, image unique ID, the entire maker note (including camera-specific focus data), XMP GPS/owner/serial/location/drone blocks, and IPTC location and creator contact fields. For embedded JPEGs, the preview's own XMP (including ratings and labels) is also stripped.
- **Kept:** Camera and lens model, exposure settings, capture time, file dates, artist and copyright fields, and (for developed exports) your Oxys XMP rating and color label.

If Oxys cannot parse an XMP packet to sanitize it, Oxys omits that packet and reports the file in the summary rather than copying uncleaned metadata.
