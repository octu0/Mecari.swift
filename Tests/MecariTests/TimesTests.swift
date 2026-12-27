import Testing
@testable import Mecari

@Suite
struct TimesTests {
    private static func buildTimeZoneDataBytes() throws -> [UInt8] {
        let keys = ["GMT", "JST", "PST", "UTC"]
        let trieBytes = TestBinaryBuilders.encodeMarisaTrie(keys)

        let definitions: [String: ([String], [String])] = [
            "JST": (["にほん_2", "ひょーじゅんじ_3"], ["日本", "標準時"]),
            "GMT": (["ぐりにっじ_3", "ひょーじゅんじ_3"], ["グリニッジ", "標準時"]),
            "UTC": (["きょうてー_0", "せかいじ_2"], ["協定", "世界時"]),
            "PST": ([], [])
        ]

        var ordered: [([String], [String])] = Array(repeating: ([], []), count: keys.count)
        try trieBytes.withUnsafeBytes { raw in
            let trie = try MarisaTrie(bytes: raw)
            for (symbol, pair) in definitions {
                let id = try #require(trie.lookup(symbol))
                ordered[id] = pair
            }
        }

        var builder = TestFlatBufferBuilder()
        var entryOffsets: [Int] = []
        for (verbs, spells) in ordered {
            let vVec = builder.writeStringsVector(verbs)
            let sVec = builder.writeStringsVector(spells)
            entryOffsets.append(
                builder.writeTable([
                    .offset(vVec),
                    .offset(sVec)
                ])
            )
        }
        let entriesVec = builder.writeOffsetsVector(entryOffsets)
        let trieVec = builder.writeBytesVector(trieBytes, alignment: 8)
        let root = builder.writeTable([
            .offset(entriesVec),
            .offset(trieVec)
        ])
        return builder.finish(rootTableOffset: root, identifier: "TZD0")
    }

    private static func populateTimeNodes(
        _ input: String,
        tzBytes: [UInt8],
        outputType: MecariOutputType
    ) throws -> [(type: Int, surface: String, pron: String)] {
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([("x", [[PronPart.plain("えっくす")]])])
        return try tzBytes.withUnsafeBytes { tzRaw in
            try lexBytes.withUnsafeBytes { lexRaw in
                let tzData = try TimeZoneData(table: FlatTable.root(of: tzRaw))
                let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))
                var pop = Populator(
                    lattice: Lattice(MecariText(input)),
                    outputType: outputType,
                    lexicon: lexicon,
                    suffixWords: nil,
                    money: nil,
                    timeZoneData: tzData,
                    foreignToKana: nil
                )
                pop.populateAfterDictionary()
                pop.finishSemiotics()
                return pop.lattice.nodes
                    .enumerated()
                    .filter { pair in
                        let node = pair.element
                        return node.deleted != true
                            && (node.semioticType == SemioticType.timeOfDay24.rawValue
                                || node.semioticType == SemioticType.timeOfDay12.rawValue)
                    }
                    .map { nodeId, node in
                        (
                            type: node.semioticType,
                            surface: pop.lattice.surface(of: nodeId),
                            pron: node.parts.map(\.pron).joined(separator: " ")
                        )
                    }
            }
        }
    }

    // Verifies 24h and 12h clock verbalization, Latin AM/PM affixes, `ごご` suppression, seconds, and `TimeZoneData` + UTC offset / LSEQ fallback.
    @Test
    func populatesClockTimesAmPmAndTimeZones() throws {
        let tzBytes = try Self.buildTimeZoneDataBytes()

        let basic = try Self.populateTimeNodes("15:30", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(basic.count == 2)
        #expect(basic[0].type == SemioticType.timeOfDay24.rawValue)
        #expect(basic[0].pron == "じゅー ご じ さん じゅっ ぷん")
        #expect(basic[1].type == SemioticType.timeOfDay12.rawValue)
        #expect(basic[1].pron == "ごご さん じ さん じゅっ ぷん")

        let pmPrefix = try Self.populateTimeNodes("PM 2:30", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(pmPrefix.count == 1)
        #expect(pmPrefix[0].surface == "PM 2:30")
        #expect(pmPrefix[0].type == SemioticType.timeOfDay12.rawValue)
        #expect(pmPrefix[0].pron == "ごご に じ さん じゅっ ぷん")

        let pmDotSuffix = try Self.populateTimeNodes("4:08 p.m.", tzBytes: tzBytes, outputType: .reading)
        #expect(pmDotSuffix.count == 1)
        #expect(pmDotSuffix[0].surface == "4:08 p.m.")
        #expect(pmDotSuffix[0].pron == "ごご よ じ はっ ぷん")

        let jpGogo = try Self.populateTimeNodes("ごご12:30", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(jpGogo.count == 1)
        #expect(jpGogo[0].type == SemioticType.timeOfDay24.rawValue)

        let seconds = try Self.populateTimeNodes("0:01:11", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(seconds[0].pron == "れー じ いっ ぷん じゅー いち びょー")

        let jst = try Self.populateTimeNodes("12:30 JST", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(jst.count == 1)
        #expect(jst[0].surface == "12:30 JST")
        #expect(jst[0].pron == "にほん ひょーじゅんじ じゅー に じ さん じゅっ ぷん")

        let gmtOffset = try Self.populateTimeNodes("12:30 GMT-05:30", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(gmtOffset.count == 1)
        #expect(gmtOffset[0].pron == "ぐりにっじ ひょーじゅんじ まいなす ご じ はん じゅー に じ さん じゅっ ぷん")

        let pstFallback = try Self.populateTimeNodes("09:00 PST", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(pstFallback.count == 1)
        #expect(pstFallback[0].pron == "く じ ぴー えす てぃー")

        let invalid = try Self.populateTimeNodes("99:10:10", tzBytes: tzBytes, outputType: .pronunciation)
        #expect(invalid.isEmpty)
    }
}
