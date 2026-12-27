import Mecari
import Testing
@testable import MecariCLI

@Suite
struct MCorpusFormatterTests {
    // Verifies plain Hiragana reading, Katakana conversion, TSV rows, and upstream `mcorpus` inline escaping and explicit span bracketing.
    @Test
    func formatsTokensAcrossReadingKatakanaTSVAndMCorpusNotations() {
        let tokens: [MecariToken] = [
            MecariToken(
                surface: "東京",
                subwordPronunciations: ["とーきょー"],
                hasPrecedingSpace: false
            ),
            MecariToken(
                surface: "{1}",
                subwordPronunciations: ["*"],
                hasPrecedingSpace: false
            ),
            MecariToken(
                surface: "へ",
                subwordPronunciations: ["え", "∅"],
                hasPrecedingSpace: true
            )
        ]

        #expect(MCorpusFormatter.format(tokens, as: .reading) == "とーきょー え")
        #expect(MCorpusFormatter.format(tokens, as: .katakana) == "トーキョー エ")
        #expect(
            MCorpusFormatter.format(tokens, as: .tsv)
                == "東京\tとーきょー\tとーきょー\n{1}\t*\t\nへ\tえ ∅\tえ"
        )
        #expect(
            MCorpusFormatter.format(tokens, as: .mcorpus)
                == "東京{とーきょー}\\{1\\} [へ]{え }"
        )

        let accentedTokens: [MecariToken] = [
            MecariToken(
                surface: "東京",
                subwords: [
                    MecariSubword(pronunciation: "とー", pitchAccent: MecariPitchAccent(phraseStart: true, downPitchMora: 0)),
                    MecariSubword(pronunciation: "きょー", pitchAccent: MecariPitchAccent(phraseStart: false, downPitchMora: 1))
                ],
                hasPrecedingSpace: false
            ),
            MecariToken(
                surface: "へ",
                subwords: [
                    MecariSubword(pronunciation: "え", pitchAccent: MecariPitchAccent(phraseStart: false, downPitchMora: 0))
                ],
                hasPrecedingSpace: true
            )
        ]

        #expect(
            MCorpusFormatter.format(accentedTokens, as: .mcorpus)
                == "東京(^とー きょ!ー) へ(え)"
        )
        #expect(
            MCorpusFormatter.format(accentedTokens, as: .ltsv)
                == "surface:東京\tpron:^とー >きょ!ー\nsurface:へ\tpron:>え\thas_preceding_space:true\n"
        )
    }
}
