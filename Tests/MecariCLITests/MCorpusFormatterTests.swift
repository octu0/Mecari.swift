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
    }
}
