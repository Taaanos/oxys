import Foundation
import Testing
@testable import Commands

@Test func mergedViewShowsTitleWithoutRepresentedURLAndSkipsDuplicates() {
    var sync = WindowChromeSync()
    let folderA = URL(fileURLWithPath: "/photos/a")

    #expect(sync.handle(.attach(isFullScreen: false)) == nil)

    let single = WindowChromeState(toolbarHidden: false, showsTitle: true, representedURL: folderA)
    let firstPlan = sync.handle(.updateDesired(single))
    #expect(firstPlan == WindowChromeSync.ApplyPlan(toolbarVisible: true, showsTitle: true, representedURL: folderA))

    // Unchanged re-render produces no AppKit write.
    #expect(sync.handle(.updateDesired(single)) == nil)

    // Merging a second folder clears representedURL while keeping the title and subtitle visible.
    let merged = WindowChromeState(toolbarHidden: false, showsTitle: true, representedURL: nil)
    let mergedPlan = sync.handle(.updateDesired(merged))
    #expect(mergedPlan == WindowChromeSync.ApplyPlan(toolbarVisible: nil, showsTitle: true, representedURL: nil))

    // Repeating the merged state produces no AppKit write.
    #expect(sync.handle(.updateDesired(merged)) == nil)
}

@Test func fullScreenTransitionsDeferWritesAndResyncOnCompletion() {
    var sync = WindowChromeSync()
    let folderA = URL(fileURLWithPath: "/photos/a")
    let initial = WindowChromeState(toolbarHidden: false, showsTitle: true, representedURL: folderA)

    _ = sync.handle(.attach(isFullScreen: false))
    _ = sync.handle(.updateDesired(initial))

    // Updates while entering full screen are deferred until completion.
    #expect(sync.handle(.willEnterFullScreen) == nil)
    let hiddenMerged = WindowChromeState(toolbarHidden: true, showsTitle: true, representedURL: nil)
    #expect(sync.handle(.updateDesired(hiddenMerged)) == nil)

    let enteredPlan = sync.handle(.didEnterFullScreen)
    #expect(enteredPlan == WindowChromeSync.ApplyPlan(toolbarVisible: false, showsTitle: true, representedURL: nil))

    // Updates while exiting full screen are deferred until completion.
    #expect(sync.handle(.willExitFullScreen) == nil)
    let visibleSingle = WindowChromeState(toolbarHidden: false, showsTitle: true, representedURL: folderA)
    #expect(sync.handle(.updateDesired(visibleSingle)) == nil)

    let exitedPlan = sync.handle(.didExitFullScreen)
    #expect(exitedPlan == WindowChromeSync.ApplyPlan(toolbarVisible: true, showsTitle: true, representedURL: folderA))
}

@Test func applyPlanMergePreservesToolbarVisibilityWhenNewerIsNil() {
    let url = URL(fileURLWithPath: "/photos/a")
    let older = WindowChromeSync.ApplyPlan(toolbarVisible: false, showsTitle: true, representedURL: url)
    let newer = WindowChromeSync.ApplyPlan(toolbarVisible: nil, showsTitle: false, representedURL: nil)

    #expect(older.merged(with: newer) == WindowChromeSync.ApplyPlan(toolbarVisible: false, showsTitle: false, representedURL: nil))

    let overrideToolbar = WindowChromeSync.ApplyPlan(toolbarVisible: true, showsTitle: true, representedURL: url)
    #expect(older.merged(with: overrideToolbar) == overrideToolbar)
}

@Test func windowChromeSyncSeededSimulation() {
    struct SeededRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        mutating func nextInt(_ upperBound: Int) -> Int {
            Int(next() % UInt64(upperBound))
        }
        mutating func nextBool() -> Bool {
            (next() & 1) == 1
        }
    }

    let urls: [URL?] = [
        nil,
        URL(fileURLWithPath: "/photos/a"),
        URL(fileURLWithPath: "/photos/b"),
    ]

    for seed in UInt64(1)...UInt64(50) {
        var rng = SeededRNG(state: seed)
        var sync = WindowChromeSync()
        var lastAppliedDesired: WindowChromeState?

        for step in 0..<80 {
            let choice = rng.nextInt(7)
            let event: WindowChromeSync.Event
            switch choice {
            case 0:
                event = .attach(isFullScreen: rng.nextBool())
            case 1:
                event = .detach
            case 2:
                let state = WindowChromeState(
                    toolbarHidden: rng.nextBool(),
                    showsTitle: rng.nextBool(),
                    representedURL: urls[rng.nextInt(urls.count)]
                )
                event = .updateDesired(state)
            case 3:
                event = .willEnterFullScreen
            case 4:
                event = .didEnterFullScreen
            case 5:
                event = .willExitFullScreen
            default:
                event = .didExitFullScreen
            }

            let plan = sync.handle(event)

            switch sync.phase {
            case .detached, .enteringFullScreen, .exitingFullScreen:
                #expect(plan == nil, "seed=\(seed) step=\(step) emitted plan during \(sync.phase)")
                lastAppliedDesired = nil
            case .windowed, .fullScreen:
                break
            }

            switch event {
            case .didEnterFullScreen, .didExitFullScreen:
                if let desired = sync.desired {
                    let expected = WindowChromeSync.ApplyPlan(
                        toolbarVisible: !desired.toolbarHidden,
                        showsTitle: desired.showsTitle,
                        representedURL: desired.representedURL
                    )
                    #expect(plan == expected, "seed=\(seed) step=\(step) missing resync after \(event)")
                    lastAppliedDesired = desired
                }
            case .updateDesired(let state):
                if sync.phase == .windowed || sync.phase == .fullScreen {
                    if state == lastAppliedDesired {
                        #expect(plan == nil, "seed=\(seed) step=\(step) emitted plan for duplicate desired state")
                    } else {
                        #expect(plan != nil, "seed=\(seed) step=\(step) failed to emit plan for changed desired state")
                        lastAppliedDesired = state
                    }
                }
            case .attach:
                lastAppliedDesired = sync.desired
            case .detach, .willEnterFullScreen, .willExitFullScreen:
                lastAppliedDesired = nil
            }
        }
    }
}
