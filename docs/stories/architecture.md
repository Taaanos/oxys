# Oxys architecture reference

Load when changing module boundaries or story dependencies.

## Proposed architecture

For orientation only. F-01 creates it; stories refine it.

| Module | Responsibility | First story |
| --- | --- | --- |
| `App` | SwiftUI app, the window, settings, menus built from the command table | F-01 |
| `Commands` | Command table, keymap files, key routing (physical keys, tap vs hold) | F-05, M-05 |
| `Library` | Folder scan, `Photo` model, decisions, selection, filter and sort, session state | M-01 |
| `Containers` | RAW and JPEG container parsing: embedded preview locations, maker notes | F-03 |
| `Imaging` | Decoding (ImageIO, CIRAWFilter, LibRaw), request tokens, prefetch, memory and disk caches | M-02, M-04 |
| `Canvas` | Metal image surface: fit, zoom, pan, overlays (peaking, clipping), histogram | M-03 |
| `Sidecar` | XMP reading, in-place patching, atomic write queue, file watching | M-07 |
| `Metadata` | EXIF via ImageIO, value formatting, maker-note fields | M-16 |
| `Diagnostics` | Signpost intervals, latency statistics, trace report tool | F-02 |

Every module except `App` is a local Swift package, so it can be tested without launching the app.


## Dependency map

### Dependency map (foundations and MVP)

```mermaid
flowchart LR
  F01[F-01 Skeleton] --> F02[F-02 Corpus and perf]
  F01 --> F03[F-03 Preview spike]
  F01 --> F05[F-05 Keys spike]
  F01 --> F06[F-06 RAW spike]
  F04[F-04 XMP spike]
  F01 --> M01[M-01 Open folder]
  F03 --> M02
  M01 --> M02[M-02 Previews] --> M03[M-03 Loupe] --> M04[M-04 Pipeline]
  F02 --> M04
  F05 --> M05[M-05 Commands]
  M03 --> M06[M-06 Cull]
  M05 --> M06
  F04 --> M07[M-07 Read XMP]
  M01 --> M07
  M06 --> M08[M-08 Write XMP]
  M07 --> M08
  M08 --> M09[M-09 Undo]
  M08 --> M10[M-10 Watch]
  M08 --> M11[M-11 Read-only]
  M04 --> M12[M-12 Grid]
  M06 --> M12
  M12 --> M13[M-13 Modes]
  M03 --> M14[M-14 Zoom 1:1] --> M15[M-15 Zoom and pan]
  M01 --> M16[M-16 EXIF]
  M03 --> M17[M-17 Histogram]
  M16 --> M18[M-18 Info and inspector]
  M17 --> M18
  M12 --> M19[M-19 Selection] --> M20[M-20 Filter]
  M19 --> M21[M-21 Reveal]
  M05 --> M22[M-22 Settings]
  M05 --> M23[M-23 Cheat sheet]
```

M-24 to M-26 close the MVP and depend on everything above. F-04 needs no code, so it can start on day one, alongside F-01.

