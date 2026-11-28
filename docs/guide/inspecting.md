# Inspect sharpness and exposure

Verify true sensor sharpness, focus placement, and exposure in Loupe and Compare views. See [Keyboard shortcuts](shortcuts.md#zoom-and-raw) for the full list of zoom, pan, and overlay keys.

## Zoom and pan

Press `Z` to toggle between Fit and 1:1, or hold `Z` to inspect at 1:1 momentarily and return to Fit on release. At 1:1, one image pixel maps to one physical screen pixel, showing true sensor detail on Retina displays.

When you zoom from Fit, Oxys anchors on the pointer if it is over the photo. Otherwise, Oxys zooms to the camera's AF point when available, or to the center of the photo.

- **Zoom steps and gestures:** Use `=` / `-` (or `⌘+` / `⌘-`) to step through Fit, 25%, 50%, 100%, 200%, and 400%. You can also pinch, `⌥` + scroll, or double-click to zoom at the pointer.
- **Pan:** Scroll with two fingers, drag (or hold `Space` and drag), or press `⌥` + arrows (quarter view) and `⌥⇧` + arrows (full view). Bare arrow keys always step to the next or previous photo.
- **Sticky Zoom (`⌥Z`):** On by default in Loupe. When you move to the next photo while zoomed in, Oxys keeps the same zoom level and position so you can check the same subject across a burst.

## Read the RAW badge

The JPEG preview embedded inside a RAW file is often smaller than the sensor image. The RAW badge shows which pixels are currently on screen. Press `⌥P` to toggle the RAW badge and `⌥I` to toggle the decision badge.

| Badge | Meaning |
| --- | --- |
| `Preview 1616 px` | Embedded preview displayed at or below its native resolution. |
| `Preview enlarged 2.4×` ⚠ | Embedded preview stretched past 100%; sharpness cannot be judged reliably. |
| `Preview 1:1, not sensor pixels` ⚠ | Embedded preview at 100%, but smaller than the camera sensor. |
| `Loading full size` ⚠ | Screen-size stand-in while the full preview loads. |
| `Developing` ⚠ | RAW development in progress; embedded preview remains visible until ready. |
| `RAW`, `RAW 1:1`, `RAW enlarged 2×` | Developed RAW. At `RAW 1:1`, every pixel is a true sensor pixel. |
| `Camera JPEG`, `Camera JPEG 1:1` | Camera JPEG from a paired RAW+JPEG photo. |
| `Camera JPEG enlarged 2×` ⚠ | Camera JPEG stretched past 100%. |
| `Full file`, `1:1`, `Enlarged 2×` ⚠ | Standalone JPEG, HEIC, or TIFF file. |

> [!IMPORTANT]
> Any badge with a warning symbol (⚠) means you are not looking at true 1:1 sensor pixels. Press `R` to develop the RAW before judging critical sharpness.

## Develop the full RAW

Press `R` to swap the embedded preview for the developed RAW (press `R` again to return to the preview, or press while developing to cancel). Stepping to another photo also cancels development. Press `⇧R` to develop every RAW for the rest of the current session.

Oxys develops RAWs neutrally, with sharpening and noise reduction turned off, so you evaluate what the sensor actually recorded.

Configure development behavior in **Settings > RAW**:

- **RAW development:** Choose **On Demand** (default; use `R` or `⇧R`), **Always** (develops every RAW and pre-develops adjacent frames in the background), or **Never** (embedded previews only; `R` and `⇧R` are disabled).
- **Automatic RAW at 1:1:** Enabled by default in **On Demand** mode. Automatically develops the RAW when you zoom to 1:1 on an undersized preview.
- **Lens correction (`⌥L`):** Off by default so 1:1 displays unresampled sensor pixels. When enabled, the macOS RAW decoder applies lens geometry correction for supported cameras, and the active RAW re-develops immediately. Check the **Lens correction** row in the inspector (`⌥⌘I`) to see whether the current image shows **Applied**, **Off**, **Not supported**, or **Camera preview**.

## Focus peaking

Press `F` to toggle focus peaking on or off, or hold `F` for a momentary check. Press `⇧F` to switch modes (and turn peaking on if it is off):

- **Edges:** Marks outlines of sharp contrast.
- **Fine Detail:** Marks fine texture and small detail, and also reveals more noise.

The peaking readout labels whether the analysis runs on the preview or the developed RAW. Adjust color (default magenta) and sensitivity (**Strict** to **Loose**) in **Settings > Analysis**.

## Highlight and shadow clipping

Press `H` to mark blown highlights in red and `S` to mark blocked shadows in blue (tap to toggle, hold for a momentary check). Press `⌥H` to open the **Clipping Thresholds** popover.

- A pixel counts as a highlight when **any** channel meets or exceeds the highlight threshold (default 98%).
- A pixel counts as a shadow when **all** channels are at or below the shadow threshold (default 2%).

Thresholds adjust in 1% steps and persist across launches. A readout displays the clipped percentage and pixel source (preview or RAW). Enable **Stripes instead of solid color** in **Settings > Analysis** to view the photo through the overlay.

## AF points

Press `P` in Loupe or Compare to overlay the camera's autofocus area (tap to toggle, hold for a momentary check).

- When the camera records an AF area size (Canon, Nikon Z, and newer Sony bodies), Oxys draws the AF box; otherwise it draws a crosshair at the focus point.
- Manual-focus Sony frames suppress stale AF coordinates so neither `P` nor `Z` uses an outdated point.

## Info overlay, histogram, and inspector

- **Info overlay (`I`):** Cycles through **Off**, **Filename and Rating**, and **Filename, Rating, and EXIF**.
- **Histogram (`⇧I`):** Toggles the luminance and RGB histogram with clipping indicators and source label (preview or RAW).
- **EXIF panel (Loupe):** Oxys reads camera, lens, exposure, GPS, and maker-note focus metadata without decoding the image (Sony, Canon, Nikon, Fujifilm, and other compatible formats). Press `↑` or `↓` to step through EXIF rows and `⌘C` to copy the focused value (or all values if none is focused). For geotagged photos, choose **View > Show in Maps**.
- **Inspector sidebar (`⌥⌘I`):** Shows the histogram, RAW lens correction status, full EXIF list, and sidecar status in any view. Click a row (or press `⌥↑` and `⌥↓` in Grid or Loupe) to step through rows, press `⌘C` to copy the focused value, and press `Esc` to return keyboard focus to the photo.
