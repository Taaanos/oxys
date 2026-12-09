# Oxys Unified Logging

Oxys uses Apple Unified Logging (`os.Logger`) under subsystem `com.thanosam.Oxys`.
Oxys writes no custom log files to disk during normal use.

## Categories

`OxysLog` in `Packages/Diagnostics` defines all logger categories:

| Category | Scope |
| --- | --- |
| `canvas` | `LoupeView` draw lifecycle, `render()`, `show(_:)`, and `presentedHandler` |
| `loupe` | `LoupeController` activation, frame load stages, and decode failures |
| `navigation` | Mode switches, folder open/close, and session memory lifecycle events |
| `pipeline` | `FramePipeline` cache misses, memory pressure, and decode failures |
| `sidecar` | `SidecarWriter` writes, refusals, and I/O errors |
| `commands` | `KeymapStore` keymap load problems and write failures |
| `export` | `ExportSizeEstimator` develop and encode errors |

## Log levels

- `.debug`: High-frequency render and load events. macOS drops these messages unless a stream or debugger attaches.
- `.info`: State transitions, folder opens, mode changes, and cache misses. macOS keeps these messages in its RAM ring buffer.
- `.error`: Real failures such as `nextDrawable()` returning `nil`, decode errors, or sidecar write errors.

## Stream live logs

Run this command to trace Grid-to-Loupe transitions, `LoupeView.render()`, and `presentedHandler` completion:

```sh
log stream --predicate 'subsystem == "com.thanosam.Oxys"' --level debug --style compact
```

Filter to one category when you debug a specific area:

```sh
log stream --predicate 'subsystem == "com.thanosam.Oxys" AND category == "canvas"' --level debug --style compact
```

Stream only `.info` and `.error` events:

```sh
log stream --predicate 'subsystem == "com.thanosam.Oxys"' --level info --style compact
```

## Inspect recent logs

Run `log show` to inspect recent in-memory and persisted system log entries:

```sh
log show --predicate 'subsystem == "com.thanosam.Oxys"' --last 5m --info --debug --style compact
```

## Notes

- User file names use default `os.Logger` privacy so system logs do not expose private paths by default.
- `FrameLog` (`OXYS_FRAME_LOG`) remains separate for automated stale-frame verification in the Bench build.
