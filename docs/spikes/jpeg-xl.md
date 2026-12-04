# B-21 spike · Native JXL decode, metadata, and encode capabilities

Spike code: the `JxlSpike` tool in `Packages/Imaging`. Re-run with:

```sh
cd Packages/Imaging && swift build -c release --product JxlSpike
.build/release/JxlSpike capabilities
.build/release/JxlSpike inspect <jxl files...>
```

Measured on a MacBook with Apple M4 (`arm64`), macOS 27.2.1 (Build `26B131`), Swift 6.4.2, and macOS 27.2 SDK.
Test fixtures were generated locally with `cjxl` v0.13.0 (`libjxl` 0.13.0), `jxlinfo` 0.13.0, and `exiftool` 13.55.
Nothing from `libjxl` or `exiftool` is bundled in Oxys.

> [!IMPORTANT]
> **Summary verdict:** macOS 27.2.1 decodes still JXL images and extracts EXIF, GPS, IPTC, and Apple/Canon maker notes. macOS 27.2.1 provides **no system encoder** for JXL. Story **B-24 (Export RAWs as JXL)** is blocked by the no-bundled-codec decision.

## Encode capabilities (rejected)

System frameworks on macOS 27.2.1 cannot encode JXL images.

| API or tool | Probe | Result |
| --- | --- | --- |
| UniformTypeIdentifiers | `UTType.jpegxl.identifier` | `public.jpeg-xl` |
| Image I/O source types | `CGImageSourceCopyTypeIdentifiers()` | Includes `public.jpeg-xl` |
| Image I/O destination types | `CGImageDestinationCopyTypeIdentifiers()` | 22 types; excludes `public.jpeg-xl` |
| Image I/O memory destination | `CGImageDestinationCreateWithData(..., "public.jpeg-xl", 1, nil)` | Returns `nil` |
| Image I/O file destination | `CGImageDestinationCreateWithURL(..., "public.jpeg-xl", 1, nil)` | Returns `nil` |
| `sips` CLI | `sips --formats` | Lists `public.jpeg-xl jxl` as read-only (no `Writable`) |
| Core Image | `CIContext` representation methods in SDK 27.2 | Supports JPEG, PNG, TIFF, HEIF, OpenEXR only; no JXL method |
| VideoToolbox encoder list | `VTCopyVideoEncoderList` | Lists `jpeg` only; no JXL encoder |
| VideoToolbox session | `VTCompressionSessionCreate(..., kCMVideoCodecType_JPEG_XL)` (`'jxlc'`) | Fails with status `-12908`, `nil` session |

**Conclusion:** 10-bit Display P3 SDR encoding through macOS frameworks is not supported.
No system-exported JXL file can be produced to verify on macOS 26 and 27.

## Decode, thumbnail, alpha, color, and layout results

Image I/O recognizes `public.jpeg-xl` from both URL extensions and raw `Data` bytes without a hint.
Each full decode timing below uses a fresh `CGImageSource` and draws the `CGImage` into a `CGContext` (median of 5 runs).
Note: Image I/O uses an out-of-process helper for JXL pixel decode, which returns zeroed pixels inside strict terminal sandboxes; unsandboxed Oxys decodes pixels normally.

