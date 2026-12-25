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
