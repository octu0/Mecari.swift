// Ported from google/mecari (Apache License 2.0).

/// One verbalized subword carrying pronunciation, optional lexical accent, and kanji spelling (`PronAndLexAccent`).
struct VerbalPart: Equatable, Sendable {
    var pron: String
    var accents: [UInt8]
    var spelling: String

    init(pron: String, accents: [UInt8], spelling: String) {
        self.pron = pron
        self.accents = accents
        self.spelling = spelling
    }

    @inline(__always)
    static func make(_ pron: String, _ spelling: String) -> VerbalPart {
        VerbalPart(
            pron: pron,
            accents: [],
            spelling: spelling
        )
    }

    @inline(__always)
    static func withAccent(_ pron: String, accent: UInt8, spelling: String) -> VerbalPart {
        VerbalPart(
            pron: pron,
            accents: [accent],
            spelling: spelling
        )
    }

    @inline(__always)
    func toPronPart() -> PronPart {
        PronPart(
            pron: pron,
            accents: accents,
            spelling: spelling
        )
    }
}

/// Japanese number factorization and cardinal/decimal verbalization across `.pronunciation`, `.reading`, and `.tenji`.
enum NumberVerbalization {
    static let maxCardinalDigits = 20
    static let digitFactorization: [Int] = [3, 2, 1, 16, 3, 2, 1, 12, 3, 2, 1, 8, 3, 2, 1, 4, 3, 2, 1, 0]

    @inline(__always)
    static func kanjiDigit(_ codePoint: UInt32) -> Int {
        switch codePoint {
        case 0x96F6, 0x3007:
            return 0
        case 0x4E00, 0x58F1:
            return 1
        case 0x4E8C, 0x5F10:
            return 2
        case 0x4E09, 0x53C2:
            return 3
        case 0x56DB:
            return 4
        case 0x4E94:
            return 5
        case 0x516D:
            return 6
        case 0x4E03:
            return 7
        case 0x516B:
            return 8
        case 0x4E5D:
            return 9
        default:
            return -1
        }
    }

    @inline(__always)
    static func kanjiPower(_ codePoint: UInt32) -> Int {
        switch codePoint {
        case 0x5341, 0x62FE:
            return 1
        case 0x767E:
            return 2
        case 0x5343:
            return 3
        case 0x4E07, 0x842C:
            return 4
        case 0x5104:
            return 8
        case 0x5146:
            return 12
        case 0x4EAC:
            return 16
        default:
            return -1
        }
    }

    @inline(__always)
    static func isKanjiDigit(_ codePoint: UInt32) -> Bool {
        kanjiDigit(codePoint) != -1
    }

    @inline(__always)
    static func isKanjiPower(_ codePoint: UInt32) -> Bool {
        kanjiPower(codePoint) != -1
    }

    @inline(__always)
    static func isArabicDigit(_ codePoint: UInt32) -> Bool {
        0x30 <= codePoint && codePoint <= 0x39
    }

    @inline(__always)
    static func arabicDigit(_ codePoint: UInt32) -> Int {
        if isArabicDigit(codePoint) {
            return Int(codePoint) - 0x30
        }
        return -1
    }

    @inline(__always)
    static func digitArabicOrKanji(_ codePoint: UInt32) -> Int {
        let arabic = arabicDigit(codePoint)
        if arabic != -1 {
            return arabic
        }
        return kanjiDigit(codePoint)
    }

    @inline(__always)
    static func isDigitArabicOrKanji(_ codePoint: UInt32) -> Bool {
        digitArabicOrKanji(codePoint) != -1
    }

    @inline(__always)
    static func isDigitGroupSeparator(_ codePoint: UInt32) -> Bool {
        codePoint == 0x2C || codePoint == 0x3001 || codePoint == 0x20
    }

    // MARK: Pronunciation Tables

