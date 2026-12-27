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
    }
}
