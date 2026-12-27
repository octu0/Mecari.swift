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

    // Ensures integer script bitmasks and raw BMP table pointer lookup match ICU script sets and indexed lookup across all entries.
    @Test
    func scriptBitmasksAndBMPPointerMatchReferenceTables() {
        let commonOrInherited: Set<String> = ["Zyyy", "Zinh"]
        let nativeJapanese: Set<String> = ["Hani", "Hira", "Jpan", "Kana", "Hrkt"]
        let nonSpaceSegmented: Set<String> = [
            "Hani", "Hira", "Jpan", "Kana", "Hrkt", "Thai", "Laoo", "Khmr", "Mymr"
        ]
        for index in 0..<UnicodeData.scriptNames.count {
            let props = CodePointProperties(packed: UInt64(index))
            let name = UnicodeData.scriptNames[index]
            #expect(Int(props.scriptID()) == index)
            #expect(props.isCommonOrInheritedScript() == commonOrInherited.contains(name))
            #expect(props.isNativeJapaneseScript() == nativeJapanese.contains(name))
            #expect(props.isNonSpaceSegmentedScript() == nonSpaceSegmented.contains(name))
        }

        UnicodeTable.withBMPTablePointer { bmpPtr in
            let samples: [UInt32] = [0x00, 0x20, 0x41, 0x3042, 0x30A2, 0x4E00, 0xFFFF]
            for cp in samples {
                #expect(CodePointProperties(packed: bmpPtr[Int(cp)]) == UnicodeTable.properties(of: cp))
            }
        }
    }
}