    static let hundred = VerbalPart.withAccent("ひゃく", accent: 2, spelling: "百")
    static let thousand = VerbalPart.withAccent("せん", accent: 1, spelling: "千")
    static let issen = VerbalPart.withAccent("いっせん", accent: 3, spelling: "一千")
    static let tenThousand = VerbalPart.withAccent("まん", accent: 1, spelling: "万")
    static let hundredMillion = VerbalPart.withAccent("おく", accent: 0, spelling: "億")
    static let trillionElongated = VerbalPart.withAccent("ちょー", accent: 0, spelling: "兆")
    static let trillionReading = VerbalPart.withAccent("ちょう", accent: 0, spelling: "兆")
    static let tenTrillionElongated = VerbalPart.withAccent("じゅっちょー", accent: 0, spelling: "十兆")
    static let tenTrillionReading = VerbalPart.withAccent("じゅっちょう", accent: 0, spelling: "十兆")
    static let tenQuadrillionElongated = VerbalPart.withAccent("けー", accent: 1, spelling: "京")
    static let tenQuadrillionReading = VerbalPart.withAccent("けい", accent: 1, spelling: "京")
    static let tenKeiElongated = VerbalPart.withAccent("じゅっけー", accent: 0, spelling: "十京")
    static let tenKeiReading = VerbalPart.withAccent("じゅっけい", accent: 0, spelling: "十京")

    static let tenElongated = VerbalPart.withAccent("じゅー", accent: 1, spelling: "十")
    static let tenReading = VerbalPart.withAccent("じゅう", accent: 1, spelling: "十")
    static let zero = VerbalPart.withAccent("ぜろ", accent: 1, spelling: "ゼロ")
    static let zeroMaru = VerbalPart.withAccent("まる", accent: 0, spelling: "丸")
    static let zeroReiElongated = VerbalPart.withAccent("れー", accent: 1, spelling: "零")
    static let zeroReiReading = VerbalPart.withAccent("れい", accent: 1, spelling: "零")
    static let twoLong = VerbalPart.withAccent("にー", accent: 1, spelling: "二")
    static let twoShort = VerbalPart.withAccent("に", accent: 1, spelling: "二")
    static let fiveLong = VerbalPart.withAccent("ごー", accent: 1, spelling: "五")
    static let fiveShort = VerbalPart.withAccent("ご", accent: 1, spelling: "五")
    static let dotTen = VerbalPart.withAccent("てん", accent: 0, spelling: "点")

    private static let hundredsElongated: [VerbalPart] = [
        hundred,
        VerbalPart.withAccent("にひゃく", accent: 3, spelling: "二百"),
        VerbalPart.withAccent("さんびゃく", accent: 1, spelling: "三百"),
        VerbalPart.withAccent("よんひゃく", accent: 1, spelling: "四百"),
        VerbalPart.withAccent("ごひゃく", accent: 3, spelling: "五百"),
        VerbalPart.withAccent("ろっぴゃく", accent: 4, spelling: "六百"),
        VerbalPart.withAccent("ななひゃく", accent: 2, spelling: "七百"),
        VerbalPart.withAccent("はっぴゃく", accent: 4, spelling: "八百"),
        VerbalPart.withAccent("きゅーひゃく", accent: 1, spelling: "九百")
    ]

    private static let hundredsReading: [VerbalPart] = [
        hundred,
        VerbalPart.withAccent("にひゃく", accent: 3, spelling: "二百"),
        VerbalPart.withAccent("さんびゃく", accent: 1, spelling: "三百"),
        VerbalPart.withAccent("よんひゃく", accent: 1, spelling: "四百"),
        VerbalPart.withAccent("ごひゃく", accent: 3, spelling: "五百"),
        VerbalPart.withAccent("ろっぴゃく", accent: 4, spelling: "六百"),
        VerbalPart.withAccent("ななひゃく", accent: 2, spelling: "七百"),
        VerbalPart.withAccent("はっぴゃく", accent: 4, spelling: "八百"),
        VerbalPart.withAccent("きゅうひゃく", accent: 1, spelling: "九百")
    ]

    private static let hundredsSokuonElongated: [VerbalPart] = [
        VerbalPart.withAccent("ひゃっ", accent: 2, spelling: "百"),
        VerbalPart.withAccent("にひゃっ", accent: 2, spelling: "二百"),
        VerbalPart.withAccent("さんびゃっ", accent: 1, spelling: "三百"),
        VerbalPart.withAccent("よんひゃっ", accent: 1, spelling: "四百"),
        VerbalPart.withAccent("ごひゃっ", accent: 3, spelling: "五百"),
        VerbalPart.withAccent("ろっぴゃっ", accent: 4, spelling: "六百"),
        VerbalPart.withAccent("ななひゃっ", accent: 2, spelling: "七百"),
        VerbalPart.withAccent("はっぴゃっ", accent: 4, spelling: "八百"),
        VerbalPart.withAccent("きゅーひゃっ", accent: 1, spelling: "九百")
    ]

