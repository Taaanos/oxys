# Phase 0: Foundations and spikes

Spikes answer a question and produce a short write-up in `docs/spikes/`. Their code is throwaway unless it turns out good enough to keep.

### F-01 · Project skeleton

**Depends on:** none

> As the developer, I want an arm64-only Swift 6 project with testable modules and an empty window, so that every later story has somewhere to land.

**Scope**
- Git repository, `.gitignore`, README with build-from-source steps.
- Xcode project: app target with `ARCHS = arm64`, deployment target macOS 27, Swift 6 language mode, App Sandbox off, ad-hoc signing ("Sign to Run Locally").
- Local Swift packages for the modules in [Proposed architecture](#proposed-architecture), each with a test target.
- A single SwiftUI `Window` scene hosting an AppKit content view, with the empty state "Drop a folder or press ⌘O" (it does nothing until M-01).
- A Settings scene stub at `⌘,`.

**Acceptance criteria**
- [x] `lipo -archs` on the built app prints only `arm64` (`make check-arch`).
- [x] One command runs every package's tests from the terminal (`make test`).
- [x] Cold launch to the empty window takes under 1 s (first measurement; the formal check is in M-26).

**Implementation notes**
- Use a `Window` scene, not `WindowGroup`: the PRD asks for exactly one window.
- Keep AppKit behind `NSViewRepresentable`: SwiftUI owns the layout, AppKit owns the pixels.

**Open questions**
1. Product name and bundle ID: see G-1 (**Decided**).
2. CI: GitHub-hosted runners may not have Xcode with the macOS 27 SDK yet. **Decided:** a local `make test` script first; add CI once such a runner exists.
3. Xcode project or SwiftPM-only (with a thin app wrapper)? **Decided:** an Xcode project plus local packages; no project generator. The bare project came from Xcode's template; build settings and package links were edited afterwards.

**Result notes**
- The Xcode project lives in `App/` (`App/Oxys.xcodeproj`, sources in `App/Oxys/`); the packages are in `Packages/`.
- Checked by hand: one window with the empty-state text, `⌘,` opens the Settings stub, `⌘N` opens no second window.
- Package manifests use `swift-tools-version: 6.4`, because `.macOS(.v27)` only exists from that version.
- Launch to first drawn frame, measured with `make launch-time` (Release, 5 runs): 392 ms for the first launch, then 161–170 ms. Formal check is M-26.

### F-02 · Test corpus and performance harness

**Progress:** real-shoot and SD/SMB measurements pending

**Depends on:** F-01

> As the developer, I want repeatable test folders and a way to measure key-to-pixel latency, so that "instant" is a number we check rather than a feeling.

**Scope**
- A script that downloads sample files for every supported format (for example from raw.pixls.us, mostly CC0; check each file's license) into a git-ignored `TestData/`. Camera files are never committed.
- A script that builds benchmark folders: 1,000 files from a 24 MP camera, 1,000 from a 45–61 MP camera, 5,000 files for scan tests, 10,000 files for Grid scrolling.
- Signpost intervals defined once in a shared helper: key event → frame on screen, preview read, decode, texture upload, sidecar write.
- A script that records an Instruments trace (`xctrace`) and prints p50 and p95 for each interval.
- The same folder copied to the internal SSD, a UHS-II SD card and a network share.

**Acceptance criteria**
- [x] One command recreates the corpus on a clean machine (`make corpus`).
- [x] One command prints the latency table for a run (`scripts/perf-record.sh <Oxys.app> [seconds]`, or `make perf-report TRACE=...`).
- [x] A manifest lists each file's camera, format, pixel size and embedded preview sizes (`make manifest` → `TestData/manifest.json`).

**Implementation notes**
- Duplicated files are fine for scan and Grid tests, but not for next-image timings: the OS file cache makes repeated bytes look faster than real. Use real shoots there.

**Open questions**
1. Slowest supported Mac: see G-3.
2. Can you provide real 1,000-frame shoots from a 24 MP and a 45–61 MP camera? Which cameras do you have access to? **Decided:** the 14 files already in `TestData/` are enough for format coverage and for the synthetic folders; no more downloads for now. Real shoots for next-image timings are still needed before M-26 (open).
3. What kind of network share? *Proposed:* SMB from a NAS.

**Result notes**
- New package `Packages/Diagnostics` (added to the module table): `PerfInterval` names the five intervals (`key-to-frame`, `preview-read`, `decode`, `texture-upload`, `sidecar-write`), `Perf.begin/end/measure` emit them through one `OSSignposter` (subsystem `dev.oxys.Oxys`, category `Performance`). `LatencyStats` gives nearest-rank p50/p95. Its `PerfTool` executable runs `xctrace export` on the `OSSignpostIntervals` table and prints the table; `PerfTool selftest` emits synthetic intervals, so `make perf-selftest` checks the whole record-and-report path (it reports key-to-frame at about 6 ms for a 4 ms sleep: `usleep` overshoots by 1–2 ms, so those numbers only prove the pipeline, not the harness's accuracy).
- No app code emits the signposts yet; each later story that touches a performance path (M-02, M-03, M-04, M-08) adds its calls.
- `scripts/corpus.tsv` lists the 9 raw.pixls.us files in `TestData/` (id, sha256, camera; all CC0 1.0). `make corpus` fetches any that are missing or wrong, verifies the checksum, and rebuilds the manifest. Checked by deleting one file and refetching it (byte-identical). The other 5 files in `TestData/` are the developer's own and are not fetched.
- The manifest tool is `CorpusManifest` in the Containers package. Pixel size comes from ImageIO and is approximate: for the R6 Mark III CR3 it reports the 4320×2880 preview, and for the K10D PEF nothing.
- `make bench-folders` builds `TestData/bench/{24mp-1000,hires-1000,scan-5000,grid-10000}` as APFS clones (no extra disk). Their sources are chosen by the manifest's megapixels: 18–36 MP, 40+ MP, and everything. The corpus has only one 40+ MP file (the DJI 48.8 MP DNG), so `hires-1000` is 1,000 clones of it. Clones share bytes, so these folders suit scan and Grid tests only.
- `scripts/copy-to-volume.sh <folder> <volume>` copies a folder to an SD card or share with rsync and checks the file count.
- **Still open for this story's scope:** measuring on a UHS-II card and an SMB share needs the hardware; the scripts are ready. A cold-cache pass needs `sudo purge`, which this session cannot run.

### F-03 · Spike: locating embedded previews

**Progress:** ORF, real RW2 and Nikon maker-note previews open

**Depends on:** F-01

> As the developer, I want to know for every supported format where its embedded JPEGs are and how fast we can read them, so that the choice between our own parser and LibRaw rests on evidence.

**Scope**
- Prototype locators that return `(offset, length, width, height)` for every embedded JPEG:
  - TIFF-based formats (ARW, CR2, NEF, DNG, ORF, RW2, PEF): the IFD chain, SubIFDs, EXIF and the vendor-specific maker-note preview IFDs.
  - CR3: ISO base media file boxes (the THMB and PRVW boxes, and the full-size JPEG track).
  - RAF: the JPEG offset and length in the fixed header.
- Compare with ImageIO's own thumbnail path (`CGImageSourceCreateThumbnailAtIndex`), which decodes previews but cannot hand back their bytes.
- Time read plus decode per format, memory-mapped, on SSD and SD card.

**Acceptance criteria**
- [x] For every corpus file, the extracted bytes are identical to what an independent reference extractor produces for the embedded JPEG (a test oracle only, never a dependency). *14 files (ARW, CR2, CR3, RAF, PEF, NEF and seven DNGs); all 25 located JPEGs match. The CR3 `PRVW` matches up to two zero bytes of padding that the oracle appends. ORF has no file; RW2 is verified only on a tiny test stub.*
- [x] `docs/spikes/previews.md` has a table: format, camera, available preview sizes, read and decode time. *Warm SSD only; cold SSD and SD card are not measured.*
- [x] The decision is recorded: our own parser, LibRaw, or ImageIO for browsing plus our parser for extraction. *Own parser for browsing and extraction; ImageIO only decodes the bytes.*

**Decisions (recorded after the spike)**
- Own locator (`Packages/Containers`) for browsing and extraction. ImageIO's file thumbnail path is not used: it hides which preview it picked, never picks the A7C II's 7008×4672 JPEG, and is 2–4× slower than locate + read + decode on the same small preview. Open question 1: no.
- A JPEG-compressed IFD is not necessarily a preview. DNG raws can be lossless-JPEG tiles, and Apple DNGs add JPEG semantic masks. Classify by photometric interpretation (exclude CFA, Linear Raw, semantic mask), tiling and subfile type.
- DNG reduced-resolution previews carry no orientation tag; fall back to IFD0's.
- No third-party code is needed for previews, so F-03 does not force G-2.
- Input for M-04: a full decode of the 33 MP preview takes about 60 ms on an M4 (target: 50 ms p95). Decode at reduced size or show the smaller preview first.
- Lossless JPEG (SOF3 and variants) is raw data, never a preview (CR2's IFD3 is a 21 MB one). CR3 JPEGs live in `THMB`, `PRVW` and a `trak` sample in `mdat`; make, model and orientation come from `CMT1`.
- Grid should decode at cell size from the extracted bytes, since some bodies (EOS 7D) offer only a thumbnail and the full-size JPEG. Detect formats by sniffing, not by extension.
- Open question 2 (bodies beyond the corpus): the corpus now covers ARW, CR2, CR3, RAF, PEF and DNG from several makers. ORF, a real RW2 (the Panasonic tag 0x002E path is checked on a stub only) and Nikon maker-note JPEG previews remain open.

**Implementation notes**
- Read only the headers and the preview bytes. Reading a whole 60 MB RAW would miss the 50 ms target on an SD card.
- Many previews carry no ICC profile. Some Adobe RGB previews signal their color space only through EXIF (`InteroperabilityIndex = R03`). Record which cameras do this, since M-02 must honor it.
- Record which previews lack an orientation tag.

**Open questions**
1. If ImageIO's thumbnail path is fast enough for browsing, may we use it for display and keep our parser only for extraction? *Proposed:* yes, if it meets the targets; fewer code paths to trust.
2. Which camera bodies must work beyond the corpus (for example older CR2 bodies, Sony's compressed and lossless ARW variants)? *Proposed:* what raw.pixls.us has for the nine formats from the last eight years or so.

### F-04 · Spike: XMP interoperability

**Progress:** ART tested; RawTherapee, `name.ext.xmp` and the preference wording still open; Lightroom deferred to M-25

**Depends on:** none (manual testing)

> As a photographer, I want the stars and colors this app writes to show up in Lightroom Classic, RawTherapee and ART, so that I never rate a shoot twice.

**Scope**
- Hand-write sidecars with `xmp:Rating` (-1 to 5), `xmp:Label` (the five names) and `xmp:MetadataDate`, in both naming styles (`name.xmp` and `name.ext.xmp`).
- Open them in Lightroom Classic (current), RawTherapee (latest) and ART (latest), with one RAW each from Sony, Canon, Nikon and Fujifilm, plus one DNG.
- The reverse direction: rate and label in each tool, save metadata, and keep the files they write as test fixtures.
- Fill in the PRD's "To test" and "to be confirmed" cells: reject in Lightroom and ART, whether `MetadataDate` is needed, custom Lightroom label sets, DNG and JPEG behavior.

**Acceptance criteria**
- [~] `docs/spikes/xmp-interop.md` holds the reader table and the exact preference steps for each tool. ART read and write results are in; RawTherapee, ART's preference wording and Lightroom are open (the last is deferred to M-25).
- [~] Fixture sidecars from each tool are committed under `Packages/Sidecar/Tests/Fixtures/xmp/` (moved there: the Sidecar package owns the tests). ART 1.26.7 is in. No RawTherapee or Lightroom fixtures yet. ART's sidecars hold no develop settings (they go to `.arp`), so the foreign-data fixture comes from Lightroom at M-25 or is hand-written `crs:` content.
- [x] Decided (provisionally, on ART alone): "no rating" writes `xmp:Rating="0"`; "no label" removes `xmp:Label` (ART writes an empty `Label=""` and reads both as no label, but removing is the safer form for readers we haven't tested). Revisit after RawTherapee and at M-25.

**Implementation notes**
- Tools write properties either as attributes of `rdf:Description` or as child elements, and older Adobe files use the `xap:` prefix for the same namespace. Collect an example of each for M-07.
- See G-8 on Lightroom and DNG.

**Open questions**
1. Who runs the tests: see G-10. **Decided:** RawTherapee and ART now; Lightroom Classic deferred to M-25. The Lightroom cells in the reader table stay "untested" and the PRD's Lightroom claims stay unverified until then.
2. If Lightroom ignores rating -1, do we still write -1 for reject? **Decided:** yes. ART writes `-1` itself for trash and reads it back, so it is the one convention we can confirm; Lightroom's behavior is documented at M-25.

**Findings that shape later stories** (details in `docs/spikes/xmp-interop.md`)
- ART reads `xmp:Rating` and `xmp:Label` as attributes, child elements, with the `xap:` prefix, and mixed: M-07 parses all four.
- Labels match exactly and case-sensitively (`Red` works, `red` does not): M-07 keeps the string as is, M-08 writes only the five names.
- ART edits an existing sidecar in place and leaves `xmp:MetadataDate` alone; it creates `<stem>.xmp` when none exists.
- ART keeps develop settings in `<name>.<ext>.arp`: M-01 and M-07 ignore `.arp` files, and nothing in Oxys writes them.

### F-05 · Spike: keyboard routing

**Progress:** router and layouts tested; live input-source and menu double-fire check pending, see `docs/spikes/keyboard-routing.md`

**Depends on:** F-01

> As a photographer, I want every bare key to act instantly and keep working with a Greek, Russian or Japanese input source active, so that the shortcut map is something I can rely on.

**Scope** (prototype in a throwaway window)
- Dispatch by physical key (`NSEvent.keyCode`), not by the character typed.
- Key labels for menus and the cheat sheet come from the current layout, or from the ASCII-capable fallback layout when the input source is non-Latin.
- Menu items show their key equivalents without firing twice alongside our dispatcher.
- Tap vs hold: a tap toggles, a hold is momentary and reverts on key-up.
- Auto-repeat for `←` / `→` arrives at the system repeat rate; see G-12 for keys that should ignore it.
- Bare keys are ignored while a text field is first responder, and `Esc` returns focus to the canvas.

**Acceptance criteria** (`[~]` = passes in router and layout tests; live check in the spike window still to run)
- [~] With a Greek or Russian layout active, `X`, `1`–`5`, `[`, `]`, `\`, `=`, `−` and `?` trigger the right commands.
- [~] `⌘` shortcuts (`⌘A`, `⌘R`, `⌘Z`) work on the same layouts.
- [~] Holding `Z` for half a second and releasing returns to the previous state; tapping toggles.
- [~] Typing in a search field never triggers a cull command.
- [x] A short write-up of the chosen routing design and its limits.

**Implementation notes**
- A likely design: a local key-down/key-up event monitor looks up `(keyCode, modifiers, mode)` in the keymap and swallows the events it handles. Menu items carry the same shortcut for display and mouse use; `NSMenuItem.allowsAutomaticKeyEquivalentLocalization` covers the `⌘` shortcuts.
- The hold threshold can be the first auto-repeat event or a fixed time; try both.

**Findings that shape later stories** (details in `docs/spikes/keyboard-routing.md`)
- The router lives in `Packages/Commands` (`KeyRouter`, `Keymap`, `KeyLayout`): M-05 builds the command table and keymap file on top of it, with bindings as `.position` or `.character` and a behavior (`once`, `repeating`, `toggleOrHold`) per key.
- The monitor must return `nil` for consumed events; menu items show shortcuts for display and mouse use only.
- Hold means "toggle again on release", so a command bound `toggleOrHold` has to handle both `perform` and `releaseHold`.
- Layout lookups (`TIS…`) are main-thread only.

**Open questions**
1. Punctuation keys (`[`, `]`, `\`, `=`, `?`) sit in different places on ISO, JIS and non-US layouts. Do we bind by US key position or by the character the user's Latin layout produces? **Decided:** position for letters and digits (works everywhere), the character on the Latin layout for punctuation; the cheat sheet always shows what to press on the current keyboard.
2. Hold threshold. **Decided:** 250 ms, tunable through the hidden default `keyHoldThresholdSeconds`; measured on event timestamps at key-up, no timers.

### F-06 · Spike: honest RAW decode

**Depends on:** F-01

> As a photographer, I want a developed RAW at 1:1 to show what the sensor recorded, with no added sharpening or noise reduction, so that a soft frame looks soft.

**Scope**
- Decode corpus RAWs with `CIRAWFilter`, with sharpening, luminance and color noise reduction, detail, local tone mapping and moiré reduction at 0 where supported; record the `is…Supported` flags per camera.
- Compare with LibRaw (no sharpening) at 1:1: a visual diff plus a numeric sharpness measure (for example variance of the Laplacian) on the same crop.
- Time decoding to a GPU texture at 24 MP and at 45–61 MP.
- Check the corpus against `CIRAWFilter.supportedCameraModels`.

**Acceptance criteria**
- [x] `docs/spikes/raw-decode.md`: per camera, whether decoding can be neutral, decode time, whether it is supported.
- [x] Decided: CIRAWFilter alone, or a LibRaw fallback in v1.0 (this feeds V-04 and G-2). **CIRAWFilter alone.**

**Implementation notes**
- Not on the MVP critical path. Run it early anyway, because it can force the license choice.
- Record the RAW output's geometry (crop, dimensions) against the embedded preview's; V-02 maps zoom positions between the two.

**Open questions**
1. Which tone rendering for RAW mode: the camera-like default, or something flatter? It changes what the clipping overlay (V-07) reports. **Decided:** CIRAWFilter's default tone and as-shot white balance, with only detail processing switched off. V-07's overlay reports the rendered pixels, not the sensor data.

**Findings that shape later stories** (details in `docs/spikes/raw-decode.md`)
- Every decodable corpus RAW can be made neutral (sharpness, both noise reductions, detail and moiré at 0; local tone map is unsupported and defaults to 0 except on ProRAW). Decode to a texture took 37–288 ms, the 48.8 MP DNG 109 ms. 61 MP is not measured; the corpus has none.
- Neutral output is never sharper than LibRaw's no-sharpening decode (crude single-crop metric plus two visual checks). So no LibRaw in v1.0: V-04 is parked.
- `CIRAWFilter.supportedCameraModels` lists marketing names and is not a gate; DNG cameras decode regardless. Success means an image with the expected `nativeSize`.
- CIRAWFilter trusts the file extension: raw.pixls.us `.tiff` files returned only the thumbnail until copied under their real extension. V-02 must sniff the container (`identifierHint` untried).
- `nativeSize` equals the embedded preview's pixel size (no crop), but `outputImage` is already rotated by the orientation tag while the preview JPEG is not. Lens correction is on by default for some bodies; whether to disable it in RAW mode is open for V-02.
- A Nikon Coolscan "NEF" is not a RAW; CIRAWFilter gives nothing, so it stays preview-only.

---

