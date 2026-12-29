import Foundation
import Testing
@testable import Sidecar

private let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)

private struct SeededRNG {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextInt(_ upper: Int) -> Int { Int(next() % UInt64(upper)) }
    mutating func nextBool() -> Bool { (next() & 1) == 0 }
}

@Test func selectionSetPatchFreshTemplateRoundTrips() throws {
    let edit = SidecarEdit(rating: 3, label: .set("Red"), selectionSets: .replace(["Partner"]))
    let patched = try XMPPatcher.patch(nil, edit: edit, date: fixedDate)
    let props = try XMPReader.parse(patched)

    #expect(props.rating == 3)
    #expect(props.label == "Red")
    #expect(props.subjects == ["Selection", "Partner"])
    #expect(props.hierarchicalSubjects == ["Selection|Partner"])
}

@Test func selectionSetPatchPreservesForeignKeywordsAndKeepLeavesBytesUntouched() throws {
    let seed = Data("""
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmlns:lr="http://ns.adobe.com/lightroom/1.0/"
           xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           xmp:Rating="4"
           crs:Exposure2012="+0.50">
           <dc:subject>
            <rdf:Bag>
             <rdf:li>Travel</rdf:li>
             <rdf:li>Greece</rdf:li>
             <rdf:li>Crete</rdf:li>
            </rdf:Bag>
           </dc:subject>
           <lr:hierarchicalSubject>
            <rdf:Bag>
             <rdf:li>Places|Greece|Crete</rdf:li>
             <rdf:li>darktable|format|raw</rdf:li>
            </rdf:Bag>
           </lr:hierarchicalSubject>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)

    // `.keep` must leave keyword blocks byte-for-byte intact.
    let kept = try XMPPatcher.patch(seed, edit: SidecarEdit(rating: 5, label: .keep, selectionSets: .keep), date: fixedDate)
    let keptText = String(decoding: kept, as: UTF8.self)
    #expect(keptText.contains("<rdf:li>Places|Greece|Crete</rdf:li>"))
    #expect(keptText.contains("<rdf:li>darktable|format|raw</rdf:li>"))
    #expect(keptText.contains("crs:Exposure2012=\"+0.50\""))

    // Add Partner & Print while preserving foreign keywords in order.
    let added = try XMPPatcher.patch(kept, edit: SidecarEdit(rating: 5, label: .keep, selectionSets: .replace(["Partner", "Print"])), date: fixedDate)
    let addedProps = try XMPReader.parse(added)
    #expect(addedProps.subjects == ["Travel", "Greece", "Crete", "Selection", "Partner", "Print"])
    #expect(addedProps.hierarchicalSubjects == ["Places|Greece|Crete", "darktable|format|raw", "Selection|Partner", "Selection|Print"])
    #expect(String(decoding: added, as: UTF8.self).contains("crs:Exposure2012=\"+0.50\""))

    // Remove Partner, keep Print.
    let narrowed = try XMPPatcher.patch(added, edit: SidecarEdit(rating: 5, label: .keep, selectionSets: .replace(["Print"])), date: fixedDate)
    let narrowedProps = try XMPReader.parse(narrowed)
    #expect(narrowedProps.subjects == ["Travel", "Greece", "Crete", "Selection", "Print"])
    #expect(narrowedProps.hierarchicalSubjects == ["Places|Greece|Crete", "darktable|format|raw", "Selection|Print"])

    // Remove all selection sets: foreign keywords remain untouched.
    let cleared = try XMPPatcher.patch(narrowed, edit: SidecarEdit(rating: 5, label: .keep, selectionSets: .replace([])), date: fixedDate)
    let clearedProps = try XMPReader.parse(cleared)
    #expect(clearedProps.subjects == ["Travel", "Greece", "Crete"])
    #expect(clearedProps.hierarchicalSubjects == ["Places|Greece|Crete", "darktable|format|raw"])
}

@Test func clearingLastSelectionSetRemovesEmptyBagsWhenNoForeignKeywords() throws {
    let added = try XMPPatcher.patch(nil, edit: SidecarEdit(rating: 2, label: .remove, selectionSets: .replace(["Partner"])), date: fixedDate)
    let cleared = try XMPPatcher.patch(added, edit: SidecarEdit(rating: 2, label: .remove, selectionSets: .replace([])), date: fixedDate)
    let text = String(decoding: cleared, as: UTF8.self)
    #expect(!text.contains("dc:subject"))
    #expect(!text.contains("lr:hierarchicalSubject"))
    let props = try XMPReader.parse(cleared)
    #expect(props.rating == 2)
    #expect(props.subjects.isEmpty)
    #expect(props.hierarchicalSubjects.isEmpty)
}

@Test func digiKamTagsListUpdatedWhenPresentAndNeverAddedWhenAbsent() throws {
    let withoutDigikam = try XMPPatcher.patch(nil, edit: SidecarEdit(rating: 1, label: .remove, selectionSets: .replace(["Partner"])), date: fixedDate)
    #expect(!String(decoding: withoutDigikam, as: UTF8.self).contains("TagsList"))

    let withDigikam = Data("""
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmlns:lr="http://ns.adobe.com/lightroom/1.0/"
           xmlns:digiKam="http://www.digikam.org/ns/1.0/">
           <dc:subject><rdf:Bag><rdf:li>Travel</rdf:li></rdf:Bag></dc:subject>
           <lr:hierarchicalSubject><rdf:Bag><rdf:li>Places|Greece</rdf:li></rdf:Bag></lr:hierarchicalSubject>
           <digiKam:TagsList><rdf:Seq><rdf:li>Places/Greece</rdf:li></rdf:Seq></digiKam:TagsList>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)

    let patched = try XMPPatcher.patch(withDigikam, edit: SidecarEdit(rating: 1, label: .remove, selectionSets: .replace(["Partner"])), date: fixedDate)
    let text = String(decoding: patched, as: UTF8.self)
    #expect(text.contains("<rdf:li>Places/Greece</rdf:li>"))
    #expect(text.contains("<rdf:li>Selection/Partner</rdf:li>"))

    let cleared = try XMPPatcher.patch(patched, edit: SidecarEdit(rating: 1, label: .remove, selectionSets: .replace([])), date: fixedDate)
    let clearedText = String(decoding: cleared, as: UTF8.self)
    #expect(clearedText.contains("<rdf:li>Places/Greece</rdf:li>"))
    #expect(!clearedText.contains("Selection/Partner"))
}

