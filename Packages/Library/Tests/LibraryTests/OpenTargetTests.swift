import Foundation
import Testing
@testable import Library

private struct OpenTargetSplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextInt(_ upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }
    mutating func nextBool() -> Bool {
        (next() & 1) == 1
    }
}

@Suite struct OpenTargetTests {
    @MainActor
    private func waitLoaded(_ model: FolderModel) async -> Bool {
        for _ in 0..<200 {
            if model.content == .photos && !model.isReadingCaptureTimes && !model.isReadingSidecars {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func openTargetResolveCases() {
        let kinds: [URL: OpenTarget.EntryKind] = [
            URL(fileURLWithPath: "/Shoot/Day1"): .folder,
            URL(fileURLWithPath: "/Shoot/App.app"): .other,
            URL(fileURLWithPath: "/Shoot/._IMG_0001.ARW"): .regularFile,
            URL(fileURLWithPath: "/Shoot/notes.txt"): .regularFile,
            URL(fileURLWithPath: "/Shoot/IMG_0001.ARW"): .regularFile,
            URL(fileURLWithPath: "/Shoot/img_0001.arw"): .regularFile,
            URL(fileURLWithPath: "/Shoot/IMG_0002.JPG"): .regularFile,
            URL(fileURLWithPath: "/Other/IMG_0003.CR3"): .regularFile,
        ]
        let classify: (URL) -> OpenTarget.EntryKind = { kinds[$0.standardizedFileURL] ?? .other }

        // Folder URL resolves to a folder open with no focused names.
        let folderTarget = OpenTarget.resolve([URL(fileURLWithPath: "/Shoot/Day1")], classify: classify)
        #expect(folderTarget == OpenTarget(folder: URL(fileURLWithPath: "/Shoot/Day1"), focusedNames: []))
        #expect(folderTarget?.isPhotoLaunch == false)

        // Single photo opens its parent folder focused on that file.
        let single = OpenTarget.resolve([URL(fileURLWithPath: "/Shoot/IMG_0001.ARW")], classify: classify)
        #expect(single == OpenTarget(folder: URL(fileURLWithPath: "/Shoot", isDirectory: true), focusedNames: ["IMG_0001.ARW"]))
        #expect(single?.isPhotoLaunch == true)

        // Multiple photos: skips hidden/unsupported/packages/other-folder files and deduplicates case-insensitively.
        let multi = OpenTarget.resolve([
            URL(fileURLWithPath: "/Shoot/App.app"),
            URL(fileURLWithPath: "/Shoot/._IMG_0001.ARW"),
            URL(fileURLWithPath: "/Shoot/notes.txt"),
            URL(fileURLWithPath: "/Shoot/IMG_0001.ARW"),
            URL(fileURLWithPath: "/Shoot/img_0001.arw"),
            URL(fileURLWithPath: "/Other/IMG_0003.CR3"),
            URL(fileURLWithPath: "/Shoot/IMG_0002.JPG"),
        ], classify: classify)
        #expect(multi == OpenTarget(folder: URL(fileURLWithPath: "/Shoot", isDirectory: true), focusedNames: ["IMG_0001.ARW", "IMG_0002.JPG"]))

        // Mixed folder after photo picks the photo target; folder first picks the folder.
        let mixedFolderFirst = OpenTarget.resolve([
            URL(fileURLWithPath: "/Shoot/Day1"),
            URL(fileURLWithPath: "/Shoot/IMG_0001.ARW"),
        ], classify: classify)
        #expect(mixedFolderFirst == OpenTarget(folder: URL(fileURLWithPath: "/Shoot/Day1"), focusedNames: []))

        let onlyInvalid = OpenTarget.resolve([
            URL(fileURLWithPath: "/Shoot/App.app"),
            URL(fileURLWithPath: "/Shoot/._IMG_0001.ARW"),
            URL(fileURLWithPath: "/Shoot/notes.txt"),
            URL(string: "https://example.com/photo.jpg")!,
        ], classify: classify)
        #expect(onlyInvalid == nil)
    }

    @Test @MainActor func folderModelFocusAndSessionOverride() async throws {
        let folder = try TempFolder()
        defer { folder.remove() }
        try folder.add("a.ARW")
        try folder.add("b.ARW")
        try folder.add("b.JPG")
        try folder.add("c.ARW")

        var savedFilter = PhotoFilter()
        savedFilter.sortKey = .filename
        savedFilter.ascending = false
        let session = SessionState(
            identity: FolderIdentity(folder.url),
            savedAt: Date().addingTimeInterval(60),
            mode: "loupe",
            currentName: "a.ARW",
            filter: savedFilter,
            selected: ["a.ARW"],
            selectionAnchor: "a.ARW",
            unsaved: [UnsavedDecision(name: "c.ARW", decision: Decision(rating: 5, label: .green))]
        )

        let model = FolderModel()
        // Focus companion JPEG ("b.JPG") and "c.ARW": resolves companion to "b.ARW", keeps sort & unsaved, overrides session focus/selection.
        model.open(folder.url, restoring: session, focusing: ["b.JPG", "c.ARW"])
        #expect(await waitLoaded(model))
        model.flushSidecarWrites()

        #expect(model.currentPhoto?.name == "b.ARW")
        #expect(model.selection.urls.map(\.lastPathComponent).sorted() == ["b.ARW", "c.ARW"])
        #expect(model.selection.anchor?.lastPathComponent == "b.ARW")
        #expect(model.filter.sortKey == .filename && !model.filter.ascending)
        #expect(model.photos.first { $0.name == "c.ARW" }?.decision == Decision(rating: 5, label: .green))

        // Narrow filter so "a.ARW" is hidden, then focus("a.ARW") on the already-open folder: clears narrowing filter.
        model.updateFilter {
            $0.setMinimumStars(5)
            $0.isOn = true
        }
        #expect(model.visible.map(\.name) == ["c.ARW"])
        #expect(model.focus(names: ["a.ARW"]))
        #expect(!model.filter.isOn)
        #expect(model.currentPhoto?.name == "a.ARW")
        #expect(model.selection.urls.map(\.lastPathComponent) == ["a.ARW"])

        // Requesting a file not yet in `photos` returns false so the caller can rescan.
        #expect(!model.focus(names: ["new.ARW"]))
    }

    @Test func launchOpenRouterTransitions() {
        let folderA = OpenTarget(folder: URL(fileURLWithPath: "/Shoots/A"))
        let photoB = OpenTarget(folder: URL(fileURLWithPath: "/Shoots/B"), focusedNames: ["IMG_1.ARW"])

        // 1. Cold external open before attach wins over session resume.
        var r1 = LaunchOpenRouter()
        #expect(r1.receiveExternalOpen(folderA) == .none)
        #expect(r1.state == .unattached(queued: folderA))
        #expect(r1.attach() == .open(folderA))
        #expect(r1.state == .openedExternally)
        #expect(r1.finishLaunch(shouldResumeSession: true) == .none)
        #expect(r1.state == .openedExternally)

        // 2. Cold external open after attach and before finishLaunch wins over session resume.
        var r2 = LaunchOpenRouter()
        #expect(r2.attach() == .none)
        #expect(r2.state == .awaitingFinishLaunch)
        #expect(r2.receiveExternalOpen(photoB) == .open(photoB))
        #expect(r2.state == .openedExternally)
        #expect(r2.finishLaunch(shouldResumeSession: true) == .none)

        // 3. Normal launch with session resume, then warm external open later.
        var r3 = LaunchOpenRouter()
        #expect(r3.attach() == .none)
        #expect(r3.finishLaunch(shouldResumeSession: true) == .resumeLastFolder)
        #expect(r3.state == .resumedSession)
        #expect(r3.receiveExternalOpen(photoB) == .open(photoB))
        #expect(r3.state == .openedExternally)

        // 4. Normal launch without session resume transitions to idle, then warm open works.
        var r4 = LaunchOpenRouter()
        #expect(r4.attach() == .none)
        #expect(r4.finishLaunch(shouldResumeSession: false) == .none)
        #expect(r4.state == .idle)
        #expect(r4.receiveExternalOpen(folderA) == .open(folderA))
    }

    @Test func openTargetAndLaunchRouterPropertySimulation() {
        let seed: UInt64 = 0x5F37_59DF_CAFE_1234
        var rng = OpenTargetSplitMix64(seed: seed)

        let folders = ["/Shoots/Alpha", "/Shoots/Beta"]
        let validExts = ["ARW", "cr2", "CR3", "nef", "RAF", "dng", "orf", "rw2", "pef", "jpg", "jpeg", "heic", "tiff"]
        let invalidExts = ["txt", "xmp", "pp3", "mov", "pdf"]

        for trial in 0..<250 {
            var urls: [URL] = []
            var kinds: [URL: OpenTarget.EntryKind] = [:]
            let count = rng.nextInt(12) + 1
            for i in 0..<count {
                let dir = folders[rng.nextInt(folders.count)]
                let roll = rng.nextInt(10)
                let url: URL
                let kind: OpenTarget.EntryKind
                if roll < 2 {
                    url = URL(fileURLWithPath: "\(dir)/Sub\(i)")
                    kind = .folder
                } else if roll == 2 {
                    url = URL(fileURLWithPath: "\(dir)/Bundle\(i).app")
                    kind = .other
                } else if roll == 3 {
                    let ext = validExts[rng.nextInt(validExts.count)]
                    url = URL(fileURLWithPath: "\(dir)/._IMG_\(i % 4).\(ext)")
                    kind = .regularFile
                } else if roll == 4 {
                    let ext = invalidExts[rng.nextInt(invalidExts.count)]
                    url = URL(fileURLWithPath: "\(dir)/doc_\(i % 4).\(ext)")
                    kind = .regularFile
                } else {
                    let ext = validExts[rng.nextInt(validExts.count)]
                    let stem = rng.nextBool() ? "IMG_\(i % 4)" : "img_\(i % 4)"
                    url = URL(fileURLWithPath: "\(dir)/\(stem).\(ext)")
                    kind = .regularFile
                }
                urls.append(url)
                kinds[url.standardizedFileURL] = kind
            }

            let target = OpenTarget.resolve(urls) { kinds[$0.standardizedFileURL] ?? .other }
            if let target {
                if target.isPhotoLaunch {
                    var lowered = Set<String>()
                    for name in target.focusedNames {
                        #expect(!name.hasPrefix("."), "seed=\(seed) trial=\(trial) hidden file leaked")
                        #expect(PhotoFormat(pathExtension: URL(fileURLWithPath: name).pathExtension) != nil, "seed=\(seed) trial=\(trial)")
                        #expect(lowered.insert(name.lowercased()).inserted, "seed=\(seed) trial=\(trial) duplicate \(name)")
                    }
                    // Build mock photos in `target.folder` (some paired with JPEG companions) and verify matchPhotos invariants.
                    let photos = target.focusedNames.enumerated().compactMap { idx, name -> Photo? in
                        guard let fmt = PhotoFormat(pathExtension: URL(fileURLWithPath: name).pathExtension) else { return nil }
                        let fileURL = target.folder.appendingPathComponent(name)
                        var photo = Photo(url: fileURL, format: fmt, fileSize: 100, modificationDate: .now)
                        if fmt.isRaw, idx.isMultiple(of: 2) {
                            let compURL = target.folder.appendingPathComponent("COMP_\(idx).JPG")
                            photo.companion = Photo.Companion(url: compURL, format: .jpeg, fileSize: 50, modificationDate: .now)
                        }
                        return photo
                    }
                    let query = target.focusedNames + photos.compactMap { $0.companion?.url.lastPathComponent }
                    let matched = OpenTarget.matchPhotos(query, in: photos)
                    #expect(Set(matched).count == matched.count, "seed=\(seed) trial=\(trial) duplicate matched URL")
                    #expect(matched.count == photos.count, "seed=\(seed) trial=\(trial) expected each photo once")
                } else {
                    #expect(kinds[target.folder.standardizedFileURL] == .folder, "seed=\(seed) trial=\(trial)")
                }
            }
        }

        // Fuzz LaunchOpenRouter transitions.
        for trial in 0..<250 {
            var router = LaunchOpenRouter()
            var externalOpenCount = 0
            var resumeCount = 0
            var finished = false
            var hadExternalBeforeFinish = false
            let steps = rng.nextInt(10) + 1
            for step in 0..<steps {
                let op = rng.nextInt(3)
                switch op {
                case 0:
                    let target = OpenTarget(folder: URL(fileURLWithPath: "/Shoots/\(step)"))
                    if !finished { hadExternalBeforeFinish = true }
                    let action = router.receiveExternalOpen(target)
                    if case .open(let opened) = action {
                        #expect(opened == target, "seed=\(seed) trial=\(trial)")
                        externalOpenCount += 1
                    }
                case 1:
                    let action = router.attach()
                    if case .open = action { externalOpenCount += 1 }
                default:
                    let shouldResume = rng.nextBool()
                    let action = router.finishLaunch(shouldResumeSession: shouldResume)
                    finished = true
                    if action == .resumeLastFolder {
                        resumeCount += 1
                        #expect(!hadExternalBeforeFinish, "seed=\(seed) trial=\(trial) resumed despite external open")
                    }
                }
            }
            #expect(resumeCount <= 1, "seed=\(seed) trial=\(trial) resumed multiple times")
            _ = externalOpenCount
        }
    }
}
