# B-24 · Export RAWs as JXL

**Status:** Parked (blocked by the no-bundled-codec decision; macOS 27.2.1 provides no system JXL encoder, see [jpeg-xl.md](../spikes/jpeg-xl.md)).

**Depends on:** B-21, B-23, V-21, V-22, V-30, V-39

> As a photographer, I want to export a developed RAW as JXL, so that I can keep a high-bit-depth image in a compact format.

**Decisions**
- JXL is an additional format in the existing export panel. Export from RAW files only.
- Develop at the decoder's defaults, as for developed JPEG and HEIC.
- Start with 10-bit Display P3 SDR. Keep future HDR support possible, but do not add HDR export in this story.
- Use the same quality control, maximum file-size control, progress, cancellation, collision naming, and destination-folder guard as other developed formats.
- Copy useful camera and capture metadata from the RAW: EXIF, GPS, IPTC/XMP, maker notes, camera and lens details, and file attributes when supported by the destination and system APIs.
- Preserve the existing private-metadata removal option. When enabled, apply its current rules.
- Preserve Oxys ratings and labels. Remove RAW develop settings and source-layout tags that would be wrong on the developed image, following V-21.
- Do not silently drop useful camera metadata. Report any field category that cannot be copied. Define fail-versus-warn behavior after B-21 measures system support.

**Scope**
- Add a developed JXL format to the existing export path, sizing estimator, panel, job summary, and remembered format settings.
- Render the developed RAW at 10-bit Display P3 SDR and encode JXL using only macOS-provided frameworks.
- Preserve orientation 1, developed pixel dimensions, the embedded color profile, camera metadata, XMP, and file attributes.
- Reuse atomic writes, no-overwrite suffixes, cancellation cleanup, and the folder guard.
- Do not implement HDR, animation, or exports from non-RAW images.

**Acceptance criteria**
- [ ] JXL appears in the existing export panel only when system encoding is available.
- [ ] Output is verified as 10-bit Display P3 SDR and opens on macOS 26 and 27.
- [ ] Output keeps useful camera and capture metadata, including maker notes when system encoding allows it.
- [ ] Output keeps XMP ratings and labels, dates, permissions, and extended attributes where supported.
- [ ] The private-metadata option removes the same fields as other developed formats.
- [ ] Quality and max-file-size modes work with a JXL-specific estimator and preserve full resolution.
- [ ] Cancel, name collisions, metadata loss, and encode failures produce accurate summaries and leave no partial files.
- [ ] The output never overwrites a file and never writes into a folder containing a selected source.

**Open questions**
1. What JXL quality scale and default match the existing 50–100 quality slider? **Proposed:** choose a default from visual and size comparisons in B-21; persist a JXL-specific value.
2. If the system encoder cannot preserve maker notes or another useful camera field, should the export fail or proceed with a warning? **Proposed:** decide after the B-21 capability report; never silently lose fields.
3. Does the system encoder produce alpha for developed RAWs? **Proposed:** preserve alpha if present; otherwise export opaque pixels.
