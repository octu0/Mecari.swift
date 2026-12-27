import Foundation
import Testing
@testable import Mecari

@Suite
struct ForeignToKanaTests {
    private static func buildSyntheticFTK0Bytes() throws -> [UInt8] {
        try TestBinaryBuilders.encodeForeignToKanaFlatBuffer(
            vocabularyEntries: [
                ("c", ["kk", "k"]),
                ("at", ["kato"]),
                ("b", ["b"]),
                ("é", ["e-"])
            ],
            stringFeatures: [
                ("G(0,0)=[c|kk]", 10.0),
                ("G(0,0)=[c|k]", 1.0),
                ("G(0,0)=[at|kato]", 10.0),
                ("G(0,0)=[b|b]", 4.0),
                ("G(0,0)=[é|e-]", 4.0)
            ],
            edgeFeatures: []
        )
    }

    // Verifies G2P Viterbi decoding, constrained A* fallback when top Viterbi romaji is unconvertible, direct romaji shortcut, and ICU Latin transliteration fallback.
    @Test
    func transliteratesViaViterbiConstrainedSearchAndLatinFallback() throws {
        let ftkBytes = try Self.buildSyntheticFTK0Bytes()
        try ftkBytes.withUnsafeBytes { raw in
            let engine = try ForeignToKana(table: FlatTable.root(of: raw))

            // Top Viterbi path for "cat" is "kk" + "kato" = "kkkato" (score 20), which fails RomajiToKana;
            // constrained A* search must recover the second-best valid path "k" + "kato" = "kkato" -> "っかと".
            #expect(engine.convertToken("cat") == "っかと")
            #expect(engine.convertToken("bé") == "べー")
            #expect(engine.transliterate("tokyo cat bé") == ["ときょ", "っかと", "べー"])
            #expect(engine.transliterate("ка") == ["か"])
        }

        let romajiFallback = ForeignToKana.withoutModelData()
        #expect(romajiFallback.transliterate("mecari café naïve") == ["めかり", "かふぇ", "ないゔぇ"])
        #expect(romajiFallback.transliterate("Zürich") == nil)
    }

    // Verifies syllable estimation heuristics for silent trailing `-e` and syllabic `-le`.
    @Test
    func estimatesEnglishSyllableCounts() {
        #expect(ForeignToKana.estimateSyllableCount(Array("make".utf8)) == 1)
        #expect(ForeignToKana.estimateSyllableCount(Array("apple".utf8)) == 2)
        #expect(ForeignToKana.estimateSyllableCount(Array("tokyo".utf8)) == 2)
    }

    // Verifies public `ForeignToKanaModel` file mapping and identifier validation.
    @Test
    func loadsStandaloneFTK0FileAndRejectsInvalidIdentifier() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let validURL = tempDir.appendingPathComponent("mecari_ftk_valid_\(UUID().uuidString).bin")
        let invalidURL = tempDir.appendingPathComponent("mecari_ftk_invalid_\(UUID().uuidString).bin")
        let ftkBytes = try Self.buildSyntheticFTK0Bytes()
        try Data(ftkBytes).write(to: validURL)
        try Data([0x00, 0x00, 0x00, 0x00, 0x42, 0x41, 0x44, 0x30]).write(to: invalidURL)
        defer {
            try? FileManager.default.removeItem(at: validURL)
            try? FileManager.default.removeItem(at: invalidURL)
        }

        let model = try ForeignToKanaModel(modelPath: validURL.path)
        #expect(model.transliterate("cat") == ["っかと"])

