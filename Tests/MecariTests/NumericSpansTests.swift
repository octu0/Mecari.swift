import Testing
@testable import Mecari

@Suite
struct NumericSpansTests {
    // Ensures `findAll` merges comma-separated groups, splits optional `京` spans, and detects mixed-kanji decimals.
    @Test
    func extractsFullArabicAndMixedKanjiSpans() {
        let commaText = MecariText("21,000円")
        let commaSpans = NumericSpans.findAll(in: commaText)
        #expect(commaSpans.count == 1)
        #expect(commaSpans[0].digits == [2, 1, 0, 0, 0])
        #expect(commaSpans[0].groupSeparator == 0x2C)

        let keiText = MecariText("10京")
        let keiSpans = NumericSpans.findAll(in: keiText)
        #expect(keiSpans.count == 2)
        #expect(keiSpans[0].digits == [1, 0])
        #expect(keiSpans[1].digits.count == 18)

        let decimalText = MecariText("1.5万")
        let decimalSpans = NumericSpans.findAll(in: decimalText)
        #expect(decimalSpans.count == 2)
        #expect(decimalSpans[0].isDecimalInt)
        #expect(decimalSpans[1].isDecimalFrac())
        #expect(decimalSpans[1].hasDecimalQuantity())
        #expect(decimalSpans[1].digits == [5])
    }

    // Protects Tenji `findPureSubMyriadOnly` rules: pure sub-myriad kanji numbers and middle-dot decimals are extracted while mixed Arabic+kanji and myriad powers remain split.
    @Test
    func extractsPureSubMyriadOnlyForTenji() {
        let mixedText = MecariText("3千3百円")
        let mixedSpans = NumericSpans.findPureSubMyriadOnly(in: mixedText)
        #expect(mixedSpans.map { mixedText.string(from: $0.span.begin, to: $0.span.end) } == ["3", "3"])

        let pureKanjiText = MecariText("三百五十五")
        let pureSpans = NumericSpans.findPureSubMyriadOnly(in: pureKanjiText)
        #expect(pureSpans.count == 1)
        #expect(pureSpans[0].digits == [3, 5, 5])
        #expect(pureSpans[0].hasKanjiDigit)
        #expect(pureSpans[0].hasKanjiPower)

        let leadingZeroKanji = MecariText("〇三")
        let zeroSpans = NumericSpans.findPureSubMyriadOnly(in: leadingZeroKanji)
        #expect(zeroSpans.count == 1)
        #expect(zeroSpans[0].digits == [0, 3])
        #expect(zeroSpans[0].isVerbalizableAsCardinal() != true)

        let middleDotKanji = MecariText("〇・〇五")
        let dotSpans = NumericSpans.findPureSubMyriadOnly(in: middleDotKanji)
        #expect(dotSpans.count == 2)
        #expect(dotSpans[0].isDecimalInt)
        #expect(dotSpans[0].digits == [0])
        #expect(dotSpans[1].isDecimalFrac())
        #expect(dotSpans[1].digits == [0, 5])

        let unmergedSeparator = MecariText("一、〇〇〇")
        let sepSpans = NumericSpans.findPureSubMyriadOnly(in: unmergedSeparator)
        #expect(sepSpans.count == 2)
    }
}
