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

    // Verifies empty-string rejection, identical-string equivalence, and UTF-8 pointer entry points across flat CSR trie lookups.
    @Test
    func handlesEmptyIdenticalAndAmbiguousPrefixMatches() {
        #expect(FuzzyPronMatch.isEquivalent("", "") != true)
        #expect(FuzzyPronMatch.isEquivalent("とうきょう", "") != true)
        #expect(FuzzyPronMatch.isEquivalent("", "とうきょう") != true)
        #expect(FuzzyPronMatch.isEquivalent("とうきょう", "とうきょう"))
        #expect(FuzzyPronMatch.startsWithConsumedBytes(text: "", prefix: "あ") == nil)
        #expect(FuzzyPronMatch.startsWithConsumedBytes(text: "あ", prefix: "") == nil)
        #expect(FuzzyPronMatch.startsWithConsumedBytes(text: "きおくをふうかさせる", prefix: "きおくおふーか") == 21)
    }
}
