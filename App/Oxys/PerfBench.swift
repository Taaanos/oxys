#if OXYS_DEV_HOOKS
import AppKit
import Canvas
import Commands
import Darwin
import Diagnostics
import Imaging
import Library
import Metadata

/// M-26 measurement driver. With `OXYS_BENCH=<scenario>` and `OXYS_OPEN=<folder>` set, the app opens the
/// folder, runs one scenario through the same commands the keys call, writes its numbers with `Perf.record`
/// (set `OXYS_PERF_LOG=<file>`; read it with `PerfTool log`) and quits. Does nothing otherwise.
///
/// Scenarios: `open` (folder open to first image), `nav-prefetched`, `nav-cold`, `nav-held` (30 steps a second),
/// `scrub` (1,000 frames, memory), `cull`, `zoom`, `develop`, `develop-always` (⇧R then browsing, V-03), `develop-cancel` (V-02),
/// `compare` (V-08: checks the pair rules, then steps both sides), `compare-link` (V-09: linked zoom and pan, overlays and `R` on both panes),
/// `compare-view` (Compare stays up for 40 s, for a screenshot), `overlays`, `peaking` (V-06: F on and off, then browsing with it on),
/// `peaking-still` (the overlay on one photo), `peaking-view` (stays up for 40 s; `OXYS_BENCH_ZOOM=1` goes to 1:1 first),
/// `clipping` and `clipping-still` (the same for H and S, V-07), `grid` (scroll 10,000 files), `grid-nav` (B-51: rapid Grid arrow bursts across default, filtered, Inspector, and collapsed-stack states), `idle`,
/// `load-memory` (P-02: the working memory of one frame load), `zoom-from-screen` (P-03: 1:1 over a screen-size frame),
/// `contrast` (D-01: every label on the test frames, captured by `scripts/contrast.sh`; see `ContrastProbe`).
/// `scripts/perf-gate.sh` (P-01) runs the ones in `scripts/perf-targets.tsv` against the PRD limits.
/// `OXYS_BENCH_DELAY_MS=<n>` makes every frame load wait n ms first, as slow media would (see `FrameLoader`).
@MainActor
enum PerfBench {
    private static let environment = DevHooks.environment
    static var scenario: String? { environment["OXYS_BENCH"] }

    static func start(store: AppStore, session: SessionModel, folder url: URL) {
        guard let scenario else { return }
        Task { @MainActor in
            await run(scenario, store: store, model: session, url: url)
            Perf.record("done", 1)
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.terminate(nil)
        }
    }

