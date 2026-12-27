import Testing
@testable import Mecari

@Suite
struct FuzzyPronMatchTests {
    // Verifies long-vowel, particle, yotsugana, historical kana, and ambiguous greedy-to-DP fallback equivalences (`を+おお` vs `お+おー`).
    @Test
    func matchesPhonologicallyEquivalentPronunciationsAndPrefixes() {
        #expect(FuzzyPronMatch.isEquivalent("とうきょう", "とーきょー"))
        #expect(FuzzyPronMatch.isEquivalent("きのう", "きのー"))
        #expect(FuzzyPronMatch.isEquivalent("すもう", "すもー"))
        #expect(FuzzyPronMatch.isEquivalent("はなぢ", "はなじ"))
        #expect(FuzzyPronMatch.isEquivalent("てぃ", "てい"))
        #expect(FuzzyPronMatch.isEquivalent("ゔぁいおりん", "ばいおりん"))
        #expect(FuzzyPronMatch.isEquivalent("しんせーきゑゔぁんげりをん", "しんせいきえばんげりをん"))
        #expect(FuzzyPronMatch.isEquivalent("くわをりをたのしませふ", "かおりをたのしましょう"))
        #expect(FuzzyPronMatch.isEquivalent("ほんきょをおおさかに", "ほんきょおおーさかに"))
        #expect(FuzzyPronMatch.isEquivalent("きおくをふうか", "きおくおふーか"))

        #expect(FuzzyPronMatch.isEquivalent("すもう", "ずもー") != true)
        #expect(FuzzyPronMatch.isEquivalent("みつまた", "みっまた") != true)
        #expect(FuzzyPronMatch.isEquivalent("をおいさか", "おおーさか") != true)

        let prefixBytes = FuzzyPronMatch.startsWithConsumedBytes(
            text: "をおおさかふ",
            prefix: "おおーさか"
        )
        #expect(prefixBytes == 15)
    }
}
