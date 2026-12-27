import Testing
@testable import Mecari

@Suite
struct RatiosTests {
    private static func populateRatioProns(_ input: String, outputType: MecariOutputType) throws -> [String] {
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
            .filter { $0.semioticType == SemioticType.ratio.rawValue }
            .map { $0.parts.map(\.pron).joined(separator: " ") }
    }

    // Verifies ratio verbalization (`:`, `∶`, `-`), `0 -> れー/れい`, `いち -> いっ` / spoken `じゅー -> じゅっ` sokuon before `たい`, and rejection of chained or decimal-followed ratios.
    @Test
    func populatesIntegerRatiosAndAppliesTaiSokuon() throws {
        #expect(try Self.populateRatioProns("16:9", outputType: .pronunciation) == ["じゅー ろく たい きゅー"])
        #expect(try Self.populateRatioProns("1 : 0", outputType: .pronunciation) == ["いっ たい れー"])
        #expect(try Self.populateRatioProns("1 : 0", outputType: .reading) == ["いっ たい れい"])
        #expect(try Self.populateRatioProns("10∶2", outputType: .pronunciation) == ["じゅっ たい に"])
        #expect(try Self.populateRatioProns("10-2", outputType: .reading) == ["じゅう たい に"])

        #expect(try Self.populateRatioProns("1:2:3", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateRatioProns("1:2.5", outputType: .pronunciation).isEmpty)
        #expect(try Self.populateRatioProns("1 :2", outputType: .pronunciation).isEmpty)
    }
}