    private static let hundredsSokuonReading: [VerbalPart] = [
        VerbalPart.withAccent("ひゃっ", accent: 2, spelling: "百"),
        VerbalPart.withAccent("にひゃっ", accent: 2, spelling: "二百"),
        VerbalPart.withAccent("さんびゃっ", accent: 1, spelling: "三百"),
        VerbalPart.withAccent("よんひゃっ", accent: 1, spelling: "四百"),
        VerbalPart.withAccent("ごひゃっ", accent: 3, spelling: "五百"),
        VerbalPart.withAccent("ろっぴゃっ", accent: 4, spelling: "六百"),
        VerbalPart.withAccent("ななひゃっ", accent: 2, spelling: "七百"),
        VerbalPart.withAccent("はっぴゃっ", accent: 4, spelling: "八百"),
        VerbalPart.withAccent("きゅうひゃっ", accent: 1, spelling: "九百")
    ]

    private static let thousandsElongated: [VerbalPart] = [
        issen,
        VerbalPart.withAccent("にせん", accent: 2, spelling: "二千"),
        VerbalPart.withAccent("さんぜん", accent: 3, spelling: "三千"),
        VerbalPart.withAccent("よんせん", accent: 3, spelling: "四千"),
        VerbalPart.withAccent("ごせん", accent: 2, spelling: "五千"),
        VerbalPart.withAccent("ろくせん", accent: 3, spelling: "六千"),
        VerbalPart.withAccent("ななせん", accent: 3, spelling: "七千"),
        VerbalPart.withAccent("はっせん", accent: 3, spelling: "八千"),
        VerbalPart.withAccent("きゅーせん", accent: 3, spelling: "九千")
    ]

    private static let thousandsReading: [VerbalPart] = [
        issen,
        VerbalPart.withAccent("にせん", accent: 2, spelling: "二千"),
        VerbalPart.withAccent("さんぜん", accent: 3, spelling: "三千"),
        VerbalPart.withAccent("よんせん", accent: 3, spelling: "四千"),
        VerbalPart.withAccent("ごせん", accent: 2, spelling: "五千"),
        VerbalPart.withAccent("ろくせん", accent: 3, spelling: "六千"),
        VerbalPart.withAccent("ななせん", accent: 3, spelling: "七千"),
        VerbalPart.withAccent("はっせん", accent: 3, spelling: "八千"),
        VerbalPart.withAccent("きゅうせん", accent: 3, spelling: "九千")
    ]

    private static let trillionsElongated: [VerbalPart] = [
        VerbalPart.withAccent("いっちょー", accent: 0, spelling: "一兆"),
        VerbalPart.withAccent("にちょー", accent: 1, spelling: "二兆"),
        VerbalPart.withAccent("さんちょー", accent: 1, spelling: "三兆"),
        VerbalPart.withAccent("よんちょー", accent: 1, spelling: "四兆"),
        VerbalPart.withAccent("ごちょー", accent: 0, spelling: "五兆"),
        VerbalPart.withAccent("ろくちょー", accent: 0, spelling: "六兆"),
        VerbalPart.withAccent("ななちょー", accent: 2, spelling: "七兆"),
        VerbalPart.withAccent("はっちょー", accent: 0, spelling: "八兆"),
        VerbalPart.withAccent("きゅーちょー", accent: 0, spelling: "九兆")
    ]

    private static let trillionsReading: [VerbalPart] = [
        VerbalPart.withAccent("いっちょう", accent: 0, spelling: "一兆"),
        VerbalPart.withAccent("にちょう", accent: 1, spelling: "二兆"),
        VerbalPart.withAccent("さんちょう", accent: 1, spelling: "三兆"),
        VerbalPart.withAccent("よんちょう", accent: 1, spelling: "四兆"),
        VerbalPart.withAccent("ごちょう", accent: 0, spelling: "五兆"),
        VerbalPart.withAccent("ろくちょう", accent: 0, spelling: "六兆"),
        VerbalPart.withAccent("ななちょう", accent: 2, spelling: "七兆"),
        VerbalPart.withAccent("はっちょう", accent: 0, spelling: "八兆"),
        VerbalPart.withAccent("きゅうちょう", accent: 0, spelling: "九兆")
    ]

