import Foundation
import Testing
@testable import Mecari

@Suite
struct AnalyzerTests {
    // Verifies `MecariToken.reading()` strips special markers (`sil-*`, `*`, `∅`) and internal subword spaces.
    @Test
    func formatsCleanTokenReadingFromSubwordPronunciations() {
        let token = MecariToken(
            surface: "東京、?",
            subwordPronunciations: ["とう きょう", "sil-s", SpecialPron.unknown, SpecialPron.empty],
            hasPrecedingSpace: false
        )
        #expect(token.reading() == "とうきょう")
    }

    // Verifies end-to-end `MecariAnalyzer` initialization and inference across `.pronunciation`, `.reading`, and `.tenji` (without embedded `foreign_to_kana`).
    @Test
    func analyzesAcrossPronunciationReadingAndTenjiModels() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let pronURL = tempDir.appendingPathComponent("mecari_pron_test_\(UUID().uuidString).bin")
        let readingURL = tempDir.appendingPathComponent("mecari_reading_test_\(UUID().uuidString).bin")
        let tenjiURL = tempDir.appendingPathComponent("mecari_tenji_test_\(UUID().uuidString).bin")
        let badURL = tempDir.appendingPathComponent("mecari_bad_test_\(UUID().uuidString).bin")

        let ftkBytes = try TestBinaryBuilders.encodeForeignToKanaFlatBuffer(
            vocabularyEntries: [("a", ["a"])],
            stringFeatures: [],
            edgeFeatures: []
        )
        let commonWords: [(String, [[PronPart]])] = [
            ("行く", [[PronPart.plain("いく")], [PronPart.plain("ゆく")]]),
            ("年", [[PronPart.plain("ねん")]])
        ]
        let commonFeatures: [(String, Float)] = [
            ("WR:行く/いく", 5.0),
            ("WR:行く/ゆく", 1.0),
            ("S:INTEGER", 4.0)
        ]

        let pronModelBytes = try TestBinaryBuilders.encodeMJL0ModelFlatBuffer(
            outputType: .pronunciation,
            words: commonWords,
            stringFeatures: commonFeatures,
            suffixVerbalizerBytes: nil,
            monetaryBytes: nil,
            foreignToKanaBytes: ftkBytes
        )
        let readingModelBytes = try TestBinaryBuilders.encodeMJL0ModelFlatBuffer(
            outputType: .reading,
            words: commonWords,
            stringFeatures: commonFeatures,
            suffixVerbalizerBytes: nil,
            monetaryBytes: nil,
            foreignToKanaBytes: ftkBytes
        )
        let tenjiModelBytes = try TestBinaryBuilders.encodeMJL0ModelFlatBuffer(
            outputType: .tenji,
            words: commonWords,
            stringFeatures: commonFeatures,
            suffixVerbalizerBytes: nil,
            monetaryBytes: nil,
            foreignToKanaBytes: nil
        )

        try Data(pronModelBytes).write(to: pronURL)
        try Data(readingModelBytes).write(to: readingURL)
        try Data(tenjiModelBytes).write(to: tenjiURL)
        try Data([0x00, 0x00, 0x00, 0x00, 0x42, 0x41, 0x44, 0x30]).write(to: badURL)
        defer {
            try? FileManager.default.removeItem(at: pronURL)
            try? FileManager.default.removeItem(at: readingURL)
            try? FileManager.default.removeItem(at: tenjiURL)
            try? FileManager.default.removeItem(at: badURL)
        }

        let pronAnalyzer = try MecariAnalyzer(modelPath: pronURL.path)
        #expect(pronAnalyzer.outputType() == .pronunciation)
        #expect(pronAnalyzer.hasPitchAccent() != true)
        #expect(pronAnalyzer.analyze("   ").isEmpty)

        let pronTokens = pronAnalyzer.analyze("10年 行く")
        #expect(pronTokens.map(\.surface) == ["10", "年", "行く"])
        #expect(pronTokens.map { $0.reading() } == ["じゅー", "ねん", "いく"])
        #expect(pronTokens[2].hasPrecedingSpace)
        #expect(pronAnalyzer.analyze("10000000000000000").map { $0.reading() } == ["いっけー"])

        let dump = pronAnalyzer.dumpLattice("行く")
        #expect(dump.contains("#S\t行く\n"))
        #expect(dump.contains("F\tWR:行く/いく\t1.0\n"))

        let readingAnalyzer = try MecariAnalyzer(modelPath: readingURL.path)
        #expect(readingAnalyzer.outputType() == .reading)
        let readingTokens = readingAnalyzer.analyze("10年")
        #expect(readingTokens.map { $0.reading() } == ["じゅう", "ねん"])

        let tenjiAnalyzer = try MecariAnalyzer(modelPath: tenjiURL.path)
        #expect(tenjiAnalyzer.outputType() == .tenji)
        // Tenji elongates u-row long vowels (`十` -> `じゅー`) while spelling ei-row diphthongs (`京` -> `けい`).
        let tenjiTokens = tenjiAnalyzer.analyze("三百五十五")
        #expect(tenjiTokens.map { $0.reading() } == ["さんびゃくごじゅーご"])
        #expect(tenjiAnalyzer.analyze("10000000000000000").map { $0.reading() } == ["いっけい"])

        #expect(throws: MecariError.self) {
            try MecariAnalyzer(modelPath: badURL.path)
        }

        let pitchURL = tempDir.appendingPathComponent("mecari_pitch_test_\(UUID().uuidString).bin")
        let pitchModelBytes = try TestBinaryBuilders.encodeMJLLModelFlatBuffer(
            outputType: .pronunciation,
            words: [
                ("雨", [[PronPart(pron: "あめ", accents: [1], spelling: "雨")]]),
                ("が", [[PronPart(pron: "が", accents: [0], spelling: "が")]])
            ],
            nodeFeatures: [
                ("WR:雨/あめ", 5.0),
                ("WR:が/が", 5.0)
            ],
            accentFeatures: [
                ("AL:^-2:W:雨", 8.0),
                ("3:64", 4.0)
            ],
            suffixVerbalizerBytes: nil,
            monetaryBytes: nil,
            foreignToKanaBytes: nil
        )
        try Data(pitchModelBytes).write(to: pitchURL)
        defer {
            try? FileManager.default.removeItem(at: pitchURL)
        }

        let pitchAnalyzer = try MecariAnalyzer(modelPath: pitchURL.path)
        #expect(pitchAnalyzer.hasPitchAccent())
        let pitchTokens = pitchAnalyzer.analyze("雨が")
        #expect(pitchTokens.count == 2)
        #expect(pitchTokens[0].subwords == [MecariSubword(pronunciation: "あめ", pitchAccent: MecariPitchAccent(phraseStart: true, downPitchMora: 1))])
        #expect(pitchTokens[1].subwords == [MecariSubword(pronunciation: "が", pitchAccent: MecariPitchAccent(phraseStart: false, downPitchMora: 0))])
    }
}
