import Testing
@testable import Mecari

@Suite
struct PopulatorTests {
    // Verifies boundary restrictions (Latin word integrity, CamelCase split, small kana attachment, ZWJ) and iteration mark `々` constraint propagation.
    @Test
    func enforcesScriptAndKanaBoundariesAndPopulatesIterationMark() throws {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([
            ("人", [[PronPart.plain("ひと")], [PronPart.plain("じん")]])
        ])
        try lexBytes.withUnsafeBytes { lexRaw in
            let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))

            var camelPop = Populator(
                lattice: Lattice(MecariText("iPhoneしゃ")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            camelPop.populateValidBoundaries()
            // "i" | "Phone" allows boundary at index 1, forbids inside "Phone" (2..5), allows at 6, forbids before small "ゃ" (7).
            #expect(camelPop.validBoundaries[1])
            #expect(camelPop.validBoundaries[2] != true)
            #expect(camelPop.validBoundaries[6])
            #expect(camelPop.validBoundaries[7] != true)

            var zwjPop = Populator(
                lattice: Lattice(MecariText("👨\u{200D}👩")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            zwjPop.populateValidBoundaries()
            #expect(zwjPop.validBoundaries[1] != true)
            #expect(zwjPop.validBoundaries[2] != true)

            var iterPop = Populator(
                lattice: Lattice(MecariText("人々")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            iterPop.populateAll()
            let secondPosProns = iterPop.lattice.beginNodes[1].map { iterPop.lattice.nodes[$0].concatenatedPron() }
            #expect(secondPosProns.contains("ひと"))
            #expect(secondPosProns.contains("じん"))
        }
    }

    // Verifies that single-apostrophe possessive `'s` tokens (such as `Obama's`) are not merged into one OOV span when `'s` is in the lexicon.
    @Test
    func splitsPossessiveSFromUnknownTitleCaseStem() throws {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([
            ("'s", [[PronPart.plain("ず")]])
        ])
        let ftkBytes = try TestBinaryBuilders.encodeForeignToKanaFlatBuffer(
            vocabularyEntries: [("a", ["a"])],
            stringFeatures: [],
            edgeFeatures: []
        )

        try lexBytes.withUnsafeBytes { lexRaw in
            try ftkBytes.withUnsafeBytes { ftkRaw in
                let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))
                let ftk = try ForeignToKana(table: FlatTable.root(of: ftkRaw))

                var pop = Populator(
                    lattice: Lattice(MecariText("Obama's")),
                    outputType: .pronunciation,
                    lexicon: lexicon,
                    suffixWords: nil,
                    money: nil,
                    timeZoneData: nil,
                    foreignToKana: ftk
                )
                pop.populateAll()

                let bestIDs = pop.lattice.decode()
                let surfaces = bestIDs.map { pop.lattice.surface(of: $0) }
                let readings = bestIDs.map { pop.lattice.nodes[$0].concatenatedPron() }
                #expect(surfaces == ["Obama", "'s"])
                #expect(readings == ["おばま", "ず"])

                // Inside a URL span, 5+ letter lowercase words that are not ordinary LSEQ candidates still receive an LSEQ candidate node.
                var urlPop = Populator(
                    lattice: Lattice(MecariText("abcde.com")),
                    outputType: .pronunciation,
                    lexicon: lexicon,
                    suffixWords: nil,
                    money: nil,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                urlPop.populateAll()
                let hasDomainLSEQ = urlPop.lattice.beginNodes[0].contains { id in
                    urlPop.lattice.surface(of: id) == "abcde"
                        && urlPop.lattice.nodes[id].attributes.contains(.lseq)
                }
                #expect(hasDomainLSEQ)
            }
        }
    }

    // Verifies invalid geminate edge removal (`せっ -> あ` and sentence-final `っ` pruning, while preserving sole surviving paths) and `makeTraversable` gap repair.
    @Test
    func prunesInvalidGeminateEdgesAndRepairsDisconnectedLattice() throws {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([
            ("接", [[PronPart.plain("せつ")], [PronPart.plain("せっ")]]),
            ("あ", [[PronPart.plain("あ")]]),
            ("か", [[PronPart.plain("か")]]),
            ("独", [[PronPart.plain("どっ")]])
        ])

        try lexBytes.withUnsafeBytes { lexRaw in
            let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))

            // `せっ -> あ` is pruned because `あ` is not geminatable and `せつ` is also available.
            var vowelFollowing = Populator(
                lattice: Lattice(MecariText("接あ")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            vowelFollowing.populateAll()
            for id in vowelFollowing.lattice.beginNodes[0]
            where vowelFollowing.lattice.nodes[id].concatenatedPron() == "せっ" {
                vowelFollowing.lattice.nodes[id].score = 50.0
            }
            let vowelPath = vowelFollowing.lattice.decode()
            let vowelReadings = vowelPath.map { vowelFollowing.lattice.nodes[$0].concatenatedPron() }
            #expect(vowelReadings == ["せつ", "あ"])

            // `せっ -> か` is kept because `か` is geminatable.
            var consonantFollowing = Populator(
                lattice: Lattice(MecariText("接か")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            consonantFollowing.populateAll()
            for id in consonantFollowing.lattice.beginNodes[0]
            where consonantFollowing.lattice.nodes[id].concatenatedPron() == "せっ" {
                consonantFollowing.lattice.nodes[id].score = 50.0
            }
            let consonantPath = consonantFollowing.lattice.decode()
            let consonantReadings = consonantPath.map { consonantFollowing.lattice.nodes[$0].concatenatedPron() }
            #expect(consonantReadings == ["せっ", "か"])

            // Sentence-final `せっ` is deleted when `せつ` exists, whereas sole `どっ` is preserved.
            var finalWithAlt = Populator(
                lattice: Lattice(MecariText("接")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            finalWithAlt.populateAll()
            let finalAltReadings = finalWithAlt.lattice.beginNodes[0].map {
                finalWithAlt.lattice.nodes[$0].concatenatedPron()
            }
            #expect(finalAltReadings == ["せつ"])

            var finalSole = Populator(
                lattice: Lattice(MecariText("独")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            finalSole.populateAll()
            let solePath = finalSole.lattice.decode()
            #expect(solePath.count == 1)

            // Disconnected gap between manual nodes is repaired by `makeTraversable`.
            var disconnected = Populator(
                lattice: Lattice(MecariText("あ漢か")),
                outputType: .pronunciation,
                lexicon: lexicon,
                suffixWords: nil,
                money: nil,
                timeZoneData: nil,
                foreignToKana: nil
            )
            disconnected.populateValidBoundaries()
            disconnected.populateDictionaryMatches()
            #expect(disconnected.lattice.decode().isEmpty)
            disconnected.makeTraversable()
            let repairedPath = disconnected.lattice.decode()
            #expect(repairedPath.count == 3)
            #expect(repairedPath.map { disconnected.lattice.surface(of: $0) } == ["あ", "漢", "か"])
        }
    }
}
