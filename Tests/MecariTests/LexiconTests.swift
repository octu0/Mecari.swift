import Testing
@testable import Mecari

@Suite
struct LexiconTests {
    // Protects pronunciation codebook decoding (silence/empty markers, hiragana blocks, accents, spellings, and empty fallback) and MARISA prefix search.
    @Test
    func decodesCodebookAccentsSpellingsAndPrefixMatches() throws {
        let tokyoEntry: [PronPart] = [
            PronPart(pron: "とー", accents: [0], spelling: "東"),
            PronPart(pron: "きょー", accents: [1], spelling: "京")
        ]
        let haEntries: [[PronPart]] = [
            [PronPart(pron: "は", accents: [1], spelling: "")],
            [PronPart(pron: "わ", accents: [0], spelling: "")]
        ]
        let commaEntries: [[PronPart]] = [
            [PronPart.plain("sil-s")],
            [PronPart.plain(SpecialPron.empty)]
        ]

        let words: [(String, [[PronPart]])] = [
            ("、", commaEntries),
            ("は", haEntries),
            ("東京", [tokyoEntry]),
            ("東京都", [[PronPart.plain("とーきょーと")]])
        ]

        let fb = try TestBinaryBuilders.encodeLexiconFlatBuffer(words)
        try fb.withUnsafeBytes { raw in
            let lexicon = try Lexicon(table: FlatTable.root(of: raw))
            let tokyoID = try #require(lexicon.lookup("東京"))
            #expect(lexicon.entries(for: tokyoID) == [tokyoEntry])

            let haID = try #require(lexicon.lookup("は"))
            #expect(lexicon.entries(for: haID) == haEntries)

            let commaID = try #require(lexicon.lookup("、"))
            #expect(lexicon.entries(for: commaID) == commaEntries)

            let query = Array("東京都庁".utf8)
            let matches = query.withUnsafeBytes { lexicon.prefixSearch($0) }
            #expect(matches.map(\.length) == [6, 9])
        }
        #expect(Lexicon.decodeEntries([]) == [[PronPart.plain(SpecialPron.unknown)]])
        let unorderedPart = PronPart(pron: "はし", accents: [2, 0, 2, 35, 1], spelling: "橋")
        #expect(unorderedPart.sortedUniqueLexicalAccents() == [0, 1, 2])
    }

    // Ensures single-pass entry decoding preserves pronunciations exceeding the 256-byte inline stack buffer alongside accents and spellings.
    @Test
    func decodesLongPronunciationsExceedingInlineScratchBuffer() throws {
        let longPron = String(repeating: "あいうえおー", count: 12)
        let longEntry: [PronPart] = [
            PronPart(pron: longPron, accents: [0, 3], spelling: "長語"),
            PronPart(pron: "sil-m", accents: [], spelling: "")
        ]
        let fb = try TestBinaryBuilders.encodeLexiconFlatBuffer([
            ("長語", [longEntry])
        ])
        try fb.withUnsafeBytes { raw in
            let lexicon = try Lexicon(table: FlatTable.root(of: raw))
            let wordID = try #require(lexicon.lookup("長語"))
            #expect(lexicon.entries(for: wordID) == [longEntry])
        }
    }
}
