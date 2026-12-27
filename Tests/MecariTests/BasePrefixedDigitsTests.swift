import Testing
@testable import Mecari

@Suite
struct BasePrefixedDigitsTests {
    private static func populateBasePrefixedProns(_ input: String, outputType: MecariOutputType) throws -> [String] {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([("x", [[PronPart.plain("えっくす")]])])
        let lexicon = try lexBytes.withUnsafeBytes { raw in
            try Lexicon(table: FlatTable.root(of: raw))
        }
        var pop = Populator(
            lattice: Lattice(MecariText(input)),
            outputType: outputType,
            lexicon: lexicon,
            suffixWords: nil,
            money: nil,
            timeZoneData: nil,
            foreignToKana: nil
        )
        pop.populateAfterDictionary()
        return pop.lattice.nodes
            .filter { $0.semioticType == SemioticType.basePrefixedDigits.rawValue }
            .map { $0.parts.map(\.pron).joined(separator: " ") }
    }

    // Verifies binary (`0b`), octal (`0o`), and hexadecimal (`0x`) verbalization in spoken and reading modes plus alphanumeric boundary guards.
    @Test
    func populatesBinaryOctalAndHexadecimalBasePrefixedLiterals() throws {
        #expect(
            try Self.populateBasePrefixedProns("0b101", outputType: .pronunciation) == [
                "に しんすー いち ぜろ いち"
            ]
        )
        #expect(
            try Self.populateBasePrefixedProns("0o752", outputType: .reading) == [
                "はっ しんすう なな ごー にー"
            ]
        )
        #expect(
            try Self.populateBasePrefixedProns("0x2Af", outputType: .pronunciation) == [
                "じゅーろく しんすー にー えー えふ"
            ]
        )
        #expect(
            try Self.populateBasePrefixedProns("0xAF", outputType: .reading) == [
                "じゅうろく しんすう えー えふ"
            ]
        )

        #expect(try Self.populateBasePrefixedProns("a0x1F", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateBasePrefixedProns("0x1FG", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateBasePrefixedProns("0b102", outputType: .pronunciation).isEmpty)
    }
}
