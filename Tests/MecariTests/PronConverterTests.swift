import Testing
@testable import Mecari

@Suite
struct PronConverterTests {
    private static func buildConverterAlignerBytes() -> [UInt8] {
        TestBinaryBuilders.encodePronAlignerFlatBuffer(
            entries: [
                ("東", "とう", 10),
                ("京", "きょう", 10),
                ("平", "へい", 10),
                ("成", "せい", 10),
                ("武", "たけ", 10),
                ("井", "い", 10),
                ("井", "ー", 200),
                ("女", "じょ", 10),
                ("王", "おう", 10),
                ("食", "た", 10),
                ("べ", "べ", 5),
                ("よ", "よ", 5),
                ("う", "う", 5),
                ("こ", "こ", 5),
                ("の", "の", 5),
                ("話", "はなし", 10),
                ("は", "は", 5),
                ("は", "わ", 5),
                ("行", "い", 10),
                ("く", "く", 5),
                ("よ", "よ", 5),
                ("な", "な", 5),
                ("覇", "は", 15),
                ("ゐ", "い", 10),
                ("ゑ", "え", 10)
            ]
        )
    }

    // Verifies TTS vs Tenji conversion (`東京`, `平成`, `武井`, `今日`, `食べよう`), `は -> わ` replacement (excluding `よなは`), Romaji word boundaries, Tenji reconciliation, archaic `ゐ`/`ゑ`, and furigana spans.
    @Test
    func convertsReadingsToSpokenAndTenjiPronunciationsAndDetectsFuriganaSpans() throws {
        let fbBytes = Self.buildConverterAlignerBytes()
        try fbBytes.withUnsafeBytes { raw in
            let aligner = try PronAlignerModel(bytes: raw)

            #expect(PronConverter.toPronunciation(surface: "東京", reading: "とうきょう", aligner: aligner) == "とーきょー")
            #expect(PronConverter.toTenjiReading(surface: "東京", reading: "とうきょう", aligner: aligner) == "とーきょー")
            #expect(PronConverter.toPronunciation(surface: "平成", reading: "へいせい", aligner: aligner) == "へーせー")
            #expect(PronConverter.toTenjiReading(surface: "平成", reading: "へいせい", aligner: aligner) == "へいせい")
            #expect(PronConverter.toPronunciation(surface: "武井", reading: "たけー", aligner: aligner) == "たけい")
            #expect(PronConverter.toPronunciation(surface: "女王", reading: "じょおう", aligner: aligner) == "じょおー")
            #expect(PronConverter.toPronunciation(surface: "今日", reading: "きょう", aligner: aligner) == "きょー")
            #expect(PronConverter.toPronunciation(surface: "言う", reading: "ゆう", aligner: aligner) == "いう")
            #expect(PronConverter.toPronunciation(surface: "食べよう", reading: "たべよう", aligner: aligner) == "たべよー")

            #expect(
                PronConverter.heuristicallyReplaceHaWithWa(
                    surface: "この話は行く",
                    reading: "このはなしはいく",
                    aligner: aligner
                ) == "このはなしわいく"
            )
            #expect(
                PronConverter.heuristicallyReplaceHaWithWa(
                    surface: "よなは行く",
                    reading: "よなはいく",
                    aligner: aligner
                ) == "よなはいく"
            )

            #expect(
                PronConverter.romajiReadingToPronunciation(
                    surface: "SEKAI NO OWARI",
                    reading: "せかいのおわり"
                ) == "せかいのおわり"
            )
            #expect(
                PronConverter.romajiReadingToPronunciation(
                    surface: "tohoku",
                    reading: "とうほく"
                ) == "とーほく"
            )

            #expect(
                PronConverter.convertReadingAndPronunciationToTenji(
                    reading: "へいせいへいく",
                    pronunciation: "へーせーえいく"
                ) == "へいせいえいく"
            )
            #expect(
                PronConverter.preserveArchaicWiWe(
                    surface: "ゐゑ",
                    pronunciation: "いえ",
                    aligner: aligner
                ) == "ゐゑ"
            )

            let furigana = PronConverter.alignFuriganaSpans(
                surface: "この話は行く",
                pronunciation: "このはなしわいく",
                aligner: aligner
            )
            #expect(
                furigana == [
                    FuriganaSpan(surface: "この", pronunciation: "この", isTrivial: true),
                    FuriganaSpan(surface: "話", pronunciation: "はなし", isTrivial: false),
                    FuriganaSpan(surface: "は", pronunciation: "わ", isTrivial: true),
                    FuriganaSpan(surface: "行", pronunciation: "い", isTrivial: false),
                    FuriganaSpan(surface: "く", pronunciation: "く", isTrivial: true)
                ]
            )
        }
    }

    // Verifies sequential in-place long-vowel rewrites, non-Hiragana slot restoration, separator/prefix `は->わ` fast paths, and Katakana/choonpu furigana merging.
    @Test
    func preservesSequentialLongVowelsNonHiraganaSlotsAndSeparatorFastPaths() throws {
        #expect(PronConverter.heuristicToPronunciation("えいい") == "えーー")
        #expect(PronConverter.heuristicToTenjiReading("えいい") == "えいい")
        #expect(PronConverter.heuristicToPronunciation("ヲヂヅヰヱ") == "おじずいえ")
        #expect(PronConverter.heuristicToTenjiReading("ヺおう") == "をおー")

        let fbBytes = Self.buildConverterAlignerBytes()
        try fbBytes.withUnsafeBytes { raw in
            let aligner = try PronAlignerModel(bytes: raw)

            #expect(
                PronConverter.toPronunciation(
                    surface: "東京",
                    reading: "とう・きょう",
                    aligner: aligner
                ) == "とー・きょー"
            )
            #expect(
                PronConverter.heuristicallyReplaceHaWithWa(
                    surface: "この・話 は 行く",
                    reading: "このはなしはいく",
                    aligner: aligner
                ) == "このはなしわいく"
            )
            #expect(
                PronConverter.heuristicallyReplaceHaWithWa(
                    surface: "99は行く",
                    reading: "ないんてぃないんはいく",
                    aligner: aligner
                ) == "ないんてぃないんわいく"
            )

            let katakanaSpans = PronConverter.alignFuriganaSpans(
                surface: "ーコノ",
                pronunciation: "ーこの",
                aligner: aligner
            )
            #expect(
                katakanaSpans == [
                    FuriganaSpan(surface: "ーコノ", pronunciation: "ーこの", isTrivial: true)
                ]
            )
        }
    }
}
