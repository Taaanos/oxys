import Foundation
import Sidecar
import Testing
@testable import Library

private func xmp(_ attrs: String) -> String {
    """
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
    <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" \(attrs)/></rdf:RDF></x:xmpmeta>
    """
}

@Suite @MainActor struct SidecarReadTests {
    private func open(_ folder: TempFolder, naming: SidecarNaming = .stem) async -> FolderModel {
        let model = FolderModel()
        model.sidecarNaming = naming
        model.open(folder.url)
        for _ in 0..<500 where model.content != .photos || model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // The task flags flip after the first suspension; one more settle covers a not-yet-started read.
        try? await Task.sleep(for: .milliseconds(50))
        for _ in 0..<500 where model.isReadingSidecars || model.isReadingCaptureTimes {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return model
    }

    private func write(_ text: String, _ name: String, in folder: TempFolder) throws {
        try Data(text.utf8).write(to: folder.url.appendingPathComponent(name))
    }

    @Test func readsDecisionsFromBothNamingStyles() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        for name in ["a.ARW", "b.ARW", "c.ARW", "d.ARW"] { try folder.add(name) }
        try write(xmp(#"xmp:Rating="4" xmp:Label="Blue""#), "a.xmp", in: folder)
        try write(xmp(#"xmp:Rating="-1""#), "b.ARW.xmp", in: folder)
        try write(xmp(#"xmp:Rating="2" xmp:Label="Select""#), "c.xmp", in: folder)
        let model = await open(folder)
        let byName = Dictionary(uniqueKeysWithValues: model.photos.map { ($0.name, $0) })
        #expect(byName["a.ARW"]?.decision == Decision(rating: 4, label: .blue))
        #expect(byName["b.ARW"]?.decision.isReject == true)
        #expect(byName["b.ARW"]?.sidecar.file?.lastPathComponent == "b.ARW.xmp")
        // A custom label is kept as read and shown, not mapped to one of ours.
        #expect(byName["c.ARW"]?.decision == Decision(rating: 2, label: nil))
        #expect(byName["c.ARW"]?.sidecar.unknownLabel == "Select")
        #expect(byName["d.ARW"]?.decision == Decision.none)
        #expect(byName["d.ARW"]?.sidecar.file == nil)
        #expect(byName["d.ARW"]?.sidecar.isRead == true)
    }

    @Test func malformedSidecarGivesNoDecisionAndAProblem() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW")
        try write("<rdf:RDF", "a.xmp", in: folder)
        let model = await open(folder)
        let photo = try #require(model.photos.first)
        #expect(photo.decision == Decision.none)
        #expect(photo.sidecar.problem != nil)
        #expect(photo.sidecar.file?.lastPathComponent == "a.xmp")
    }

    @Test func configuredStyleWinsWhenBothExist() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW")
        try write(xmp(#"xmp:Rating="1""#), "a.xmp", in: folder)
        try write(xmp(#"xmp:Rating="5""#), "a.ARW.xmp", in: folder)
        let stem = await open(folder, naming: .stem)
        #expect(stem.photos.first?.decision.rating == 1)
        #expect(stem.photos.first?.sidecar.alsoPresent?.lastPathComponent == "a.ARW.xmp")
        let full = await open(folder, naming: .fullName)
        #expect(full.photos.first?.decision.rating == 5)
    }

    @Test func aDecisionMadeBeforeTheReadFinishesIsKept() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        for i in 0..<150 {
            try folder.add(String(format: "p%03d.ARW", i))
            try write(xmp(#"xmp:Rating="1""#), String(format: "p%03d.xmp", i), in: folder)
        }
        let model = FolderModel()
        model.open(folder.url)
        let source = try #require(model.sources.first)
        var targetURL: URL?
        var token: UUID?
        token = source.addObserver { change in
            if case .listChanged = change, targetURL == nil, model.content == .photos,
               let target = model.photos.last(where: { !$0.sidecar.isRead }) {
                targetURL = target.url
                model.apply(.setRating(5), to: target.url)
                if let token { source.removeObserver(token) }
            }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while (targetURL == nil || model.isReadingSidecars || model.photos.first(where: { $0.url == targetURL })?.sidecar.isRead != true),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let target = try #require(targetURL)
        #expect(model.photos.first { $0.url == target }?.sidecar.isRead == true)
        #expect(model.photos.first { $0.url == target }?.decision.rating == 5)
        #expect(model.photos.first { $0.url != target }?.decision.rating == 1)
    }

    private func pmXMP(_ attrs: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" \
        xmlns:photomechanic="http://ns.camerabits.com/photomechanic/1.0/" \(attrs)/></rdf:RDF></x:xmpmeta>
        """
    }

    @Test func photoMechanicColorClassFallbackMapsOneThroughFive() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        let cases: [(name: String, attrs: String, expected: ColorLabel?, unknown: String?)] = [
            ("c1.ARW", #"xmp:Rating="0" xmp:Label="Winner" photomechanic:ColorClass="1""#, .red, nil),
            ("c2.ARW", #"photomechanic:ColorClass="2""#, .yellow, nil),
            ("c3.ARW", #"xmp:Label="Superior" photomechanic:ColorClass="3""#, .green, nil),
            ("c4.ARW", #"photomechanic:ColorClass="4""#, .blue, nil),
            ("c5.ARW", #"xmp:Label="Typical" photomechanic:ColorClass="5""#, .purple, nil),
            ("c8.ARW", #"xmp:Label="Trash" photomechanic:ColorClass="8""#, nil, "Trash"),
            ("known.ARW", #"xmp:Label="Blue" photomechanic:ColorClass="1""#, .blue, nil),
        ]
        for item in cases {
            try folder.add(item.name)
            let stem = (item.name as NSString).deletingPathExtension
            try write(pmXMP(item.attrs), "\(stem).XMP", in: folder)
        }
        let model = await open(folder)
        let byName = Dictionary(uniqueKeysWithValues: model.photos.map { ($0.name, $0) })
        for item in cases {
            let photo = try #require(byName[item.name])
            #expect(photo.decision.label == item.expected, "label mismatch for \(item.name)")
            #expect(photo.sidecar.unknownLabel == item.unknown, "unknownLabel mismatch for \(item.name)")
        }
    }

    @Test func ratingEditPreservesPhotoMechanicLabelAndColorClass() async throws {
        let folder = try TempFolder(); defer { folder.remove() }
        try folder.add("a.ARW"); try folder.add("b.ARW")
        try write(pmXMP(#"xmp:Rating="0" xmp:Label="Winner" photomechanic:ColorClass="1""#), "a.XMP", in: folder)
        try write(pmXMP(#"xmp:Rating="0" photomechanic:ColorClass="2""#), "b.XMP", in: folder)
        let model = await open(folder)
        let a = try #require(model.photos.first { $0.name == "a.ARW" })
        let b = try #require(model.photos.first { $0.name == "b.ARW" })

        model.apply(.setRating(4), to: a.url)
        model.apply(.setRating(3), to: b.url)
        model.flushSidecarWrites()

        let aProps = try XMPReader.parse(Data(contentsOf: folder.url.appendingPathComponent("a.XMP")))
        #expect(aProps == XMPProperties(rating: 4, label: "Winner", colorClass: 1))
        let bProps = try XMPReader.parse(Data(contentsOf: folder.url.appendingPathComponent("b.XMP")))
        #expect(bProps == XMPProperties(rating: 3, label: nil, colorClass: 2))

        // An explicit color change writes xmp:Label while leaving photomechanic:ColorClass untouched.
        model.apply(.toggleLabel(.blue), to: a.url)
        model.flushSidecarWrites()
        let aChanged = try XMPReader.parse(Data(contentsOf: folder.url.appendingPathComponent("a.XMP")))
        #expect(aChanged == XMPProperties(rating: 4, label: "Blue", colorClass: 1))

        // Undo restores the Photo Mechanic label preservation state.
        model.undo()
        model.flushSidecarWrites()
        let aUndone = try #require(model.photos.first { $0.name == "a.ARW" })
        #expect(aUndone.decision.label == .red)
        #expect(aUndone.sidecar.labelPreservation == .photoMechanicColorClass(originalLabel: "Winner"))
    }

    @Test func photoMechanicResolutionProperty() {
        let seed: UInt64 = 0x504D_434C_4153_5301
        var state = seed
        func next() -> UInt64 {
            state ^= state >> 12; state ^= state << 25; state ^= state >> 27
            return state &* 0x2545F4914F6CDD1D
        }
        let labels: [String?] = [nil, "Red", "Yellow", "Green", "Blue", "Purple", "Winner", "Select", "red"]
        let classes: [Int?] = [nil, 1, 2, 3, 4, 5, 6, 7, 8]
        let mapped: [Int: ColorLabel] = [1: .red, 2: .yellow, 3: .green, 4: .blue, 5: .purple]

        for trial in 0..<200 {
            let label = labels[Int(next() % UInt64(labels.count))]
            let colorClass = classes[Int(next() % UInt64(classes.count))]
            let props = XMPProperties(rating: 0, label: label, colorClass: colorClass)
            let (info, decision) = SidecarInfo.resolve(.embedded(props))
            let known = label.flatMap(ColorLabel.init(xmpName:))
            let expectedLabel = known ?? colorClass.flatMap { mapped[$0] }

            #expect(decision?.label == expectedLabel, "seed=\(seed) trial=\(trial)")
            if known != nil {
                #expect(info.labelPreservation == .managed, "seed=\(seed) trial=\(trial)")
            } else if expectedLabel != nil {
                #expect(info.labelPreservation == .photoMechanicColorClass(originalLabel: label), "seed=\(seed) trial=\(trial)")
            } else if let label {
                #expect(info.labelPreservation == .unknown(label), "seed=\(seed) trial=\(trial)")
            } else {
                #expect(info.labelPreservation == .managed, "seed=\(seed) trial=\(trial)")
            }
        }
    }
}
