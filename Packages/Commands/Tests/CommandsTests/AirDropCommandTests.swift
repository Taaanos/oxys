import Testing
@testable import Commands

@Test func airDropCommandsExistInPhotoGroupAndHaveNoShortcutConflicts() {
    let table = CommandTable.standard
    let airDrop = table["file.airDrop"]
    let originals = table["file.airDropOriginals"]

    #expect(airDrop?.menu?.menu == .photo)
    #expect(airDrop?.menu?.group == 4)
    #expect(airDrop?.requires == .photos)
    #expect(airDrop?.requiresWindow == true)
    #expect(airDrop?.defaultKeys.isEmpty == true)

    #expect(originals?.menu?.menu == .photo)
    #expect(originals?.menu?.group == 4)
    #expect(originals?.requires == .photos)
    #expect(originals?.requiresWindow == true)
    #expect(originals?.defaultKeys.isEmpty == true)

    let defaultResolved = Keymap.resolve(table: .standard, file: nil, presets: KeymapPreset.bundled)
    #expect(defaultResolved.problems.isEmpty)
    let pmResolved = Keymap.resolve(table: .standard, file: KeymapFile(preset: "photomechanic"), presets: KeymapPreset.bundled)
    #expect(pmResolved.problems.isEmpty)
}

@Test func airDropCommandRulesAndCancelTitlePriority() {
    #expect(SessionCommandRules.allowsAirDrop(isAirDropRunning: false, hasFileTargets: true, isServiceAvailable: true))
    #expect(!SessionCommandRules.allowsAirDrop(isAirDropRunning: true, hasFileTargets: true, isServiceAvailable: true))
    #expect(!SessionCommandRules.allowsAirDrop(isAirDropRunning: false, hasFileTargets: false, isServiceAvailable: true))
    #expect(!SessionCommandRules.allowsAirDrop(isAirDropRunning: false, hasFileTargets: true, isServiceAvailable: false))

    #expect(SessionCommandRules.allowsAirDropOriginals(hasFileTargets: true, isServiceAvailable: true))
    #expect(!SessionCommandRules.allowsAirDropOriginals(hasFileTargets: false, isServiceAvailable: true))
    #expect(!SessionCommandRules.allowsAirDropOriginals(hasFileTargets: true, isServiceAvailable: false))

    #expect(SessionCommandRules.airDropTitle(formatTitle: "Developed HEIC", hasRawTarget: true) == "AirDrop Developed HEIC…")
    #expect(SessionCommandRules.airDropTitle(formatTitle: "Developed HEIC", hasRawTarget: false) == "AirDrop…")

    #expect(SessionCommandRules.backgroundCancelTitle(isAirDropRunning: true, isAirDropShowing: true, isExportRunning: true) == "Cancel AirDrop")
    #expect(SessionCommandRules.backgroundCancelTitle(isAirDropRunning: false, isAirDropShowing: true, isExportRunning: true) == "Close AirDrop Notice")
    #expect(SessionCommandRules.backgroundCancelTitle(isAirDropRunning: false, isAirDropShowing: false, isExportRunning: true) == "Cancel Export")
    #expect(SessionCommandRules.backgroundCancelTitle(isAirDropRunning: false, isAirDropShowing: false, isExportRunning: false) == "Close Export Summary")
}

@Test func commandSearchFindsAirDrop() {
    let items = CommandTable.standard.commands.map { cmd in
        CommandSearchItem(
            id: cmd.id,
            title: cmd.title,
            category: cmd.menu.map { "\($0.menu)" } ?? "Other",
            shortcutLabels: [],
            aliases: cmd.searchAliases,
            isEnabled: true
        )
    }
    let engine = CommandSearchEngine()
    let results = engine.search(items: items, query: "airdrop")
    #expect(results.first?.id == "file.airDrop")
}

