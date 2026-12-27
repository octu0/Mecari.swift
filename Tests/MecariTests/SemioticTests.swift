import Testing
@testable import Mecari

@Suite
struct SemioticTests {
    private static func makeEmptyPopulator(text: String, outputType: MecariOutputType) throws -> Populator {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([(" dummy ", [[PronPart.plain("だみー")]])])
        let lexicon = try lexBytes.withUnsafeBytes { raw in
            try Lexicon(table: FlatTable.root(of: raw))
        }
        return Populator(
            lattice: Lattice(MecariText(text)),
            outputType: outputType,
            lexicon: lexicon,
            suffixWords: nil,
            money: nil,
            timeZoneData: nil,
            foreignToKana: nil
        )
    }

    // Verifies Tenji-specific `いっせん` dual candidate adjacent to myriad powers, middle-dot kanji decimal dual population, and suppression of `DIGITS_EN`.
    @Test
    func populatesTenjiSpecificNumberCandidates() throws {
        var myriadPop = try Self.makeEmptyPopulator(text: "2万1000", outputType: .tenji)
        let myriadSpans = NumericSpans.findPureSubMyriadOnly(in: myriadPop.lattice.text)
        myriadPop.populateNumbers(myriadSpans)

        let thousandNodes = myriadPop.lattice.beginNodes[2].map { myriadPop.lattice.nodes[$0] }
        let integerProns = thousandNodes
            .filter { $0.semioticType == SemioticType.integer.rawValue }
            .map { $0.concatenatedPron() }
        #expect(integerProns == ["せん", "いっせん"])
        #expect(thousandNodes.contains(where: { $0.semioticType == SemioticType.digitsEn.rawValue }) != true)

        var nonNumericMyriadPop = try Self.makeEmptyPopulator(text: "東京1000円", outputType: .tenji)
        nonNumericMyriadPop.populateNumbers(NumericSpans.findPureSubMyriadOnly(in: nonNumericMyriadPop.lattice.text))
        let tokyoThousandProns = nonNumericMyriadPop.lattice.beginNodes[2]
            .map { nonNumericMyriadPop.lattice.nodes[$0] }
            .filter { $0.semioticType == SemioticType.integer.rawValue }
            .map { $0.concatenatedPron() }
        #expect(tokyoThousandProns == ["せん"])

        var dotPop = try Self.makeEmptyPopulator(text: "二・二六事件", outputType: .tenji)
        dotPop.populateNumbers(NumericSpans.findPureSubMyriadOnly(in: dotPop.lattice.text))
        let hasFullDecimal = dotPop.lattice.beginNodes[0].contains { id in
            dotPop.lattice.nodes[id].end == 4 && dotPop.lattice.nodes[id].semioticType == SemioticType.decimal.rawValue
        }
        let hasSplitHead = dotPop.lattice.beginNodes[0].contains { id in
            dotPop.lattice.nodes[id].end == 1 && dotPop.lattice.nodes[id].semioticType == SemioticType.integer.rawValue
        }
        let hasSplitTail = dotPop.lattice.beginNodes[2].contains { id in
            dotPop.lattice.nodes[id].end == 4 && dotPop.lattice.nodes[id].semioticType == SemioticType.integer.rawValue
        }
        #expect(hasFullDecimal)
        #expect(hasSplitHead)
        #expect(hasSplitTail)
    }

    // Ensures `finishSemiotics` deletes `*` nodes marked for deletion and orphaned sub-span nodes within semiotic ranges.
    @Test
    func cleansUpMarkedAndIncompleteNodesWithinSemioticSpan() throws {
        var pop = try Self.makeEmptyPopulator(text: "0.5", outputType: .pronunciation)
        let dotNode = pop.lattice.insert(begin: 1, surfaceBegin: 1, end: 2)
        pop.lattice.nodes[dotNode].parts = [PronPart.plain("てん")]

        pop.populateNumbers(NumericSpans.findAll(in: pop.lattice.text))
        pop.finishSemiotics()

        #expect(pop.lattice.nodes[dotNode].deleted)
        #expect(pop.lattice.beginNodes[1].isEmpty)
    }
}