    private static let tenQuadrillionsElongated: [VerbalPart] = [
        VerbalPart.withAccent("いっけー", accent: 0, spelling: "一京"),
        VerbalPart.withAccent("にけー", accent: 1, spelling: "二京"),
        VerbalPart.withAccent("さんけー", accent: 1, spelling: "三京"),
        VerbalPart.withAccent("よんけー", accent: 1, spelling: "四京"),
        VerbalPart.withAccent("ごけー", accent: 0, spelling: "五京"),
        VerbalPart.withAccent("ろっけー", accent: 0, spelling: "六京"),
        VerbalPart.withAccent("ななけー", accent: 2, spelling: "七京"),
        VerbalPart.withAccent("はっけー", accent: 0, spelling: "八京"),
        VerbalPart.withAccent("きゅーけー", accent: 0, spelling: "九京")
    ]

    private static let tenQuadrillionsReading: [VerbalPart] = [
        VerbalPart.withAccent("いっけい", accent: 0, spelling: "一京"),
        VerbalPart.withAccent("にけい", accent: 1, spelling: "二京"),
        VerbalPart.withAccent("さんけい", accent: 1, spelling: "三京"),
        VerbalPart.withAccent("よんけい", accent: 1, spelling: "四京"),
        VerbalPart.withAccent("ごけい", accent: 0, spelling: "五京"),
        VerbalPart.withAccent("ろっけい", accent: 0, spelling: "六京"),
        VerbalPart.withAccent("ななけい", accent: 2, spelling: "七京"),
        VerbalPart.withAccent("はっけい", accent: 0, spelling: "八京"),
        VerbalPart.withAccent("きゅうけい", accent: 0, spelling: "九京")
    ]

    private static let digitsShortElongated: [VerbalPart] = [
        zero,
        VerbalPart.withAccent("いち", accent: 2, spelling: "一"),
        twoShort,
        VerbalPart.withAccent("さん", accent: 0, spelling: "三"),
        VerbalPart.withAccent("よん", accent: 1, spelling: "四"),
        fiveShort,
        VerbalPart.withAccent("ろく", accent: 2, spelling: "六"),
        VerbalPart.withAccent("なな", accent: 1, spelling: "七"),
        VerbalPart.withAccent("はち", accent: 2, spelling: "八"),
        VerbalPart.withAccent("きゅー", accent: 1, spelling: "九")
    ]

    private static let digitsShortReading: [VerbalPart] = [
        zero,
        VerbalPart.withAccent("いち", accent: 2, spelling: "一"),
        twoShort,
        VerbalPart.withAccent("さん", accent: 0, spelling: "三"),
        VerbalPart.withAccent("よん", accent: 1, spelling: "四"),
        fiveShort,
        VerbalPart.withAccent("ろく", accent: 2, spelling: "六"),
        VerbalPart.withAccent("なな", accent: 1, spelling: "七"),
        VerbalPart.withAccent("はち", accent: 2, spelling: "八"),
        VerbalPart.withAccent("きゅう", accent: 1, spelling: "九")
    ]

    private static let digitsLongElongated: [VerbalPart] = [
        zero,
        digitsShortElongated[1],
        twoLong,
        digitsShortElongated[3],
        digitsShortElongated[4],
        fiveLong,
        digitsShortElongated[6],
        digitsShortElongated[7],
        digitsShortElongated[8],
        digitsShortElongated[9]
    ]

    private static let digitsLongReading: [VerbalPart] = [
        zero,
        digitsShortReading[1],
        twoLong,
        digitsShortReading[3],
        digitsShortReading[4],
        fiveLong,
        digitsShortReading[6],
        digitsShortReading[7],
        digitsShortReading[8],
        digitsShortReading[9]
    ]