| Fixture | Layout & coding | Expected (`jxlinfo`) | Image I/O full decode | Thumbnail (`max 512`, `WithTransform=true`) |
| --- | --- | --- | --- | --- |
| `srgb-lossy.jxl` | Bare codestream, lossy | 240×160, 8-bit sRGB | 240×160, 8 bpc, `kCGColorSpaceSRGB`, 0.01 ms | 240×160, 8 bpc, `kCGColorSpaceSRGB`, 1.10 ms |
| `srgb-lossless.jxl` | Bare codestream, lossless | 240×160, 8-bit sRGB | 240×160, 8 bpc, `kCGColorSpaceSRGB`, exact pixels | 240×160, 8 bpc, `kCGColorSpaceSRGB`, 4.25 ms |
| `container.jxl` | ISOBMFF container, lossy | 240×160, 8-bit sRGB | 240×160, 8 bpc, `kCGColorSpaceSRGB`, 0.01 ms | 240×160, 8 bpc, `kCGColorSpaceSRGB`, 1.07 ms |
| `p3-10bit-lossy.jxl` | Container, lossy | 240×160, 10-bit Display P3 | 240×160, 10 bpc, 32 bpp, `kCGColorSpaceDisplayP3` | 240×160, 10 bpc, `kCGColorSpaceDisplayP3`, 1.31 ms |
| `p3-10bit-lossless.jxl` | Container, lossless | 240×160, 10-bit Display P3 | 240×160, 10 bpc, 32 bpp, `kCGColorSpaceDisplayP3` | 240×160, 10 bpc, `kCGColorSpaceDisplayP3`, 4.12 ms |
| `p3-16bit-lossy.jxl` | Container, lossy | 240×160, 16-bit Display P3 | 240×160, 16 bpc, 64 bpp, `kCGColorSpaceDisplayP3` | 240×160, 16 bpc, `kCGColorSpaceDisplayP3`, 0.92 ms |
| `p3-16bit-lossless.jxl` | Container, lossless | 240×160, 16-bit Display P3 | 240×160, 16 bpc, 64 bpp, `kCGColorSpaceDisplayP3` | 240×160, 16 bpc, `kCGColorSpaceDisplayP3`, 3.71 ms |
| `rec2020-16bit-lossy.jxl` | Container, lossy | 240×160, 16-bit Rec. 2100/709 | 240×160, 16 bpc, `ProfileName=QuickTime 'nclc' Video (9,1,2)`, `cs=nil` | 240×160, 16 bpc, `cs=nil`, 1.28 ms |
| `alpha-lossy.jxl` | Container, lossy | 240×160, 8-bit RGB+Alpha | 240×160, `alpha=last`, `(0,0,0,0)` / `(100,10,10,128)` / `(20,80,240,255)` | 240×160, `alpha=last`, 1.47 ms |
| `alpha-lossless.jxl` | Container, lossless | 240×160, 8-bit RGB+Alpha | 240×160, `alpha=last`, exact alpha preserved | 240×160, `alpha=last`, 2.38 ms |
| `photo-1616-jpegtran.jxl` | Container, JPEG reconstruction | 1616×1080, 8-bit sRGB | 1616×1080, 8 bpc, `kCGColorSpaceSRGB`, 0.21 ms | 512×342, 8 bpc, 7.25 ms |
| `photo-1616-lossy.jxl` | Container, lossy photo | 1616×1080, 8-bit sRGB | 1616×1080, 8 bpc, `kCGColorSpaceSRGB`, 24.29 ms | 512×342, 8 bpc, 11.95 ms |
| `large-12mp-p3-lossy.jxl` | Container, lossy | 4000×3000, 10-bit Display P3 | 4000×3000, 10 bpc, `kCGColorSpaceDisplayP3`, 246.14 ms | 512×384, 10 bpc, 51.52 ms |
| `large-12mp-p3-lossless.jxl` | Container, lossless | 4000×3000, 10-bit Display P3 | 4000×3000, 10 bpc, `kCGColorSpaceDisplayP3`, 650.92 ms | 512×384, 10 bpc, 261.71 ms |
| `orient6-codestream.jxl` | Container, codestream Orient=6 | 1616×1080, Orientation 6 | 1616×1080, `Orientation=6` property | 342×512 (rotated upright), 7.37 ms |
| `orientation-6.jxl` | Container, Exif-only Orient=6 | Codestream 1, Exif 6 | 240×160, `Orientation=1` (Exif ignored) | 240×160 (not rotated), 1.06 ms |
| `animated.jxl` / `animated-container.jxl` | 2-frame animation (200 ms) | Animation, 2 frames | `count=1`, `CanAnimate=0`, silently decodes frame 0 | 120×80, `CGAnimateImageAtURLWithBlock` `frames=1` |
| `corrupt-truncated.jxl` | First 64 bytes of JXL | Truncated codestream | Reports `status=complete`, returns blank `(0,0,0,0)` image | 240×160 blank image |
| `corrupt-garbage.jxl` | 62 random ASCII bytes | Invalid data | `type=nil`, `status=invalidData`, returns `nil` | Returns `nil` |

Key decode observations:

- Setting `kCGImageSourceShouldAllowFloat: true` still returns integer `CGImage` buffers (`float=no`, 8/10/16 bpc).
- Setting `kCGImageSourceCreateThumbnailFromImageIfAbsent: false` still decodes and downscales a 512 px thumbnail (`51.62 ms` for 12 MP lossy, `259.81 ms` for 12 MP lossless).
- Image I/O reads `Orientation` from the JXL codestream header and ignores a conflicting EXIF `Orientation` tag.
- Image I/O does not detect JXL animation (`CGImageSourceGetCount == 1`, `CanAnimate == 0`) and returns frame 0 without error.
- Truncated JXL headers pass `CGImageSourceGetStatus == .statusComplete` and produce blank `(0,0,0,0)` pixels when drawn.

## Metadata read and write results

We copied full metadata from four `TestData/` RAW files into ISOBMFF JXL containers (`brob`-compressed `Exif` box and uncompressed `xml ` box), plus one XMP-only container (`xmp-only.jxl`).
`exiftool` and `jxlinfo -v` confirmed every source tag existed in the JXL files.

