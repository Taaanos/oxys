# ADR-016: Command Discoverability and Menu Surfaces

- **Date:** 2026-12-07
- **Status:** Accepted
- **Legacy ID:** —
- **Area:** ux
- **Affects:** App/Oxys, Menus, Shortcuts, System Integration

## Context

Oxys is keyboard-first for culling speed.
Users who rely on menus, mouse clicks, or system integration also need to find every action and learn its shortcut.
Putting every option on every surface creates menu bloat and slows scanning.

## Decision

Oxys uses a five-part surface model with strict placement rules for every user command:

1. **Main Menu Bar (Complete Catalog):** List every user command in standard macOS menus (`File`, `Edit`, `View`, `Photo`, `Navigate`, `Window`, `Help`) with its keyboard shortcut.
   - Group related value sets (ratings, color labels, sort modes) into submenus.
   - Place advanced or destructive variants behind `Option`-key alternate menu items.
   - Keep inactive commands visible and disabled so users can learn where they live.
2. **Contextual Menu (Curated Subset):** Show at most 8 photo-scoped or selection-scoped actions on right-click.
   - Use submenus for ratings and color labels.
   - Omit global app, window, and view settings.
   - Omit actions that do not apply to the clicked item.
3. **Toolbar and Canvas UI (Top 20%):** Show only primary folder, view, and filter controls.
   - Include the keyboard shortcut in every button tooltip.
   - Keep the photo canvas neutral and uncluttered.
4. **Shortcut Overlay and Command Search:** Provide an in-app shortcut sheet (`?`) synced with the command catalog.
5. **macOS System Integration:** Register Finder integration (`Open With`, Quick Action, or Service) and drag-and-drop for folders and supported files.
   - Support standard macOS accessibility labels and Full Keyboard Access (`Tab` navigation).

Every new command must pass a three-question filter before placement:
- Does it act on the clicked photo or selection? If yes, allow it in the Contextual Menu.
- Is it one of a family of values? If yes, place it in a Submenu.
- Is it an advanced variant of an existing action? If yes, make it an `Option` alternate or keep it in the Menu Bar only.

## Consequences

- Mouse and new users can discover every feature through the Menu Bar and learn its shortcut.
- Contextual menus and toolbars stay compact and fast to scan.
- Future features require a surface placement check before UI wiring.
