import Testing
@testable import Mecari

@Suite
struct MorasTests {
    // Verifies yoon coalescence (`きょ`, `とぅ`), non-coalescing precursors (`っ`, `ん`, `ー`, consecutive yoon), mora counting, and all three `NonMoraHandling` modes.
    @Test
    func splitsMorasAndHandlesNonKanaSpans() {
        #expect(JapaneseMoras.split("とうきょう", nonMora: .omitNonMora) == ["と", "う", "きょ", "う"])
        #expect(JapaneseMoras.split("とーきょー", nonMora: .omitNonMora) == ["と", "ー", "きょ", "ー"])
        #expect(JapaneseMoras.split("がっこう", nonMora: .omitNonMora) == ["が", "っ", "こ", "う"])
        #expect(JapaneseMoras.split("しんゃーぁ", nonMora: .omitNonMora) == ["し", "ん", "ゃ", "ー", "ぁ"])
        #expect(JapaneseMoras.split("トゥール", nonMora: .omitNonMora) == ["トゥ", "ー", "ル"])
        #expect(JapaneseMoras.countMoras("とーきょー sil-s") == 4)
        #expect(JapaneseMoras.countMoras("sil-s") == 0)

        #expect(
            JapaneseMoras.split("東京タワー12", nonMora: .omitNonMora) == [
                "タ", "ワ", "ー"
            ]
        )
        #expect(
            JapaneseMoras.split("東京タワー12", nonMora: .individualCodePoints) == [
                "東", "京", "タ", "ワ", "ー", "1", "2"
            ]
        )
        #expect(
            JapaneseMoras.split("東京タワー12", nonMora: .contiguousSpans) == [
                "東京", "タ", "ワ", "ー", "12"
            ]
        )
    }
}
