#if OXYS_DEV_HOOKS
import AppKit
import Canvas
import Commands
import Diagnostics
import Foundation
import Library

/// Automated marketing and documentation screenshot driver (`OXYS_BENCH=screenshots`, B-69).
/// Reuses the `D-01` `req-<n>.json` capture handshake and never runs in Release builds.
@MainActor
enum ScreenshotHarness {
    private static let environment = DevHooks.environment

    static func run(store: AppStore, model: SessionModel, rootURL: URL) async {
        guard let directoryPath = environment["OXYS_SCREENSHOT_DIR"], !directoryPath.isEmpty else {
            Perf.record("screenshots-no-dir", 1)
            return
        }
        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)
        let spec = loadSpec()

        NSApp.appearance = NSAppearance(named: .darkAqua)
        LoupeView.paintsOverlays = true

        let captureSession = await openSessions(store: store, primary: model, rootURL: rootURL, spec: spec)
        await waitForScanCompletion(store: store)
        if let window = captureSession.attachedWindow {
            sizeWindow(window)
        }
        applyStackConfiguration(to: captureSession, spec: spec)
        await settle(.milliseconds(400))

        var requestIndex = 0
        func shoot(_ image: String, window: NSWindow?) async -> Bool {
            guard let window else {
                Perf.record("screenshots-missing-window", 1)
                return false
            }
            HUD.shared.dismissImmediately()
            window.makeKeyAndOrderFront(nil)
            await DisplayTick.next()
            await DisplayTick.next()
            await settle(.milliseconds(350))

            let target = directory.appending(path: image)
            let request: [String: Any] = ["window": window.windowNumber, "image": image]
            let data = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
            try? data.write(to: directory.appending(path: "req-\(requestIndex).json"), options: .atomic)
            requestIndex += 1

            let began = ContinuousClock.now
            while !FileManager.default.fileExists(atPath: target.path), began.duration(to: .now) < .seconds(20) {
                try? await Task.sleep(for: .milliseconds(25))
            }
            let ok = FileManager.default.fileExists(atPath: target.path)
            if !ok { Perf.record("screenshots-capture-timeout", 1) }
            return ok
        }

        // 1. Grid
        await captureGrid(captureSession, spec: spec, shoot: shoot)

        // 2. Loupe
        await captureLoupe(captureSession, spec: spec, shoot: shoot)

        // 3. Inspect 1:1 (RAW + peaking + AF points + histogram)
        await captureInspect(captureSession, spec: spec, shoot: shoot)

        // 4. Compare 1:1 (RAW + active Candidate + EXIF diff)
        await captureCompare(captureSession, spec: spec, shoot: shoot)

        // 5. Similar Photos
        await captureSimilar(captureSession, spec: spec, shoot: shoot)

        // 6. Light Table
        await captureLightTable(store: store, session: captureSession, spec: spec, shoot: shoot)

