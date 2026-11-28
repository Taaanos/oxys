# Settings and custom keys

Press `⌘,` to open **Settings**. Changes apply immediately across six tabs: **General**, **Keys**, **RAW**, **Analysis**, **Memory**, and **Editors**.

## Settings overview

| Tab | Setting | Default | Notes |
| --- | --- | --- | --- |
| **General** | **Reopen the last folder at launch** | On | Restores active photo, sort, selection, and unsaved decisions (no filter). Starts empty after an unclean quit. |
| **General** | **Advance after rating, label, or reject** | Off | Toggle with `A`. See [Auto-advance](culling.md#auto-advance). |
| **General** | **Show a RAW and its JPEG as one photo** | On | Pairs same-name RAW and JPEG/HEIC files in the same folder. Displays the camera JPEG, applies decisions to both, and selects both in Finder. Switching reloads the folder immediately. |
| **General** | **Burst grouping** | `1 s` | Choose **Off**, **0.5 s**, **1 s**, or **2 s**. See [Cull capture bursts](culling.md#cull-capture-bursts). |
| **General** | **Sidecar name** | `name.xmp` | Choose `name.xmp` or `name.ext.xmp` (darktable style). See [Sidecar naming](sidecars.md#sidecar-naming). |
| **RAW** | **RAW development**, **Automatic RAW at 1:1**, **Lens correction for RAW** | **On Demand**, On, Off | Controls when Oxys develops full RAWs and whether lens correction runs. See [Develop the full RAW](inspecting.md#develop-the-full-raw). |
| **Analysis** | **Focus Peaking**, **Highlight and Shadow Clipping** | **Edges** / magenta, `98%` / `2%` | Configures peaking mode, color, sensitivity, clipping thresholds, and stripes, with reset buttons. See [Inspect sharpness and exposure](inspecting.md). |
| **Memory** | **Frame Cache**, **Cached RAW Frames**, **Thumbnail Cache** | Automatic (`2 GB` cap, `5` RAWs) | Tunes memory usage and clears disk thumbnails. See [Memory](#memory). |
| **Editors** | **Default editor**, **Configured Editors** | First installed preset | Configures apps for `⌘E` and `⌥⌘E`. See [Editors](#editors). |

## Memory

- **Frame Cache:** Memory budget for decoded frames. **Automatic** uses 2 GB or one quarter of your Mac's RAM, whichever is smaller. Choose **Custom** to set a lower limit on lower-memory Macs.
- **Cached RAW Frames:** Maximum developed RAW frames held in memory: **Automatic** (`5`) or **Custom** (`1` to `1000`). **Frame Cache** takes precedence: if cached RAWs exceed the byte limit, the oldest frames are evicted first.
- **Thumbnail Cache:** Shows disk space used by cached Grid and film-strip thumbnails (up to 2 GB). Click **Clear Thumbnail Cache** to delete cached thumbnails without affecting photos, sidecars, or recent folders.

## Editors

Choose your default external editor from the **Default editor** menu (`⌘E` opens photos in it). **Configured Editors** includes Lightroom Classic, RawTherapee, and ART by default; uninstalled apps appear dimmed and cannot be chosen as the default. Click **Add Editor…** to add any macOS app, or **Remove** to delete an editor you added.

## Keys

Use **Settings > Keys** to customize any command's shortcuts or switch key sets. Changes save immediately and update menus and the **Command Bar** (`⌘K` or `?`) without restarting.

| Task | Steps |
| --- | --- |
| Switch key set | Choose **Default** or **Photo Mechanic** in **Key set**. |
| Find a command | Type a command name, view mode, or shortcut in the search field. |
| Change a key | Click an existing key, choose **Change Key…**, and press the new shortcut. |
| Add a key | Click `+` next to a command and press the shortcut. A command can have multiple keys. |
| Remove a key | Click a key and choose **Remove Key** (the command remains in the menu bar). |
| Cancel recording | Press `Esc` while Oxys is waiting for a key. |
| Reset shortcuts | Click the reset arrow next to a modified command, or choose **Keymap file > Reset All…**. |

### Photo Mechanic key set

The **Default** key set follows Lightroom Classic for ratings, labels, and rejects. The **Photo Mechanic** key set adds Photo Mechanic macOS shortcuts while keeping Oxys's Default keys as secondary bindings:

| Command | Added shortcut | Default shortcut (kept) |
| --- | --- | --- |
| Clear Rating / 1–5 Stars | `⌃0`–`⌃5` | `0`–`5`, keypad |
| Zoom In | `+` | `=`, `⌘=`, `⇧⌘=` |
| Highlight Clipping | `B` | `H` |
| Shadow Clipping | `N` | `S` |
| Compare | `V` | `C` |
| Link Zoom and Pan | `L` | `⇧Z` |
| Deselect Active Photo | `D` | `/` |
| Select None | `⌘D` | `⇧⌘A` |
| Invert Selection | `⇧⌘O` | `⇧⌘I` |
| Reload Folder | `F5` | `⌥⌘R` |

Switching key sets clears your custom overrides (Oxys shows how many changes will be removed so you can cancel or export first). If macOS **Switch to Desktop** shortcuts are enabled for `⌃1`–`⌃5`, macOS intercepts those chords, but bare `0`–`5` still rate.

*Photo Mechanic is a trademark of Camera Bits, Inc. Oxys is not affiliated with Camera Bits.*

### Shortcut rules and reserved keys

- **Mode scoping:** Commands that only run in specific views display those modes beneath their name. The same key can run different commands in different modes (for example, `↑` moves up a row in Grid and steps through EXIF values in Loupe).
- **Conflicts:** If a key is already assigned in overlapping modes, Oxys names the conflicting command and waits for **Reassign** or **Cancel**.
- **Cull `⇧` twins:** Rebinding any rating, label, or reject command automatically moves its `⇧` apply-and-advance twin with it. You cannot assign another command to a cull key's `⇧` twin without rebinding the cull command first.
- **Function keys:** `F1`–`F12`, `Page Up`, `Page Down`, and forward delete are supported. On MacBooks, hold `fn` with `F` keys unless configured otherwise in System Settings.
- **Reserved keys:** Oxys does not allow rebinding macOS/app shortcuts (`⌘Q`, `⌘W`, `⌘H`, `⌥⌘H`, `⌘M`, `⌘,`, `⇧⌘/`, ``⌘` ``), `Space` in Loupe (used to drag-pan), or recording `Esc` (use **Remove Key** to unbind `Esc`).

### `Keymap.json` format and recovery

Oxys stores custom bindings and the selected preset in `~/Library/Application Support/Oxys/Keymap.json` (created only when you customize a key or switch presets). Use the **Keymap file** menu to **Export…**, **Import…**, **Show File in Finder**, or **Reset All…**.

You can edit `Keymap.json` directly; Oxys reloads it when you return to the app:

```json
{
  "version": 1,
  "preset": "photomechanic",
  "bindings": {
    "cull.reject": [ { "position": "q" } ],
    "zoom.in": [ { "character": "=", "modifiers": ["command"] } ]
  }
}
```

- Each listed command uses only the shortcuts in its array (`[]` removes all shortcuts for that command).
- `position` binds to a physical key location (layout-independent); `character` binds to a typed punctuation character.
- `modifiers` accepts `"shift"`, `"control"`, `"option"`, and `"command"`.
- Invalid entries are ignored and reported in **Settings > Keys**. If the file cannot be read, Oxys falls back to **Default** and offers **Start Over**, which moves the broken file to `Keymap.json.bak`.
