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
}
