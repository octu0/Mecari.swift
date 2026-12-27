import Testing
@testable import Mecari

@Suite
struct MoneyTests {
    private static func buildMonetaryDataBytes() throws -> [UInt8] {
        var builder = TestFlatBufferBuilder()

        let usdISO = builder.writeString("USD")
        let usdCountry = builder.writeString("べー_1 どる_1")
        let usdPlain = builder.writeString("どる_1")
        let usdSub = builder.writeString("せんと_1")
        let usdTable = builder.writeTable([
            .offset(usdISO),
            .uint8(0),
            .offset(usdCountry),
            .offset(usdPlain),
            .none,
            .offset(usdSub),
            .uint8(0)
        ])

        let gbpISO = builder.writeString("GBP")
        let gbpPlain = builder.writeString("ぽんど_1")
        let gbpSub = builder.writeString("ぺんす_1")
        let gbpTable = builder.writeTable([
            .offset(gbpISO),
            .uint8(0),
            .none,
            .offset(gbpPlain),
            .none,
            .offset(gbpSub),
            .uint8(0)
        ])

        let jpyISO = builder.writeString("JPY")
        let jpyPlain = builder.writeString("えん_1")
        let jpyTable = builder.writeTable([
            .offset(jpyISO),
            .uint8(0),
            .none,
            .offset(jpyPlain),
            .none,
            .none,
            .uint8(0)
        ])

        let currenciesVec = builder.writeOffsetsVector([usdTable, gbpTable, jpyTable])

        let forwardKeys = ["$", "£", "円"]
        let forwardTrieBytes = TestBinaryBuilders.encodeMarisaTrie(forwardKeys)
        let reverseTrieBytes = TestBinaryBuilders.encodeMarisaTrieBytes(forwardKeys.map { Array($0.utf8).reversed() })

        var forwardSymbols = Array(repeating: (UInt16(0), UInt8(0)), count: 3)
        var reverseSymbols = Array(repeating: (UInt16(0), UInt8(0)), count: 3)
        let meta: [(String, UInt16, UInt8)] = [
            ("$", 0, 0),
            ("£", 1, 2),
            ("円", 2, 2)
        ]
        try forwardTrieBytes.withUnsafeBytes { fRaw in
            try reverseTrieBytes.withUnsafeBytes { rRaw in
                let fTrie = try MarisaTrie(bytes: fRaw)
                let rTrie = try MarisaTrie(bytes: rRaw)
                for (sym, currIdx, cType) in meta {
                    let fID = try #require(fTrie.lookup(sym))
                    let rID = try #require(rTrie.lookupBytes(Array(sym.utf8).reversed()))
                    forwardSymbols[fID] = (currIdx, cType)
                    reverseSymbols[rID] = (currIdx, cType)
                }
            }
        }

        func packStructs(_ items: [(UInt16, UInt8)]) -> [UInt8] {
            var raw: [UInt8] = []
            for (currIdx, cType) in items {
                TestBinaryBuilders.appendUInt16LE(currIdx, to: &raw)
                raw.append(cType)
                raw.append(0)
            }
            return raw
        }

        let fSymVec = builder.writeStructsVector(elementCount: 3, rawBytes: packStructs(forwardSymbols), alignment: 4)
        let fTrieVec = builder.writeBytesVector(forwardTrieBytes, alignment: 8)
        let rSymVec = builder.writeStructsVector(elementCount: 3, rawBytes: packStructs(reverseSymbols), alignment: 4)
        let rTrieVec = builder.writeBytesVector(reverseTrieBytes, alignment: 8)

        let root = builder.writeTable([
            .offset(currenciesVec),
            .offset(fSymVec),
            .offset(fTrieVec),
            .offset(rSymVec),
            .offset(rTrieVec),
            .uint16(3)
        ])
        return builder.finish(rootTableOffset: root, identifier: "MON0")
    }

    // Verifies currency prefix/suffix matching, unit/subunit sandhi across `.pronunciation` and `.reading`, and skipping in `.tenji`.
    @Test
    func verbalizesMonetaryAmountsAndAppliesReadingSandhi() throws {
        let monBytes = try Self.buildMonetaryDataBytes()
        let lexBytes = try TestBinaryBuilders.encodeLexiconFlatBuffer([("円", [[PronPart.plain("えん")]])])

        try monBytes.withUnsafeBytes { monRaw in
            try lexBytes.withUnsafeBytes { lexRaw in
                let monetary = try MonetaryData(table: FlatTable.root(of: monRaw))
                let lexicon = try Lexicon(table: FlatTable.root(of: lexRaw))

                // 4円 -> よえん, £10 -> じゅっぽんど even in `.reading` where 10 is `じゅう`.
                var gbpReadingPop = Populator(
                    lattice: Lattice(MecariText("£10")),
                    outputType: .reading,
                    lexicon: lexicon,
                    suffixWords: nil,
                    money: monetary,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                gbpReadingPop.populateAfterDictionary()
                let gbpProns = gbpReadingPop.lattice.beginNodes[0].map { gbpReadingPop.lattice.nodes[$0].concatenatedPron() }
                #expect(gbpProns.contains("じゅっぽんど"))

                // $0.20 in `.reading` -> にじゅっせんと (sandhi from `じゅう` -> `じゅっ`) and れいてんにどる.
                var usdReadingPop = Populator(
                    lattice: Lattice(MecariText("$0.20")),
                    outputType: .reading,
                    lexicon: lexicon,
                    suffixWords: nil,
                    money: monetary,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                usdReadingPop.populateAfterDictionary()
                let usdProns = usdReadingPop.lattice.beginNodes[0].map { usdReadingPop.lattice.nodes[$0].concatenatedPron() }
                #expect(usdProns.contains("にじゅっせんと"))
                #expect(usdProns.contains("れいてんにどる"))
                let usdSubunitNode = try #require(
                    usdReadingPop.lattice.beginNodes[0].first {
                        usdReadingPop.lattice.nodes[$0].concatenatedPron() == "にじゅっせんと"
                    }
                )
                #expect(usdReadingPop.lattice.nodes[usdSubunitNode].parts.last?.accents == [1])

                // Tenji mode skips `populateMoney`.
                var tenjiPop = Populator(
                    lattice: Lattice(MecariText("4円")),
                    outputType: .tenji,
                    lexicon: lexicon,
                    suffixWords: nil,
                    money: monetary,
                    timeZoneData: nil,
                    foreignToKana: nil
                )
                tenjiPop.populateAfterDictionary()
                let hasMoneyInTenji = tenjiPop.lattice.beginNodes[0].contains { id in
                    tenjiPop.lattice.nodes[id].semioticType == SemioticType.money.rawValue
                }
                #expect(hasMoneyInTenji != true)
            }
        }
    }
}
