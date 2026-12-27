import Testing
@testable import Mecari

@Suite
struct RomajiTests {
    // Verifies 26x26 phonotactic bigram bitmask decoding so G2P edge filtering matches reference masks.
    @Test
    func decodesInvalidRomajiBigramBitmasks() {
        #expect(ForeignToKanaTables.isInvalidBigram(leftIndex: 0, rightIndex: 0) != true)
        #expect(ForeignToKanaTables.isInvalidBigram(leftIndex: 2, rightIndex: 7) != true)
        #expect(ForeignToKanaTables.isInvalidBigram(leftIndex: 10, rightIndex: 10) != true)
        #expect(ForeignToKanaTables.isInvalidBigram(leftIndex: 2, rightIndex: 0))
        #expect(ForeignToKanaTables.isInvalidBigram(leftIndex: 11, rightIndex: 0))
        #expect(ForeignToKanaTables.isInvalidBigram(leftIndex: 16, rightIndex: 20))
    }

    // Verifies strict G2P romaji-to-hiragana conversion including geminates, syllable dots, trailing glottal stop, and invalid clusters.
    @Test
    func convertsStrictG2PRomajiAndRejectsInvalidClusters() {
        #expect(RomajiToKana.convert(ArraySlice("to-kyo-".utf8)) == "とーきょー")
        #expect(RomajiToKana.convert(ArraySlice("gakkou'".utf8)) == "がっこうっ")
        #expect(RomajiToKana.convert(ArraySlice("kon.nichiwa".utf8)) == "こんにちわ")
        #expect(RomajiToKana.convert(ArraySlice("kkka".utf8)) == nil)
        #expect(RomajiToKana.convert(ArraySlice("xyz".utf8)) == nil)
    }

    // Verifies human-typed romaji pronunciation rules including initial/final vowel elongation, `oh` elongation, geminates, and rejection of triple runs or dangling consonants.
    @Test
    func convertsTypedRomajiToHiraganaPronunciation() {
        #expect(RomajiToHiraganaPron.convert("oo") == "おー")
        #expect(RomajiToHiraganaPron.convert("iie") == "いーえ")
        #expect(RomajiToHiraganaPron.convert("kaa") == "かー")
        #expect(RomajiToHiraganaPron.convert("ohsaka") == "おーさか")
        #expect(RomajiToHiraganaPron.convert("Gakkou") == "がっこう")
        #expect(RomajiToHiraganaPron.convert("shinkansen") == "しんかんせん")
        #expect(RomajiToHiraganaPron.convert("kkk") == nil)
        #expect(RomajiToHiraganaPron.convert("cat") == nil)
    }
}
