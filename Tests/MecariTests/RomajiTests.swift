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

    // Verifies packed UTF-8 lookup across all 153 table entries, prefix queries, macron vowels, and >256-byte temporary allocations.
    @Test
    func verifiesPackedRomajiLookupAndLongInputs() {
        for (romaji, kana) in ForeignToKanaTables.romajiToHiragana {
            let bytes = Array(romaji.utf8)
            #expect(RomajiToKana.convert(bytes[...]) == kana)
            #expect(RomajiToKana.canConvert(bytes[...]))
            let prefixMatch = RomajiToKana.longestPrefixMatch(bytes[...])
            #expect(prefixMatch?.value == kana)
            #expect(prefixMatch?.length == bytes.count)
            for prefixLen in 1...bytes.count {
                #expect(RomajiToKana.isKeyPrefix(bytes[0..<prefixLen]))
                bytes.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress {
                        #expect(RomajiToKana.isKeyPrefixUTF8(base, count: prefixLen))
                    }
                }
            }
            bytes.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    #expect(RomajiToKana.canConvertUTF8(base, count: buf.count))
                    #expect(RomajiToKana.convertUTF8(base, count: buf.count) == kana)
                }
            }
        }
        #expect(RomajiToKana.isKeyPrefix(ArraySlice("xyz".utf8)) != true)
        #expect(RomajiToKana.canConvert(ArraySlice([UInt8]())))
        #expect(RomajiToKana.convert(ArraySlice([UInt8]())) == "")

        let longChunk = "shinkansen"
        var longRomaji = ""
        var expectedLongKana = ""
        var rep = 0
        while rep < 40 {
            longRomaji += longChunk
            expectedLongKana += "しんかんせん"
            rep += 1
        }
        #expect(RomajiToKana.convert(ArraySlice(longRomaji.utf8)) == expectedLongKana)
        #expect(RomajiToHiraganaPron.convert(longRomaji) == expectedLongKana)
        #expect(RomajiToHiraganaPron.convert(longRomaji + "cat") == nil)
        #expect(RomajiToHiraganaPron.convert("Tōkyō") == "とーきょー")
    }
}
