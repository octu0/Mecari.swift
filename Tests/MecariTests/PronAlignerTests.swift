import Testing
@testable import Mecari

@Suite
struct PronAlignerTests {
    private static func buildSampleAlignerBytes() -> [UInt8] {
        TestBinaryBuilders.encodePronAlignerFlatBuffer(
            entries: [
                ("東", "とう", 10),
                ("東", "とー", 12),
                ("京", "きょう", 15),
                ("京", "きょー", 18),
                ("大", "だい", 8),
                ("学", "がく", 9),
                ("千", "ち", 20),
                ("の", "の", 5)
            ]
        )
    }

    // Verifies exact character-to-mora DP alignment, sub-span pronunciation slicing, robust non-adjacent OOV alignment, and rejection of adjacent OOVs.
    @Test
    func alignsExactAndRobustCharacterMoraPairs() throws {
        let fbBytes = Self.buildSampleAlignerBytes()
        try fbBytes.withUnsafeBytes { raw in
            let model = try PronAlignerModel(bytes: raw)
            #expect(model.pairCost(surface: "東", pronunciation: "とう") == 10)
            #expect(model.pairCost(surface: "未知", pronunciation: "みち") == nil)

            let exact = model.align(surface: "東京大学", pronunciation: "とうきょうだいがく")
            #expect(
                exact.pairs == [
                    PronAlignmentPair(surface: "東", pronunciation: "とう"),
                    PronAlignmentPair(surface: "京", pronunciation: "きょう"),
                    PronAlignmentPair(surface: "大", pronunciation: "だい"),
                    PronAlignmentPair(surface: "学", pronunciation: "がく")
                ]
            )
            #expect(exact.cost == 42)
            #expect(exact.slicePronunciation(characterBegin: 0, characterEnd: 2) == "とうきょう")
            #expect(exact.slicePronunciation(characterBegin: 1, characterEnd: 4) == "きょうだいがく")

            // `温` is absent from the fixture; exact alignment fails while robust alignment predicts `温 -> はる` (2 moras, weight 5 * 65535).
            let exactMissing = model.align(surface: "千温の", pronunciation: "ちはるの")
            #expect(exactMissing.cost == PronAlignerModel.unalignedCost)

            let robust = model.alignRobust(surface: "千温の", pronunciation: "ちはるの")
            #expect(
                robust.pairs == [
                    PronAlignmentPair(surface: "千", pronunciation: "ち"),
                    PronAlignmentPair(surface: "温", pronunciation: "はる"),
                    PronAlignmentPair(surface: "の", pronunciation: "の")
                ]
            )

            // Adjacent unknown characters (`温` and `美`) are rejected even in robust mode.
            let adjacentUnknowns = model.alignRobust(surface: "千温美の", pronunciation: "ちはるみの")
            #expect(adjacentUnknowns.cost == PronAlignerModel.unalignedCost)
        }
    }

    // Verifies on-demand scalar boundary slicing across multi-character pairs, empty spans, and out-of-bounds indices.
    @Test
    func slicesPronunciationOnDemandAtExactScalarBoundaries() throws {
        let fbBytes = Self.buildSampleAlignerBytes()
        try fbBytes.withUnsafeBytes { raw in
            let model = try PronAlignerModel(bytes: raw)

            let emptyAligned = model.align(surface: "", pronunciation: "")
            #expect(emptyAligned.pairs.isEmpty)
            #expect(emptyAligned.cost == 0)
            #expect(emptyAligned.slicePronunciation(characterBegin: 0, characterEnd: 0) == "")
            #expect(emptyAligned.slicePronunciation(characterBegin: 0, characterEnd: 1) == "")

            let mismatchedEmpty = model.align(surface: "", pronunciation: "とう")
            #expect(mismatchedEmpty.cost == PronAlignerModel.unalignedCost)

            let multiCharResult = PronAlignmentResult(
                pairs: [
                    PronAlignmentPair(surface: "東京", pronunciation: "とうきょう"),
                    PronAlignmentPair(surface: "", pronunciation: "っ"),
                    PronAlignmentPair(surface: "大学", pronunciation: "だいがく")
                ],
                cost: 25
            )
            #expect(multiCharResult.slicePronunciation(characterBegin: 0, characterEnd: 2) == "とうきょう")
            #expect(multiCharResult.slicePronunciation(characterBegin: 2, characterEnd: 4) == "だいがく")
            #expect(multiCharResult.slicePronunciation(characterBegin: 0, characterEnd: 4) == "とうきょうっだいがく")
            #expect(multiCharResult.slicePronunciation(characterBegin: 0, characterEnd: 1) == "")
            #expect(multiCharResult.slicePronunciation(characterBegin: 1, characterEnd: 2) == "")
            #expect(multiCharResult.slicePronunciation(characterBegin: 1, characterEnd: 4) == "")
            #expect(multiCharResult.slicePronunciation(characterBegin: 2, characterEnd: 2) == "")
            #expect(multiCharResult.slicePronunciation(characterBegin: -1, characterEnd: 2) == "")
            #expect(multiCharResult.slicePronunciation(characterBegin: 0, characterEnd: 5) == "")
        }
    }
}
