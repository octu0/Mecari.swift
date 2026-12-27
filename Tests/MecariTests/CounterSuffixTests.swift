import Testing
@testable import Mecari

@Suite
struct CounterSuffixTests {
    private static func buildHonCounterVerbalizerBytes() -> [UInt8] {
        var builder = TestFlatBufferBuilder()

        // Word entry: "本" with reading "ほん" and unidic category "本".
        let honReading = builder.writeString("ほん")
        let honCat = builder.writeString("本")
        let wordTable = builder.writeTable([
            .offset(honReading),
            .offset(honCat),
            .none
        ])
        let wordsVec = builder.writeOffsetsVector([wordTable])
        let honKey = builder.writeString("本")
        let mapEntry = builder.writeTable([
            .offset(honKey),
            .offset(wordsVec)
        ])
        let mapEntriesVec = builder.writeOffsetsVector([mapEntry])
        let mapTable = builder.writeTable([.offset(mapEntriesVec)])

        // Matchers for "本":
        // - val = 1 (いち -> いっ + devoice ぽん, sokuon = 1, suf = 2)
        // - val = 3 (さん + voice ぼん, suf = 1)
        // - val = 100 (ひゃく/びゃく -> ひゃっ/びゃっ + devoice ぽん, sokuon = 1, suf = 2)
        // - val = 101 (せん/ぜん + voice ぼん, suf = 1)
        let m1 = builder.writeTable([.uint8(1), .uint8(1), .none, .uint8(2), .none, .uint8(0)])
        let m3 = builder.writeTable([.uint8(3), .uint8(0), .none, .uint8(1), .none, .uint8(0)])
        let m100 = builder.writeTable([.uint8(100), .uint8(1), .none, .uint8(2), .none, .uint8(0)])
        let m101 = builder.writeTable([.uint8(101), .uint8(0), .none, .uint8(1), .none, .uint8(0)])
        let matchersVec = builder.writeOffsetsVector([m1, m3, m100, m101])
        let unidicValueTable = builder.writeTable([.offset(matchersVec)])
        let unidicValuesVec = builder.writeOffsetsVector([unidicValueTable])

        let unidicKeyStr = builder.writeString("本")
        let unidicKeyEntry = builder.writeTable([
            .offset(unidicKeyStr),
            .uint32(0)
        ])
        let unidicKeysVec = builder.writeOffsetsVector([unidicKeyEntry])

        let emptyVec = builder.writeOffsetsVector([])
        let rulesTable = builder.writeTable([
            .offset(emptyVec),
            .offset(emptyVec),
            .offset(unidicKeysVec),
            .offset(unidicValuesVec),
            .offset(emptyVec)
        ])
        let root = builder.writeTable([
            .offset(mapTable),
            .offset(rulesTable)
        ])
        return builder.finish(rootTableOffset: root, identifier: "SWV0")
    }

    // Verifies `NumPronSuffix.sen` matching voiced `ぜん` (`3000本` -> `さんぜんぼん`) and Tenji standalone kanji power counter sandhi (`2千本` -> `にせんぼん`).
    @Test
    func appliesCounterSandhiForVoicedZenAndTenjiKanjiPowerNodes() throws {
        let swvBytes = Self.buildHonCounterVerbalizerBytes()
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([
            ("千", [[PronPart.plain("せん")]]),
            ("本", [[PronPart.plain("ほん")]])
        ])

        try swvBytes.withUnsafeBytes { swvRaw in
            try lexBytes.withUnsafeBytes { lexRaw in
                let verbalizer = try SuffixWordVerbalizer(table: FlatTable.root(of: swvRaw))
                let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))

                // 3000本 -> 3000 ends with `さんぜん`, matcher 101 voices `ほん` -> `ぼん`.
                var pop3000 = Populator(
                    lattice: Lattice(MecariText("3000本")),
                    outputType: .pronunciation,
                    lexicon: lexicon,
                    suffixWords: verbalizer,
                    money: nil,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                pop3000.populateAll()
                let honProns3000 = pop3000.lattice.beginNodes[4].map { pop3000.lattice.nodes[$0].concatenatedPron() }
                #expect(honProns3000.contains("ぼん"))

                // Tenji mode: `2千本` keeps `千` as a dictionary node, and `isStandaloneKanjiPowerNode` triggers `ほん` -> `ぼん`.
                var popTenji = Populator(
                    lattice: Lattice(MecariText("2千本")),
                    outputType: .tenji,
                    lexicon: lexicon,
                    suffixWords: verbalizer,
                    money: nil,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                popTenji.populateAll()
                let honPronsTenji = popTenji.lattice.beginNodes[2].map { popTenji.lattice.nodes[$0].concatenatedPron() }
                #expect(honPronsTenji.contains("ぼん"))

                #expect(verbalizer.counterSuffixType(suffix: "本", reading: "ほん") == "本")
                #expect(verbalizer.counterSuffixType(suffix: "個", reading: "こ") == nil)
            }
        }
    }