    static let englishDigits: [VerbalPart] = [
        zero,
        VerbalPart.withAccent("わん", accent: 1, spelling: "ワン"),
        VerbalPart.withAccent("つー", accent: 1, spelling: "ツー"),
        VerbalPart.withAccent("すりー", accent: 2, spelling: "スリー"),
        VerbalPart.withAccent("ふぉー", accent: 1, spelling: "フォー"),
        VerbalPart.withAccent("ふぁいぶ", accent: 1, spelling: "ファイブ"),
        VerbalPart.withAccent("しっくす", accent: 1, spelling: "シックス"),
        VerbalPart.withAccent("せぶん", accent: 1, spelling: "セブン"),
        VerbalPart.withAccent("えいと", accent: 1, spelling: "エイト"),
        VerbalPart.withAccent("ないん", accent: 1, spelling: "ナイン")
    ]

    @inline(__always)
    static func zeroRei(for outputType: MecariOutputType) -> VerbalPart {
        if outputType == .pronunciation {
            return zeroReiElongated
        }
        return zeroReiReading
    }

    @inline(__always)
    static func ten(for outputType: MecariOutputType) -> VerbalPart {
        if outputType != .reading {
            return tenElongated
        }
        return tenReading
    }

    @inline(__always)
    static func nativeDigitShort(_ digit: Int, outputType: MecariOutputType) -> VerbalPart {
        if outputType != .reading {
            return digitsShortElongated[digit]
        }
        return digitsShortReading[digit]
    }

    @inline(__always)
    static func nativeDigitLong(_ digit: Int, outputType: MecariOutputType) -> VerbalPart {
        if outputType != .reading {
            return digitsLongElongated[digit]
        }
        return digitsLongReading[digit]
    }

    @inline(__always)
    static func powerPron(_ power: Int, outputType: MecariOutputType) -> VerbalPart? {
        switch power {
        case 1:
            return ten(for: outputType)
        case 2:
            return hundred
        case 3:
            return thousand
        case 4:
            return tenThousand
        case 8:
            return hundredMillion
        case 12:
            if outputType != .reading {
                return trillionElongated
            }
            return trillionReading
        case 16:
            if outputType == .pronunciation {
                return tenQuadrillionElongated
            }
            return tenQuadrillionReading
        default:
            return nil
        }
    }

    // MARK: Digit Utilities

    @inline(__always)
    static func isEmptyOrAllZero(_ digits: [Int]) -> Bool {
        digits.allSatisfy { $0 == 0 }
    }

    static func removeZeroesTail(_ digits: [Int]) -> [Int] {
        var trimmed = digits
        while 1 < trimmed.count && trimmed[trimmed.count - 1] == 0 {
            trimmed.removeLast()
        }
        return trimmed
    }

    static func removeLeadingZeroes(_ digits: [Int]) -> [Int] {
        var trimmed = digits
        while 1 < trimmed.count && trimmed[0] == 0 {
            trimmed.removeFirst()
        }
        return trimmed
    }

    // MARK: Cardinals

