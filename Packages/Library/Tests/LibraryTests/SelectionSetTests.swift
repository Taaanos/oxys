import Foundation
import Sidecar
import Testing
@testable import Library

@Test func selectionSetValidationAndResolution() {
    #expect(SelectionSet("Partner")?.name == "Partner")
    #expect(SelectionSet("  Tom & Anna  ")?.name == "Tom & Anna")
    #expect(SelectionSet("") == nil)
    #expect(SelectionSet("   \n  ") == nil)
    #expect(SelectionSet("A|B") == nil)
    #expect(SelectionSet("A/B") == nil)
    #expect(SelectionSet("A\nB") == nil)
    #expect(SelectionSet(String(repeating: "x", count: SelectionSet.maxLength)) != nil)
    #expect(SelectionSet(String(repeating: "x", count: SelectionSet.maxLength + 1)) == nil)

    let existing = [SelectionSet("Partner")!, SelectionSet("Print")!]
    #expect(SelectionSetRules.resolveName("partner", existing: existing)?.name == "Partner")
    #expect(SelectionSetRules.resolveName("Book", existing: existing)?.name == "Book")
    #expect(SelectionSetRules.resolveName("Bad/Name", existing: existing) == nil)
}

@Test func selectionSetToggleActionHandlesSingleMixedAndAllIn() {
    let partner = SelectionSet("Partner")!
    let dEmpty = Decision(rating: 3, label: .red, sets: [])
    let dIn = Decision(rating: 3, label: .red, sets: [partner])

    #expect(SelectionSetRules.toggleAction(for: [], target: partner) == .addToSet(partner))
    #expect(SelectionSetRules.toggleAction(for: [dEmpty], target: partner) == .addToSet(partner))
    #expect(SelectionSetRules.toggleAction(for: [dIn], target: partner) == .removeFromSet(partner))
    #expect(SelectionSetRules.toggleAction(for: [dEmpty, dIn], target: partner) == .addToSet(partner))
    #expect(SelectionSetRules.toggleAction(for: [dIn, dIn], target: partner) == .removeFromSet(partner))
}

@Test func decisionAndCullActionsAreOrthogonal() {
    let partner = SelectionSet("Partner")!
    let printSet = SelectionSet("Print")!

    var d = Decision(rating: 4, label: .blue)
    d = CullAction.addToSet(partner).applied(to: d)
    #expect(d.rating == 4)
    #expect(d.label == .blue)
    #expect(d.sets == [partner])
    #expect(d.summary == "4 stars, blue label, in Partner")

    // Rating, label, and reject actions must never clear sets.
    d = CullAction.setRating(2).applied(to: d)
    #expect(d.sets == [partner])
    d = CullAction.stepRating(1).applied(to: d)
    #expect(d.sets == [partner])
    d = CullAction.toggleLabel(.green).applied(to: d)
    #expect(d.sets == [partner])
    d = CullAction.toggleReject.applied(to: d)
    #expect(d.isReject)
    #expect(d.sets == [partner])

    // Set-only summary omits "No rating".
    let setOnly = Decision(rating: 0, label: nil, sets: [partner, printSet])
    #expect(setOnly.summary == "in Partner, Print")
    #expect(!setOnly.isUndecided)
}

@Test func photoFilterMatchesSetsAndDecodesLegacyJSON() throws {
    let partner = SelectionSet("Partner")!
    let printSet = SelectionSet("Print")!

    var p1 = Photo(url: URL(fileURLWithPath: "/tmp/a.arw"), format: .arw, fileSize: 100, modificationDate: .distantPast)
    p1.decision = Decision(rating: 4, label: .red, sets: [partner])
    var p2 = Photo(url: URL(fileURLWithPath: "/tmp/b.arw"), format: .arw, fileSize: 100, modificationDate: .distantPast)
    p2.decision = Decision(rating: 2, label: .blue, sets: [printSet])
    var p3 = Photo(url: URL(fileURLWithPath: "/tmp/c.arw"), format: .arw, fileSize: 100, modificationDate: .distantPast)
    p3.decision = Decision(rating: 5, label: .red, sets: [])

    var filter = PhotoFilter()
    filter.sets = [partner]
    #expect(filter.hasCriteria)
    #expect(filter.matches(p1))
    #expect(!filter.matches(p2))
    #expect(!filter.matches(p3))
    #expect(filter.summary == "in Partner")

    filter.sets = [partner, printSet]
    #expect(filter.matches(p1))
    #expect(filter.matches(p2))
    #expect(!filter.matches(p3))

    filter.stars = [4, 5]
    #expect(filter.matches(p1))
    #expect(!filter.matches(p2))
    #expect(!filter.matches(p3))

    // Legacy JSON without `sets` key must decode cleanly.
    let legacyJSON = Data("""
        {"isOn":true,"stars":[],"labels":[],"rejects":"showAll","search":"","sortKey":"captureTime","ascending":true}
        """.utf8)
    let decoded = try JSONDecoder().decode(PhotoFilter.self, from: legacyJSON)
    #expect(decoded.sets.isEmpty)
}

@MainActor
@Test func folderModelTogglesSetsPersistsSidecarUndoesAndReloadsOutsideChanges() async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("oxys-set-test-\(UUID().uuidString)")
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }

    let rawURL = temp.appendingPathComponent("IMG_0001.ARW")
    let jpgURL = temp.appendingPathComponent("IMG_0001.JPG")
    try Data([1, 2, 3]).write(to: rawURL)
    try Data([4, 5, 6]).write(to: jpgURL)

    let model = FolderModel()
    model.sidecarNaming = .fullName
    model.open(temp)
    model.stopWatcher()

    for _ in 0..<200 where model.content != .photos || model.isReadingSidecars {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.photos.count == 1)
    let photoURL = model.photos[0].url

    let partner = SelectionSet("Partner")!
    model.apply(.addToSet(partner), to: photoURL)
    model.flushSidecarWrites()

    let rawXMP = temp.appendingPathComponent("IMG_0001.ARW.xmp")
    let jpgXMP = temp.appendingPathComponent("IMG_0001.JPG.xmp")
    let rawProps = try XMPReader.parse(Data(contentsOf: rawXMP))
    let jpgProps = try XMPReader.parse(Data(contentsOf: jpgXMP))
    #expect(rawProps.hierarchicalSubjects == ["Selection|Partner"])
    #expect(jpgProps.hierarchicalSubjects == ["Selection|Partner"])

    // Undo removes the set and deletes sidecars created by us.
    #expect(model.undoName == "Add to “Partner”")
    model.undo()
    model.flushSidecarWrites()
    #expect(model.decision(for: photoURL)?.sets.isEmpty == true)
    #expect(!fm.fileExists(atPath: rawXMP.path))

    // External sidecar with Selection|Book reloads into model.
    let external = try XMPPatcher.patch(nil, edit: SidecarEdit(rating: 3, label: .remove, selectionSets: .replace(["Book"])), date: Date())
    try external.write(to: rawXMP)
    model.handleChanges([rawXMP.lastPathComponent])
    for _ in 0..<200 where model.decision(for: photoURL)?.sets != [SelectionSet("Book")!] {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.decision(for: photoURL)?.rating == 3)
    #expect(model.decision(for: photoURL)?.sets == [SelectionSet("Book")!])
}
