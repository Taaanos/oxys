# Oxys story decisions

Load when a story references a `G-n` decision.

## Cross-cutting decisions and open questions

These are questions, plus gaps I found in the PRD while splitting it, that affect more than one story.

| ID | Question | Proposed default | Affects |
| --- | --- | --- | --- |
| G-1 | Is "Oxys" the product name? It sets the bundle ID, the Application Support folder and the Homebrew cask name. | **Decided:** product name Oxys. Bundle ID `com.thanosam.Oxys`, from the owner's own domain (decided in V-17, 2026-10-04; it replaced the placeholder `dev.oxys.Oxys` that 0.1.0 shipped with, so 0.1.0 users start with default settings once). Do not change it again: it resets users' settings and cache. | F-01, V-17 |
| G-2 | License (deferred in the PRD). It decides whether LibRaw or GPL code is usable, and it has to be settled before the first third-party code lands. F-06 found LibRaw is not needed for v1.0. | **Decided (V-17, 2026-10-04): GPL-3.0-or-later.** Free for anyone to use and change; a changed version must stay open under the GPL, which also stops a closed copy on the Mac App Store. The name and icon are not licensed for reuse. The owner keeps the right to sell on the App Store later, so: no GPL-only, AGPL or LGPL dependency without the owner's decision, and a Contributor License Agreement (not only a DCO) before the first outside contribution is merged. Audit: `docs/license-audit.md` (no third-party code). | F-03, V-04, V-17 |
| G-3 | What is the slowest supported Mac? Every performance target is measured on it. | **Decided:** the reference Mac is the development Mac (Apple M4, 24 GB, internal SSD). No other Mac is available, so every target is measured on it. The PRD's "slowest supported Mac" stays unmeasured, and the v1.0 gate (V-18, P-11) says so. | F-02, M-04, M-26, P-01, P-11 |
| G-4 | Scan subfolders? Cards use `DCIM/100XXXXX/`. | Not recursive in the MVP; show a hint when the folder holds no photos but its subfolders do. | M-01 |
| G-5 | In Grid with several photos selected, do cull keys apply to all of them or only to the active one? | All selected in Grid (as in Lightroom's Grid), only the active photo in Loupe and Compare. One undo step for the group. | M-06, M-09, M-19 |
| G-6 | When a decision makes the current photo leave the active filter (you press `2` while showing ≥3 stars), does it disappear at once? | It stays until you move away, so the view never jumps under your fingers. | M-06, M-20 |
| G-7 | The PRD puts the disk cache in Application Support; the macOS convention for data that can be regenerated is `~/Library/Caches` (Time Machine skips it and the system can purge it). | `~/Library/Caches/<bundle id>/`. | M-04 |
| G-8 | Lightroom Classic writes metadata inside DNG, JPEG and TIFF files rather than in sidecars, so it will likely ignore our sidecars for DNG and TIFF too, not only JPEG as the PRD says. DNG is in the supported set. | Verify in F-04; read embedded ratings as a fallback (M-07/Q3); explain it in the app (V-16). | F-04, M-07, V-16 |
| G-9 | An atomic rename needs the temporary file on the same volume, so for a moment it sits in the photo folder under a hidden name. That is the one exception to "nothing but sidecars in the photographer's folders". | Accept it; clean up leftover temp files from a crash when the folder is next opened. | M-08 |
| G-10 | Who runs the manual interoperability tests, and on which machine with a Lightroom Classic license? | **Decided:** you run the GUI steps from a checklist I write; I analyze the files they produce. No Lightroom license is available during the spikes (only RawTherapee and ART), so Lightroom Classic is tested later with users, against the real app, in M-25. | F-04, M-25 |
| G-11 | Do the performance targets apply on SD cards and network shares too? | **Decided:** the targets apply on the internal SSD only. No SD card or SMB share is available. The request tokens that prevent stale frames are the only protection on slow media; P-01 checks them with a delay injected into the loader, not on real media. | M-26, P-01 |
| G-12 | Auto-repeat on cull keys: holding `⇧3` would rate and advance through many frames. | Cull keys and overlay toggles ignore auto-repeat; only navigation, zoom and pan repeat. | F-05, M-06 |
| G-13 | `Esc` means both "return focus to the image" (from a text field) and "go to Grid". | First `Esc` leaves the text field or closes the popover or cheat sheet; the next `Esc` goes to Grid. | M-05, M-13 |
| G-14 | Does v1.0 (V-18) wait for the design phase (Phase 2c)? | D-01 to D-10 come before V-18, because the Apple Design Award entry is the v1.0 app. The spikes D-11 and D-12 do not block v1.0: if one is not done, it moves to v1.x. | D-01 to D-12, V-18 |

---

