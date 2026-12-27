import Testing
@testable import Mecari

@Suite
struct FractionsTests {
    private static func populateFractionProns(_ input: String, outputType: MecariOutputType) throws -> [String] {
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
            .filter { $0.semioticType == SemioticType.fraction.rawValue }
            .map { $0.parts.map(\.pron).joined(separator: " ") }
    }

    // Verifies Unicode vulgar fractions (`½`, `⅒`, `1 ⅔`) and slash fractions (`2/3`, `2 / 3`, `2 4/9`) across spoken and reading modes while rejecting asymmetric spacing and chained slashes.
    @Test
    func populatesVulgarAndSlashFractions() throws {
        #expect(try Self.populateFractionProns("½", outputType: .pronunciation) == ["に ぶん の いち"])
        #expect(try Self.populateFractionProns("⅒", outputType: .pronunciation) == ["じゅー ぶん の いち"])
        #expect(try Self.populateFractionProns("⅒", outputType: .reading) == ["じゅう ぶん の いち"])
        #expect(try Self.populateFractionProns("1 ⅔", outputType: .pronunciation) == ["いち と さん ぶん の に"])
        #expect(try Self.populateFractionProns("2/3", outputType: .pronunciation) == ["さん ぶん の に"])
        #expect(try Self.populateFractionProns("2 / 3", outputType: .pronunciation) == ["さん ぶん の に"])
        #expect(try Self.populateFractionProns("2 4⁄9", outputType: .pronunciation) == ["に と きゅー ぶん の よん"])
        #expect(try Self.populateFractionProns("2 4⁄9", outputType: .reading) == ["に と きゅう ぶん の よん"])

        #expect(try Self.populateFractionProns("2 /3", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateFractionProns("2/ 3", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateFractionProns("1/2/3", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateFractionProns("2/3", outputType: .tenji).isEmpty)
    }
}