| Metadata category | Source fixture | `exiftool` / `jxlinfo` ground truth | Image I/O read (`PropertiesAtIndex` / `CopyMetadataAtIndex`) | Image I/O write |
| --- | --- | --- | --- | --- |
| `{TIFF}` | All camera fixtures | Make, Model, Software, DateTime, Artist, Copyright | Read cleanly | Unsupported |
| `{Exif}` | Sony, Canon, DJI, Apple | FocalLength, FNumber, ExposureTime, ISO, Bias, DateTimeOriginal, BodySerialNumber | Read cleanly | Unsupported |
| `{GPS}` | DJI DNG, iPhone DNG | Latitude, Longitude, Altitude, Refs | Read cleanly (`{GPS}` 9–15 keys) | Unsupported |
| `{IPTC}` | Sony, DJI | Caption/Abstract | Read cleanly (`{IPTC}` 1 key) | Unsupported |
| Apple maker notes | `meta-apple-orient.jxl` | `MakerNoteApple` (1464 bytes) | Read cleanly (`{MakerApple}` 47 keys) | Unsupported |
| Canon maker notes | `meta-canon.jxl` | `MakerNoteCanon` (7504 bytes) | Read cleanly (`{MakerCanon}` 7 keys + `{ExifAux}` 9 keys + `{PictureStyle}` 5 keys) | Unsupported |
| Sony maker notes | `meta-sony.jxl` | `MakerNoteSony5` (33516 bytes) | **Not exposed** (no `{MakerSony}`, no `Exif.MakerNote` blob) | Unsupported |
| DJI maker notes | `meta-dji-gps-xmp.jxl` | `MakerNoteDJI`, `MakerNoteDJIInfo` (49178 bytes) | **Not exposed** | Unsupported |
| Embedded XMP (`xml ` box) | `meta-sony.jxl`, `meta-dji-gps-xmp.jxl`, `xmp-only.jxl` | `xmp:Rating`, `xmp:Label`, `dc:subject`, `drone-dji:*` (3006 B `xml ` box) | **Not read from `xml ` box**; `CGImageSourceCopyMetadataAtIndex` returns only tags synthesized from `Exif` | Unsupported |

**MakerNoteReader note:** Oxys's `MakerNoteReader` (`Packages/Metadata`) currently sniffs TIFF, RAF, and CR3 headers only.
It cannot read `brob`-compressed `Exif` boxes in JXL containers without an ISOBMFF + Brotli box reader.

## Independent reader verification

`jxlinfo` (0.13.0) and `exiftool` (13.55) verified every input fixture's dimensions, bit depth, alpha channel, color space, orientation, animation flag, and metadata boxes.
`sips -g all` on macOS 27.2.1 confirmed Image I/O's view (`format: jxl`, `bitsPerSample: 10`, `profile: Display P3`, `make: SONY`, `model: ZV-1`, and `Writable` absent).
No macOS-exported JXL sample could be created because no macOS framework encodes JXL.

## Impact on dependent stories and reduced scope

| Story | Status | Spike impact |
| --- | --- | --- |
| **B-22 · Basic JXL viewing** | **Unblocked** | Image I/O decodes lossy, lossless, 8/10/16-bit, wide-gamut, and alpha JXL files cleanly. **Requirement note:** Image I/O cannot detect animated JXL (`count=1, CanAnimate=0`). B-22 must check the JXL codestream header (`have_animation` bit) to reject animated files. B-22 must also guard against truncated files that return `statusComplete` with blank pixels. |
| **B-23 · Complete JXL photo workflow** | **Unblocked** | Standard EXIF, TIFF, GPS, IPTC, Apple maker notes, and Canon maker notes work via Image I/O. **Limitation:** Image I/O ignores Sony/DJI maker notes and the JXL `xml ` XMP box (`xmp:Rating`, `xmp:Label`). B-23 can show system-supported metadata, or add ISOBMFF `Exif`/`xml ` box parsing in `Containers` if Sony AF points and embedded XMP ratings are required. |
| **B-24 · Export RAWs as JXL** | **Blocked** | Blocked by the no-bundled-codec decision. Neither Image I/O, Core Image, nor VideoToolbox encodes JXL on macOS 27.2.1. |

**Proposed reduced scope:**

- Implement **B-22** (JXL viewing) and **B-23** (JXL culling workflow with sidecars and system-readable metadata).
- Mark **B-24** `parked` until Apple adds native JXL encoding to macOS or the team reverses the no-bundled-codec decision.

## Settled open questions (B-21)

1. **Missing 10-bit system JXL encoder:** **Decided:** Defer JXL export (`B-24` parked); do not bundle `libjxl` and do not ship a non-system codec.
2. **Independent JXL reader for spike verification:** **Decided:** Used Homebrew `jpeg-xl` (`cjxl`/`jxlinfo` 0.13.0) and `exiftool` (13.55) locally for the spike only. Nothing was added to the repository or product dependencies.
