<p align="left">
  <img src="docs/design/icon/app-icon.png" width="80" alt="Oxys app icon">
</p>

# Oxys

Oxys is a keyboard-first RAW photo culler for macOS. Browse embedded previews instantly, verify sharpness at true 1:1 on developed RAWs, and save ratings and labels in standard XMP sidecars without importing files or modifying originals.

![Loupe view showing one photo with the EXIF panel, histogram, and film strip](docs/screenshots/loupe.png)

## Features

- **Instant browsing:** Open any folder directly in Grid, Loupe, or [Compare](https://oxys.thanosam.com/docs/compare/) view with a Loupe film strip and trackpad swipe and pinch gestures.
- **Keyboard-first culling:** Rate, color-label, and reject photos with single keys, customize any shortcut, or switch to the Photo Mechanic key set.
- **Burst grouping:** Group consecutive shots by EXIF capture time, jump between bursts, and reject unstarred siblings with one key (`⌥X`).
- **True 1:1 inspection:** Develop full RAWs on demand with optional lens correction, and inspect focus peaking, AF points, highlight and shadow clipping, EXIF, and histograms.
- **Distraction-free Focus mode:** Hide all panels except the RAW badge and current decision with `⇥`.
- **Discoverable commands:** Open the Command Bar (`⌘K` or `?`) to search commands and inspect shortcuts for the current view, or right-click any photo for common actions.
- **Standard XMP sidecars:** Save decisions in `.xmp` sidecars readable by Lightroom Classic, RawTherapee, ART, and RapidRAW. Oxys never modifies original photos.
- **Flexible hand-off:** Reveal selections in Finder, copy paths (`⌥⌘C`), share via macOS Share, open in an external editor, or export embedded JPEGs and developed JPEGs or HEICs with optional privacy stripping.

![Grid view showing thumbnails with star ratings](docs/screenshots/grid.png)

![Compare view at 1:1 showing the select on the left and the candidate on the right](docs/screenshots/compare-1to1.png)

## Documentation

Read the [Oxys user guide](https://oxys.thanosam.com/docs/) to [install Oxys](https://oxys.thanosam.com/docs/install/), [get started](https://oxys.thanosam.com/docs/), configure [XMP sidecars](https://oxys.thanosam.com/docs/sidecars/), or browse all [keyboard shortcuts](https://oxys.thanosam.com/docs/shortcuts/).

## Install

**Requirements:** Apple silicon Mac running macOS 27 or later.

### Homebrew

```sh
brew install --cask taaanos/tap/oxys
```

### GitHub Releases

Download `Oxys.zip` from [Releases](https://github.com/Taaanos/oxys/releases), verify the signature, move `Oxys.app` to `/Applications`, and remove the quarantine attribute:

```sh
xattr -dr com.apple.quarantine /Applications/Oxys.app
```

See [Install & Verify](https://oxys.thanosam.com/docs/install/) for signature verification, System Settings instructions, and `curl` installation.

### Release key fingerprint

Each release archive is signed with the Taaanos release key ([`docs/release-signers`](docs/release-signers)):

```text
SHA256:LwCXsIldlnJTEIbwsXmy8q/6twNbhYRjW9FjZ/nLyC0
```

Verify that this fingerprint matches [github.com/Taaanos](https://github.com/Taaanos) and [thanosam.com/about](https://www.thanosam.com/about) before trusting the key.

## Build from source

**Requirements:** Apple silicon Mac, macOS 27 or later, and Xcode 27 (Swift 6.4).

```sh
git clone https://github.com/Taaanos/oxys.git && cd oxys
make build        # Build Release Oxys.app into ./build
make check-arch   # Verify arm64-only binary
make test         # Run unit tests for all local packages
make install      # Build Release and copy Oxys.app to /Applications
```

Oxys uses ad-hoc signing ("Sign to Run Locally"), so no Apple Developer account is required. You can also open `App/Oxys.xcodeproj` in Xcode and run the `Oxys` scheme. Run `make help` to list benchmark, stress, and contrast targets.

## Project layout

| Path | Description |
| --- | --- |
| `App/` | Xcode project and SwiftUI/AppKit application target |
| `Packages/` | Local Swift packages: `Commands`, `Library`, `Containers`, `Imaging`, `Canvas`, `Sidecar`, `Metadata`, `Diagnostics` |
| `scripts/` | Build, release, benchmark, and verification scripts |
| `docs/` | Design and performance reports, audits, spikes, and release-signing notes (user guide: [oxys.thanosam.com/docs](https://oxys.thanosam.com/docs/)) |

See [CHANGELOG.md](CHANGELOG.md) for release history, [PRD.md](PRD.md) for product specifications, and [CONTRIBUTING.md](CONTRIBUTING.md) to contribute.

## License

Oxys is licensed under the [GNU General Public License, version 3 or later](LICENSE). Oxys ships with zero third-party code (see [docs/license-audit.md](docs/license-audit.md)).

The name "Oxys" and the app icon identify the official release and are not licensed for reuse. Distributed modified versions must use a different name and icon.

Copyright (C) 2026 Athanasios Amoutzias.