    private static func verbalizeFactor(
        digits: [Int],
        digitIndex: Int,
        factorIndex: Int,
        prevNonzeroFactor: Int,
        prevNonzeroDigit: Int,
        outputType: MecariOutputType,
        result: inout [VerbalPart]
    ) -> Bool {
        let digit = digits[digitIndex + 0]
        let factor = digitFactorization[factorIndex]
        if digit == 0 && (factor <= 3 || 4 <= prevNonzeroFactor) {
            return false
        }

        switch factor {
        case 2:
            let part = if outputType != .reading {
                hundredsElongated[digit - 1]
            } else {
                hundredsReading[digit - 1]
            }
            result.append(part)
        case 3:
            // Emit `いっせん` for 1 at the thousands place when the trailing 3 digits are all 0,
            // except for standalone 1000 (no higher non-zero digits and no higher 4-digit unit following).
            let trailingAllZero = digits[digitIndex + 1] == 0
                && digits[digitIndex + 2] == 0
                && digits[digitIndex + 3] == 0
            let isStandaloneThousand = prevNonzeroFactor == -1 && digits.count <= (digitIndex + 4)
            if digit == 1 && (isStandaloneThousand || trailingAllZero != true) {
                result.append(thousand)
            } else {
                let part = if outputType != .reading {
                    thousandsElongated[digit - 1]
                } else {
                    thousandsReading[digit - 1]
                }
                result.append(part)
            }
        case 12:
            if digit == 0 {
                if prevNonzeroFactor == 1 {
                    let tenTrillion = if outputType != .reading {
                        tenTrillionElongated
                    } else {
                        tenTrillionReading
                    }
                    result[result.count - 1] = tenTrillion
                } else {
                    let trillion = if outputType != .reading {
                        trillionElongated
                    } else {
                        trillionReading
                    }
                    result.append(trillion)
                }
            } else {
                let part = if outputType != .reading {
                    trillionsElongated[digit - 1]
                } else {
                    trillionsReading[digit - 1]
                }
                result.append(part)
            }
        case 16:
            if digit == 0 {
                if prevNonzeroFactor == 1 {
                    let tenKei = if outputType == .pronunciation {
                        tenKeiElongated
                    } else {
                        tenKeiReading
                    }
                    result[result.count - 1] = tenKei
                } else {
                    if prevNonzeroFactor == 2 {
                        let sokuonHundred = if outputType != .reading {
                            hundredsSokuonElongated[prevNonzeroDigit - 1]
                        } else {
                            hundredsSokuonReading[prevNonzeroDigit - 1]
                        }
                        result[result.count - 1] = sokuonHundred
                    }
                    let kei = if outputType == .pronunciation {
                        tenQuadrillionElongated
                    } else {
                        tenQuadrillionReading
                    }
                    result.append(kei)
                }
            } else {
                let part = if outputType == .pronunciation {
                    tenQuadrillionsElongated[digit - 1]
                } else {
                    tenQuadrillionsReading[digit - 1]
                }
                result.append(part)
            }
        default:
            if digit != 0 && (digit == 1 && factor == 1) != true {
                result.append(nativeDigitShort(digit, outputType: outputType))
            }
            if factor != 0, let powerPart = powerPron(factor, outputType: outputType) {
                result.append(powerPart)
            }
        }
        return true
    }

    static func cardinalFromDigits(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart]? {
        if maxCardinalDigits < digits.count {
            return nil
        }
        return unsafeCardinalFromDigits(digits, outputType: outputType)
    }

    static func unsafeCardinalFromDigits(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart] {
        if digits.count == 1 && digits[0] == 0 {
            return [zero]
        }
        return verbalizeNonZeroCardinal(digits, outputType: outputType)
    }

    static func unsafeCardinalWithZeroRei(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart] {
        if digits.count == 1 && digits[0] == 0 {
            return [zeroRei(for: outputType)]
        }
        return verbalizeNonZeroCardinal(digits, outputType: outputType)
    }

    private static func verbalizeNonZeroCardinal(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart] {
        var result: [VerbalPart] = []
        var factorIndex = maxCardinalDigits - digits.count
        var prevFactor = -1
        var prevDigit = -1
        for index in 0..<digits.count {
            let emitted = verbalizeFactor(
                digits: digits,
                digitIndex: index,
                factorIndex: factorIndex,
                prevNonzeroFactor: prevFactor,
                prevNonzeroDigit: prevDigit,
                outputType: outputType,
                result: &result
            )
            if emitted {
                prevFactor = digitFactorization[factorIndex]
                prevDigit = digits[index]
            }
            factorIndex += 1
        }
        return result
    }

    // MARK: Parsing

    static func parseArabicCardinal(_ input: [UInt32]) -> [Int]? {
        guard let first = input.first else {
            return nil
        }
        let firstDigit = arabicDigit(first)
        if firstDigit == -1 || (firstDigit == 0 && 1 < input.count) {
            return nil
        }
        var digits = [firstDigit]
        for cp in input.dropFirst() {
            if isDigitGroupSeparator(cp) {
                continue
            }
            let digit = arabicDigit(cp)
            if digit == -1 || digits.count == maxCardinalDigits {
                return nil
            }
            digits.append(digit)
        }
        return digits
    }