    private static func run(_ scenario: String, store: AppStore, model: SessionModel, url: URL) async {
        if scenario == "screenshots" {
            await ScreenshotHarness.run(store: store, model: model, rootURL: url)
            return
        }
        let folder = model.folder, loupe = model.loupe, commands = model.commands
        // The monitor's own timers would show up as idle CPU, so the idle run goes without it.
        let monitor = Monitor()
        if scenario != "idle" { monitor.start() }
        defer { if scenario != "idle" { monitor.finish() } }

        let staysInGrid = scenario == "grid" || scenario == "grid-nav" || scenario == "similarity"
        let opened = ContinuousClock.now
        if staysInGrid {
            let targets = await discoverGridNavFolders(root: url)
            if targets.count >= 2 {
                model.openMerged(targets)
            } else {
                model.open(targets[0])
                commands.mode = .grid
            }
            while opened.duration(to: .now) < .seconds(120) {
                let allScanned = folder.sources.allSatisfy { $0.state != .idle && $0.state != .opening }
                if allScanned && !folder.isReadingCaptureTimes && !folder.isReadingSidecars && !folder.isResolvingLivePhotos {
                    break
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            Perf.record("folder-count", Double(folder.folders.count))
            Perf.record("folder-photos", Double(folder.photos.count))
            await settle(.seconds(2))
        } else {
            model.open(url)   // always lands in Grid, as for a user
            if !staysInGrid { commands.mode = .loupe }
            // Folder open to first image: the first preview on the canvas (Loupe) or a settled Grid.
            if !staysInGrid {
                while loupe.shown == nil, opened.duration(to: .now) < .seconds(30) { try? await Task.sleep(for: .milliseconds(1)) }
                Perf.record("folder-open-to-first-image", ms(opened.duration(to: .now)))
            }
            while folder.isReadingCaptureTimes || folder.isReadingSidecars { try? await Task.sleep(for: .milliseconds(20)) }
            Perf.record("folder-photos", Double(folder.photos.count))
            await settle(.seconds(2))
            if !staysInGrid { commands.perform("nav.first"); await settle(.seconds(1)) }
        }

        switch scenario {
        case "open": break
        case "nav-prefetched":
            // One step every 300 ms leaves the prefetch time to fill the next frames.
            for _ in 0..<200 { commands.perform("nav.next"); await settle(.milliseconds(300)) }
        case "nav-cold":
            // The cache is emptied before each jump to a far photo, so no frame and no prefetch is ready.
            for i in 0..<60 {
                loupe.reset()
                store.imageCache.clearAll()
                await settle(.milliseconds(300))
                commands.perform(i % 2 == 0 ? "nav.last" : "nav.first")
                await settle(.milliseconds(700))
            }
        case "nav-held":
            await held(commands, steps: 400, every: .milliseconds(33))
        case "scrub":
            // 1,000 frames in a row, fast enough to stay ahead of the loads, slow enough to load most of them.
            await held(commands, steps: 1000, every: .milliseconds(100))
            // P-04: 2 s after the last key the footprint must be down to what the caches hold plus the fixed part.
            await settle(.seconds(2))
            let cached = Double(await loupe.pipeline.cachedBytes + loupe.rawCache.totalCost) / 1_048_576
            Perf.record("cache-after-scrub-mb", cached)
            Perf.record("footprint-excess-after-scrub-mb", max(0, footprintMB() - cached))
            await recordCacheMemory(store)
        case "cull":
            let ids = ["cull.rate.1", "cull.rate.2", "cull.rate.3", "cull.rate.4", "cull.rate.5", "cull.reject", "cull.label.red"]
            for i in 0..<300 {
                commands.perform(CommandID(rawValue: ids[i % ids.count]))
                await settle(.milliseconds(60))
                commands.perform("nav.next")
                await settle(.milliseconds(120))
            }
        case "compare":
            await compareWalk(model)
        case "compare-link":
            await compareLinkWalk(model)
        case "contrast":
            await ContrastProbe.run(model)
        case "compare-view":
            // Compare stays up for 40 s so a screenshot can look at it.
            commands.perform("compare.enter"); await settle(.seconds(1))
            commands.perform("cull.rate.3"); await settle(.seconds(40))
        case "zoom":
            for _ in 0..<60 {
                commands.perform("zoom.actual"); await settle(.milliseconds(500))
                commands.perform("zoom.fit"); await settle(.milliseconds(500))
                commands.perform("nav.next"); await settle(.milliseconds(300))
            }
        case "zoom-from-screen":
            // P-03: a cold photo, then 1:1 while only its screen-size frame is up. The badge must say so at once, and
            // the full-size frame must replace the frame in place. `full-after-zoom-ms` is the zoom command to the
            // full frame; `screen-frame-at-zoom` and `badge-warns-at-zoom` count the runs where the zoom found the
            // screen-size frame up and the badge warning.
            for i in 0..<20 {
                loupe.reset(); await settle(.milliseconds(300))
                commands.perform(i % 2 == 0 ? "nav.last" : "nav.first")
                let waiting = ContinuousClock.now
                while !loupe.showingScreenSize, waiting.duration(to: .now) < .seconds(3) { await settle(.milliseconds(1)) }
                let screenUp = loupe.showingScreenSize
                Perf.record("screen-frame-at-zoom", screenUp ? 1 : 0)
                let began = ContinuousClock.now
                commands.perform("zoom.actual")
                await settle(.milliseconds(30))
                Perf.record("badge-warns-at-zoom", loupe.truthBadge?.text == "Loading full size" ? 1 : 0)
                while loupe.showingScreenSize, began.duration(to: .now) < .seconds(3) { await settle(.milliseconds(1)) }
                Perf.record("full-after-zoom-ms", ms(began.duration(to: .now)))
                await settle(.milliseconds(400))
                commands.perform("zoom.fit"); await settle(.milliseconds(300))
            }
        case "develop":
            // R, wait for the RAW on screen, R back, next photo. `raw-ready` is press to developed frame (V-02).
            for _ in 0..<20 {
                await nextRaw(model)
                let began = ContinuousClock.now
                commands.perform("zoom.raw")
                while loupe.developState != .raw, began.duration(to: .now) < .seconds(15) { try? await Task.sleep(for: .milliseconds(1)) }
                if loupe.developState != .raw { Perf.record("raw-timeout", 1) }
                Perf.record("raw-ready", ms(began.duration(to: .now))) // a timeout counts as the full wait, so the gate fails on it (P-10)
                await settle(.milliseconds(300))
                commands.perform("zoom.raw"); await settle(.milliseconds(200))
                commands.perform("nav.next"); await settle(.milliseconds(500))
            }
        case "develop-always":
            // ⇧R, then key-repeat browsing (the previews must keep up while neighbors develop), then steps with a
            // pause: the neighbor ahead should be developed, so `raw-ready` after a step is short (V-03).
            commands.perform("zoom.rawAlways"); await settle(.milliseconds(500))
            await held(commands, steps: 300, every: .milliseconds(33))
            await settle(.seconds(3))
            await recordCacheMemory(store)
            Perf.record("footprint-after-held-mb", footprintMB())
            for _ in 0..<20 {
                let began = ContinuousClock.now
                commands.perform("nav.next")
                // A TIFF scan never develops, and the bench folders mix them in: wait only for a RAW (P-10).
                guard model.folder.currentPhoto?.showsRaw == true else { await settle(.milliseconds(500)); continue }
                while loupe.developState != .raw, began.duration(to: .now) < .seconds(15) { try? await Task.sleep(for: .milliseconds(1)) }
                if loupe.developState != .raw { Perf.record("raw-timeout", 1) }
                Perf.record("raw-ready", ms(began.duration(to: .now))) // a timeout counts as the full wait, so the gate fails on it (P-10)
                await settle(.seconds(2))
            }
        case "develop-cancel":
            // R and then on to the next photo before the decode ends: `raw-wasted` must not appear in the log.
            for _ in 0..<30 {
                await nextRaw(model)
                commands.perform("zoom.raw"); await settle(.milliseconds(Int(environment["OXYS_BENCH_CANCEL_MS"] ?? "") ?? 30))
                commands.perform("nav.next"); await settle(.milliseconds(1000))
            }
        case "overlays":
            for _ in 0..<60 {
                for id in ["info.histogram", "info.cycle"] {
                    let began = ContinuousClock.now
                    commands.perform(CommandID(rawValue: id))
                    await DisplayTick.next()
                    Perf.record(id, ms(began.duration(to: .now)))
                    await settle(.milliseconds(250))
                }
            }
        case "clipping":
            // H and S on and off (`clipping-on` is the command to the next display frame; the first one runs the
            // analysis), then browsing with both overlays on.
            for _ in 0..<40 {
                for id in ["clipping-on", "clipping-off"] {
                    let began = ContinuousClock.now
                    commands.perform("overlay.highlights")
                    await DisplayTick.next()
                    Perf.record(id, ms(began.duration(to: .now)))
                    await settle(.milliseconds(250))
                }
                commands.perform("nav.next"); await settle(.milliseconds(300))
            }
            commands.perform("overlay.highlights"); commands.perform("overlay.shadows"); await settle(.milliseconds(300))
            await held(commands, steps: 300, every: .milliseconds(33))
            commands.perform("overlay.highlights"); commands.perform("overlay.shadows")
        case "clipping-still":
            // The overlay on and off on one photo: the cost of the analysis and the draw alone.
            for _ in 0..<100 {
                for id in ["clipping-on", "clipping-off"] {
                    let began = ContinuousClock.now
                    commands.perform("overlay.highlights")
                    await DisplayTick.next()
                    Perf.record(id, ms(began.duration(to: .now)))
                    await settle(.milliseconds(150))
                }
            }
        case "peaking-view":
            // The overlay stays on for 40 s so a screenshot can look at it. `OXYS_BENCH_ZOOM=1` goes to 1:1 first.
            if environment["OXYS_BENCH_ZOOM"] == "1" { commands.perform("zoom.actual"); await settle(.milliseconds(500)) }
            commands.perform("overlay.peaking")
            await settle(.seconds(40))
        case "peaking-still":
            // The overlay on and off on one photo: the cost of the analysis and the draw, with no other work going on.
            for _ in 0..<100 {
                for id in ["peaking-on", "peaking-off"] {
                    let began = ContinuousClock.now
                    commands.perform("overlay.peaking")
                    await DisplayTick.next()
                    Perf.record(id, ms(began.duration(to: .now)))
                    await settle(.milliseconds(150))
                }
            }
        case "peaking":
            // F on and off (`peaking-on` is the command to the next display frame, the first one runs the analysis),
            // then browsing with the overlay on: each frame carries its own analysis, so key-to-frame shows its cost.
            for _ in 0..<40 {
                for id in ["peaking-on", "peaking-off"] {
                    let began = ContinuousClock.now
                    commands.perform("overlay.peaking")
                    await DisplayTick.next()
                    Perf.record(id, ms(began.duration(to: .now)))
                    await settle(.milliseconds(250))
                }
                commands.perform("nav.next"); await settle(.milliseconds(300))
            }
            commands.perform("overlay.peaking"); await settle(.milliseconds(300))
            await held(commands, steps: 300, every: .milliseconds(33))
            commands.perform("overlay.peaking")
        case "grid":
            await scrollGrid(store, model)
        case "grid-nav":
            await gridNav(store, model)
        case "similarity":
            await similarityBench(store, model)
        case "load-memory":
            await loadMemory(model)
        case "idle":
            // P-09: the window starts once the pipeline reports idle and has stayed so for a second. Nothing happens
            // for 30 s; the process's CPU time over that span is the idle cost.
            let waited = ContinuousClock.now
            var quiet = 0
            while quiet < 10, waited.duration(to: .now) < .seconds(60) {
                quiet = await loupe.isPipelineIdle ? quiet + 1 : 0
                try? await Task.sleep(for: .milliseconds(100))
            }
            Perf.record("idle-wait-ms", ms(waited.duration(to: .now)))
            let before = cpuSeconds(), began = ContinuousClock.now
            await settle(.seconds(30))
            let wall = seconds(began.duration(to: .now))
            Perf.record("idle-cpu-ms-loupe", (cpuSeconds() - before) * 1000)
            Perf.record("idle-cpu-percent-loupe", (cpuSeconds() - before) / wall * 100)
            commands.mode = .grid
            await settle(.seconds(3))
            let beforeGrid = cpuSeconds(), gridBegan = ContinuousClock.now
            await settle(.seconds(30))
            Perf.record("idle-cpu-ms-grid", (cpuSeconds() - beforeGrid) * 1000)
            Perf.record("idle-cpu-percent-grid", (cpuSeconds() - beforeGrid) / seconds(gridBegan.duration(to: .now)) * 100)
        default:
            Perf.record("unknown-scenario", 1)
        }
        await settle(.seconds(1))
    }

    // MARK: drivers

    /// V-08: the keys of Compare through the commands they call. First a walk with checks (`check-<name>` is 1 when it
    /// held, 0 when not), then 100 rounds of stepping both sides, swapping and advancing, so key-to-frame covers both panes.
    private static func compareWalk(_ model: SessionModel) async {
        let folder = model.folder, commands = model.commands, compare = model.compare
        let urls = folder.visible.map(\.url)
        guard urls.count >= 8 else { Perf.record("check-folder-too-small", 0); return }
        func check(_ name: String, _ ok: Bool) { Perf.record("check-\(name)", ok ? 1 : 0) }
        func pair() -> (ComparePairSnapshot) {
            guard let p = compare.pair else { return ComparePairSnapshot(select: nil, candidate: nil, active: nil) }
            return ComparePairSnapshot(select: p.select, candidate: p.candidate, active: p.active)
        }
        let first = urls[0]
        folder.setCurrent(first)
        await settle(.milliseconds(500))
        commands.perform("compare.enter"); await settle(.seconds(1))
        check("enter-from-loupe", commands.mode == .compare && pair().select == urls[0] && pair().candidate == urls[1] && pair().active == .candidate)
        commands.perform("nav.next"); await settle(.milliseconds(500))
        check("step-candidate", pair().candidate == urls[2] && pair().select == urls[0])
        commands.perform("compare.switchSide")
        check("switch-side", pair().active == .select && folder.currentURL == urls[0])
        commands.perform("nav.next"); await settle(.milliseconds(500))
        commands.perform("nav.next"); await settle(.milliseconds(500))
        check("step-skips-other-side", pair().select == urls[3] && pair().candidate == urls[2])
        commands.perform("compare.swap"); await settle(.milliseconds(500))
        check("swap", pair().select == urls[2] && pair().candidate == urls[3] && pair().active == .select)
        commands.perform("cull.rate.3"); await settle(.milliseconds(300))
        check("rate-active-side", folder.decision(for: urls[2])?.stars == 3 && folder.decision(for: urls[3])?.stars == 0)
        commands.perform("cull.reject", phase: .performAdvancing); await settle(.milliseconds(500))
        check("reject-advances-side", folder.decision(for: urls[2])?.isReject == true && pair().select == urls[4] && pair().candidate == urls[3])
        commands.perform("compare.advance"); await settle(.milliseconds(500))
        check("advance", pair().select == urls[3] && pair().candidate == urls[4] && pair().active == .candidate)
        commands.perform("view.loupe"); await settle(.milliseconds(500))
        check("to-loupe-on-active", commands.mode == .loupe && folder.currentURL == urls[4])
        commands.perform("compare.enter"); await settle(.milliseconds(500))
        commands.perform("view.grid"); await settle(.milliseconds(300))
        check("to-grid", commands.mode == .grid)
        // Two selected photos compare those two (Grid).
        folder.selectNone(); folder.click(urls[6], mode: .replace); folder.click(urls[7], mode: .toggle)
        commands.perform("compare.enter"); await settle(.milliseconds(500))
        check("enter-from-selection", pair().select == urls[6] && pair().candidate == urls[7] && pair().active == .candidate)
        for _ in 0..<100 {
            for id in ["nav.next", "compare.switchSide", "nav.next", "compare.swap", "compare.advance", "nav.previous", "compare.switchSide"] {
                commands.perform(CommandID(rawValue: id)); await settle(.milliseconds(250))
            }
        }
        commands.perform("view.grid")
    }

    /// V-09: linked zoom and pan, the overlays and `R` on both panes, through the commands the keys call. Each
    /// `check-<name>` is 1 when it held, 0 when not.
    private static func compareLinkWalk(_ model: SessionModel) async {
        let folder = model.folder, commands = model.commands, compare = model.compare
        let urls = folder.visible.map(\.url)
        guard urls.count >= 4 else { Perf.record("check-folder-too-small", 0); return }
        func check(_ name: String, _ ok: Bool) { Perf.record("check-\(name)", ok ? 1 : 0) }
        func state(_ pane: ComparePane) -> ViewState? { pane.canvas?.viewState }
        func same(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-4 && abs(a.y - b.y) < 1e-4 }
        func moved(_ a: CGPoint, _ b: CGPoint) -> Bool { !same(a, b) }
        let select = compare.select, candidate = compare.candidate
        folder.setCurrent(urls[0])
        await settle(.milliseconds(500))
        commands.perform("compare.enter"); await settle(.seconds(1.5))
        check("linked-at-start", compare.linked)
        // Z: both sides at 1:1, at the same relative point.
        commands.perform("zoom.toggle"); await settle(.milliseconds(500))
        let a = state(select), b = state(candidate)
        check("z-both-actual-size", a?.level == .actual && b?.level == .actual)
        check("z-same-relative-point", a != nil && b != nil && same(a!.center, b!.center))
        // Linked, a pan moves both by the same amount.
        commands.perform("pan.right"); await settle(.milliseconds(300))
        let a2 = state(select), b2 = state(candidate)
        check("linked-pan-moves-both", a2 != nil && b2 != nil && moved(a!.center, a2!.center) && same(a2!.center, b2!.center))
        // Linked, a zoom step moves both.
        commands.perform("zoom.in"); await settle(.milliseconds(300))
        check("linked-zoom-step", state(select)?.level == state(candidate)?.level && state(select)?.level != a2?.level)
        commands.perform("zoom.actual"); await settle(.milliseconds(300))
        // Unlinked, each side pans on its own (the active side is the candidate).
        commands.perform("zoom.link"); await settle(.milliseconds(200))
        check("unlinked", !compare.linked)
        let before = (state(select), state(candidate))
        commands.perform("pan.down"); await settle(.milliseconds(300))
        let after = (state(select), state(candidate))
        check("unlinked-pans-alone", before.1 != nil && after.1 != nil && moved(before.1!.center, after.1!.center)
              && before.0?.center == after.0?.center)
        // Relinking keeps the offset the separate panning left.
        commands.perform("zoom.link"); await settle(.milliseconds(200))
        let offset = (state(candidate)!.center.x - state(select)!.center.x, state(candidate)!.center.y - state(select)!.center.y)
        check("relink-keeps-offset", offset.0 == 0 ? offset.1 != 0 : true)
        commands.perform("pan.left"); await settle(.milliseconds(300))
        let end = (state(candidate)!.center.x - state(select)!.center.x, state(candidate)!.center.y - state(select)!.center.y)
        check("relinked-pan-keeps-offset", abs(end.0 - offset.0) < 1e-4 && abs(end.1 - offset.1) < 1e-4)
        // The other side leads just as well.
        commands.perform("compare.switchSide")
        let preSwitch = (state(select), state(candidate))
        commands.perform("pan.up"); await settle(.milliseconds(300))
        check("select-leads", preSwitch.0 != nil && preSwitch.1 != nil
              && moved(preSwitch.0!.center, state(select)!.center) && moved(preSwitch.1!.center, state(candidate)!.center))
        // Overlays reach both panes.
        commands.perform("overlay.peaking"); await settle(.milliseconds(800))
        check("peaking-on-both", select.canvas?.peaking != nil && candidate.canvas?.peaking != nil)
        commands.perform("overlay.peaking"); await settle(.milliseconds(300))
        check("peaking-off-both", select.canvas?.peaking == nil && candidate.canvas?.peaking == nil)
        commands.perform("overlay.highlights"); commands.perform("overlay.shadows"); await settle(.milliseconds(800))
        check("clipping-on-both", select.canvas?.clipping != nil && candidate.canvas?.clipping != nil
              && select.clippingStats != nil && candidate.clippingStats != nil)
        commands.perform("overlay.highlights"); commands.perform("overlay.shadows"); await settle(.milliseconds(300))
        check("clipping-off-both", select.canvas?.clipping == nil && candidate.canvas?.clipping == nil)
        // R develops both RAW panes, and back.
        let raws = [select, candidate].filter(\.isRaw)
        if !raws.isEmpty {
            let began = ContinuousClock.now
            commands.perform("zoom.raw")
            for _ in 0..<100 where raws.contains(where: { $0.developState != .raw }) { await settle(.milliseconds(100)) }
            Perf.record("raw-both-ready-ms", ms(began.duration(to: .now)))
            for pane in raws { Perf.record("raw-state-\(pane.side.title.lowercased())-\(pane.developState)", 1) }
            check("r-develops-both", raws.allSatisfy { $0.developState == .raw })
            commands.perform("zoom.raw"); await settle(.milliseconds(500))
            check("r-back-to-previews", raws.allSatisfy { $0.developState == .preview })
        }
        // The EXIF line marks differences against the other photo.
        let fields = select.exif?.compareFields(against: candidate.exif) ?? []
        check("exif-line-has-values", !fields.isEmpty)
        // Stepping a side keeps the zoom and the spot (sticky), and the link follows the new photo.
        for _ in 0..<100 {
            for id in ["nav.next", "pan.right", "compare.switchSide", "nav.next", "pan.left", "zoom.fit", "zoom.actual", "compare.switchSide"] {
                commands.perform(CommandID(rawValue: id)); await settle(.milliseconds(250))
            }
        }
        commands.perform("view.grid")
    }

    private struct ComparePairSnapshot {
        let select: URL?
        let candidate: URL?
        let active: ComparePair.Side?
    }

    /// Goes to a RAW 37 places on (the list wraps), so that 20 calls meet different files (P-10). The bench folders mix in
    /// TIFF scans, and once the capture times have sorted the list the clones of one file sit together, in runs of
    /// hundreds: stepping one by one would meet one file, or no RAW at all. 37 shares no factor with the folder sizes.
    private static func nextRaw(_ model: SessionModel) async {
        let photos = model.folder.visible
        let target = ((model.folder.currentIndex ?? -1) + 37) % max(1, photos.count)
        guard let index = (photos.indices.filter { $0 >= target } + photos.indices.filter { $0 < target }).first(where: { photos[$0].showsRaw }) else { return }
        model.folder.setCurrent(index: index)
        for _ in 0..<500 where model.loupe.shown?.url != model.folder.currentURL { await settle(.milliseconds(10)) }
        await settle(.milliseconds(400))
    }

    private static func held(_ commands: CommandCenter, steps: Int, every interval: Duration) async {
        let clock = ContinuousClock()
        var next = clock.now
        for _ in 0..<steps {
            commands.perform("nav.next")
            next += interval
            try? await clock.sleep(until: next)
        }
    }

    /// Discovers media-bearing subfolders when `root` is a parent directory, otherwise returns `[root]`.
    private static func discoverGridNavFolders(root: URL) async -> [URL] {
        let hasDirect = await Task.detached(priority: .userInitiated) {
            FolderTreeScanner.hasDirectPhotos(in: root)
        }.value
        if hasDirect { return [root] }
        guard let scan = try? await FolderTreeScanner.scan(root: root) else { return [root] }
        let discovered = FolderTreeSelectorState().selectableURLs(in: scan.children)
        return discovered.isEmpty ? [root] : discovered
    }

    /// B-62: measures 3,000-photo warm cache lookup + tiled matrix + cluster re-build, slider re-cluster,
    /// and in-place Grid cull latency inside a synthetic SimilaritySnapshot without touching the user's cache.
    private static func similarityBench(_ store: AppStore, _ model: SessionModel) async {
        let folder = model.folder, commands = model.commands
        let sample = Array(folder.photos.prefix(3000))
        guard sample.count >= 2 else {
            Perf.record("similarity-folder-too-small", 1)
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oxys-similarity-bench-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            folder.setSimilarityGroups(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let tempCache = FeaturePrintCache(directory: tempDir)
        let visionRevision = VisionFeatureExtractor().visionRevision
        let dimension = 768
        let clusterCount = min(250, sample.count / 4)
        let clusterSize = 4

        var seed: UInt64 = 0xB620_2026_1219_0001
        func nextRandom() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        func nextUnitFloat() -> Float {
            Float(Double(nextRandom() >> 11) * (1.0 / 9_007_199_254_740_992.0)) * 2.0 - 1.0
        }
        func makeUnitVector() -> [Float] {
            var values = [Float](repeating: 0, count: dimension)
            var sumSq: Float = 0
            for i in 0..<dimension {
                let v = nextUnitFloat()
                values[i] = v
                sumSq += v * v
            }
            let inv = 1.0 / max(sqrt(sumSq), 1e-6)
            for i in 0..<dimension { values[i] *= inv }
            return values
        }

        var keys: [FeaturePrintKey] = []
        var itemsToStore: [(key: FeaturePrintKey, vector: FeatureVector)] = []
        keys.reserveCapacity(sample.count)
        itemsToStore.reserveCapacity(sample.count)

        var currentBase = [Float]()
        for idx in 0..<sample.count {
            let photo = sample[idx]
            let frameKey = FrameLoader.key(for: photo)
            let featureKey = FeaturePrintKey(
                url: frameKey.url,
                fileSize: frameKey.fileSize,
                modified: frameKey.modified,
                visionRevision: visionRevision
            )
            keys.append(featureKey)

            let raw: [Float]
            if idx < clusterCount * clusterSize {
                if idx % clusterSize == 0 {
                    currentBase = makeUnitVector()
                    raw = currentBase
                } else {
                    var perturbed = [Float](repeating: 0, count: dimension)
                    for d in 0..<dimension {
                        perturbed[d] = currentBase[d] + nextUnitFloat() * 0.015
                    }
                    raw = perturbed
                }
            } else {
                raw = makeUnitVector()
            }
            if let vector = FeatureVector(normalizing: raw) {
                itemsToStore.append((key: featureKey, vector: vector))
            }
        }
        tempCache.store(itemsToStore)
        let prepared = SimilarityClustering.prepareInputs(from: sample)
        Perf.record("similarity-sample-count", Double(sample.count))

        func waitForGridUpdate(_ perform: () -> Void) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                var resumed = false
                let finish: @MainActor () -> Void = {
                    guard !resumed else { return }
                    resumed = true
                    model.grid.onFolderChanged = nil
                    continuation.resume()
                }
                model.grid.onFolderChanged = finish
                perform()
                if !resumed {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1))
                        finish()
                    }
                }
            }
        }