    // Protects direct scalar decimal-fraction digit counting and UTF-8 byte-level sandhi node classification for `何`, `数`, and `いく`.
    @Test
    func countsDecimalFractionDigitsAndMatchesByteLevelSandhiNodes() throws {
        var builder = TestFlatBufferBuilder()
        let honReading = builder.writeString("ほん")
        let honCat = builder.writeString("本")
        let wordTable = builder.writeTable([.offset(honReading), .offset(honCat), .none])
        let wordsVec = builder.writeOffsetsVector([wordTable])
        let honKey = builder.writeString("本")
        let mapEntry = builder.writeTable([.offset(honKey), .offset(wordsVec)])
        let mapTable = builder.writeTable([.offset(builder.writeOffsetsVector([mapEntry]))])

        // Matcher for val = 1 (`いち` -> `いっ` + `ぽん`) restricted to `decimalFractionDigitsCountLt = 2` (1 fraction digit allowed, 2 rejected), plus val = 92 (`なん` -> `ぼん`).
        let mFrac = builder.writeTable([.uint8(1), .uint8(1), .none, .uint8(2), .none, .uint8(2)])
        let mNan = builder.writeTable([.uint8(92), .uint8(0), .none, .uint8(1), .none, .uint8(0)])
        let unidicValueTable = builder.writeTable([.offset(builder.writeOffsetsVector([mFrac, mNan]))])
        let unidicKeyEntry = builder.writeTable([.offset(builder.writeString("本")), .uint32(0)])
        let emptyVec = builder.writeOffsetsVector([])
        let rulesTable = builder.writeTable([
            .offset(emptyVec),
            .offset(emptyVec),
            .offset(builder.writeOffsetsVector([unidicKeyEntry])),
            .offset(builder.writeOffsetsVector([unidicValueTable])),
            .offset(emptyVec)
        ])
        let swvBytes = builder.finish(
            rootTableOffset: builder.writeTable([.offset(mapTable), .offset(rulesTable)]),
            identifier: "SWV0"
        )
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([
            ("何", [[PronPart.plain("なん")]]),
            ("数", [[PronPart.plain("すーいち")]]),
            ("いく", [[PronPart.plain("いくいち")]]),
            ("本", [[PronPart.plain("ほん")]])
        ])

        try swvBytes.withUnsafeBytes { swvRaw in
            try lexBytes.withUnsafeBytes { lexRaw in
                let verbalizer = try SuffixWordVerbalizer(table: FlatTable.root(of: swvRaw))
                let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))

                // `0.1本` has 1 fraction digit (< 2), triggering `ぽん`.
                var popOneFrac = Populator(
                    lattice: Lattice(MecariText("0.1本")),
                    outputType: .pronunciation,
                    lexicon: lexicon,
                    suffixWords: verbalizer,
                    money: nil,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                popOneFrac.populateAll()
                let pronsOneFrac = popOneFrac.lattice.beginNodes[3].map { popOneFrac.lattice.nodes[$0].concatenatedPron() }
                #expect(pronsOneFrac.contains("ぽん"))

                // `0.21本` has 2 fraction digits (not < 2), keeping `ほん` without `ぽん`.
                var popTwoFrac = Populator(
                    lattice: Lattice(MecariText("0.21本")),
                    outputType: .pronunciation,
                    lexicon: lexicon,
                    suffixWords: verbalizer,
                    money: nil,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                popTwoFrac.populateAll()
                let pronsTwoFrac = popTwoFrac.lattice.beginNodes[4].map { popTwoFrac.lattice.nodes[$0].concatenatedPron() }
                #expect(pronsTwoFrac == ["ほん"])

                for query in ["何本", "数本", "いく本"] {
                    var popWord = Populator(
                        lattice: Lattice(MecariText(query)),
                        outputType: .pronunciation,
                        lexicon: lexicon,
                        suffixWords: verbalizer,
                        money: nil,
                        timeZoneData: nil,
                        foreignToKana: nil
                    )
                    popWord.populateAll()
                    let boundary = popWord.lattice.size() - 1
                    let sufProns = popWord.lattice.beginNodes[boundary].map { popWord.lattice.nodes[$0].concatenatedPron() }
                    #expect(sufProns.contains("ぼん") || sufProns.contains("ぽん"))
                }
            }
        }
    }
}
