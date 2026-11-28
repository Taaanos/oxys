# Security and privacy

Oxys runs offline with no telemetry and never modifies original photo files. This page summarizes the security model, accepted risks, and local data stored on your Mac.

## Image decoders and sandboxing

Oxys decodes images using Apple's macOS frameworks (ImageIO and Core Image), the same system decoders used by Preview and Finder. Apple delivers security fixes for these decoders through macOS updates.

Unlike Preview and Quick Look, Oxys is not sandboxed. Image decoders run inside the Oxys process with your user account's file permissions. A photo crafted to exploit a decoder vulnerability could execute code with your access.

**Recommended precautions:**

- Open only photo folders and camera cards you trust.
- Keep macOS up to date.

For full audit details and accepted risks, see [docs/security-audit.md](../security-audit.md).

## File access and network

- **Zero network activity:** Oxys makes no network connections and sends no analytics or crash reports.
- **Photo folders:** Oxys never alters original photos. It writes only `.xmp` sidecars and short-lived hidden temporary files used for atomic sidecar replacement. See [Sidecars and other apps](sidecars.md).

## Local data stored on your Mac

- **Sessions and keymap:** Last opened folder, per-folder session state (pruned after 90 days unused or 500 folders), and `Keymap.json` live in `~/Library/Application Support/Oxys/`.
- **Thumbnail cache:** Cached thumbnails (up to 2 GB) live in `~/Library/Caches/com.thanosam.Oxys/thumbnails/`. Clear them at any time with **Clear Thumbnail Cache** in **Settings > Memory**.

## Download verification

Every official release archive is signed with the Taaanos release key. Verify signatures before removing quarantine by following [Check the download](install.md#check-the-download).