        // 1. Warm 3,000-photo re-cluster (cache lookup + tiled BLAS + clustering + Grid update).
        var latestSnapshot: SimilaritySnapshot?
        for _ in 0..<5 {
            folder.setSimilarityGroups(nil)
            await settle(.milliseconds(50))
            let began = ContinuousClock.now
            let lookup = tempCache.lookup(keys: keys)
            var denseVectors: [FeatureVector] = []
            denseVectors.reserveCapacity(keys.count)
            for key in keys {
                if let vector = lookup.hits[key] {
                    denseVectors.append(vector)
                }
            }
            let edges = SimilarityMatrix.candidateEdges(
                draining: &denseVectors,
                minSimilarity: SimilarityMatrix.defaultMinSimilarity
            )
            let snapshot = SimilaritySnapshot(
                items: prepared.items,
                edges: edges,
                initialDecisions: prepared.initialDecisions,
                skippedVideoCount: prepared.skippedVideoCount,
                threshold: .balanced,
                matchMode: .anywhere
            )
            await waitForGridUpdate {
                folder.setSimilarityGroups(snapshot.groups)
            }
            Perf.record("similarity-warm-recluster", ms(began.duration(to: .now)))
            latestSnapshot = snapshot
        }

        guard let baseSnapshot = latestSnapshot else { return }
        Perf.record("similarity-group-count", Double(baseSnapshot.groups.count))
        Perf.record("similarity-edge-count", Double(baseSnapshot.edges.count))

