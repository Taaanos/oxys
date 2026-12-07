/// Every command the app has, in menu order within each group. Adding an entry here gives it a menu item and
/// its default keys; the app registers the handler. Later stories append to `standard`.
public struct CommandTable: Sendable {
    public let commands: [Command]
    private let byID: [CommandID: Command]

    public init(_ commands: [Command]) {
        self.commands = commands
        byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public subscript(id: CommandID) -> Command? { byID[id] }

    /// A menu item or nested submenu inside a menu group.
    public enum MenuNode: Sendable, Equatable {
        case item(Command)
        case submenu(title: String, groups: [[Command]])
    }

    /// The menu's commands as groups (one divider between groups), in table order.
    public func groups(in menu: AppMenu) -> [[Command]] {
        let inMenu = commands.filter { $0.menu?.menu == menu }
        return Dictionary(grouping: inMenu, by: { $0.menu?.group ?? 0 })
            .sorted { $0.key < $1.key }
            .map(\.value)
    }

    /// The menu's commands organized into top-level items and coalesced submenus.
    /// Consecutive items in the same group sharing a non-nil `submenu` title form a `.submenu`;
    /// inside a submenu, toggle/choice items are separated from action items by a subgroup boundary.
    public func menuNodes(in menu: AppMenu) -> [[MenuNode]] {
        groups(in: menu).map { group in
            var nodes: [MenuNode] = []
            var i = 0
            while i < group.count {
                if let sub = group[i].menu?.submenu {
                    var run: [Command] = [group[i]]
                    var j = i + 1
                    while j < group.count, group[j].menu?.submenu == sub {
                        run.append(group[j])
                        j += 1
                    }
                    nodes.append(.submenu(title: sub, groups: Self.splitSubmenuGroups(run)))
                    i = j
                } else {
                    nodes.append(.item(group[i]))
                    i += 1
                }
            }
            return nodes
        }
    }

    private static func splitSubmenuGroups(_ commands: [Command]) -> [[Command]] {
        var result: [[Command]] = []
        var current: [Command] = []
        var previousIsChoice: Bool?
        for command in commands {
            let isChoice = switch command.kind {
            case .toggle, .toggleOrHold: true
            case .action: false
            }
            if let prev = previousIsChoice, prev != isChoice, !current.isEmpty {
                result.append(current)
                current = []
            }
            current.append(command)
            previousIsChoice = isChoice
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The Default preset: every command's own keys.
    public var defaultBindings: [KeyBinding] {
        commands.flatMap { command in command.defaultKeys.flatMap(command.bindings(for:)) }
    }

    public static let standard = CommandTable([
        Command("file.open", "Open…", menu: .init(.file), requiresWindow: false, symbol: "folder",
                keys: [Shortcut(.position(.o), [.command])]),
        Command("file.openInNewTab", "Open in New Tab…", menu: .init(.file), requiresWindow: false, symbol: "plus.rectangle.on.folder",
                keys: [Shortcut(.position(.o), [.command, .shift])]),
        Command("file.openInNewWindow", "Open in New Window…", menu: .init(.file), requiresWindow: false, symbol: "macwindow.badge.plus",
                keys: [Shortcut(.position(.o), [.command, .option])]),
        Command("file.addFolder", "Add Folder to View…", menu: .init(.file), requires: .photos, symbol: "folder.badge.plus"),
        // The "3 new files, reload" banner's action (M-10).
        Command("file.reload", "Reload Folder", menu: .init(.file), requires: .photos,
                keys: [Shortcut(.position(.r), [.command, .option])]),
        // Decisions that could not be written next to the photos go to another folder (M-11).
        Command("file.saveDecisions", "Save Decisions To…", menu: .init(.file), requires: .photos, requiresWindow: false,
                keys: [Shortcut(.position(.s), [.command, .shift])]),

        // Undo and redo (M-09). The titles in the menu gain the action's name ("Undo Set Rating").
        Command("edit.undo", "Undo", menu: .init(.edit, group: 0), requires: .photos,
                keys: [Shortcut(.position(.z), [.command])]),
        Command("edit.redo", "Redo", menu: .init(.edit, group: 0), requires: .photos,
                keys: [Shortcut(.position(.z), [.command, .shift])]),

        // Selection (M-19), in every mode. `⇧`-arrows extend it in Grid. `/` takes the active photo out.
        Command("select.all", "Select All", menu: .init(.edit, group: 1), requires: .photos,
                keys: [Shortcut(.position(.a), [.command])]),
        Command("select.none", "Select None", menu: .init(.edit, group: 1), requires: .photos,
                keys: [Shortcut(.position(.a), [.command, .shift])]),
        // Esc in Grid drops the selection (the same as Select None). With nothing selected it is unavailable, so Esc
        // falls through to whatever else it does.
        Command("select.cancel", "Cancel Selection", menu: .init(.edit, group: 1), modes: grid, requires: .photos,
                keys: [Shortcut(.position(.escape))]),
        Command("select.invert", "Invert Selection", menu: .init(.edit, group: 1), requires: .photos,
                keys: [Shortcut(.position(.i), [.command, .shift])]),
        Command("select.deselectActive", "Deselect Active Photo", menu: .init(.edit, group: 1), requires: .photos,
                keys: [Shortcut(.position(.slash))]),
        Command("select.by", "Select by Rating or Label…", menu: .init(.edit, group: 1), requires: .photos,
                keys: [Shortcut(.position(.a), [.command, .option])]),
        Command("select.extendNext", "Extend Selection Right", menu: .init(.edit, group: 1), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.rightArrow), [.shift])]),
        Command("select.extendPrevious", "Extend Selection Left", menu: .init(.edit, group: 1), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.leftArrow), [.shift])]),
        Command("select.extendUp", "Extend Selection Up", menu: .init(.edit, group: 1), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.upArrow), [.shift])]),
        Command("select.extendDown", "Extend Selection Down", menu: .init(.edit, group: 1), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.downArrow), [.shift])]),

        // Filter and sort (M-20). `\` shows the bar, `⌘L` turns filtering on and off, `⌘F` finds by filename, `⌥⌘0`–`⌥⌘5`
        // set the minimum stars, `⌥⌘6`–`⌥⌘9` toggle the red, yellow, green and blue labels, `⌥⌘X` cycles the rejects.
        Command("filter.bar", "Show Filter Bar", menu: .init(.filter, group: 0), requires: .photos,
                symbol: "line.3.horizontal.decrease.circle", keys: [Shortcut(.position(.backslash))]),
        Command("filter.enabled", "Filter Photos", menu: .init(.filter, group: 0), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.l), [.command])]),
        Command("filter.find", "Find by Filename", menu: .init(.filter, group: 0), requires: .photos,
                keys: [Shortcut(.position(.f), [.command])]),
        Command("filter.clear", "Clear Filter", menu: .init(.filter, group: 0), requires: .photos, symbol: "xmark.circle"),
        Command("filter.stars.0", "Any Rating", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit0), [.command, .option])]),
        Command("filter.stars.1", "1 Star or More", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit1), [.command, .option])]),
        Command("filter.stars.2", "2 Stars or More", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit2), [.command, .option])]),
        Command("filter.stars.3", "3 Stars or More", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit3), [.command, .option])]),
        Command("filter.stars.4", "4 Stars or More", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit4), [.command, .option])]),
        Command("filter.stars.5", "5 Stars", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit5), [.command, .option])]),
        Command("filter.stars.unrated", "No Stars", menu: .init(.filter, group: 1), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.u), [.command, .option])]),
        Command("filter.label.any", "Any Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle),
        Command("filter.label.red", "Red Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit6), [.command, .option])]),
        Command("filter.label.yellow", "Yellow Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit7), [.command, .option])]),
        Command("filter.label.green", "Green Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit8), [.command, .option])]),
        Command("filter.label.blue", "Blue Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.digit9), [.command, .option])]),
        Command("filter.label.purple", "Purple Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle),
        Command("filter.label.none", "No Label", menu: .init(.filter, group: 2), requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.minus), [.command, .option])]),
        Command("filter.rejects.showAll", "Show Rejected", menu: .init(.filter, group: 3), requires: .photos, kind: .toggle),
        Command("filter.rejects.hide", "Hide Rejected", menu: .init(.filter, group: 3), requires: .photos, kind: .toggle),
        Command("filter.rejects.only", "Only Rejected", menu: .init(.filter, group: 3), requires: .photos, kind: .toggle),
        Command("filter.rejects.cycle", "Cycle Rejects", menu: .init(.filter, group: 3), requires: .photos,
                keys: [Shortcut(.position(.x), [.command, .option])]),
        Command("filter.sort.time", "Sort by Capture Time", menu: .init(.filter, group: 4), requires: .photos, kind: .toggle),
        Command("filter.sort.name", "Sort by Filename", menu: .init(.filter, group: 4), requires: .photos, kind: .toggle),
        Command("filter.sort.folder", "Sort by Folder", menu: .init(.filter, group: 4), requires: .photos, kind: .toggle),
        Command("filter.sort.folderTime", "Sort by Folder, then Capture Time", menu: .init(.filter, group: 4), requires: .photos, kind: .toggle),
        Command("filter.sort.reverse", "Descending Order", menu: .init(.filter, group: 4), requires: .photos, kind: .toggle),

        Command("nav.next", "Next Photo", menu: .init(.photo, group: 0), requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.rightArrow))]),
        Command("nav.previous", "Previous Photo", menu: .init(.photo, group: 0), requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.leftArrow))]),
        Command("nav.first", "First Photo", menu: .init(.photo, group: 0), requires: .photos,
                keys: [Shortcut(.position(.home))]),
        Command("nav.last", "Last Photo", menu: .init(.photo, group: 0), requires: .photos,
                keys: [Shortcut(.position(.end))]),
        Command("nav.burstNext", "Next Stack", menu: .init(.photo, group: 0), requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.rightArrow), [.command, .option])]),
        Command("nav.burstPrevious", "Previous Stack", menu: .init(.photo, group: 0), requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.leftArrow), [.command, .option])]),

        // Grid (M-12) and the mode diagram (M-13). Up and down move by a row. Return, Space and E open the
        // photo in Loupe; G and Esc go back to Grid. Compare (V-08) is below.
        Command("nav.up", "Up a Row", menu: .init(.photo, group: 0), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.upArrow))]),
        Command("nav.down", "Down a Row", menu: .init(.photo, group: 0), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.downArrow))]),
        Command("view.loupe", "Open in Loupe", menu: .init(.view, group: 0), modes: [.grid, .compare], requires: .photos,
                keys: [Shortcut(.position(.e)), Shortcut(.position(.return)), Shortcut(.position(.space))]),
        Command("view.grid", "Show Grid", menu: .init(.view, group: 0), modes: [.loupe, .compare], requires: .photos,
                keys: [Shortcut(.position(.g)), Shortcut(.position(.escape))]),
        // Compare (V-08). `C` opens two photos side by side; `←` `→` (the Photo menu's commands) step the active side,
        // and `⇧X` or any `⇧` cull key acts on it and moves it on. `⌥⇥` and `↑` `↓` are Compare's own.
        Command("compare.enter", "Compare", menu: .init(.view, group: 0), modes: [.grid, .loupe], requires: .photos,
                keys: [Shortcut(.position(.c))]),
        Command("compare.switchSide", "Switch Active Side", menu: .init(.view, group: 6), modes: compare, requires: .photos,
                keys: [Shortcut(.position(.tab), [.option])]),
        Command("compare.swap", "Swap Select and Candidate", menu: .init(.view, group: 6), modes: compare, requires: .photos,
                keys: [Shortcut(.position(.downArrow))]),
        Command("compare.advance", "Next Pair", menu: .init(.view, group: 6), modes: compare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.upArrow))]),
        Command("grid.smaller", "Smaller Thumbnails", menu: .init(.view, group: 1), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.character("-")), Shortcut(.position(.minus), [.command])]),
        Command("grid.larger", "Larger Thumbnails", menu: .init(.view, group: 1), modes: grid, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.character("=")), Shortcut(.position(.equal), [.command]),
                       Shortcut(.position(.equal), [.command, .shift])]),

        // Zoom (M-14). `Z` toggles Fit and 1:1, and shows 1:1 only while held; `⌘1` and `⌘0` are explicit.
        Command("zoom.toggle", "Zoom to Fit or 1:1", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos,
                kind: .toggleOrHold, keys: [Shortcut(.position(.z))]),
        Command("zoom.actual", "Actual Size (1:1)", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.digit1), [.command])]),
        Command("zoom.fit", "Zoom to Fit", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.digit0), [.command])]),
        // Steps and panning (M-15). `=` and `−` step Fit, 25, 50, 100, 200, 400% in Loupe, and `⌘+` and `⌘−` do too
        // (Grid gives the same keys to its thumbnails). `⌥`-arrows pan a quarter of the view, `⌥⇧` a whole view.
        // `⌥Z` turns sticky zoom (zoom and spot carry over to the next photo) off and on.
        Command("zoom.in", "Zoom In", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.character("=")), Shortcut(.position(.equal), [.command]),
                       Shortcut(.position(.equal), [.command, .shift])]),
        Command("zoom.out", "Zoom Out", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.character("-")), Shortcut(.position(.minus), [.command])]),
        // Compare (V-09): `⇧Z` links and unlinks the two panes' zoom and pan. Linked, a zoom or pan on either pane moves both.
        Command("zoom.link", "Link Zoom and Pan", menu: .init(.view, group: 1), modes: compare, requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.z), [.shift])]),
        Command("zoom.sticky", "Sticky Zoom", menu: .init(.view, group: 1), modes: loupe, requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.z), [.option])]),
        Command("pan.left", "Pan Left", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.leftArrow), [.option])]),
        Command("pan.right", "Pan Right", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.rightArrow), [.option])]),
        Command("pan.up", "Pan Up", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.upArrow), [.option])]),
        Command("pan.down", "Pan Down", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.downArrow), [.option])]),
        Command("pan.pageLeft", "Pan Left a View", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.leftArrow), [.option, .shift])]),
        Command("pan.pageRight", "Pan Right a View", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.rightArrow), [.option, .shift])]),
        Command("pan.pageUp", "Pan Up a View", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.upArrow), [.option, .shift])]),
        Command("pan.pageDown", "Pan Down a View", menu: .init(.view, group: 3), modes: loupeAndCompare, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.downArrow), [.option, .shift])]),

        // Develop the RAW (V-02). `R` swaps the embedded preview for the decoded RAW in place, and back. While it
        // decodes, `R` cancels. Moving to another photo cancels it too.
        Command("zoom.raw", "Develop RAW", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.r))]),
        // `⇧R` (V-03): develop every RAW this session, and back to On demand. Never mode turns `R` and `⇧R` off.
        Command("zoom.rawAlways", "Always Develop RAW", menu: .init(.view, group: 1), modes: loupe, requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.r), [.shift])]),
        // Lens correction (V-29). `⌥L` toggles RAW lens correction in UserDefaults and re-develops the current RAW.
        Command("zoom.lensCorrection", "Lens Correction", menu: .init(.view, group: 1), modes: loupeAndCompare, requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.l), [.option])]),

        // Focus peaking (V-06). `F` toggles the overlay and shows it only while held; `⇧F` switches between Edges and
        // Fine detail (and turns the overlay on if it is off). Color and sensitivity are in Settings.
        Command("overlay.peaking", "Focus Peaking", menu: .init(.view, group: 5), modes: loupeAndCompare, requires: .photos,
                kind: .toggleOrHold, symbol: "scope", keys: [Shortcut(.position(.f))]),
        Command("overlay.peakingEdges", "Edges", menu: .init(.view, group: 5, submenu: "Peaking Mode"), modes: loupeAndCompare, requires: .photos,
                kind: .toggle),
        Command("overlay.peakingDetail", "Fine Detail", menu: .init(.view, group: 5, submenu: "Peaking Mode"), modes: loupeAndCompare, requires: .photos,
                kind: .toggle),
        Command("overlay.peakingMode", "Cycle Peaking Mode", menu: .init(.view, group: 5, submenu: "Peaking Mode"), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.f), [.shift])]),

        // Clipping (V-07). `H` marks blown highlights, `S` blocked shadows; each toggles and shows only while held.
        // `⌥H` opens the thresholds popover. The percentages persist (Settings → Analysis has them too).
        Command("overlay.highlights", "Highlight Clipping", menu: .init(.view, group: 5), modes: loupeAndCompare, requires: .photos,
                kind: .toggleOrHold, symbol: "sun.max.fill", keys: [Shortcut(.position(.h))]),
        Command("overlay.shadows", "Shadow Clipping", menu: .init(.view, group: 5), modes: loupeAndCompare, requires: .photos,
                kind: .toggleOrHold, symbol: "moon.fill", keys: [Shortcut(.position(.s))]),
        Command("overlay.clippingThresholds", "Clipping Thresholds…", menu: .init(.view, group: 5), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.h), [.option])]),
        // AF points (PRD v1.x): `P` toggles the camera's autofocus points on the canvas and shows them only while held.
        Command("overlay.focusPoints", "AF Points", menu: .init(.view, group: 5), modes: loupeAndCompare, requires: .photos,
                kind: .toggleOrHold, symbol: "viewfinder", keys: [Shortcut(.position(.p))]),

        // Info on the image (M-18). `I` cycles off, filename and stars, plus EXIF; `⇧I` toggles the
        // histogram on its own; `⌥I` shows the decision and `⌥P` the RAW badge (V-24). `⌥⌘I` opens the inspector (every mode). In Loupe `↑` and `↓` walk the EXIF values (M-16), `⌘C` copies the
        // focused one (all when none is), and Show in Maps opens the GPS spot.
        Command("info.level.off", "Off", menu: .init(.view, group: 4, submenu: "Info Overlay"), modes: loupeAndCompare, requires: .photos,
                kind: .toggle),
        Command("info.level.name", "Filename and Rating", menu: .init(.view, group: 4, submenu: "Info Overlay"), modes: loupeAndCompare, requires: .photos,
                kind: .toggle),
        Command("info.level.exif", "Filename, Rating, and EXIF", menu: .init(.view, group: 4, submenu: "Info Overlay"), modes: loupeAndCompare, requires: .photos,
                kind: .toggle),
        Command("info.cycle", "Cycle Info", menu: .init(.view, group: 4, submenu: "Info Overlay"), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.i))]),
        Command("info.decision", "Show Decision", menu: .init(.view, group: 4), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.i), [.option])]),
        Command("info.truthBadge", "Show RAW Badge", menu: .init(.view, group: 4), modes: loupeAndCompare, requires: .photos,
                keys: [Shortcut(.position(.p), [.option])]),
        Command("info.histogram", "Show Histogram", menu: .init(.view, group: 4), modes: loupe, requires: .photos,
                keys: [Shortcut(.position(.i), [.shift])]),
        Command("info.inspector", "Show Inspector", menu: .init(.view, group: 4), requires: .photos,
                symbol: "sidebar.trailing", keys: [Shortcut(.position(.i), [.command, .option])]),
        Command("info.fieldNext", "Next EXIF Value", menu: .init(.view, group: 4), modes: loupe, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.downArrow))]),
        Command("info.fieldPrevious", "Previous EXIF Value", menu: .init(.view, group: 4), modes: loupe, requires: .photos, kind: .action(.repeating),
                keys: [Shortcut(.position(.upArrow))]),
        Command("info.copy", "Copy EXIF Value", menu: .init(.view, group: 4), modes: loupe, requires: .photos),
        Command("info.maps", "Show in Maps", menu: .init(.view, group: 4), modes: loupe, requires: .photos),

        // Focus mode (V-24): `⇥` hides every panel but the RAW badge and the decision, and `⇥` again brings back the
        // layout as it was, in every mode. Each panel keeps its own key. Compare's `⌥⇥` switches the active side.
        // `⌥⌘T` is the toolbar alone.
        Command("view.chrome", "Hide Toolbar", menu: .init(.view, group: 2),
                keys: [Shortcut(.position(.t), [.option, .command])]),
        Command("view.tabBar", "Show Tab Bar", menu: .init(.view, group: 2),
                keys: [Shortcut(.position(.t), [.shift, .command])]),
        Command("view.focus", "Enter Focus Mode", menu: .init(.view, group: 2),
                keys: [Shortcut(.position(.tab))]),
        // The film strip (V-20): a row of thumbnails under the picture in Loupe, off at first launch, hidden by focus mode.
        Command("view.filmstrip", "Show Film Strip", menu: .init(.view, group: 2), modes: loupe, requires: .photos,
                keys: [Shortcut(.position(.f), [.command, .option])]),
        Command("view.burstStrip", "Show Stack Strip", menu: .init(.view, group: 2), modes: loupe, requires: .photos,
                kind: .toggle, keys: [Shortcut(.position(.f), [.command, .option, .shift])]),
        Command("view.burstGrouping", "Group into Stacks", menu: .init(.view, group: 2),
                kind: .toggle, symbol: "square.stack",
                keys: [Shortcut(.position(.b), [.command, .option])]),
        Command("view.stackingOptions", "Stacking…", menu: .init(.view, group: 2),
                symbol: "square.stack.3d.up",
                keys: [Shortcut(.position(.b), [.option])]),
        Command("view.burstCollapseAll", "Collapse All Stacks", menu: .init(.view, group: 2),
                modes: grid, requires: .photos, symbol: "rectangle.compress.vertical",
                keys: [Shortcut(.position(.b), [.command, .option, .shift])]),
        Command("view.folderHeaders", "Show Folder Headers", menu: .init(.view, group: 2),
                modes: grid, requires: .photos, kind: .toggle),
        Command("view.fullscreen", "Enter Full Screen", menu: .init(.view, group: 2),
                keys: [Shortcut(.position(.f), [.control, .command])]),

        // Cull (M-06). Each has a ⇧ twin that also moves to the next photo. Keypad digits mirror the digit row.
        Command("cull.rate.0", "Clear Rating", menu: .init(.photo, group: 1), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit0)), Shortcut(.position(.keypad0))]),
        Command("cull.rate.1", "1 Star", menu: .init(.photo, group: 1), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit1)), Shortcut(.position(.keypad1))]),
        Command("cull.rate.2", "2 Stars", menu: .init(.photo, group: 1), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit2)), Shortcut(.position(.keypad2))]),
        Command("cull.rate.3", "3 Stars", menu: .init(.photo, group: 1), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit3)), Shortcut(.position(.keypad3))]),
        Command("cull.rate.4", "4 Stars", menu: .init(.photo, group: 1), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit4)), Shortcut(.position(.keypad4))]),
        Command("cull.rate.5", "5 Stars", menu: .init(.photo, group: 1), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit5)), Shortcut(.position(.keypad5))]),
        Command("cull.rate.down", "Decrease Rating", menu: .init(.photo, group: 1), modes: cull, requires: .photos,
                kind: .action(.shiftAdvancing), keys: [Shortcut(.character("["))]),
        Command("cull.rate.up", "Increase Rating", menu: .init(.photo, group: 1), modes: cull, requires: .photos,
                kind: .action(.shiftAdvancing), keys: [Shortcut(.character("]"))]),
        Command("cull.reject", "Reject", menu: .init(.photo, group: 2), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                symbol: "xmark.circle", keys: [Shortcut(.position(.x))]),
        Command("cull.rejectBurstRest", "Reject Rest of Stack", menu: .init(.photo, group: 2), modes: cull, requires: .photos,
                symbol: "rectangle.stack.badge.minus", keys: [Shortcut(.position(.x), [.option])]),
        Command("cull.label.red", "Red Label", menu: .init(.photo, group: 3), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit6)), Shortcut(.position(.keypad6))]),
        Command("cull.label.yellow", "Yellow Label", menu: .init(.photo, group: 3), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit7)), Shortcut(.position(.keypad7))]),
        Command("cull.label.green", "Green Label", menu: .init(.photo, group: 3), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit8)), Shortcut(.position(.keypad8))]),
        Command("cull.label.blue", "Blue Label", menu: .init(.photo, group: 3), modes: cull, requires: .photos, kind: .action(.shiftAdvancing),
                keys: [Shortcut(.position(.digit9)), Shortcut(.position(.keypad9))]),
        Command("cull.label.purple", "Purple Label", menu: .init(.photo, group: 3), modes: cull, requires: .photos),
        // Auto-advance (V-11): every rating, label and reject moves on; `⇧` then applies without moving.
        Command("cull.autoAdvance", "Auto-Advance After Rating", menu: .init(.photo, group: 5), modes: cull, kind: .toggle,
                symbol: "forward.end.fill", keys: [Shortcut(.position(.a))]),

        // Reveal (M-21): one Finder window with the selection (or the active photo) highlighted.
        Command("file.reveal", "Reveal in Finder", menu: .init(.photo, group: 4), requires: .photos,
                symbol: "folder", keys: [Shortcut(.position(.r), [.command])]),
        // Copy Originals: `⌘C` copies the photo(s), companion JPEG/HEIC, and existing `.xmp` sidecars to the pasteboard.
        Command("file.copyOriginals", "Copy Originals", menu: .init(.photo, group: 4), requires: .photos,
                symbol: "doc.on.doc", keys: [Shortcut(.position(.c), [.command])]),
        // Copy Path (V-32): `⌥⌘C` copies newline-separated POSIX paths of the selection or active photo.
        Command("file.copyPath", "Copy Path", menu: .init(.photo, group: 4), requires: .photos,
                symbol: "link", keys: [Shortcut(.position(.c), [.command, .option])]),

        // External editors (V-12): `⌘E` opens in the default one, `⌥⌘E` picks. The "Edit In" submenu is built by the app.
        Command("file.edit", "Edit in External Editor", menu: .init(.photo, group: 4), requires: .photos,
                symbol: "square.and.pencil", keys: [Shortcut(.position(.e), [.command])]),
        Command("file.editIn", "Edit In…", menu: .init(.photo, group: 4), requires: .photos,
                keys: [Shortcut(.position(.e), [.command, .option])]),

        // Export (V-13, V-21): `⇧⌘E` picks a folder and a format (the embedded JPEG, or the RAW developed to JPEG or HEIC)
        // and runs in the background; `⌘.` cancels it or closes its summary.
        Command("file.extract", "Export…", menu: .init(.photo, group: 4), requires: .photos,
                symbol: "square.and.arrow.down", keys: [Shortcut(.position(.e), [.command, .shift])]),
        Command("file.extractCancel", "Cancel Export", menu: .init(.photo, group: 5), requiresWindow: false,
                keys: [Shortcut(.position(.period), [.command])]),

        // Window tabs and merged views (B-27).
        Command("window.mergeTabs", "Merge Open Tabs", menu: .init(.window, group: 0), requires: .photos,
                symbol: "rectangle.stack.badge.plus", keys: [Shortcut(.position(.m), [.command, .shift])]),
        Command("window.openMergedView", "Open Merged View (Keep Tabs)", menu: .init(.window, group: 0), requires: .photos,
                symbol: "rectangle.on.rectangle.angled"),
        Command("window.separateTabs", "Separate into Tabs", menu: .init(.window, group: 0), requires: .photos,
                symbol: "rectangle.split.2x1"),

        // The command bar (M-23): `⌘K` (and `?` alias) in every mode. Lists the mode's shortcuts and runs any enabled command.
        Command("help.cheatsheet", "Command Bar…", menu: .init(.help),
                keys: [Shortcut(.position(.k), [.command]), Shortcut(.character("?"))]),
    ])

    private static let grid: Set<ViewMode> = [.grid]
    private static let loupe: Set<ViewMode> = [.loupe]
    private static let compare: Set<ViewMode> = [.compare]
    /// Zoom, pan, RAW, the overlays and the info level work in Compare too (V-09), on both panes.
    private static let loupeAndCompare: Set<ViewMode> = [.loupe, .compare]

    /// Cull keys act on the active photo in every mode. In Grid they act on the whole selection when there is one (G-5, M-19).
    private static let cull: Set<ViewMode> = [.grid, .loupe, .compare]
}
