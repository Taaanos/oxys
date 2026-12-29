import Foundation
import PreviewOracle
import Testing

@Suite struct PreviewOracleTests {
    @Test func candidateQueriesOrderAliasesAfterPrimaryGroup() {
        let cases: [(location: String, expectedGroups: [String])] = [
            ("RAF", ["RAF", "File"]),
            ("THMB", ["THMB", "Canon"]),
            ("PRVW", ["PRVW", "QuickTime"]),
            ("IFD0", ["IFD0"]),
        ]

        for (location, expectedGroups) in cases {
            let expected = expectedGroups.flatMap { group in
                PreviewOracle.previewTags.map { PreviewOracle.Query(group: group, tag: $0) }
            }
            #expect(PreviewOracle.candidateQueries(for: location) == expected)
        }
    }

    @Test func bytesMatchAllowsOnlyTrailingZeroPadding() {
        let extracted = Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9])
        #expect(PreviewOracle.bytesMatch(oracle: extracted, extracted: extracted))
        #expect(PreviewOracle.bytesMatch(oracle: extracted + Data([0x00, 0x00, 0x00]), extracted: extracted))
        #expect(!PreviewOracle.bytesMatch(oracle: extracted + Data([0x00, 0x01]), extracted: extracted))
        #expect(!PreviewOracle.bytesMatch(oracle: Data(extracted.dropLast()), extracted: extracted))
        #expect(!PreviewOracle.bytesMatch(oracle: Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9]), extracted: extracted))
    }
}