    static func parseMixedKanjiCardinal(_ input: [UInt32]) -> [Int]? {
        guard let first = input.first else {
            return nil
        }
        if digitArabicOrKanji(first) == 0 {
            if input.count != 1 {
                return nil
            }
            return [0]
        }

        var factorIndex = maxCardinalDigits
        var digits: [Int] = []
        var kanjiPowerValue = -1
        for cp in input.reversed() {
            if isDigitGroupSeparator(cp) {
                continue
            }
            let digit = digitArabicOrKanji(cp)
            if digit != -1 {
                if kanjiPowerValue != -1 {
                    digits[digits.count - 1] = digit
                    kanjiPowerValue = -1
                } else {
                    if factorIndex == 0 {
                        return nil
                    }
                    digits.append(digit)
                    factorIndex -= 1
                }
                continue
            }

            let prevPower = kanjiPowerValue
            kanjiPowerValue = kanjiPower(cp)
            if kanjiPowerValue == -1 {
                return nil
            }
            if prevPower != -1 && prevPower < 4 {
                digits[digits.count - 1] = 1
            }

            var powerAllowed = false
            var cursor = factorIndex
            while 0 < cursor {
                digits.append(0)
                factorIndex -= 1
                if digitFactorization[cursor - 1] == kanjiPowerValue {
                    powerAllowed = true
                    break
                }
                cursor -= 1
            }
            if powerAllowed != true {
                return nil
            }
        }

        if 3 < kanjiPowerValue || digits.isEmpty {
            return nil
        }
        digits.reverse()
        if digits[0] == 0 {
            digits[0] = 1
        }
        return digits
    }

    static func parseFraction(_ input: [UInt32], digitParser: (UInt32) -> Int) -> [Int]? {
        var digits: [Int] = []
        for cp in input {
            let digit = digitParser(cp)
            if digit == -1 {
                return nil
            }
            digits.append(digit)
        }
        return digits
    }

    // MARK: Decimals

    private static func multiplyBy10(intPart: inout [Int], fracPart: inout [Int]) {
        if fracPart.isEmpty {
            if isEmptyOrAllZero(intPart) != true {
                intPart.append(0)
            }
            return
        }
        if (isEmptyOrAllZero(intPart) && fracPart[0] == 0) != true {
            intPart.append(fracPart[0])
        }
        fracPart.removeFirst()
    }

    private static func quantityLog10(_ quantityScalars: [UInt32]) -> Int? {
        var totalPower = 0
        var prevPower = -1
        for cp in quantityScalars {
            let power = kanjiPower(cp)
            if power == -1 || power <= prevPower {
                return nil
            }
            prevPower = power
            totalPower += power
        }
        return totalPower
    }

    /// Decimal verbalization for general number and range spans (`omit_nil_frac_part = false`, `omit_trailing_frac_part_zeroes = false`).
    static func decimalForNumberPopulator(
        intPart: [Int],
        fracPart: [Int],
        quantity: String,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        verbalizeDecimal(
            intPartInput: intPart,
            fracPartInput: fracPart,
            quantityInput: quantity,
            omitNilFracPart: false,
            omitTrailingFracPartZeroes: false,
            outputType: outputType
        )
    }

    /// Decimal verbalization for monetary amounts (`omit_nil_frac_part = true`, `omit_trailing_frac_part_zeroes = true`).
    static func decimalForMoney(
        intPart: [Int],
        fracPart: [Int],
        quantity: String,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        verbalizeDecimal(
            intPartInput: intPart,
            fracPartInput: fracPart,
            quantityInput: quantity,
            omitNilFracPart: true,
            omitTrailingFracPartZeroes: true,
            outputType: outputType
        )
    }

