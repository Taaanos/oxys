# B-31: Video XMP interoperability

Status: **spike complete; manual GUI checks pending (ADR-010, ADR-017).**

Oxys never modifies original video files (`.mov`, `.mp4`, `.m4v`).
Oxys stores video ratings and color labels in standard XMP sidecars (`name.xmp` or `name.ext.xmp` per user setting).

## Findings by tool

| Tool | Reads external `.xmp` for `.mov`/`.mp4` | Writes external `.xmp` for `.mov`/`.mp4` | Notes |
| --- | --- | --- | --- |
| **Lightroom Classic** | No | No | Stores video ratings and labels in its catalog (`.lrcat`). Does not create `.mov.xmp` or `.mp4.xmp`. |
| **Adobe Bridge** | Limited | No (prefers embedded) | Prefers embedded XMP atoms inside video containers rather than external `.xmp` sidecars. |
| **Photo Mechanic** | Yes | Yes | Supports external `.xmp` sidecars for `.mov`, `.mp4`, and `.m4v` without modifying original files. |
| **FastRawViewer** | Yes | Yes | Writes standard external `.xmp` sidecars for supported video previews. |

## Oxys decision (ADR-017)

1. Keep original `.mov`, `.mp4`, and `.m4v` files untouched on disk.
2. Read and write `xmp:Rating` and `xmp:Label` in `name.xmp` (stem) or `name.ext.xmp` (full name), matching the user's sidecar naming setting.
3. Preserve unknown foreign XMP properties and labels using the existing `XMPPatcher` and `SidecarInfo` rules.

## Manual verification checklist (ADR-010)

Run these checks with a local copy of a `.mov` clip and a `.mp4` clip.

| Check | Tool | Steps | Expected or observed |
| --- | --- | --- | --- |
| Read `name.xmp` | Lightroom Classic | Rate/label a clip in Oxys (`name.xmp`). Import folder and run *Metadata > Read Metadata from Files*. | Record whether stars or label appear. |
| Read `name.ext.xmp` | Lightroom Classic | Rate/label a clip in Oxys (`name.ext.xmp`). Import folder and run *Metadata > Read Metadata from Files*. | Record whether stars or label appear. |
| Write metadata | Lightroom Classic | Rate/label a clip in Lightroom and press `Cmd+S`. | Record whether Lightroom writes a sidecar, modifies the video, or keeps it in `.lrcat`. |
| Read/write sidecar | Adobe Bridge | Open a folder with Oxys video sidecars in Bridge; rate/label a clip in Bridge. | Record whether Bridge reads external `.xmp` or embeds XMP in the container. |