        #expect(throws: MecariError.self) {
            try ForeignToKanaModel(modelPath: invalidURL.path)
        }
    }

    // Verifies 8-byte register FarmHash parity, radix-sorted Elias-Fano edge-weight sweep parity against direct lookup, SIMD16 ASCII normalization, and >8-byte InlineRomaji8 overflow.
    @Test
    func matchesRegisterFarmHashAndRadixSweepEdgeWeights() throws {
        let sampleValues: [UInt32] = [0, 1, 17, 458, 459, 65_535, 0x1234_5678, UInt32.max]
        for highVal in sampleValues {
            for lowVal in sampleValues {
                let combined = (UInt64(highVal) << 32) | UInt64(lowVal)
                let expected = withUnsafeBytes(of: combined.littleEndian) { raw in
                    FarmHash.hash32(raw)
                }
                let actual = ForeignToKana.hash32Pair8LE(
                    low32: lowVal,
                    high32: highVal
                )
                #expect(actual == expected)
            }
        }

        let spellingCount = 40
        let dimension = spellingCount + 1
        var codebook = [Float](repeating: 0, count: 256)
        var hashedEntries: [(UInt32, UInt8)] = []
        var codeIdx: UInt8 = 1
        for step in 0..<80 {
            let leftID = (step * 7) % dimension
            let rightID = (step * 11 + 3) % dimension
            let fp = ForeignToKana.hash32Pair8LE(
                low32: UInt32(rightID + spellingCount),
                high32: UInt32(leftID + spellingCount)
            )
            let weight = Float(step + 1) * 0.25
            codebook[Int(codeIdx)] = weight
            hashedEntries.append((fp, codeIdx))
            codeIdx += 1
        }
        // Include extra synthetic fingerprints sharing upper bits so multi-element buckets are exercised.
        if let firstFP = hashedEntries.first?.0 {
            let sameBucketFP = (firstFP & 0xFFFC_0000) | ((firstFP &+ 7) & 0x0003_FFFF)
            codebook[Int(codeIdx)] = 19.5
            hashedEntries.append((sameBucketFP, codeIdx))
        }
        hashedEntries.sort { $0.0 < $1.0 }

        var uniqueFPs: [UInt64] = []
        var weightIndices: [UInt8] = []
        for (fp, cIdx) in hashedEntries {
            let fp64 = UInt64(fp)
            if uniqueFPs.last == fp64 {
                weightIndices[weightIndices.count - 1] = cIdx
            } else {
                uniqueFPs.append(fp64)
                weightIndices.append(cIdx)
            }
        }

        let efBytes = TestBinaryBuilders.encodeEliasFano(
            uniqueFPs,
            lowBitWidth: 18
        )
        var builder = TestFlatBufferBuilder()
        let keysVec = builder.writeBytesVector(efBytes, alignment: 8)
        let codebookVec = builder.writeFloatsVector(codebook)
        let indicesVec = builder.writeBytesVector(weightIndices, alignment: 4)
        let weightsTable = builder.writeTable([
            .offset(codebookVec),
            .offset(indicesVec)
        ])
        let indexerRoot = builder.writeTable([
            .offset(keysVec),
            .uint8(2),
            .offset(weightsTable),
            .uint8(0)
        ])
        let indexerFlatBytes = builder.finish(
            rootTableOffset: indexerRoot,
            identifier: "FID0"
        )

        try indexerFlatBytes.withUnsafeBytes { raw in
            let rootTable = FlatTable.root(of: raw)
            let indexer = try FeatureIndexer(table: rootTable)
            guard let keyBytes = rootTable.bytes(0) else {
                Issue.record("missing keyBytes")
                return
            }
            let direct = ForeignToKana.computeEdgeWeightsDirect(
                dimension: dimension,
                spellingCount: spellingCount,
                indexer: indexer
            )
            let swept = try ForeignToKana.computeEdgeWeightsRadixSweep(
                dimension: dimension,
                spellingCount: spellingCount,
                indexer: indexer,
                keyBytes: keyBytes
            )
            #expect(swept == direct)
            #expect(swept.contains { $0 != 0 })
        }

        let longTokenFTK = try TestBinaryBuilders.encodeForeignToKanaFlatBuffer(
            vocabularyEntries: [
                ("internationalization", ["intanashonarize-shon."])
            ],
            stringFeatures: [
                ("G(0,0)=[internationalization|intanashonarize-shon.]", 5.0)
            ],
            edgeFeatures: []
        )
        try longTokenFTK.withUnsafeBytes { raw in
            let engine = try ForeignToKana(table: FlatTable.root(of: raw))
            #expect(engine.convertToken("InTeRnAtIoNaLiZaTiOn") == "いんたなしょなりぜーしょん")
        }
    }
}