@Test func selectionSetNameWithSpecialXMLCharactersRoundTrips() throws {
    let edit = SidecarEdit(rating: 4, label: .remove, selectionSets: .replace(["Tom & Anna", "Pick's <1>"]))
    let patched = try XMPPatcher.patch(nil, edit: edit, date: fixedDate)
    let props = try XMPReader.parse(patched)
    #expect(props.subjects == ["Selection", "Pick's <1>", "Tom & Anna"])
    #expect(props.hierarchicalSubjects == ["Selection|Pick's <1>", "Selection|Tom & Anna"])
}

@Test func seededSelectionSetPatchSimulationPreservesInvariants() throws {
    let setPool = ["Partner", "Print", "Book", "Tom & Anna", "Client A"]
    let labelPool = ["Red", "Yellow", "Green", "Blue", "Purple"]

    for seed: UInt64 in [0x1111, 0x2222, 0x3333, 0x4444, 0x5555] {
        var rng = SeededRNG(state: seed)
        var current: Data? = Data("""
            <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about=""
               xmlns:xmp="http://ns.adobe.com/xap/1.0/"
               xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
               crs:Contrast2012="+12"/>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """.utf8)
        var expectedSets = Set<String>()

        for step in 0..<25 {
            let rating = rng.nextInt(7) - 1
            let label: SidecarEdit.LabelChange = switch rng.nextInt(3) {
            case 0: .keep
            case 1: .remove
            default: .set(labelPool[rng.nextInt(labelPool.count)])
            }
            let setChange: SidecarEdit.SelectionSetsChange
            if rng.nextBool() {
                setChange = .keep
            } else {
                var nextSets = Set<String>()
                for candidate in setPool where rng.nextBool() {
                    nextSets.insert(candidate)
                }
                expectedSets = nextSets
                setChange = .replace(nextSets)
            }
            let patched = try XMPPatcher.patch(current, edit: SidecarEdit(rating: rating, label: label, selectionSets: setChange), date: fixedDate)
            let props = try XMPReader.parse(patched)
            #expect(props.rating == rating, "seed=\(seed) step=\(step) rating mismatch")
            let actualSets = Set(props.hierarchicalSubjects.compactMap { entry -> String? in
                entry.hasPrefix("Selection|") ? String(entry.dropFirst("Selection|".count)) : nil
            })
            #expect(actualSets == expectedSets, "seed=\(seed) step=\(step) sets mismatch")
            #expect(String(decoding: patched, as: UTF8.self).contains("crs:Contrast2012=\"+12\""),
                    "seed=\(seed) step=\(step) lost foreign crs attribute")
            current = patched
        }
    }
}

@Test func sidecarWriterParsesExistingXMPOnceWhenUpdatingSelectionSets() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oxys-b71-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let xmpURL = dir.appendingPathComponent("photo.xmp")
    let seed = Data("""
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmlns:lr="http://ns.adobe.com/lightroom/1.0/"
           xmlns:digiKam="http://www.digikam.org/ns/1.0/"
           xmp:Rating="2">
           <dc:subject><rdf:Bag><rdf:li>Travel</rdf:li></rdf:Bag></dc:subject>
           <lr:hierarchicalSubject><rdf:Bag><rdf:li>Places|Greece</rdf:li></rdf:Bag></lr:hierarchicalSubject>
           <digiKam:TagsList><rdf:Seq><rdf:li>Places/Greece</rdf:li></rdf:Seq></digiKam:TagsList>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)
    try seed.write(to: xmpURL)

    var parseCount = 0
    let result = SidecarWriter.writeReturningBytes(
        SidecarEdit(rating: 5, label: .set("Green"), selectionSets: .replace(["Partner"])),
        to: SidecarTarget(primary: xmpURL),
        now: fixedDate,
        parsePacket: { data in
            parseCount += 1
            return try XMPReader.parsePacket(data)
        }
    )

    #expect(parseCount == 1)
    #expect(result.outcome == .written(xmpURL))
    let updated = try #require(result.bytes)
    let props = try XMPReader.parse(updated)
    #expect(props.rating == 5)
    #expect(props.label == "Green")
    #expect(props.subjects == ["Travel", "Selection", "Partner"])
    #expect(props.hierarchicalSubjects == ["Places|Greece", "Selection|Partner"])
    let text = String(decoding: updated, as: UTF8.self)
    #expect(text.contains("<rdf:li>Places/Greece</rdf:li>"))
    #expect(text.contains("<rdf:li>Selection/Partner</rdf:li>"))
}
