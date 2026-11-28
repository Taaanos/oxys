# Sidecars and other apps

Oxys saves every rating, color label, and reject in a standard `.xmp` sidecar file next to your photo. Oxys never modifies original photo files.

## XMP format

| Decision | XMP property and value |
| --- | --- |
| 1 to 5 stars | `xmp:Rating` = `1` to `5` |
| No rating | `xmp:Rating` = `0` |
| Reject | `xmp:Rating` = `-1` (Adobe Bridge convention) |
| Color label | `xmp:Label` = `Red`, `Yellow`, `Green`, `Blue`, or `Purple` (removed when cleared) |

## How Oxys writes sidecars

- **Created on demand:** Oxys creates a sidecar only when you make a decision on a photo. Browsing alone creates no files.
- **Preserves existing metadata:** If a sidecar already contains Lightroom, Camera Raw, or other metadata, Oxys updates only its own rating and label properties.
- **Atomic writes:** Oxys writes a short-lived hidden temporary file and renames it into place so a crash never leaves a partial file. Writes run in the background without blocking input.
- **Protects damaged files:** If an existing sidecar is malformed or unreadable, Oxys refuses to overwrite it, keeps your decision in memory, and warns you in a banner and the inspector (`⌥⌘I`).
- **Merges external edits:** If another app modifies a sidecar while the folder is open, Oxys reloads it before writing and merges changes property by property.

## Sidecar naming

By default, Oxys names sidecars `name.xmp` (for example, `IMG_0042.xmp`), matching Lightroom Classic and FastRawViewer. To match tools like darktable (`IMG_0042.ARW.xmp`), change **Sidecar name** in **Settings > General**.

- Existing sidecars are never renamed.
- If a photo already has a sidecar in the other naming style, Oxys keeps updating that file.
- New sidecars use your selected style. Check the **File** and **Saved** rows in the inspector (`⌥⌘I`) to see which sidecar a photo uses.

## If Oxys cannot save

If a photo folder is read-only, a camera card is locked or removed, or the disk is full, Oxys displays a non-blocking banner and keeps your decisions in memory so you can continue culling:

- Click **Retry** after fixing the issue (Oxys also retries automatically when you return to the app).
- Press `⇧⌘S` (or click **Save Decisions To…**) to save the `.xmp` sidecars to another folder. Later, move those sidecars next to the matching photos without renaming them.

> [!NOTE]
> If you quit with unsaved decisions, Oxys asks whether to **Save Decisions To…**, **Cancel**, or **Quit Anyway**. If you choose **Quit Anyway**, Oxys retains those decisions in the folder's session and retries writing them the next time you open the folder.

## Use Oxys with other apps

| App | Stars | Color labels | Reject (`-1`) | Setup required |
| --- | --- | --- | --- | --- |
| **Lightroom Classic** | Yes | Yes | Unconfirmed | Copy files to disk first; read metadata if already imported. |
| **RawTherapee 5.11+** | Yes | Yes | No | Enable XMP sidecars in Preferences; match naming style. |
| **RawTherapee 5.10 and earlier** | No | No | No | Upgrade to 5.11 or later. |
| **ART** | Yes | Yes | Yes (trash) | Match sidecar naming style in ART metadata preferences. |
| **RapidRAW** | Yes | Yes | Unconfirmed | Reads `name.xmp` ratings and color labels directly. |

### Lightroom Classic

- Copy photos from the camera card to local storage before adding the folder. Lightroom ignores sidecars when importing directly from a card.
- For photos already in your catalog, select them and choose **Metadata > Read Metadata from Files**.
- **JPEG, HEIC, TIFF, and DNG:** Lightroom stores metadata inside these formats and may ignore `.xmp` sidecars next to them. Oxys still writes the sidecar and never modifies the photo file.

### RawTherapee

1. Open **Preferences > File Browser**.
2. Enable **Load/Save thumbnail rank and color from/to XMP sidecars**.
3. Set **XMP sidecar style** to match Oxys: **Adobe** for `name.xmp`, or **darktable** for `name.ext.xmp`.

RawTherapee stores its trash state outside XMP and ignores `xmp:Rating="-1"`, so rejects from Oxys do not appear in RawTherapee.

### Verification status

Sidecar compatibility has been verified with ART. Lightroom Classic and RawTherapee behavior in the table above is based on their documentation. If an app behaves differently, trust the app and [report an issue](README.md#report-an-issue) with a copy of the `.xmp` file.
