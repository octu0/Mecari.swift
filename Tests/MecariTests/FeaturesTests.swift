import Testing
@testable import Mecari

@Suite
struct FeaturesTests {
    // Verifies precomputed nearest-letter distances and salient substring occurrence distances.
    @Test
    func computesCodePointAndSalientSubstringDistances() throws {
        let distances = CodePointDistances(count: 5) { index in
            index == 1 || index == 3
        }
        #expect(distances.left[0] == nil)
        #expect(distances.right[0] == 1)
        #expect(distances.left[1] == 0)
        #expect(distances.right[1] == 0)
        #expect(distances.left[2] == 1)
        #expect(distances.right[2] == 1)
        #expect(distances.left[4] == 1)
        #expect(distances.right[4] == nil)

        let trieBytes = TestBinaryBuilders.encodeMarisaTrie(["電話", "番号"])
        try trieBytes.withUnsafeBytes { raw in
            let trie = try MarisaTrie(bytes: raw)
            let text = MecariText("電話番号9")
            let salient = SubstringDistances(trie: trie, text: text)
            #expect(salient.substrings.count == 2)
            #expect(salient.substrings[0].precedingDistance(from: 4) == 4)
            #expect(salient.substrings[1].precedingDistance(from: 4) == 2)
            #expect(salient.substrings[1].followingDistance(from: 0) == 2)
        }
    }

    // Verifies vowel-to-consonant ratio bucketing across zero, infinity, unity, sub-unity, and super-unity ratios.
    @Test
    func bucketsVowelToConsonantRatios() {
        #expect(FeatureExtractor.ratioBucket(vowels: 0, consonants: 3) == "0")
        #expect(FeatureExtractor.ratioBucket(vowels: 2, consonants: 0) == "inf")
        #expect(FeatureExtractor.ratioBucket(vowels: 2, consonants: 2) == "1")
        #expect(FeatureExtractor.ratioBucket(vowels: 1, consonants: 4) == "(1/5, 1/4]")
        #expect(FeatureExtractor.ratioBucket(vowels: 4, consonants: 1) == "1 + (1/5, 1/4]")
    }

    // Verifies dot-product scoring, diagnostic key collection, and `INTEGER_OR_DIGIT` semiotic feature emission.
    @Test
    func extractsFeaturesAndAccumulatesExactLinearWeights() throws {
        let extractorBytes = TestBinaryBuilders.encodeFeatureExtractorFlatBuffer(
            stringFeatures: [
                ("W:東京", 2.5),
                ("WR:東京/とうきょう", 1.25),
                ("S:INTEGER_OR_DIGIT", 3.0),
                ("SALIENT:>=-32:電話:INTEGER_OR_DIGIT", 4.0)
            ],
            leftContextWidth: 2,
            version: 3,
            salientTokens: ["電話"]
        )

        try extractorBytes.withUnsafeBytes { raw in
            let extractor = try FeatureExtractor(table: FlatTable.root(of: raw))

            var tokyoLattice = Lattice(MecariText("東京"))
            let tokyoID = tokyoLattice.insert(begin: 0, surfaceBegin: 0, end: 2)
            tokyoLattice.nodes[tokyoID].parts = [PronPart.plain("とうきょう")]
            extractor.scoreAll(&tokyoLattice)
            #expect(tokyoLattice.nodes[tokyoID].score == 3.75)

            let global = extractor.analyzeGlobal(tokyoLattice)
            var collector = FeatureDebugCollector(indexer: extractor.indexer)
            extractor.populateFeatures(
                in: tokyoLattice,
                nodeID: tokyoID,
                global: global,
                into: &collector
            )
            #expect(collector.score == 3.75)
            #expect(collector.matchedKeys.contains("W:東京\t1.0"))
            #expect(collector.matchedKeys.contains("WR:東京/とうきょう\t1.0"))

            var digitLattice = Lattice(MecariText("電話5"))
            let telID = digitLattice.insert(begin: 0, surfaceBegin: 0, end: 2)
            digitLattice.nodes[telID].parts = [PronPart.plain("でんわ")]
            let fiveID = digitLattice.insert(begin: 2, surfaceBegin: 2, end: 3)
            digitLattice.nodes[fiveID].parts = [PronPart.plain("ご")]
            digitLattice.nodes[fiveID].semioticType = SemioticType.integer.rawValue

            #expect(extractor.semioticTypeString(digitLattice, nodeID: fiveID) == "INTEGER_OR_DIGIT")
            extractor.scoreAll(&digitLattice)
            #expect(digitLattice.nodes[fiveID].score == 7.0)

            var urlLattice = Lattice(MecariText("google.com:443"))
            let domainID = urlLattice.insert(begin: 0, surfaceBegin: 0, end: 10)
            urlLattice.nodes[domainID].parts = [PronPart.plain("ぐーぐる"), PronPart.plain("どっと"), PronPart.plain("こむ")]
            urlLattice.nodes[domainID].attributes.insert(.aswd)
            let portID = urlLattice.insert(begin: 11, surfaceBegin: 11, end: 14)
            urlLattice.nodes[portID].parts = [PronPart.plain("よんひゃく"), PronPart.plain("よんじゅう"), PronPart.plain("さん")]
            urlLattice.nodes[portID].semioticType = SemioticType.integer.rawValue

            let urlGlobal = extractor.analyzeGlobal(urlLattice)
            var urlCollector = FeatureDebugCollector(
                indexer: try {
                    let urlFeatBytes = TestBinaryBuilders.encodeFeatureExtractorFlatBuffer(
                        stringFeatures: [
                            ("ASWD:URL_DOMAIN", 2.0),
                            ("google.com/ぐーぐる どっと こむ:URL_DOMAIN", 4.0),
                            ("INTEGER:URL_PORT", 6.0)
                        ],
                        leftContextWidth: 2,
                        version: 3,
                        salientTokens: []
                    )
                    return try urlFeatBytes.withUnsafeBytes { uRaw in
                        try FeatureExtractor(table: FlatTable.root(of: uRaw)).indexer
                    }
                }()
            )
            extractor.populateFeatures(
                in: urlLattice,
                nodeID: domainID,
                global: urlGlobal,
                into: &urlCollector
            )
            #expect(urlCollector.matchedKeys.contains("ASWD:URL_DOMAIN\t0.5"))
            #expect(urlCollector.matchedKeys.contains("google.com/ぐーぐる どっと こむ:URL_DOMAIN\t0.5"))

            var portCollector = FeatureDebugCollector(indexer: urlCollector.indexer)
            extractor.populateFeatures(
                in: urlLattice,
                nodeID: portID,
                global: urlGlobal,
                into: &portCollector
            )
            #expect(portCollector.matchedKeys.contains("INTEGER:URL_PORT\t0.5"))
        }
    }