    private static func verbalizeDecimal(
        intPartInput: [Int],
        fracPartInput: [Int],
        quantityInput: String,
        omitNilFracPart: Bool,
        omitTrailingFracPartZeroes: Bool,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        var intPart = intPartInput
        var fracPart = fracPartInput
        var quantity = quantityInput
        var normalizedQuantity = true

        switch quantity {
        case "百万":
            multiplyBy10(intPart: &intPart, fracPart: &fracPart)
            multiplyBy10(intPart: &intPart, fracPart: &fracPart)
            quantity = "万"
        case "千万":
            multiplyBy10(intPart: &intPart, fracPart: &fracPart)
            multiplyBy10(intPart: &intPart, fracPart: &fracPart)
            multiplyBy10(intPart: &intPart, fracPart: &fracPart)
            quantity = "万"
        case "十億":
            multiplyBy10(intPart: &intPart, fracPart: &fracPart)
            quantity = "億"
        default:
            normalizedQuantity = false
        }

        if normalizedQuantity {
            if isEmptyOrAllZero(intPart) {
                intPart = [0]
            }
            if isEmptyOrAllZero(fracPart) {
                fracPart = []
            }
        }

        let hasFracDigits = if omitNilFracPart {
            isEmptyOrAllZero(fracPart) != true
        } else {
            fracPart.isEmpty != true
        }

        if hasFracDigits != true {
            if quantity.isEmpty != true {
                if isEmptyOrAllZero(intPart) {
                    if intPart.isEmpty {
                        intPart.append(0)
                    }
                } else {
                    guard let powerOf10 = quantityLog10(quantity.unicodeScalars.map(\.value)) else {
                        return nil
                    }
                    intPart.append(contentsOf: Array(repeating: 0, count: powerOf10))
                }
            }
            return cardinalFromDigits(intPart, outputType: outputType)
        }

        var result: [VerbalPart] = []
        let useZeroRei = isEmptyOrAllZero(intPart)
        if useZeroRei {
            result.append(zeroRei(for: outputType))
        } else {
            guard let cardinal = cardinalFromDigits(intPart, outputType: outputType) else {
                return nil
            }
            result = cardinal
            let lastIndex = result.count - 1
            let lastPron = result[lastIndex].pron
            let tenPron = ten(for: outputType).pron
            switch true {
            case lastPron == "いち":
                result[lastIndex].pron = "いっ"
            case lastPron == "はち":
                result[lastIndex].pron = "はっ"
            case lastPron == tenPron:
                result[lastIndex].pron = "じゅっ"
            case lastPron == "に":
                result[lastIndex] = twoLong
            case lastPron == "ご":
                result[lastIndex] = fiveLong
            default:
                break
            }
        }

        result.append(dotTen)
        let fracDigits = if omitTrailingFracPartZeroes {
            removeZeroesTail(fracPart)
        } else {
            fracPart
        }

        for digit in fracDigits {
            if digit == 0 && useZeroRei {
                result.append(zeroRei(for: outputType))
            } else {
                result.append(nativeDigitLong(digit, outputType: outputType))
            }
        }

        if fracDigits.count == 1 && fracDigits[0] != 0 {
            result[result.count - 1] = nativeDigitShort(fracDigits[0], outputType: outputType)
        }
        let lastDigit = fracDigits.last ?? 0
        var quantityScalars = Array(quantity.unicodeScalars.map(\.value))
        if quantityScalars.isEmpty != true {
            adjustLastDigitBeforeQuantity(
                result: &result,
                lastDigit: lastDigit,
                quantityScalars: &quantityScalars,
                outputType: outputType
            )
            for cp in quantityScalars {
                guard let powerPart = powerPron(kanjiPower(cp), outputType: outputType) else {
                    return nil
                }
                result.append(powerPart)
            }
        }
        return result
    }

    private static func adjustLastDigitBeforeQuantity(
        result: inout [VerbalPart],
        lastDigit: Int,
        quantityScalars: inout [UInt32],
        outputType: MecariOutputType
    ) {
        if lastDigit == 2 || lastDigit == 5 {
            result[result.count - 1] = nativeDigitShort(lastDigit, outputType: outputType)
            return
        }
        if quantityScalars[0] == 0x767E && (lastDigit == 3 || lastDigit == 6 || lastDigit == 8) {
            let hundredPart = if outputType == .pronunciation {
                hundredsElongated[lastDigit - 1]
            } else {
                hundredsReading[lastDigit - 1]
            }
            result[result.count - 1] = hundredPart
            quantityScalars.removeFirst()
            return
        }
        if quantityScalars[0] != 0x5343 {
            return
        }
        switch lastDigit {
        case 0:
            result[result.count - 1] = zero
        case 1:
            result[result.count - 1] = issen
            quantityScalars.removeFirst()
        case 3, 8:
            let thousandPart = if outputType == .pronunciation {
                thousandsElongated[lastDigit - 1]
            } else {
                thousandsReading[lastDigit - 1]
            }
            result[result.count - 1] = thousandPart
            quantityScalars.removeFirst()
        default:
            break
        }
    }
}