        try? Data().write(to: directory.appending(path: "done"))
    }

    // MARK: - Spec & Window Sizing

    private static func loadSpec() -> ScreenshotSpec {
        guard let specPath = environment["OXYS_SCREENSHOT_SPEC"], !specPath.isEmpty else {
            return .empty
        }
        let url = URL(fileURLWithPath: specPath)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? ScreenshotSpec.decode(from: data) else {
            Perf.record("screenshots-spec-decode-failed", 1)
            return .empty
        }
        return decoded
    }

    private static func sizeWindow(_ window: NSWindow) {
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = ScreenshotWindowGeometry.fittingFrame(
            visibleX: Double(visible.origin.x),
            visibleY: Double(visible.origin.y),
            visibleWidth: Double(visible.size.width),
            visibleHeight: Double(visible.size.height)
        )
        window.setFrame(NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), display: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Multi-tab & Merged Session Setup

    private static func openSessions(
        store: AppStore,
        primary: SessionModel,
        rootURL: URL,
        spec: ScreenshotSpec
    ) async -> SessionModel {
        let resolvedTabs: [URL]
        if let explicitTabs = spec.tabs, !explicitTabs.isEmpty {
            let existing = explicitTabs.map { rootURL.appending(path: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            resolvedTabs = existing.isEmpty ? [rootURL] : existing
        } else {
            let hasDirect = await Task.detached(priority: .userInitiated) {
                FolderTreeScanner.hasDirectPhotos(in: rootURL)
            }.value
            if hasDirect {
                resolvedTabs = [rootURL]
            } else if let scan = try? await FolderTreeScanner.scan(root: rootURL) {
                let discovered = FolderTreeSelectorState().selectableURLs(in: scan.children)
                resolvedTabs = discovered.isEmpty ? [rootURL] : discovered
            } else {
                resolvedTabs = [rootURL]
            }
        }

        let mergedTargets: [URL]
        if let explicitMerged = spec.mergedTabs, !explicitMerged.isEmpty {
            mergedTargets = explicitMerged.map { rootURL.appending(path: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        } else {
            mergedTargets = resolvedTabs
        }

        guard resolvedTabs.count >= 2 else {
            primary.open(resolvedTabs[0])
            primary.commands.mode = .grid
            return primary
        }

        primary.open(resolvedTabs[0])
        primary.commands.mode = .grid
        if let window = primary.attachedWindow {
            sizeWindow(window)
            for tabURL in resolvedTabs.dropFirst() {
                store.openInNewTab(OpenTarget(folder: tabURL), relativeTo: window)
            }
            if mergedTargets.count >= 2 {
                store.openFoldersInNewTab(mergedTargets, relativeTo: window)
            }
        }

        let expectedCount = resolvedTabs.count + (mergedTargets.count >= 2 ? 1 : 0)
        let began = ContinuousClock.now
        while store.openSessions.count < expectedCount || store.openSessions.contains(where: { $0.attachedWindow == nil }),
              began.duration(to: .now) < .seconds(15) {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if let lastWindow = store.openSessions.last?.attachedWindow,
           lastWindow.tabGroup?.isTabBarVisible == false {
            lastWindow.toggleTabBar(nil)
            store.syncTabBarVisibility()
        }
        return store.openSessions.last ?? primary
    }

    private static func waitForScanCompletion(store: AppStore) async {
        let began = ContinuousClock.now
        while began.duration(to: .now) < .seconds(120) {
            let ready = store.openSessions.allSatisfy { session in
                let folder = session.folder
                let scanned = folder.sources.allSatisfy { $0.state != .idle && $0.state != .opening }
                return scanned && !folder.isReadingCaptureTimes && !folder.isReadingSidecars && !folder.isResolvingLivePhotos
            }
            if ready { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func applyStackConfiguration(to session: SessionModel, spec: ScreenshotSpec) {
        let folder = session.folder
        if let rule = ScreenshotShotSelector.parseStackRule(spec.stackRule) {
            folder.stackRule = rule
        }
        if let collapseAll = spec.collapseAllStacks {
            folder.burstExpansion.setAll(collapseAll ? .collapsed : .expanded)
        }
        if let collapsed = spec.collapsedStacks, !collapsed.isEmpty {
            let ids = ScreenshotShotSelector.matchingBurstIDs(
                identifiers: collapsed,
                in: folder.photos,
                members: folder.burstMembers
            )
            for id in ids { folder.burstExpansion.setCollapsed(id) }
        }
        if let expanded = spec.expandedStacks, !expanded.isEmpty {
            let ids = ScreenshotShotSelector.matchingBurstIDs(
                identifiers: expanded,
                in: folder.photos,
                members: folder.burstMembers
            )
            for id in ids { folder.burstExpansion.setExpanded(id) }
        }
        folder.normalizeForGridEntry()
    }

    // MARK: - Shot Drivers

    private static func captureGrid(
        _ session: SessionModel,
        spec: ScreenshotSpec,
        shoot: (String, NSWindow?) async -> Bool
    ) async {
        let folder = session.folder
        let gridSpec = spec.grid
        session.commands.mode = .grid
        session.setInspector(gridSpec?.showInspector ?? false)
        session.setFilterBar(gridSpec?.showFilterBar ?? false)
        if let showHeaders = gridSpec?.showFolderHeaders {
            session.setFolderHeaders(showHeaders)
        }
        if let step = gridSpec?.thumbnailStep {
            session.grid.setThumbnailStep(step)
        }
        if let photo = ScreenshotShotSelector.photo(named: gridSpec?.photo, in: folder.visible)
            ?? ScreenshotShotSelector.defaultGridPhoto(in: folder.visible) {
            folder.setCurrent(photo.url)
        }
        folder.normalizeForGridEntry()
        await waitUntil(timeout: .seconds(15)) { session.grid.areVisibleThumbnailsReady }
        _ = await shoot("grid.png", session.attachedWindow)
    }

    private static func captureLoupe(
        _ session: SessionModel,
        spec: ScreenshotSpec,
        shoot: (String, NSWindow?) async -> Bool
    ) async {
        let folder = session.folder
        let loupe = session.loupe
        let loupeSpec = spec.loupe
        guard let target = ScreenshotShotSelector.photo(named: loupeSpec?.photo, in: folder.visible)
            ?? ScreenshotShotSelector.defaultLoupePhoto(in: folder.visible) else { return }

        session.setInspector(loupeSpec?.showInspector ?? false)
        session.setFilterBar(false)
        session.setFilmStrip(loupeSpec?.showFilmStrip ?? true)
        let targetInfoLevel = parseInfoLevel(loupeSpec?.infoLevel, defaultLevel: .name)
        loupe.setInfoLevel(targetInfoLevel)
        if (loupeSpec?.showHistogram ?? false) != loupe.showHistogram {
            loupe.toggleHistogram()
        }
        session.commands.perform("zoom.fit")
        folder.setCurrent(target.url)
        session.commands.mode = .loupe

        await waitUntil(timeout: .seconds(15)) {
            loupe.shown?.url == target.url && !loupe.showingStandIn
        }
        if targetInfoLevel == .exif {
            await waitUntil(timeout: .seconds(5)) { loupe.isExifLoaded }
        }
        if session.filmStripVisible {
            await waitUntil(timeout: .seconds(10)) { session.filmStrip.areVisibleThumbnailsReady }
        }
        _ = await shoot("loupe.png", session.attachedWindow)
    }

    private static func captureInspect(
        _ session: SessionModel,
        spec: ScreenshotSpec,
        shoot: (String, NSWindow?) async -> Bool
    ) async {
        let folder = session.folder
        let loupe = session.loupe
        let inspectSpec = spec.inspect
        guard let target = ScreenshotShotSelector.photo(named: inspectSpec?.photo, in: folder.visible)
            ?? ScreenshotShotSelector.defaultInspectPhoto(in: folder.visible) else { return }

        session.setInspector(false)
        session.setFilterBar(false)
        session.setFilmStrip(inspectSpec?.showFilmStrip ?? false)
        let targetInfoLevel = parseInfoLevel(inspectSpec?.infoLevel, defaultLevel: .exif)
        loupe.setInfoLevel(targetInfoLevel)
        if (inspectSpec?.showHistogram ?? true) != loupe.showHistogram {
            loupe.toggleHistogram()
        }
        folder.setCurrent(target.url)
        session.commands.mode = .loupe

        await waitUntil(timeout: .seconds(15)) {
            loupe.shown?.url == target.url && !loupe.showingStandIn
        }
        if (inspectSpec?.developRaw ?? true), target.showsRaw, loupe.canDevelop, loupe.developState != .raw {
            session.commands.perform("zoom.raw")
            await waitUntil(timeout: .seconds(20)) { loupe.developState == .raw }
        }
        if inspectSpec?.zoomActual ?? true {
            session.commands.perform("zoom.actual")
            await waitUntil(timeout: .seconds(15)) {
                (loupe.zoomInfo?.isActualSize ?? false) && !loupe.showingScreenSize
            }
        }
        if (inspectSpec?.focusPeaking ?? true), !loupe.peakingOn {
            session.commands.perform("overlay.peaking")
            await waitUntil(timeout: .seconds(5)) { loupe.canvas?.peaking != nil }
        }
        if (inspectSpec?.focusPoints ?? true), !loupe.focusPointsOn {
            session.commands.perform("overlay.focusPoints")
        }
        await waitUntil(timeout: .seconds(5)) { loupe.isExifLoaded && loupe.histogram != nil }
        if let pan = inspectSpec?.pan, let canvas = loupe.canvas {
            canvas.pan(byPoints: CGPoint(x: pan.x, y: pan.y))
        }
        _ = await shoot("inspect-1to1.png", session.attachedWindow)

        if loupe.peakingOn { session.commands.perform("overlay.peaking") }
        if loupe.focusPointsOn { session.commands.perform("overlay.focusPoints") }
        session.commands.perform("zoom.fit")
    }

    private static func captureCompare(
        _ session: SessionModel,
        spec: ScreenshotSpec,
        shoot: (String, NSWindow?) async -> Bool
    ) async {
        let folder = session.folder
        let compare = session.compare
        let loupe = session.loupe
        let compareSpec = spec.compare

        let pair: (select: Photo, candidate: Photo)?
        if let selectPhoto = ScreenshotShotSelector.photo(named: compareSpec?.select, in: folder.visible),
           let candidatePhoto = ScreenshotShotSelector.photo(named: compareSpec?.candidate, in: folder.visible),
           selectPhoto.url != candidatePhoto.url {
            pair = (select: selectPhoto, candidate: candidatePhoto)
        } else {
            pair = ScreenshotShotSelector.defaultComparePair(in: folder.visible, members: folder.burstMembers)
        }
        guard let pair else { return }

        session.commands.perform("view.grid")
        await settle(.milliseconds(200))
        let collapsed = folder.collapsedBurstIDs(for: [pair.select.url, pair.candidate.url])
        if !collapsed.isEmpty {
            folder.expandBursts(collapsed)
            await settle(.milliseconds(100))
        }
        folder.selectNone()
        folder.click(pair.select.url, mode: .replace)
        folder.click(pair.candidate.url, mode: .toggle)
        session.commands.perform("compare.enter")

        await waitUntil(timeout: .seconds(15)) {
            compare.select.shown?.url == pair.select.url && compare.candidate.shown?.url == pair.candidate.url
        }
        if compare.pair?.active != .candidate {
            compare.switchSide()
        }
        loupe.setInfoLevel(parseInfoLevel(compareSpec?.infoLevel, defaultLevel: .exif))
        if compareSpec?.zoomActual ?? true {
            session.commands.perform("zoom.actual")
            await waitUntil(timeout: .seconds(15)) {
                (compare.select.zoomInfo?.isActualSize ?? false) && (compare.candidate.zoomInfo?.isActualSize ?? false)
            }
        }
        if compareSpec?.developRaw ?? true {
            await waitUntil(timeout: .seconds(20)) {
                (!compare.select.isRaw || compare.select.developState == .raw)
                    && (!compare.candidate.isRaw || compare.candidate.developState == .raw)
            }
        }
        await waitUntil(timeout: .seconds(5)) {
            compare.select.exifLoaded && compare.candidate.exifLoaded
        }
        if (compareSpec?.unlink ?? false), compare.linked {
            compare.toggleLink()
        }
        if let selectPan = compareSpec?.selectPan, let canvas = compare.select.canvas {
            canvas.pan(byPoints: CGPoint(x: selectPan.x, y: selectPan.y))
        }
        if let candidatePan = compareSpec?.candidatePan, let canvas = compare.candidate.canvas {
            canvas.pan(byPoints: CGPoint(x: candidatePan.x, y: candidatePan.y))
        }
        _ = await shoot("compare-1to1.png", session.attachedWindow)

        session.commands.perform("view.grid")
        await settle(.milliseconds(200))
    }

    private static func captureSimilar(
        _ session: SessionModel,
        spec: ScreenshotSpec,
        shoot: (String, NSWindow?) async -> Bool
    ) async {
        let similarity = session.similarity
        let similarSpec = spec.similar
        session.commands.mode = .grid
        session.setInspector(false)
        session.setFilterBar(false)
        if let step = similarSpec?.thumbnailStep {
            session.grid.setThumbnailStep(step)
        }
        if let threshold = similarSpec?.threshold {
            similarity.setThreshold(SimilarityThreshold(Float(threshold)))
        }
        if let rawMode = similarSpec?.matchMode?.lowercased() {
            similarity.setMatchMode(rawMode == "nearby" ? .defaultNearby : .anywhere)
        }
        if let hideResolved = similarSpec?.hideResolved {
            similarity.setHideResolved(hideResolved)
        }

        similarity.start()
        await waitUntil(timeout: .seconds(60)) {
            !similarity.isIndexing && similarity.isShowingResults
        }
        await waitUntil(timeout: .seconds(15)) { session.grid.areVisibleThumbnailsReady }
        _ = await shoot("similar-photos.png", session.attachedWindow)

        similarity.exit()
        await settle(.milliseconds(200))
    }

    private static func captureLightTable(
        store: AppStore,
        session: SessionModel,
        spec: ScreenshotSpec,
        shoot: (String, NSWindow?) async -> Bool
    ) async {
        let lightTable = store.lightTable
        let ltSpec = spec.lightTable
        let selectedPhotos: [Photo]
        if let explicitNames = ltSpec?.photos, !explicitNames.isEmpty {
            let matched = explicitNames.compactMap { ScreenshotShotSelector.photo(named: $0, in: session.folder.photos) }
            selectedPhotos = matched.isEmpty
                ? ScreenshotShotSelector.defaultLightTablePhotos(in: session.folder.photos)
                : matched
        } else {
            selectedPhotos = ScreenshotShotSelector.defaultLightTablePhotos(in: session.folder.photos)
        }

        lightTable.replaceItems(with: selectedPhotos)
        lightTable.setColumns(parseLightTableColumns(ltSpec?.columns))
        store.showLightTableWindow()

        await waitUntil(timeout: .seconds(10)) { lightTable.attachedWindow != nil }
        if let ltWindow = lightTable.attachedWindow {
            sizeWindow(ltWindow)
        }
        await waitUntil(timeout: .seconds(15)) { lightTable.areThumbnailsIdle }
        _ = await shoot("light-table.png", lightTable.attachedWindow)
    }

    // MARK: - Helpers

    private static func parseInfoLevel(_ raw: String?, defaultLevel: InfoLevel) -> InfoLevel {
        switch raw?.lowercased() {
        case "off": .off
        case "name": .name
        case "exif": .exif
        default: defaultLevel
        }
    }

    private static func parseLightTableColumns(_ raw: String?) -> LightTableColumns {
        switch raw?.lowercased() {
        case "1", "one": .one
        case "2", "two": .two
        case "3", "three": .three
        case "auto": .auto
        default: .three
        }
    }

    private static func waitUntil(timeout: Duration, predicate: @MainActor () -> Bool) async {
        let began = ContinuousClock.now
        while !predicate(), began.duration(to: .now) < timeout {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func settle(_ duration: Duration) async {
        try? await Task.sleep(for: duration)
    }
}
#endif
