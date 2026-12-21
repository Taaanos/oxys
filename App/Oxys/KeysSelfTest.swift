#if OXYS_DEV_HOOKS
import AppKit
import Canvas
import Commands
import CoreGraphics
import Foundation
import ImageIO
import Library
import UniformTypeIdentifiers

/// V-14: checks the keymap path inside the running app, with key events built in code and sent through
/// `NSApp.sendEvent`, the way the system delivers them. It needs no Accessibility permission, so a script can run it.
/// Set `OXYS_KEYS_SELFTEST=1`, `OXYS_OPEN=<folder with photos>`, `OXYS_KEYMAP=<a file that does not exist yet>` and
/// `OXYS_SELFTEST_OUT=<file>`; the app runs the steps, writes one line per check and quits. Does nothing otherwise.
/// `scripts/keys-selftest.sh` does the setup.
@MainActor
enum KeysSelfTest {
    static var enabled: Bool { DevHooks.environment["OXYS_KEYS_SELFTEST"] != nil }

    private static var lines: [String] = []
    private static var failures = 0

    static func start(store: AppStore, session: SessionModel, folder url: URL) {
        Task { @MainActor in
            await run(store: store, session: session, url: url)
            let out = DevHooks.environment["OXYS_SELFTEST_OUT"]
            lines.append("done failures=\(failures)")
            if let out { try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8) }
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.terminate(nil)
        }
    }

    // MARK: helpers

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { failures += 1 }
        lines.append(ok ? "PASS \(name)" : "FAIL \(name) \(detail())")
        // Written as it goes, so a run that hangs still shows how far it got.
        if let out = DevHooks.environment["OXYS_SELFTEST_OUT"] { try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8) }
    }

    private static func wait(_ seconds: Double = 0.15) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    private static func until(_ seconds: Double = 10, _ done: () -> Bool) async -> Bool {
        let start = ContinuousClock.now
        while !done() {
            if start.duration(to: .now) > .seconds(seconds) { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// A key press, down then up, to `window`.
    private static func press(_ key: PhysicalKey, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) async {
        let typed = key.hasFixedLabel ? "" : key.usLabel.lowercased()
        for down in [true, false] {
            guard let event = NSEvent.keyEvent(
                with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: key.rawValue)
            else { continue }
            NSApp.sendEvent(event)
        }
        await wait()
    }

    /// The key equivalent the menu bar shows for an item, or nil when no item has the title. SwiftUI fills a menu in
    /// when it opens (`menuNeedsUpdate`), so each menu is asked to update first, as AppKit does before it shows one.
    private static func menuKey(_ title: String, in menu: NSMenu? = NSApp.mainMenu) -> String? {
        guard let menu else { return nil }
        for item in menu.items {
            if let submenu = item.submenu { submenu.delegate?.menuNeedsUpdate?(submenu) }
            if item.title == title { return item.keyEquivalent }
            if let found = menuKey(title, in: item.submenu) { return found }
        }
        return nil
    }

    // MARK: the steps

    private static func run(store appStore: AppStore, session: SessionModel, url: URL) async {
        let folder = session.folder, commands = session.commands, store = appStore.keymapStore
        let reject: CommandID = "cull.reject"

        session.open(url)
        commands.mode = .loupe
        guard await until(30, { folder.currentPhoto != nil && NSApp.windows.contains { $0.isVisible && !($0 is NSPanel) } }),
              let main = session.attachedWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else {
            check("the folder opens", false, "no photo or no window")
            return
        }
        // Other apps may have the focus while this runs, and macOS will not always give it to Oxys, so the monitor is
        // told to take the window an event names as the key window (the check of key status is not what is tested here).
        commands.selfTestTakesAnyWindowAsKey = true
        await wait(1)
        lines.append("INFO first responder in the photo window: \(main.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
        // The photo has the keyboard, as it does when a user is culling (a text field or control would keep the keys).
        main.makeFirstResponder(nil)
        func decision() -> Decision? { folder.currentPhoto?.decision }
        func clear() async {
            commands.perform("cull.rate.0")
            await wait()
        }
        await clear()

        // 1. The Default keys work through the monitor.
        await press(.x, in: main)
        check("X rejects with the Default keys", decision()?.isReject == true)
        await clear()

        // 2. A remap made in the store reaches the keymap, the file and the menu at once.
        let remap = store.assign(Shortcut(.position(.q)), to: reject, replacing: Shortcut(.position(.x)))
        check("recording Q for Reject is accepted", remap == .ok, "\(String(describing: remap))")
        check("the file was written", FileManager.default.fileExists(atPath: store.url.path))
        check("the command center has the new key", commands.keymap.shortcuts(for: reject) == [Shortcut(.position(.q))])
        check("the Photo menu shows Q for Reject", menuKey("Reject") == "q", "menu key: \(menuKey("Reject") ?? "none")")
        await press(.x, in: main)
        check("X no longer rejects", decision()?.isReject == false)
        await press(.q, in: main)
        check("Q rejects", decision()?.isReject == true)
        await clear()

        // 3. While the Keys pane records, every key goes to the recorder and nothing runs.
        var captured: [KeyInput] = []
        commands.keyCapture = { captured.append($0) }
        await press(.q, in: main)
        await press(.z, [.command], in: main)
        await press(.escape, in: main)
        commands.keyCapture = nil
        check("the recorder gets Q, ⌘Z and Esc", captured.map(\.keyCode) == [PhysicalKey.q, .z, .escape].map(\.rawValue),
              "\(captured.map(\.keyCode))")
        check("Q did not reject while recording", decision()?.isReject == false)
        check("the recorder saw ⌘ and read Esc as cancel",
              captured.dropFirst().first?.modifiers == [.command] && Shortcut.capture(captured.last!) == .cancel)

        // 4. The Settings window does not run cull keys.
        let settingsItem = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.title == "Settings…" }
        let sent = settingsItem.flatMap { item in item.action.map { NSApp.sendAction($0, to: item.target, from: item) } } ?? false
        let opened = await until(5) { appStore.settingsWindow?.isVisible == true }
        if !sent { lines.append("INFO the Settings menu item was not found or did not act") }
        check("the Settings window opens and is known to the command center", opened)
        if let settings = appStore.settingsWindow {
            settings.makeKeyAndOrderFront(nil)
            check("Settings is on screen", settings.isVisible)
            lines.append("INFO first responder in Settings: \(settings.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
            // Nothing focused: the case where the monitor would route the key as it does in the photo window.
            settings.makeFirstResponder(nil)
            await press(.q, in: settings)
            await press(.digit3, in: settings)
            check("Q and 3 in Settings change nothing", decision()?.isUndecided == true, "\(String(describing: decision()))")
            await keysPaneSteps(store: appStore, session: session, settings: settings)
            settings.close()
        }
        store.resetAll()
        await wait()

        // 5. A conflict is reported first, and reassigning moves the key.
        let before = try? Data(contentsOf: store.url)
        let clash = store.assign(Shortcut(.position(.e)), to: reject)
        if case .conflicts(let list)? = clash {
            check("E is reported as the key of Open in Loupe", list.map(\.command) == ["view.loupe"])
        } else {
            check("E is reported as the key of Open in Loupe", false, "\(String(describing: clash))")
        }
        check("a conflict leaves the file as it was", (try? Data(contentsOf: store.url)) == before)
        check("reassigning E is accepted", store.assign(Shortcut(.position(.e)), to: reject, reassign: true) == .ok)
        check("Open in Loupe lost E", commands.keymap.shortcuts(for: "view.loupe") == [Shortcut(.position(.return)), Shortcut(.position(.space))])
        await press(.e, in: main)
        check("E rejects", decision()?.isReject == true)
        await clear()

        // 6. Reset puts every key back.
        store.resetAll()
        check("Reset All removes the file", !FileManager.default.fileExists(atPath: store.url.path))
        check("the Default keys are back", commands.keymap.shortcuts(for: reject) == [Shortcut(.position(.x))]
              && commands.keymap.shortcuts(for: "view.loupe").first == Shortcut(.position(.e)))
        check("the Photo menu shows X again", menuKey("Reject") == "x", "menu key: \(menuKey("Reject") ?? "none")")
        await press(.x, in: main)
        check("X rejects again", decision()?.isReject == true)
        await clear()

        // 7. The Photo Mechanic key set: it is in the app bundle, `⌃3` rates, the Default `3` still does, and nil goes back.
        check("the Photo Mechanic key set is in the app", store.editor.presets.contains { $0.id == "photomechanic" })
        store.selectPreset("photomechanic")
        check("the file names the key set", (try? String(contentsOf: store.url, encoding: .utf8))?.contains("\"preset\" : \"photomechanic\"") == true)
        check("Rate 3 Stars has ⌃3 first", commands.keymap.shortcuts(for: "cull.rate.3").first == Shortcut(.position(.digit3), [.control]))
        await press(.digit3, [.control], in: main)
        check("⌃3 rates 3 stars", decision()?.rating == 3, "\(String(describing: decision()))")
        await clear()
        await press(.digit3, in: main)
        check("3 still rates 3 stars", decision()?.rating == 3, "\(String(describing: decision()))")
        await clear()
        store.selectPreset(nil)
        check("the Default keys are back and the file is gone",
              commands.keymap.shortcuts(for: "cull.rate.3").first == Shortcut(.position(.digit3)) && !FileManager.default.fileExists(atPath: store.url.path))
        await press(.digit3, [.control], in: main)
        check("⌃3 does nothing on the Default keys", decision()?.isUndecided == true, "\(String(describing: decision()))")

        // 8. A file edited outside the app is read when the app becomes active; a file Oxys cannot read blocks editing.
        try? Data(#"{"version":1,"bindings":{"nav.last":[{"position":"l"}]}}"#.utf8).write(to: store.url)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await wait()
        check("a hand edit is picked up", commands.keymap.shortcuts(for: "nav.last") == [Shortcut(.position(.l))])
        let garbage = Data("not json".utf8)
        try? garbage.write(to: store.url)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await wait()
        check("an unreadable file blocks editing", store.isBlocked)
        check("the Default keys are on while it is blocked", commands.keymap.shortcuts(for: "nav.last") == [Shortcut(.position(.end))])
        check("a blocked store refuses an edit", store.assign(Shortcut(.position(.q)), to: reject) == nil)
        check("the unreadable file was not touched", (try? Data(contentsOf: store.url)) == garbage)
        store.startOver()
        check("Start Over keeps the old file as .bak", FileManager.default.fileExists(atPath: store.url.appendingPathExtension("bak").path)
              && !FileManager.default.fileExists(atPath: store.url.path))
        check("and the store works again", !store.isBlocked)
        try? FileManager.default.removeItem(at: store.url.appendingPathExtension("bak"))

        // 9. B-61: Find Similar Photos (⌥⌘S) and Esc layering across Loupe and Grid.
        commands.mode = .grid
        folder.selectNone()
        main.makeFirstResponder(nil)
        await wait()
        await press(.s, [.command, .option], in: main)
        let similarityReady = await until(30) { session.similarity.state.snapshot != nil }
        check("⌥⌘S runs similarity indexing to ready state", similarityReady, "\(session.similarity.state)")
        check("Similar Photos stays active when opening Loupe", {
            commands.mode = .loupe
            return session.similarity.isActive && session.folder.isSimilarityActive
        }())
        await press(.escape, in: main)
        check("Esc in Loupe returns to Grid without exiting Similar Photos",
              commands.mode == .grid && session.similarity.isActive)
        await press(.escape, in: main)
        check("Esc in Grid with empty selection exits Similar Photos",
              !session.similarity.isActive && !session.folder.isSimilarityActive)

        // 10. B-62: Sibling group actions (⌥X, clear stars, demote, undo), group jump, and context menu.
        if folder.photos.count >= 2 {
            let photoA = folder.photos[0]
            let photoB = folder.photos[1]
            _ = folder.apply(.setRating(0), toAll: [photoA.url, photoB.url])
            let group = SimilarityGroup(id: 0, anchorURL: photoA.url, memberURLs: [photoA.url, photoB.url], minSimilarity: 0.90)
            folder.setSimilarityGroups([group])
            folder.setCurrent(photoA.url)
            folder.click(photoA.url, mode: .replace)
            main.makeFirstResponder(nil)
            await wait()

            if let rejectRestCmd = CommandTable.standard["cull.rejectBurstRest"] {
                check("cull.rejectBurstRest retitles to Reject Rest of Group",
                      commands.title(for: rejectRestCmd) == "Reject Rest of Group",
                      commands.title(for: rejectRestCmd))
            }
            if let nextGroupCmd = CommandTable.standard["nav.burstNext"],
               let prevGroupCmd = CommandTable.standard["nav.burstPrevious"] {
                check("nav.burstNext/Previous retitle to Next/Previous Group",
                      commands.title(for: nextGroupCmd) == "Next Group" && commands.title(for: prevGroupCmd) == "Previous Group")
            }

            await press(.x, [.option], in: main)
            check("⌥X rejects unstarred sibling in similarity group",
                  folder.decision(for: photoA.url)?.isReject == false && folder.decision(for: photoB.url)?.isReject == true,
                  "A=\(String(describing: folder.decision(for: photoA.url))) B=\(String(describing: folder.decision(for: photoB.url)))")
            await press(.z, [.command], in: main)
            check("⌘Z undoes Reject Rest of Group",
                  folder.decision(for: photoB.url)?.isUndecided == true,
                  "\(String(describing: folder.decision(for: photoB.url)))")

            _ = folder.apply(.setRating(3), to: photoB.url)
            folder.setCurrent(photoA.url)
            folder.click(photoA.url, mode: .replace)
            await wait()
            commands.perform("cull.demoteGroupStars")
            await wait()
            check("Demote Rest by 1 Star drops sibling from 3 to 2 stars",
                  folder.decision(for: photoB.url)?.stars == 2,
                  "\(String(describing: folder.decision(for: photoB.url)))")
            commands.perform("cull.clearGroupStars")
            await wait()
            check("Clear Stars on Rest of Group drops sibling to 0 stars",
                  folder.decision(for: photoB.url)?.stars == 0,
                  "\(String(describing: folder.decision(for: photoB.url)))")
            await press(.z, [.command], in: main)
            check("⌘Z undoes Clear Stars on Rest of Group",
                  folder.decision(for: photoB.url)?.stars == 2,
                  "\(String(describing: folder.decision(for: photoB.url)))")

            let menuTitles = session.photoContextMenu(clicking: photoA.url, inGrid: true)?.items.map(\.title) ?? []
            check("Context menu exposes Reject, Clear Stars, and Demote group actions",
                  menuTitles.contains("Reject Rest of Group")
                    && menuTitles.contains("Clear Stars on Rest of Group")
                    && menuTitles.contains("Demote Rest by 1 Star"),
                  menuTitles.joined(separator: ", "))

            folder.setCurrent(photoB.url)
            main.makeFirstResponder(nil)
            await wait()
            await press(.leftArrow, [.command, .option], in: main)
            check("⌥⌘← jumps back to start of similarity group",
                  folder.currentURL == photoA.url,
                  "\(String(describing: folder.currentURL))")

            folder.setSimilarityGroups(nil)
            _ = folder.apply(.setRating(0), toAll: [photoA.url, photoB.url])
        }

        // 11. BUG-01: ⌘ shortcuts and unfocused ? do not leak through open modals or strand KeyRouter.held.
        commands.mode = .grid
        folder.selectNone()
        if let firstPhoto = folder.photos.first {
            folder.setCurrent(firstPhoto.url)
        }
        main.makeFirstResponder(nil)
        await wait()
        await press(.digit3, in: main)
        check("setup rates photo to 3 stars before modal checks", decision()?.rating == 3, "\(String(describing: decision()))")

        let filterWasOn = folder.filter.isOn
        session.openEditorChooser()
        await wait()
        if let undoCmd = CommandTable.standard["edit.undo"],
           let trashCmd = CommandTable.standard["file.moveToTrash"] {
            check("Editor Chooser disables edit.undo and file.moveToTrash",
                  session.showEditorChooser && !commands.isEnabled(undoCmd) && !commands.isEnabled(trashCmd))
        }
        await press(.z, [.command], in: main)
        await press(.a, [.command], in: main)
        await press(.l, [.command], in: main)
        await press(.k, [.command], in: main)
        check("⌘Z, ⌘A, ⌘L, ⌘K do not leak behind Editor Chooser",
              session.showEditorChooser && decision()?.rating == 3 && folder.selection.isEmpty && folder.filter.isOn == filterWasOn,
              "chooser=\(session.showEditorChooser) rating=\(String(describing: decision()?.rating)) selected=\(folder.selection.count) filter=\(folder.filter.isOn) (was \(filterWasOn))")
        await press(.escape, in: main)
        check("Esc closes Editor Chooser", !session.showEditorChooser)
        await press(.z, [.command], in: main)
        check("⌘Z works again after closing Editor Chooser", decision()?.rating == 0, "\(String(describing: decision()))")

        await press(.a, [.command, .option], in: main)
        check("⌥⌘A opens Select By", session.showSelectBy)
        await press(.a, [.command], in: main)
        await press(.k, [.command], in: main)
        check("⌘A and ⌘K do not leak behind Select By",
              session.showSelectBy && folder.selection.isEmpty)
        await press(.a, [.command, .option], in: main)
        check("⌥⌘A closes Select By", !session.showSelectBy)

        await press(.k, [.command], in: main)
        check("⌘K opens Command Bar with underlying commands enabled",
              session.showCheatSheet && session.cheatSections.flatMap(\.entries).contains(where: \.isEnabled))
        session.cheatSearch = "rate"
        main.makeFirstResponder(nil)
        await wait()
        await press(.slash, [.shift], in: main)
        check("unfocused ? with non-empty search keeps Command Bar open", session.showCheatSheet)
        await press(.z, [.command], in: main)
        check("⌘Z does not leak behind Command Bar", session.showCheatSheet && decision()?.rating == 0)
        await press(.escape, in: main)
        check("Esc closes Command Bar", !session.showCheatSheet)

        // 12. BUG-02: Clicking an Inspector row in Compare does not trap focus, hijack ⌘C, or leak on exit.
        if folder.photos.count >= 2 {
            let inspectorWasShown = session.showInspector
            session.setInspector(true)
            commands.mode = .grid
            folder.selectNone()
            main.makeFirstResponder(nil)
            let rowsReady = await until(5) { session.inspectorVisible && !session.inspectorRows.isEmpty }
            if let firstRowID = session.inspectorRows.first?.id, rowsReady {
                session.activateInspector(at: firstRowID)
                check("Inspector row activates in Grid", session.inspectorActive && session.inspectorFocusID == firstRowID)

                await press(.c, in: main)
                check("Entering Compare clears active Inspector focus",
                      commands.mode == .compare && !session.inspectorActive && session.inspectorValue == nil)

                session.activateInspector(at: firstRowID)
                check("Clicking Inspector row in Compare keeps focus inactive",
                      !session.inspectorActive && session.inspectorFocusID == nil && session.inspectorValue == nil && !commands.contextualCopy())

                let activeURL = session.compare.pair?.activeURL
                NSPasteboard.general.clearContents()
                await press(.c, [.command], in: main)
                let copiedURLs = NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
                check("⌘C in Compare copies original file instead of Inspector row",
                      activeURL.map { copiedURLs.contains($0) } ?? false,
                      "active=\(String(describing: activeURL)) copied=\(copiedURLs)")

                await press(.escape, in: main)
                check("Esc exits Compare to Grid without leaking Inspector focus",
                      commands.mode == .grid && !session.inspectorActive
                        && !session.inspectorKey(code: PhysicalKey.downArrow.rawValue, shift: false, option: false))
            } else {
                check("Inspector rows populate in Grid for BUG-02 check", false,
                      "visible=\(session.inspectorVisible) count=\(session.inspectorRows.count)")
            }
            session.setInspector(inspectorWasShown)
        }

        // 13. BUG-03: Empty filter clears active Inspector focus so the first Esc navigates out.
        if !folder.photos.isEmpty {
            let inspectorWasShown = session.showInspector
            let savedFilter = folder.filter
            session.setInspector(true)
            commands.mode = .loupe
            folder.selectNone()
            main.makeFirstResponder(nil)
            let rowsReady = await until(5) { session.inspectorVisible && !session.inspectorRows.isEmpty }
            if let firstRowID = session.inspectorRows.first?.id, rowsReady {
                session.activateInspector(at: firstRowID)
                check("Inspector row activates in Loupe for BUG-03 check", session.inspectorActive && session.inspectorFocusID == firstRowID)

                folder.updateFilter { $0.search = "__oxys_no_match_bug03__"; $0.isOn = true }
                let rowsCleared = await until(5) { session.inspectorRows.isEmpty }
                check("Empty filter clears Inspector rows", rowsCleared)
                check("Empty filter deactivates Inspector focus in Loupe",
                      !session.inspectorActive && session.inspectorFocusID == nil && !session.inspectorFocus.isActive)
                check("Empty filter does not let bare arrows be consumed by Inspector",
                      !session.inspectorKey(code: PhysicalKey.downArrow.rawValue, shift: false, option: false)
                        && !session.inspectorKey(code: PhysicalKey.upArrow.rawValue, shift: false, option: false))

                await press(.escape, in: main)
                check("First Esc in Loupe with empty filter returns to Grid", commands.mode == .grid)

                folder.updateFilter { $0 = savedFilter }
                let gridRowsReady = await until(5) { session.inspectorVisible && !session.inspectorRows.isEmpty }
                if let gridFirstRowID = session.inspectorRows.first?.id, gridRowsReady {
                    session.activateInspector(at: gridFirstRowID)
                    await press(.s, [.command, .option], in: main)
                    let simReady = await until(30) { session.similarity.isActive && session.similarity.state.snapshot != nil }
                    check("Similar Photos activates for BUG-03 Grid check", simReady)

                    folder.setSimilarityGroups([])
                    let simRowsCleared = await until(5) { session.inspectorRows.isEmpty }
                    check("Empty Similar Photos clears Inspector rows and focus",
                          simRowsCleared && !session.inspectorActive && !session.inspectorFocus.isActive)

                    await press(.escape, in: main)
                    check("First Esc in Grid with empty Similar Photos exits Similar Photos",
                          !session.similarity.isActive && !session.folder.isSimilarityActive)
                } else {
                    check("Inspector rows repopulate in Grid for BUG-03 check", false,
                          "visible=\(session.inspectorVisible) count=\(session.inspectorRows.count)")
                }
            } else {
                check("Inspector rows populate in Loupe for BUG-03 check", false,
                      "visible=\(session.inspectorVisible) count=\(session.inspectorRows.count)")
            }
            folder.setSimilarityGroups(nil)
            folder.updateFilter { $0 = savedFilter }
            session.setInspector(inspectorWasShown)
        }

        // 14. BUG-04: Modified chords do not trigger modal close, navigation, or selection actions.
        main.makeFirstResponder(nil)
        await wait()
        await press(.a, [.command, .option], in: main)
        check("⌥⌘A opens Select By for BUG-04 check", session.showSelectBy)
        await press(.return, [.command], in: main)
        await press(.x, [.control], in: main)
        await press(.escape, [.shift], in: main)
        check("⌘Return, ⌃X, and ⇧Esc do not close or mutate Select By",
              session.showSelectBy && session.selectByCriteria.rating == nil,
              "show=\(session.showSelectBy) rating=\(String(describing: session.selectByCriteria.rating))")
        await press(.x, in: main)
        check("bare X toggles rejected in Select By", session.selectByCriteria.rating == .rejected)
        await press(.escape, in: main)
        check("bare Esc closes Select By after BUG-04 check", !session.showSelectBy)

        session.openEditorChooser()
        await wait()
        await press(.digit1, [.option], in: main)
        await press(.digit1, [.control], in: main)
        await press(.digit1, [.shift], in: main)
        await press(.keypad1, [.option], in: main)
        await press(.return, [.shift], in: main)
        await press(.escape, [.control], in: main)
        check("modified digits, ⇧Return, and ⌃Esc do not confirm or close Editor Chooser", session.showEditorChooser)
        await press(.escape, in: main)
        check("bare Esc closes Editor Chooser after BUG-04 check", !session.showEditorChooser)

        await press(.k, [.command], in: main)
        await wait()
        let selectedBeforeModNav = session.cheatSelectedID
        await press(.downArrow, [.option], in: main)
        await press(.upArrow, [.shift], in: main)
        await press(.return, [.command], in: main)
        await press(.escape, [.control], in: main)
        check("⌥↓, ⇧↑, ⌘Return, and ⌃Esc do not navigate or close Command Bar",
              session.showCheatSheet && session.cheatSelectedID == selectedBeforeModNav,
              "show=\(session.showCheatSheet) before=\(String(describing: selectedBeforeModNav)) after=\(String(describing: session.cheatSelectedID))")
        await press(.escape, in: main)
        check("bare Esc closes Command Bar after BUG-04 check", !session.showCheatSheet)
        folder.selectNone()

        // 15. BUG-07: Zoomed Loupe yields ⌥↑/⌥↓ to vertical panning when Inspector is inactive, and info.copy announces "Copied".
        if !folder.photos.isEmpty {
            let inspectorWasShown = session.showInspector
            session.setInspector(true)
            commands.mode = .loupe
            folder.selectNone()
            main.makeFirstResponder(nil)
            let ready = await until(5) {
                session.inspectorVisible && !session.inspectorRows.isEmpty
                    && session.loupe.isActive && session.loupe.shown != nil && session.loupe.zoomInfo != nil
            }
            if let firstRowID = session.inspectorRows.first?.id, ready {
                commands.perform("zoom.fit")
                _ = await until(5) { session.loupe.zoomInfo?.level.isFit == true }
                session.deactivateInspector()

                await press(.downArrow, [.option], in: main)
                check("⌥↓ activates Inspector in Loupe at Fit", session.inspectorActive)
                await press(.escape, in: main)
                check("Esc deactivates Inspector in Loupe at Fit without leaving Loupe",
                      !session.inspectorActive && commands.mode == .loupe)

                for _ in 0..<4 {
                    commands.perform("zoom.in")
                    await wait(0.08)
                }
                let zoomed = await until(5) {
                    session.loupe.zoomInfo?.level.isFit == false && session.loupe.canvas?.viewState.level.isFit == false
                }
                check("Loupe zooms past Fit for BUG-07 check", zoomed,
                      "zoom=\(String(describing: session.loupe.zoomInfo)) active=\(session.loupe.isActive) view=\(String(describing: session.loupe.canvas?.viewState))")

                if zoomed {
                    await press(.downArrow, [.option], in: main)
                    let afterDown = session.loupe.canvas?.viewState.center.y
                    await press(.upArrow, [.option], in: main)
                    let afterUp = session.loupe.canvas?.viewState.center.y
                    await press(.downArrow, [.option], in: main)
                    let afterDownAgain = session.loupe.canvas?.viewState.center.y
                    let panned = if let afterDown, let afterUp, let afterDownAgain {
                        afterUp < afterDown && afterDownAgain > afterUp
                    } else {
                        false
                    }
                    check("⌥↑/⌥↓ pan vertically in zoomed Loupe without activating Inspector",
                          !session.inspectorActive && panned,
                          "active=\(session.inspectorActive) down=\(String(describing: afterDown)) up=\(String(describing: afterUp)) downAgain=\(String(describing: afterDownAgain))")
                }

                session.activateInspector(at: firstRowID)
                let expectedValue = session.inspectorValue
                var announcements: [String] = []
                session.onAnnounce = { announcements.append($0) }
                NSPasteboard.general.clearContents()
                commands.perform("info.copy")
                session.onAnnounce = nil
                check("info.copy copies active Inspector value and announces Copied",
                      expectedValue != nil
                        && NSPasteboard.general.string(forType: .string) == expectedValue
                        && announcements.contains("Copied"),
                      "expected=\(String(describing: expectedValue)) announcements=\(announcements)")

                session.deactivateInspector()
                commands.perform("zoom.fit")
                _ = await until(5) { session.loupe.zoomInfo?.level.isFit == true }
            } else {
                check("Loupe and Inspector ready for BUG-07 check", false,
                      "visible=\(session.inspectorVisible) count=\(session.inspectorRows.count) zoom=\(String(describing: session.loupe.zoomInfo))")
            }
            session.setInspector(inspectorWasShown)
        }

        // 16. BUG-05: Collapsed-stack Grid bulk selection and ⇧-cull advance respect visible Grid cells.
        let savedRule = folder.stackRule
        let savedExpansion = folder.burstExpansion
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-bug05-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempRoot)
            folder.stackRule = savedRule
            folder.burstExpansion = savedExpansion
            session.open(url)
        }
        if (try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)) != nil {
            func writeStampJPEG(_ name: String, subsec: String, time: String) -> URL? {
                let target = tempRoot.appendingPathComponent(name)
                let cs = CGColorSpaceCreateDeviceRGB()
                guard let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let image = ctx.makeImage(),
                      let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
                else { return nil }
                let exif: [CFString: Any] = [
                    kCGImagePropertyExifDateTimeOriginal: time,
                    kCGImagePropertyExifSubsecTimeOriginal: subsec,
                ]
                CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
                return CGImageDestinationFinalize(dest) ? target : nil
            }
            let created = [
                writeStampJPEG("00_lead.jpg", subsec: "000", time: "2026:10:01 12:00:00"),
                writeStampJPEG("01_b0.jpg", subsec: "100", time: "2026:10:01 12:00:10"),
                writeStampJPEG("02_b1.jpg", subsec: "400", time: "2026:10:01 12:00:10"),
                writeStampJPEG("03_b2.jpg", subsec: "700", time: "2026:10:01 12:00:10"),
            ].compactMap { $0 }
            if created.count == 4 {
                folder.stackRule = .gap(value: 1, unit: .seconds)
                folder.burstExpansion = BurstExpansionState(defaultMode: .collapsed)
                commands.mode = .grid
                folder.open(tempRoot)
                let loaded = await until(10) {
                    folder.content == .photos && !folder.isReadingCaptureTimes && !folder.isReadingSidecars && folder.photos.count == 4
                }
                if loaded,
                   let lead = folder.photos.first(where: { $0.name == "00_lead.jpg" })?.url,
                   let b1 = folder.photos.first(where: { $0.name == "02_b1.jpg" })?.url {
                    folder.apply(.setRating(5), to: b1)
                    folder.selectNone()
                    main.makeFirstResponder(nil)
                    await wait()

                    await press(.a, [.command], in: main)
                    check("⌘A in Grid selects only visible collapsed stack cells",
                          folder.selection.urls == Set([lead, b1]),
                          "selected=\(folder.selection.urls.map(\.lastPathComponent))")

                    folder.clickInGrid(lead, mode: .replace)
                    await press(.i, [.shift, .command], in: main)
                    check("⇧⌘I in Grid inverts only over visible collapsed stack cells",
                          folder.selection.urls == Set([b1]),
                          "selected=\(folder.selection.urls.map(\.lastPathComponent))")

                    await press(.a, [.command, .option], in: main)
                    await press(.digit0, in: main)
                    await press(.escape, in: main)
                    check("Select By unrated in Grid excludes hidden stack frames",
                          folder.selection.urls == Set([lead]),
                          "selected=\(folder.selection.urls.map(\.lastPathComponent))")

                    folder.selectNone()
                    folder.setCurrent(lead)
                    await press(.digit3, [.shift], in: main)
                    check("⇧3 in Grid advances past hidden frames to starred cover",
                          folder.currentURL == b1,
                          "current=\(String(describing: folder.currentURL?.lastPathComponent))")
                } else {
                    check("BUG-05 temporary burst folder loads", false, "loaded=\(loaded) count=\(folder.photos.count)")
                }
            }
        }
    }

    /// What a user does in Settings → Keys, through the pane's own model: the monitor hands the keys to the recorder.
    private static func keysPaneSteps(store: AppStore, session: SessionModel, settings: NSWindow) async {
        let keys = store.keysModel, commands = session.commands
        let reject: CommandID = "cull.reject"
        func reached(_ phrase: String) -> Bool { keys.notice?.text.contains(phrase) == true }

        // Change a key in place.
        keys.startRecording(.init(command: reject, replacing: Shortcut(.position(.q))))
        await press(.w, in: settings)
        check("recording W in place of Q", keys.recording == nil && commands.keymap.shortcuts(for: reject) == [Shortcut(.position(.w))],
              "\(commands.keymap.shortcuts(for: reject))")

        // A key macOS owns is refused, and the recorder stays on for another try.
        keys.startRecording(.init(command: reject, replacing: nil))
        await press(.q, [.command], in: settings)
        check("⌘Q is refused with its owner named, and the app keeps running", reached("Quit Oxys") && keys.recording != nil,
              "\(String(describing: keys.notice?.text))")
        await press(.escape, in: settings)
        check("Esc stops recording and keeps the keys", keys.recording == nil && keys.notice == nil
              && commands.keymap.shortcuts(for: reject) == [Shortcut(.position(.w))])

        // The twin of another command's key is named, not offered.
        keys.startRecording(.init(command: "info.cycle", replacing: nil))
        await press(.w, [.shift], in: settings)
        check("⇧W is named as the twin of Reject's W", reached("apply-and-move") && keys.notice?.pending == nil && keys.recording != nil,
              "\(String(describing: keys.notice?.text))")
        await press(.escape, in: settings)

        // A key another command has is reported first; Reassign moves it.
        keys.startRecording(.init(command: "info.cycle", replacing: nil))
        await press(.e, in: settings)
        check("E is offered for reassignment from Open in Loupe", reached("Open in Loupe") && keys.notice?.pending != nil && keys.recording == nil,
              "\(String(describing: keys.notice?.text))")
        check("nothing changed yet", commands.keymap.shortcuts(for: "info.cycle") == [Shortcut(.position(.i))])
        // OXYS_SELFTEST_SHOT=<file.png> draws the Settings window into a file (this window only, no screen capture).
        if let path = DevHooks.environment["OXYS_SELFTEST_SHOT"], let view = settings.contentView?.superview ?? settings.contentView {
            keys.search = "cycle info"
            await wait(1)
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
        keys.reassign()
        check("Reassign gives E to Cycle Info and takes it from Open in Loupe",
              commands.keymap.shortcuts(for: "info.cycle") == [Shortcut(.position(.i)), Shortcut(.position(.e))]
              && commands.keymap.shortcuts(for: "view.loupe") == [Shortcut(.position(.return)), Shortcut(.position(.space))])
    }
}
#endif
