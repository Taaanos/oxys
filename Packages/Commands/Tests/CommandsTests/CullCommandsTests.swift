import Testing
@testable import Commands

@Test func cullCommandIDsExistWithoutDuplicates() {
    let allIDs = CullCommand.all.map(\.id)
    #expect(Set(allIDs).count == allIDs.count)

    let checkedIDs = allIDs + CullCommand.starRatingIDs + [CullCommand.clearRatingID] + CullCommand.labelIDs
    for id in checkedIDs {
        #expect(CommandTable.standard[id] != nil, "Missing command \(id.rawValue)")
    }
}

@Test func cullCommandTableMatchesStandardCommandsBidirectionally() {
    let mapped = Set(CullCommand.all.map(\.id))
    let expected = Set(
        CommandTable.standard.commands
            .map(\.id)
            .filter { id in
                id.rawValue.hasPrefix("cull.rate.")
                    || id.rawValue.hasPrefix("cull.label.")
                    || id == "cull.reject"
            }
    )
    #expect(mapped == expected)
}

@Test func cullCommandSemanticMappingsAreExact() {
    let byID = Dictionary(uniqueKeysWithValues: CullCommand.all.map { ($0.id, $0.action) })

    #expect(CullCommand.starRatingIDs.count == 5)
    for (offset, id) in CullCommand.starRatingIDs.enumerated() {
        #expect(byID[id] == .setRating(offset + 1))
    }

    #expect(byID[CullCommand.clearRatingID] == .setRating(0))
    #expect(byID["cull.rate.down"] == .stepRating(-1))
    #expect(byID["cull.rate.up"] == .stepRating(1))
    #expect(byID["cull.reject"] == .toggleReject)

    let labels = CullCommand.Label.allCases
    #expect(CullCommand.labelIDs.count == labels.count)
    for (id, label) in zip(CullCommand.labelIDs, labels) {
        #expect(byID[id] == .toggleLabel(label))
    }
}