    // Verifies ambiguous-span pruning skips unambiguous and unreachable nodes while preserving decoded paths, inner character n-grams, context windows, and dash/sandhi keys.
    @Test
    func prunesUnambiguousAndUnreachableSpansAndEmitsContextAndDashFeatures() throws {
        let extractorBytes = TestBinaryBuilders.encodeFeatureExtractorFlatBuffer(
            stringFeatures: [
                ("W:今日", 3.0),
                ("WR:行く/いく", 6.0),
                ("WR:行く/ゆく", 1.5),
                ("W:日", 2.0),
                ("W:幽霊", 99.0),
                ("BSS-2_3:日は行", 5.0),
                ("ESS-1_2:く日", 4.0),
                ("ESS0_2:日で", 3.0),
                ("W-1:行く+いく/は", 2.5),
                ("W+1:行く+いく/日", 2.5),
                ("W2+0:行く+いく/は/日", 3.5),
                ("SALIENT:>=-32:〒:-/の", 8.0),
                ("CNT_S_NUM", 1.0),
                ("CNT_S_SUF_L1+SP:3+本/ぼん", 7.0)
            ],
            leftContextWidth: 2,
            version: 3,
            salientTokens: ["〒"]
        )

        try extractorBytes.withUnsafeBytes { raw in
            let extractor = try FeatureExtractor(table: FlatTable.root(of: raw))

            // 1. Fully unambiguous lattice: scoreAmbiguous must skip scoring completely while decoding the unique path.
            var uniqueLattice = Lattice(MecariText("今日は"))
            let uniqueKyoo = uniqueLattice.insert(begin: 0, surfaceBegin: 0, end: 2)
            uniqueLattice.nodes[uniqueKyoo].parts = [PronPart.plain("きょう")]
            let uniqueWa = uniqueLattice.insert(begin: 2, surfaceBegin: 2, end: 3)
            uniqueLattice.nodes[uniqueWa].parts = [PronPart.plain("わ")]

            var uniqueAll = uniqueLattice
            extractor.scoreAll(&uniqueAll)
            #expect(uniqueAll.nodes[uniqueKyoo].score == 3.0)

            extractor.scoreAmbiguous(&uniqueLattice)
            #expect(uniqueLattice.nodes[uniqueKyoo].score == 0.0)
            #expect(uniqueLattice.nodes[uniqueWa].score == 0.0)
            #expect(uniqueLattice.decode() == uniqueAll.decode())

            // 2. Mixed lattice ("今日は行く日です", length 8): unambiguous prefix [0,3), ambiguous span [3,5), unambiguous suffix [5,8), plus dead-end unreachable node at [3,4).
            var mixedLattice = Lattice(MecariText("今日は行く日です"))
            let kyooID = mixedLattice.insert(begin: 0, surfaceBegin: 0, end: 2)
            mixedLattice.nodes[kyooID].parts = [PronPart.plain("きょう")]
            let waID = mixedLattice.insert(begin: 2, surfaceBegin: 2, end: 3)
            mixedLattice.nodes[waID].parts = [PronPart.plain("わ")]
            let ikuID = mixedLattice.insert(begin: 3, surfaceBegin: 3, end: 5)
            mixedLattice.nodes[ikuID].parts = [PronPart.plain("いく")]
            let yukuID = mixedLattice.insert(begin: 3, surfaceBegin: 3, end: 5)
            mixedLattice.nodes[yukuID].parts = [PronPart.plain("ゆく")]
            let deadEndID = mixedLattice.insert(begin: 3, surfaceBegin: 3, end: 4)
            mixedLattice.nodes[deadEndID].parts = [PronPart.plain("ゆ")]
            let hiID = mixedLattice.insert(begin: 5, surfaceBegin: 5, end: 6)
            mixedLattice.nodes[hiID].parts = [PronPart.plain("ひ")]
            let desuID = mixedLattice.insert(begin: 6, surfaceBegin: 6, end: 8)
            mixedLattice.nodes[desuID].parts = [PronPart.plain("です")]

            var mixedAll = mixedLattice
            extractor.scoreAll(&mixedAll)
            extractor.scoreAmbiguous(&mixedLattice)

            #expect(mixedLattice.nodes[kyooID].score == 0.0)
            #expect(mixedLattice.nodes[hiID].score == 0.0)
            #expect(mixedLattice.nodes[deadEndID].score == 0.0)
            #expect(mixedLattice.nodes[ikuID].score == mixedAll.nodes[ikuID].score)
            #expect(mixedLattice.nodes[yukuID].score == mixedAll.nodes[yukuID].score)
            #expect(mixedLattice.decode() == mixedAll.decode())
            #expect(mixedLattice.decode() == [kyooID, waID, ikuID, hiID, desuID])

            let mixedGlobal = extractor.analyzeGlobal(mixedLattice)
            var ikuCollector = FeatureDebugCollector(indexer: extractor.indexer)
            extractor.populateFeatures(
                in: mixedLattice,
                nodeID: ikuID,
                global: mixedGlobal,
                into: &ikuCollector
            )
            #expect(ikuCollector.matchedKeys.contains("BSS-2_3:日は行\t0.1"))
            #expect(ikuCollector.matchedKeys.contains("ESS-1_2:く日\t0.1"))
            #expect(ikuCollector.matchedKeys.contains("ESS0_2:日で\t0.1"))
            #expect(ikuCollector.matchedKeys.contains("W-1:行く+いく/は\t0.5"))
            #expect(ikuCollector.matchedKeys.contains("W+1:行く+いく/日\t0.5"))
            #expect(ikuCollector.matchedKeys.contains("W2+0:行く+いく/は/日\t0.5"))

            // 3. Dash between digits with salient indicator and counter-sandhi number/suffix pair.
            var dashLattice = Lattice(MecariText("〒1-3本"))
            let markID = dashLattice.insert(begin: 0, surfaceBegin: 0, end: 1)
            dashLattice.nodes[markID].parts = [PronPart.plain("ゆうびん")]
            let oneID = dashLattice.insert(begin: 1, surfaceBegin: 1, end: 2)
            dashLattice.nodes[oneID].parts = [PronPart.plain("いち")]
            dashLattice.nodes[oneID].semioticType = SemioticType.integer.rawValue
            let dashID = dashLattice.insert(begin: 2, surfaceBegin: 2, end: 3)
            dashLattice.nodes[dashID].parts = [PronPart.plain("の")]
            let threeID = dashLattice.insert(begin: 3, surfaceBegin: 3, end: 4)
            threeLatticeConfigureSandhi(&dashLattice, numID: threeID)
            let honID = dashLattice.insert(begin: 4, surfaceBegin: 4, end: 5)
            dashLattice.nodes[honID].parts = [PronPart.plain("ぼん")]
            dashLattice.nodes[honID].attributes.insert(.counterSandhiSuffix)

            let dashGlobal = extractor.analyzeGlobal(dashLattice)
            var dashCollector = FeatureDebugCollector(indexer: extractor.indexer)
            extractor.populateFeatures(
                in: dashLattice,
                nodeID: dashID,
                global: dashGlobal,
                into: &dashCollector
            )
            #expect(dashCollector.matchedKeys.contains("SALIENT:>=-32:〒:-/の\t1.0"))

            var sufCollector = FeatureDebugCollector(indexer: extractor.indexer)
            extractor.populateFeatures(
                in: dashLattice,
                nodeID: honID,
                global: dashGlobal,
                into: &sufCollector
            )
            #expect(sufCollector.matchedKeys.contains("CNT_S_SUF_L1+SP:3+本/ぼん\t1.0"))
        }
    }

    private func threeLatticeConfigureSandhi(_ lattice: inout Lattice, numID: Int) {
        lattice.nodes[numID].parts = [PronPart.plain("さん")]
        lattice.nodes[numID].semioticType = SemioticType.integer.rawValue
        lattice.nodes[numID].attributes.insert(.counterSandhiNumber)
    }
}
