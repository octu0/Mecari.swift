import Testing
@testable import Mecari

@Suite
struct JapaneseUtilTests {
    @Test
    func convertsBetweenHiraganaAndKatakanaIncludingAinuAndSmallVariants() {
        #expect(JapaneseUtil.toKatakana("とうきょうとーきょーゝゞ") == "トウキョウトーキョーヽヾ")
        #expect(JapaneseUtil.kanaToHiraganaReading("トウキョウ一ヶ月にヵ月アイヌㇰㇷ゚ツ゚") == "とうきょう一か月にか月あいぬくぷとぅ")
    }

    @Test
    func identifiesKanaAndGeminatableInitialHiragana() {
        let kanaScalars: [UInt32] = Array("カタカナひらがなー".unicodeScalars.map(\.value))
        #expect(JapaneseUtil.isKanaScalars(kanaScalars[...]))
        let mixedScalars: [UInt32] = Array("東京かな".unicodeScalars.map(\.value))
        #expect(JapaneseUtil.isKanaScalars(mixedScalars[...]) != true)

        #expect(JapaneseUtil.startsWithGeminatableHiragana("きって"))
        #expect(JapaneseUtil.startsWithGeminatableHiragana("ぱん"))
        #expect(JapaneseUtil.startsWithGeminatableHiragana("らーめん"))
        #expect(JapaneseUtil.startsWithGeminatableHiragana("ん"))
        #expect(JapaneseUtil.startsWithGeminatableHiragana("あさ") != true)
        #expect(JapaneseUtil.startsWithGeminatableHiragana("ー") != true)
        #expect(JapaneseUtil.startsWithGeminatableHiragana("") != true)

        #expect(JapaneseUtil.startsWithHiraganaYoon("ゃく"))
        #expect(JapaneseUtil.startsWithHiraganaYoon("ー"))
        #expect(JapaneseUtil.startsWithHiraganaYoon("きょ") != true)

        #expect(JapaneseUtil.isAccentNumber("2026万阡零"))
        #expect(JapaneseUtil.isAccentNumber("10京") != true)
        #expect(JapaneseUtil.isSpecialSound("きょ"))
        #expect(JapaneseUtil.isSpecialSound("あめ") != true)

        #expect(JapaneseUtil.hiraganaVowelType(of: 0x304B) == .a)
        #expect(JapaneseUtil.hiraganaVowelType(of: 0x304D) == .i)
        #expect(JapaneseUtil.hiraganaVowelType(of: 0x3094) == .u)
        #expect(JapaneseUtil.hiraganaVowelType(of: 0x3051) == .e)
        #expect(JapaneseUtil.hiraganaVowelType(of: 0x3092) == .o)
        #expect(JapaneseUtil.hiraganaVowelType(of: 0x3093) == .none)

        #expect(JapaneseUtil.defaultForeignWordAccentType("めも") == 1)
        #expect(JapaneseUtil.defaultForeignWordAccentType("わーるど") == 1)
        #expect(JapaneseUtil.defaultForeignWordAccentType("ぷろぐらみんぐ") == 0)
        #expect(JapaneseUtil.defaultForeignWordAccentType("あんちぐらびてぃ") == 5)
    }
}
