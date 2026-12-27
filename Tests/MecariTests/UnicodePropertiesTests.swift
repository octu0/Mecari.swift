import Testing
@testable import Mecari

@Suite
struct UnicodePropertiesTests {
    // Ensures BMP direct table and SMP binary-search lookup decode identical ICU 78 script, block, category, and emoji bits.
    @Test
    func matchesExpectedICU78PropertiesAcrossBMPAndSMP() {
        let hiraganaA = UnicodeTable.properties(of: 0x3042)
        #expect(hiraganaA.scriptName() == "Hira")
        #expect(hiraganaA.generalCategory() == .otherLetter)
        #expect(hiraganaA.blockCode() == UnicodeBlockCode.hiragana)
        #expect(hiraganaA.featureCategory() == UInt8(ascii: "F"))

        let choonpu = UnicodeTable.properties(of: 0x30FC)
        #expect(choonpu.scriptName() == "Zyyy")
        #expect(choonpu.hasKatakana() && choonpu.hasHiragana())

        let asciiSpace = UnicodeTable.properties(of: 0x20)
        #expect(asciiSpace.isWhitespace())

        let latinUpperA = UnicodeTable.properties(of: 0x41)
        #expect(latinUpperA.hasLatin())
        #expect(latinUpperA.isCaseSensitive())
        #expect(latinUpperA.featureCategory() == UInt8(ascii: "A"))

        let grinningEmoji = UnicodeTable.properties(of: 0x1F600)
        #expect(grinningEmoji.isEmoji())
        #expect(grinningEmoji.featureCategory() == UInt8(ascii: "`"))
    }
}
