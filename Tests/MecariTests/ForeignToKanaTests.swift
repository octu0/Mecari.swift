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
}
