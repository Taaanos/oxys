# Oxys — Now

## Active

None. Pick an item from Up Next or [BACKLOG.md](BACKLOG.md).

## Up Next

None queued.

## Parked

- [B-24 · Export RAWs as JXL](active/B-24-jxl-export.md) — Blocked because macOS 27.2.1 has no system JXL encoder.
- [B-68 · Sidebar Settings window](active/B-68-sidebar-settings.md) — Parked by choice.

## Open Bugs

- **BUG-08 · Late Live Photo MOV arrival does not pair in Hot Folder** — In `HotFolderTests.lateLivePhotoMOVPairsWithExistingHEIC` (disabled), an incoming `MOV` enters `FolderModel.photos` but `livePhotoPairs` remains empty. Check `LivePhotoMetadata` content-ID reads and `LivePhotoResolutionQueue` during incremental ingestion.

## Workflow

- `docs/NOW.md` is the live dashboard.
- `docs/active/` holds specs in progress or parked.
- `docs/BACKLOG.md` holds unstarted ideas.
- `docs/archive/` holds completed specs and closed reports.
