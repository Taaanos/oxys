# Oxys user guide

Oxys is a keyboard-first RAW photo culler for macOS. Open a folder of photos, rate or reject frames from the keyboard, verify sharpness and exposure, and pass your keepers to your editor.

Oxys works directly on folders with three guarantees:

- **No import or catalog:** Open any folder and start culling immediately.
- **Non-destructive:** Oxys never modifies original photos or deletes files. A reject is an XMP mark, not a deletion.
- **Offline:** Oxys makes no network requests and writes only `.xmp` sidecars into photo folders.

## Guide overview

| Page | What it covers |
| --- | --- |
| [Install Oxys](install.md) | System requirements, Homebrew, GitHub Releases, quarantine removal, and signature verification. |
| [Get started](getting-started.md) | Open your first folder, cull in Loupe, and reveal your keepers in two minutes. |
| [Cull photos](culling.md) | Views, ratings, color labels, rejects, burst grouping, selection, and context menus. |
| [Inspect sharpness and exposure](inspecting.md) | True 1:1 zoom, RAW badge, RAW development, lens correction, focus peaking, clipping, AF points, and EXIF. |
| [Compare two photos](compare.md) | Side-by-side select and candidate workflow with linked 1:1 zoom and EXIF diffs. |
| [Filter, sort, and export](filtering.md) | Multi-pass filtering, sorting, Finder hand-off, external editors, and JPEG or HEIC export. |
| [Sidecars and other apps](sidecars.md) | XMP format, naming styles, read-only recovery, and Lightroom, RawTherapee, ART, and RapidRAW setup. |
| [Settings and custom keys](settings.md) | Settings reference, shortcut remapping, the Photo Mechanic key set, and `Keymap.json`. |
| [Keyboard shortcuts](shortcuts.md) | Complete shortcut reference for every view. |
| [Security and privacy](security.md) | Non-sandboxed decoder risk, local storage paths, and download verification. |

> [!TIP]
> Press `⌘K` (or `?`) anywhere in Oxys to open the **Command Bar**, view shortcuts for the current mode, and run any enabled command. You can also search all commands from the macOS **Help** menu.

## Report an issue

To report a bug, open an issue on [GitHub](https://github.com/Taaanos/oxys/issues) and include:

- The file format (for example, ARW, CR3, or DNG).
- The keys or commands you used.
- The expected and actual behavior.

For interoperability issues with another editor, attach the `.xmp` sidecar file. Do not upload private photos.