        // 2. Slider re-cluster from cached sparse edges.
        let sweep: [SimilarityThreshold] = [.loose, .tight, .balanced, .loose, .tight, .balanced]
        for threshold in sweep {
            let began = ContinuousClock.now
            let next = baseSnapshot.withThreshold(threshold)
            await waitForGridUpdate {
                folder.setSimilarityGroups(next.groups)
            }
            Perf.record("similarity-slider-recluster", ms(began.duration(to: .now)))
        }

        await settle(.milliseconds(300))
        commands.perform("nav.first")
        await settle(.milliseconds(100))

        // 3. In-place Grid cull latency (group membership must remain unchanged).
        let cullIDs: [CommandID] = [
            "cull.rate.1", "cull.rate.2", "cull.rate.3", "cull.rate.4",
            "cull.rate.5", "cull.reject", "cull.rate.0",
        ]
        let initialGroupCount = folder.similarityGroups?.count ?? 0
        for i in 0..<40 {
            if i > 0 && i % 7 == 0 {
                commands.perform("nav.next")
                await settle(.milliseconds(20))
            }
            let id = cullIDs[i % cullIDs.count]
            let began = ContinuousClock.now
            await waitForGridUpdate {
                commands.perform(id)
            }
            Perf.record("similarity-grid-cull", ms(began.duration(to: .now)))
            await settle(.milliseconds(20))
        }
        let finalGroupCount = folder.similarityGroups?.count ?? 0
        Perf.record("similarity-groups-stable", initialGroupCount == finalGroupCount ? 1 : 0)

