# ADR-023: Direct LocalSend Sharing

- **Date:** 2026-12-27
- **Status:** Accepted
- **Legacy ID:** —
- **Area:** sharing, storage, ux
- **Affects:** Library, Commands, App/Oxys

## Context

Oxys supports direct AirDrop sharing with a session disk cache (`ADR-022`).
Photographers who send photos to Android, Windows, or Linux devices also use LocalSend.
Users want direct LocalSend sharing for developed RAWs and originals when LocalSend is installed.

## Decision

Oxys adds direct LocalSend sharing backed by the existing `ADR-022` preparation pipeline and session cache:

1. **Detection and Delivery:**
   - Detect `org.localsend.localsendApp` through Launch Services at launch and on app activation.
   - Open prepared or original file URLs with `NSWorkspace.shared.open(_:withApplicationAt:configuration:)` and `activates = true`.
   - Avoid the macOS Share Extension because Launch Services grants sandbox access to all files in one batch without manual setup.
2. **Commands and Conditional Visibility (`ADR-016`):**
   - Add `LocalSend…` (`file.localSend`) and `LocalSend Originals…` (`file.localSendOriginals`) in `Photo` menu group 4.
   - Show both items in the photo context menu after AirDrop, with `LocalSend Originals…` as an `Option`-key alternate.
   - Keep default keyboard shortcuts unbound so existing presets stay conflict-free.
   - Hide both commands from the `Photo` menu, context menu, and Command Bar when LocalSend is not installed.
   - Keep both IDs in `CommandTable` so custom `Keymap.json` bindings stay valid.
3. **Shared Settings and Session Cache (`ADR-022`):**
   - Reuse the `Settings → Sharing` RAW format, quality, privacy toggle, and 512 MB session disk cache.
   - Keep cached files on disk after `NSWorkspace.open` returns because LocalSend reads queued files asynchronously.
   - Rename the Settings copy to `Direct Sharing` and `Share cache` while keeping the `airdrop-share` cache directory.

## Consequences

- Photographers can send developed HEIC or JPEG photos directly to LocalSend without temporary export folders.
- Repeat shares across AirDrop and LocalSend reuse the same session cache with zero re-development.
- Users without LocalSend see no extra menu items or Command Bar clutter.