@Test func localSendCommandsExistInPhotoGroupAndHaveNoShortcutConflicts() {
    let table = CommandTable.standard
    let localSend = table["file.localSend"]
    let originals = table["file.localSendOriginals"]

    #expect(localSend?.menu?.menu == .photo)
    #expect(localSend?.menu?.group == 4)
    #expect(localSend?.requires == .photos)
    #expect(localSend?.requiresWindow == true)
    #expect(localSend?.defaultKeys.isEmpty == true)

    #expect(originals?.menu?.menu == .photo)
    #expect(originals?.menu?.group == 4)
    #expect(originals?.requires == .photos)
    #expect(originals?.requiresWindow == true)
    #expect(originals?.defaultKeys.isEmpty == true)

    let defaultResolved = Keymap.resolve(table: .standard, file: nil, presets: KeymapPreset.bundled)
    #expect(defaultResolved.problems.isEmpty)
    let pmResolved = Keymap.resolve(table: .standard, file: KeymapFile(preset: "photomechanic"), presets: KeymapPreset.bundled)
    #expect(pmResolved.problems.isEmpty)
}

@Test func localSendCommandRulesAndCancelTitle() {
    #expect(SessionCommandRules.allowsLocalSend(isShareRunning: false, hasFileTargets: true, isInstalled: true))
    #expect(!SessionCommandRules.allowsLocalSend(isShareRunning: true, hasFileTargets: true, isInstalled: true))
    #expect(!SessionCommandRules.allowsLocalSend(isShareRunning: false, hasFileTargets: false, isInstalled: true))
    #expect(!SessionCommandRules.allowsLocalSend(isShareRunning: false, hasFileTargets: true, isInstalled: false))

    #expect(SessionCommandRules.allowsLocalSendOriginals(hasFileTargets: true, isInstalled: true))
    #expect(!SessionCommandRules.allowsLocalSendOriginals(hasFileTargets: false, isInstalled: true))
    #expect(!SessionCommandRules.allowsLocalSendOriginals(hasFileTargets: true, isInstalled: false))

    #expect(SessionCommandRules.localSendTitle(formatTitle: "Developed HEIC", hasRawTarget: true) == "LocalSend Developed HEIC…")
    #expect(SessionCommandRules.localSendTitle(formatTitle: "Developed HEIC", hasRawTarget: false) == "LocalSend…")

    #expect(SessionCommandRules.backgroundCancelTitle(isAirDropRunning: true, isAirDropShowing: true, shareDestinationName: "LocalSend", isExportRunning: true) == "Cancel LocalSend")
    #expect(SessionCommandRules.backgroundCancelTitle(isAirDropRunning: false, isAirDropShowing: true, shareDestinationName: "LocalSend", isExportRunning: true) == "Close LocalSend Notice")
}

@Test func commandSearchFindsLocalSendAndCheatSheetFiltersHiddenCommands() {
    let items = CommandTable.standard.commands.map { cmd in
        CommandSearchItem(
            id: cmd.id,
            title: cmd.title,
            category: cmd.menu.map { "\($0.menu)" } ?? "Other",
            shortcutLabels: [],
            aliases: cmd.searchAliases,
            isEnabled: true
        )
    }
    let engine = CommandSearchEngine()
    let results = engine.search(items: items, query: "localsend")
    #expect(results.first?.id == "file.localSend")

    let keymap = Keymap.resolve(table: .standard, file: nil, presets: KeymapPreset.bundled).keymap
    let hidden: Set<CommandID> = ["file.localSend", "file.localSendOriginals"]
    let sections = CheatSheet.sections(table: .standard, keymap: keymap, mode: .grid, isIncluded: { !hidden.contains($0.id) })
    let visibleIDs = Set(sections.flatMap(\.entries).map(\.id))
    #expect(!visibleIDs.contains("file.localSend"))
    #expect(!visibleIDs.contains("file.localSendOriginals"))
    #expect(visibleIDs.contains("file.airDrop"))
}
