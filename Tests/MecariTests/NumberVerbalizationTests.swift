import Testing
@testable import Mecari

@Suite
struct NumberVerbalizationTests {
    // Verifies vowel elongation differences across `.pronunciation`, `.reading`, and `.tenji` for 10, 9, 0 (零), 兆, and 京.
    @Test(arguments: [
        ([1, 0], "じゅー", "じゅう", "じゅー"),
        ([9], "きゅー", "きゅう", "きゅー"),
        ([1] + Array(repeating: 0, count: 12), "いっちょー", "いっちょう", "いっちょー"),
        ([1] + Array(repeating: 0, count: 16), "いっけー", "いっけい", "いっけい")
    ])
    func differentiatesOutputTypesForCardinals(
        digits: [Int],
        expectedProns: String,
        expectedReadings: String,
        expectedTenji: String
    ) throws {
        let pronParts = try #require(NumberVerbalization.cardinalFromDigits(digits, outputType: .pronunciation))
        let readingParts = try #require(NumberVerbalization.cardinalFromDigits(digits, outputType: .reading))
        let tenjiParts = try #require(NumberVerbalization.cardinalFromDigits(digits, outputType: .tenji))

        #expect(pronParts.map(\.pron).joined() == expectedProns)
        #expect(readingParts.map(\.pron).joined() == expectedReadings)
        #expect(tenjiParts.map(\.pron).joined() == expectedTenji)
    }

    // Guards the `1000` -> `せん` vs `21,000` -> `にまんいっせん` vs `21,500` -> `にまんせんごひゃく` rule.
    @Test(arguments: [
        ([1, 0, 0, 0], "せん"),
        ([2, 1, 0, 0, 0], "にまんいっせん"),
        ([1, 0, 1, 0, 0, 0], "じゅーまんいっせん"),
        ([2, 1, 5, 0, 0], "にまんせんごひゃく")
    ])
    func verbalizesThousandsAfterHigherDigits(digits: [Int], expected: String) throws {
        let parts = try #require(NumberVerbalization.cardinalFromDigits(digits, outputType: .pronunciation))
        #expect(parts.map(\.pron).joined() == expected)
    }

    // Ensures decimal sandhi before `.` and before `万`/`百`/`千` quantities respects `outputType`.
    @Test
    func verbalizesDecimalsAndZeroReiAcrossOutputTypes() throws {
        #expect(NumberVerbalization.zeroRei(for: .pronunciation).pron == "れー")
        #expect(NumberVerbalization.zeroRei(for: .reading).pron == "れい")
        #expect(NumberVerbalization.zeroRei(for: .tenji).pron == "れい")

        let decProns = try #require(
            NumberVerbalization.decimalForNumberPopulator(
                intPart: [0],
                fracPart: [0, 5],
                quantity: "",
                outputType: .pronunciation
            )
        )
        #expect(decProns.map(\.pron).joined() == "れーてんれーごー")

        let decTenji = try #require(
            NumberVerbalization.decimalForNumberPopulator(
                intPart: [0],
                fracPart: [0, 5],
                quantity: "",
                outputType: .tenji
            )
        )
        #expect(decTenji.map(\.pron).joined() == "れいてんれいごー")

        let tenPointFiveReading = try #require(
            NumberVerbalization.decimalForNumberPopulator(
                intPart: [1, 0],
                fracPart: [5],
                quantity: "万",
                outputType: .reading
            )
        )
        #expect(tenPointFiveReading.map(\.pron).joined() == "じゅってんごまん")
    }
}