        // Smoke-exercise sibling actions and undo before tearing down.
        commands.perform("cull.rejectBurstRest")
        await settle(.milliseconds(20))
        commands.perform("cull.demoteGroupStars")
        await settle(.milliseconds(20))
        commands.perform("cull.clearGroupStars")
        await settle(.milliseconds(20))
        commands.perform("edit.undo")
        await settle(.milliseconds(20))
    }

    /// B-51: drives rapid Grid arrow bursts across default, narrowing filter, Inspector ON, and collapsed-stack states.
    private static func gridNav(_ store: AppStore, _ model: SessionModel) async {
        let folder = model.folder, commands = model.commands
        let savedInspector = model.showInspector
        let savedStackRule = folder.stackRule
        let savedBurstMode = folder.burstExpansion.defaultMode
        defer {
            model.setInspector(savedInspector)
            folder.stackRule = savedStackRule
            folder.burstExpansion.setAll(savedBurstMode)
            folder.updateFilter { $0 = PhotoFilter() }
        }

        // 1. Default state (no filter, Inspector closed).
        model.setInspector(false)
        folder.updateFilter { $0 = PhotoFilter() }
        folder.burstExpansion.setAll(.expanded)
        commands.perform("nav.first")
        await settle(.milliseconds(500))
        await gridNavBurst(commands)
        await settle(.milliseconds(500))
        await recordGridNavMemory(store)

        // 2. Narrowing filter ON (prefer 2-star filter, fall back when fixture lacks 2-star items).
        let twoStarCount = folder.photos.filter { !$0.decision.isReject && $0.decision.stars == 2 }.count
        let unstarredCount = folder.photos.filter { !$0.decision.isReject && $0.decision.stars == 0 }.count
        if twoStarCount >= 2 {
            folder.updateFilter { $0.stars = [2]; $0.isOn = true }
        } else if unstarredCount >= 2 {
            folder.updateFilter { $0.stars = [0]; $0.isOn = true }
        } else {
            folder.updateFilter { $0.rejects = .hideRejected; $0.isOn = true }
        }
        Perf.record("grid-nav-filter-visible", Double(folder.visible.count))
        commands.perform("nav.first")
        await settle(.milliseconds(500))
        await gridNavBurst(commands)
        await settle(.milliseconds(500))
        await recordGridNavMemory(store)

        // 3. Inspector ON.
        folder.updateFilter { $0 = PhotoFilter() }
        model.setInspector(true)
        commands.perform("nav.first")
        await settle(.milliseconds(500))
        await gridNavBurst(commands)
        await settle(.milliseconds(500))
        await recordGridNavMemory(store)

        // 4. Collapsed stacks ON.
        model.setInspector(false)
        if !folder.isBurstGroupingEnabled { folder.stackRule = .defaultRule }
        folder.burstExpansion.setAll(.collapsed)
        commands.perform("nav.first")
        await settle(.milliseconds(500))
        await gridNavBurst(commands)
        await settle(.milliseconds(500))
        await recordGridNavMemory(store)
    }

    private static func gridNavBurst(_ commands: CommandCenter, every interval: Duration = .milliseconds(33)) async {
        let sequence: [CommandID] = Array(repeating: "nav.next", count: 20)
            + Array(repeating: "nav.down", count: 10)
            + Array(repeating: "nav.previous", count: 10)
            + Array(repeating: "nav.up", count: 10)
            + Array(repeating: "nav.next", count: 10)
        let clock = ContinuousClock()
        var next = clock.now
        for id in sequence {
            commands.perform(id)
            next += interval
            try? await clock.sleep(until: next)
        }
    }

    private static func recordCacheMemory(_ store: AppStore) async {
        let snapshot = await store.exactMemoryTelemetrySnapshot()
        Perf.record("memory-budget-mb", snapshot.budgetMB)
        Perf.record("frames-cache-mb", snapshot.framesMB)
        Perf.record("raw-cache-mb", snapshot.rawMB)
        Perf.record("overlays-cache-mb", snapshot.overlaysMB)
        Perf.record("grid-thumbs-mb", snapshot.gridThumbnailsMB)
        Perf.record("video-thumbs-mb", snapshot.videoThumbnailsMB)
        Perf.record("filmstrip-thumbs-mb", snapshot.filmStripThumbnailsMB)
        Perf.record("total-cache-mb", snapshot.totalCachedMB)
    }

    private static func recordGridNavMemory(_ store: AppStore) async {
        let footprint = footprintStatsMB()
        await recordCacheMemory(store)
        Perf.record("phys-footprint-mb", footprint.current)
        Perf.record("phys-footprint-peak-mb", footprint.peak)
    }

    /// Scrolls Grid from top to bottom at a fast flick twice: the first pass fills the thumbnail cache (its frames
    /// are logged apart), the second is the measurement ("thumbnails from disk cache").
    private static func scrollGrid(_ store: AppStore, _ model: SessionModel) async {
        for pass in ["grid-warmup-frame", "grid-frame"] {
            model.grid.scrollToTop()
            await settle(.seconds(1))
            let layout = model.grid.layoutSummary
            Perf.record(pass + "-columns", Double(layout.columns))
            Perf.record(pass + "-document-height-pt", layout.documentHeight)
            Perf.record(pass + "-clip-width-pt", layout.clipWidth)
            await model.grid.scrollWithDisplayLink(pointsPerSecond: 6000) { Perf.record(pass + "-ms", $0) }
            await settle(.seconds(2))
            await recordGridNavMemory(store)
        }
    }

    // MARK: helpers

    fileprivate static func ms(_ d: Duration) -> Double { seconds(d) * 1000 }
    fileprivate static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
    private static func settle(_ d: Duration) async { try? await Task.sleep(for: d) }

    fileprivate static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(usage.ru_utime) + s(usage.ru_stime)
    }

    /// P-02: the working memory of one frame load. Twelve photos spread over the folder load one at a time, straight
    /// through `FrameLoader.load` (no cache, no prefetch); a 1 ms sampler keeps the footprint peak of each load.
    /// `load-working-mb` is that peak less the footprint before the load and less the finished frame, so it is
    /// the memory the load needs on top of its result. `load-working-ratio` divides it by the frame's cost (frames of 20 MB or more).
    private static func loadMemory(_ model: SessionModel) async {
        model.loupe.reset()
        model.store.imageCache.clearAll()
        await settle(.seconds(2))
        let photos = model.folder.photos
        guard photos.count >= 24 else { Perf.record("load-memory-folder-too-small", 1); return }
        let keys = stride(from: 10, to: photos.count, by: photos.count / 12).prefix(12).map { FrameLoader.key(for: photos[$0]) }
        for key in keys {
            let base = footprintMB()
            let sampler = PeakSampler()
            sampler.start()
            let cost = await Task.detached { () -> Int? in
                (try? await FrameLoader.load(key, thumbnails: FrameLoader.sharedThumbnails))?.cost
            }.value
            let peak = sampler.stop()
            guard let cost else { continue }
            let frameMB = Double(cost) / 1_048_576
            let working = max(0, peak - base - frameMB)
            Perf.record("load-frame-mb", frameMB)
            Perf.record("load-working-mb", working)
            // Under 20 MB a frame is smaller than the load's fixed overhead (a few MB), so the ratio says nothing.
            if frameMB >= 20 { Perf.record("load-working-ratio", working / frameMB) }
            await settle(.milliseconds(500))
        }
    }

    /// Polls `footprintMB` every millisecond on its own thread and keeps the highest value.
    // SAFETY: Mutable state (`peak`, `running`) is guarded by `lock`.
    private nonisolated final class PeakSampler: @unchecked Sendable {
        private let lock = NSLock()
        private var peak = 0.0
        private var running = false

        func start() {
            lock.withLock { running = true; peak = PerfBench.footprintMB() }
            Thread.detachNewThread { [self] in
                while lock.withLock({ running }) {
                    let mb = PerfBench.footprintMB()
                    lock.withLock { peak = max(peak, mb) }
                    usleep(1000)
                }
            }
        }

        func stop() -> Double {
            lock.withLock { running = false; return max(peak, PerfBench.footprintMB()) }
        }
    }

    fileprivate nonisolated static func footprintStatsMB() -> (current: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }

    fileprivate nonisolated static func footprintMB() -> Double {
        footprintStatsMB().current
    }

    /// Samples memory every 250 ms and how late a 10 ms main-thread timer fires (a blocked main thread shows as lateness).
    @MainActor
    private final class Monitor {
        private var memory: Task<Void, Never>?
        private var timer: Timer?
        private var expected = ContinuousClock.now
        private var peak = 0.0

        private var observers: [CFRunLoopObserver] = []
        private var iterationStart = 0.0, flushStart = 0.0

        /// P-08: which part of a long run-loop turn it was. `runloop-busy-ms` is a whole turn (wake to sleep),
        /// `ca-flush-ms` the part Core Animation's own observer spent committing layers; both only above 20 ms.
        private func observeRunLoop() {
            func add(_ activity: CFRunLoopActivity, order: CFIndex, _ body: @escaping () -> Void) {
                let o = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, _ in body() }!
                CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
                observers.append(o)
            }
            func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
            add(.afterWaiting, order: Int.min) { [unowned self] in iterationStart = now() }
            add(.beforeWaiting, order: 0) { [unowned self] in flushStart = now() }
            add(.beforeWaiting, order: Int.max) { [unowned self] in
                let end = now()
                if end - flushStart > 20 { Perf.record("ca-flush-ms", end - flushStart) }
                if end - iterationStart > 20 { Perf.record("runloop-busy-ms", end - iterationStart) }
            }
        }

        func start() {
            observeRunLoop()
            Perf.record("resident-start-mb", PerfBench.footprintMB())
            memory = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let mb = PerfBench.footprintMB()
                    self?.peak = max(self?.peak ?? 0, mb)
                    Perf.record("footprint-mb", mb)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            expected = .now + .milliseconds(10)
            timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Perf.record("main-thread-lateness-ms", max(0, PerfBench.ms(self.expected.duration(to: .now))))
                    self.expected = .now + .milliseconds(10)
                }
            }
        }

        func finish() {
            for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
            memory?.cancel()
            timer?.invalidate()
            Perf.record("footprint-peak-mb", peak)
            Perf.record("footprint-end-mb", PerfBench.footprintMB())
        }
    }
}

/// Waits for the next display-link tick of the key window: the time a change needs to reach the screen, at best.
@MainActor
enum DisplayTick {
    static func next() async {
        guard let view = NSApp.keyWindow?.contentView else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ticker = Ticker(continuation)
            ticker.link = view.displayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
            ticker.link?.add(to: .main, forMode: .common)
        }
    }

    @MainActor
    private final class Ticker: NSObject {
        var link: CADisplayLink?
        private var continuation: CheckedContinuation<Void, Never>?
        private var keepAlive: Ticker?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
            super.init()
            keepAlive = self
        }

        @objc func tick(_ link: CADisplayLink) {
            link.invalidate()
            self.link = nil
            continuation?.resume()
            continuation = nil
            keepAlive = nil
        }
    }
}
#endif
