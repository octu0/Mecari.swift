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

    // Verifies `analyzeCandidates` returns distinct Hiragana readings with full path scores across `MJL0` and `MJLL` models.
    @Test
    func analyzesRankedReadingCandidatesAcrossModels() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let readingURL = tempDir.appendingPathComponent("mecari_candidates_reading_\(UUID().uuidString).bin")
        let pitchURL = tempDir.appendingPathComponent("mecari_candidates_pitch_\(UUID().uuidString).bin")

        let readingBytes = try TestBinaryBuilders.encodeMJL0ModelFlatBuffer(
            outputType: .reading,
            words: [
                ("夢", [[PronPart.plain("ゆめ")]]),
                ("を", [[PronPart.plain("を")]]),
                ("抱", [[PronPart.plain("かかえ")]]),
                ("抱い", [[PronPart.plain("だい")], [PronPart.plain("いだい")]]),
                ("いて", [[PronPart.plain("いて")]]),
                ("て", [[PronPart.plain("て")]])
            ],
            stringFeatures: [
                ("WR:夢/ゆめ", 4.0),
                ("WR:を/を", 3.0),
                ("WR:抱い/だい", 6.0),
                ("WR:抱い/いだい", 5.5),
                ("WR:抱/かかえ", 1.0),
                ("WR:いて/いて", 1.0),
                ("WR:て/て", 3.5)
            ],
            suffixVerbalizerBytes: nil,
            monetaryBytes: nil,
            foreignToKanaBytes: nil
        )

        let pitchBytes = try TestBinaryBuilders.encodeMJLLModelFlatBuffer(
            outputType: .pronunciation,
            words: [
                ("私", [[PronPart(pron: "わたし", accents: [0], spelling: "私")], [PronPart(pron: "わたくし", accents: [0], spelling: "私")]])
            ],
            nodeFeatures: [
                ("WR:私/わたし", 5.0),
                ("WR:私/わたくし", 3.0)
            ],
            accentFeatures: [
                ("AL:^-2:W:私", 4.0)
            ],
            suffixVerbalizerBytes: nil,
            monetaryBytes: nil,
            foreignToKanaBytes: nil
        )

        try Data(readingBytes).write(to: readingURL)
        try Data(pitchBytes).write(to: pitchURL)
        defer {
            try? FileManager.default.removeItem(at: readingURL)
            try? FileManager.default.removeItem(at: pitchURL)
        }

        let readingAnalyzer = try MecariAnalyzer(modelPath: readingURL.path)
        #expect(readingAnalyzer.analyzeCandidates("   ", maxCount: 5).isEmpty)
        #expect(readingAnalyzer.analyzeCandidates("抱いて", maxCount: 0).isEmpty)

        let daiteCandidates = readingAnalyzer.analyzeCandidates("抱いて", maxCount: 3)
        #expect(daiteCandidates.count == 3)
        #expect(daiteCandidates.map(\.reading) == ["だいて", "いだいて", "かかえいて"])
        #expect(daiteCandidates[1].score < daiteCandidates[0].score)
        #expect(daiteCandidates[2].score < daiteCandidates[1].score)
        #expect(daiteCandidates[0].score == 9.5)
        #expect(daiteCandidates[1].score == 9.0)

        let bestSingle = readingAnalyzer.analyze("抱いて").map { $0.reading() }.joined()
        #expect(daiteCandidates[0].reading == bestSingle)

        // Includes unambiguous span scores (`夢` = 4.0 and `を` = 3.0) in the returned path score.
        let phraseCandidates = readingAnalyzer.analyzeCandidates("夢を抱いて", maxCount: 2)
        #expect(
            phraseCandidates == [
                MecariCandidate(reading: "ゆめをだいて", score: 16.5),
                MecariCandidate(reading: "ゆめをいだいて", score: 16.0)
            ]
        )

        let pitchAnalyzer = try MecariAnalyzer(modelPath: pitchURL.path)
        let pitchCandidates = pitchAnalyzer.analyzeCandidates("私", maxCount: 5)
        #expect(
            pitchCandidates == [
                MecariCandidate(reading: "わたし", score: 5.0),
                MecariCandidate(reading: "わたくし", score: 3.0)
            ]
        )
    }
}
