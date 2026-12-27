// Ported from google/mecari (Apache License 2.0).

/// Japanese script conversion and phonological predicates.
public enum JapaneseUtil {
    private static let smallAndVariantKanaPairs: [([Unicode.Scalar], [Unicode.Scalar])] = [
        (["ㇷ", "\u{309A}"], Array("ぷ".unicodeScalars)),
        (["セ", "\u{309A}"], Array("せ".unicodeScalars)),
        (["ツ", "\u{309A}"], Array("とぅ".unicodeScalars)),
        (["ト", "\u{309A}"], Array("とぅ".unicodeScalars)),
        (["ㇰ"], Array("く".unicodeScalars)),
        (["ㇱ"], Array("し".unicodeScalars)),
        (["ㇲ"], Array("す".unicodeScalars)),
        (["ㇳ"], Array("と".unicodeScalars)),
        (["ㇴ"], Array("ぬ".unicodeScalars)),
        (["ㇵ"], Array("は".unicodeScalars)),
        (["ㇶ"], Array("ひ".unicodeScalars)),
        (["ㇷ"], Array("ふ".unicodeScalars)),
        (["ㇸ"], Array("へ".unicodeScalars)),
        (["ㇹ"], Array("ほ".unicodeScalars)),
        (["ㇺ"], Array("む".unicodeScalars)),
        (["ㇻ"], Array("ら".unicodeScalars)),
        (["ㇼ"], Array("り".unicodeScalars)),
        (["ㇽ"], Array("る".unicodeScalars)),
        (["ㇾ"], Array("れ".unicodeScalars)),
        (["ㇿ"], Array("ろ".unicodeScalars)),
        (["ヵ"], Array("か".unicodeScalars)),
        (["ヶ"], Array("か".unicodeScalars)),
        (["ゕ"], Array("か".unicodeScalars)),
        (["ゖ"], Array("け".unicodeScalars))
    ]

    /// Converts Hiragana code points in `text` to their corresponding Katakana characters (`mecari::japanese_util::ToKatakana`).
    public static func toKatakana(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isConvertibleHiragana = (0x3041 <= value && value <= 0x3096)
                || value == 0x309D
                || value == 0x309E
            if isConvertibleHiragana, let converted = Unicode.Scalar(value + 0x60) {
                output.append(converted)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }

    /// Converts Katakana, Ainu small kana, and `ヵ`/`ヶ` variants to Hiragana readings (`KanaToHiraganaReading`).
    public static func kanaToHiraganaReading(_ kana: String) -> String {
        let scalars = Array(kana.unicodeScalars)
        var expanded = String.UnicodeScalarView()
        var index = 0
        outerLoop: while index < scalars.count {
            for (pattern, replacement) in smallAndVariantKanaPairs {
                let patternCount = pattern.count
                if (index + patternCount) <= scalars.count {
                    var matches = true
                    for offset in 0..<patternCount {
                        if scalars[index + offset] != pattern[offset] {
                            matches = false
                            break
                        }
                    }
                    if matches {
                        expanded.append(contentsOf: replacement)
                        index += patternCount
                        continue outerLoop
                    }
                }
            }
            expanded.append(scalars[index])
            index += 1
        }

        var output = String.UnicodeScalarView()
        for scalar in expanded {
            let value = scalar.value
            let isConvertibleKatakana = (0x30A1 <= value && value <= 0x30F6)
                || value == 0x30FD
                || value == 0x30FE
            if isConvertibleKatakana, let converted = Unicode.Scalar(value - 0x60) {
                output.append(converted)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }
}

extension JapaneseUtil {
    @inline(__always)
    static func isKanaCodePoint(_ codePoint: UInt32) -> Bool {
        if codePoint == 0x30FC {
            return true
        }
        let script = UnicodeTable.properties(of: codePoint).scriptName()
        return script == "Kana" || script == "Hira"
    }

    static func isKanaScalars(_ scalars: ArraySlice<UInt32>) -> Bool {
        if scalars.isEmpty {
            return false
        }
        return scalars.allSatisfy { isKanaCodePoint($0) }
    }

    /// Returns whether `pron` begins with a Hiragana consonant mora that may follow a geminate `っ` (`StartsWithGeminatableHiragana`).
    @inline(__always)
    static func startsWithGeminatableHiragana(_ pron: String) -> Bool {
        guard let firstScalar = pron.unicodeScalars.first else {
            return false
        }
        let cp = firstScalar.value
        return (0x304B <= cp && cp <= 0x3062)
            || (0x3063 <= cp && cp <= 0x3082)
            || cp == 0x3084
            || cp == 0x3086
            || cp == 0x3088
            || (0x3089 <= cp && cp <= 0x308D)
            || (0x308F <= cp && cp <= 0x3091)
            || cp == 0x3093
    }

    enum HiraganaVowelType: Equatable, Sendable {
        case none
        case a
        case i
        case u
        case e
        case o
    }

    @inline(__always)
    static func isHiraganaYoon(_ cp: UInt32) -> Bool {
        switch cp {
        case 0x30FC, 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3083, 0x3085, 0x3087, 0x308E:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    static func startsWithHiraganaYoon(_ pron: String) -> Bool {
        guard let firstScalar = pron.unicodeScalars.first else {
            return false
        }
        return isHiraganaYoon(firstScalar.value)
    }

    static func isAccentNumber(_ surface: String) -> Bool {
        if surface.isEmpty {
            return false
        }
        for scalar in surface.unicodeScalars {
            let cp = scalar.value
            if 0x30 <= cp && cp <= 0x39 {
                continue
            }
            switch cp {
            case 0x96F6, 0x3007, 0x4E00, 0x4E8C, 0x4E09, 0x56DB, 0x4E94, 0x516D,
                 0x4E03, 0x516B, 0x4E5D, 0x5341, 0x767E, 0x5343, 0x4E07, 0x5104,
                 0x5146, 0x53C2, 0x58F1, 0x5F10, 0x62FE, 0x9621, 0x842C:
                continue
            default:
                return false
            }
        }
        return true
    }

    static func isSpecialSound(_ pron: String) -> Bool {
        for scalar in pron.unicodeScalars {
            switch scalar.value {
            case 0x3083, 0x3085, 0x3087, 0x30FC, 0x3093, 0x3063:
                return true
            default:
                break
            }
        }
        return false
    }

    static func hiraganaVowelType(of cp: UInt32) -> HiraganaVowelType {
        switch cp {
        case 0x3042, 0x304B, 0x3055, 0x305F, 0x306A, 0x306F, 0x307E, 0x3084, 0x3089, 0x308F,
             0x304C, 0x3056, 0x3060, 0x3070, 0x3071, 0x3041, 0x3083, 0x308E:
            return .a
        case 0x3044, 0x304D, 0x3057, 0x3061, 0x306B, 0x3072, 0x307F, 0x308A,
             0x304E, 0x3058, 0x3062, 0x3073, 0x3074, 0x3043:
            return .i
        case 0x3046, 0x304F, 0x3059, 0x3064, 0x306C, 0x3075, 0x3080, 0x3086, 0x308B,
             0x3094, 0x3050, 0x305A, 0x3065, 0x3076, 0x3077, 0x3045, 0x3085:
            return .u
        case 0x3048, 0x3051, 0x305B, 0x3066, 0x306D, 0x3078, 0x3081, 0x308C,
             0x3052, 0x305C, 0x3067, 0x3079, 0x307A, 0x3047:
            return .e
        case 0x304A, 0x3053, 0x305D, 0x3068, 0x306E, 0x307B, 0x3082, 0x3088, 0x308D, 0x3092,
             0x3054, 0x305E, 0x3069, 0x307C, 0x307D, 0x3049, 0x3087:
            return .o
        default:
            return .none
        }
    }

    private static let ingPrecedingHiragana: Set<UInt32> = [
        0x3044, 0x304D, 0x3057, 0x3061, 0x306B, 0x3072, 0x307F, 0x308A,
        0x3090, 0x304E, 0x3058, 0x3062, 0x3073, 0x3074, 0x3043
    ]

    private static func isNonAccentMora(_ mora: String) -> Bool {
        mora == "ん" || mora == "ー" || mora == "っ"
    }

    private static func hasIngSuffix(_ pron: String) -> Bool {
        let scalars = Array(pron.unicodeScalars)
        if scalars.count < 3 {
            return false
        }
        let count = scalars.count
        if scalars[count - 2].value != 0x3093 || scalars[count - 1].value != 0x3050 {
            return false
        }
        return ingPrecedingHiragana.contains(scalars[count - 3].value)
    }

    /// Predicts the default 1-based lexical accent nucleus mora index (or `0` for flat `-ing` words) for loanword Hiragana pronunciations.
    static func defaultForeignWordAccentType(_ pronHiragana: String) -> UInt8 {
        let moras = JapaneseMoras.split(pronHiragana, nonMora: .omitNonMora)
        let numMora = moras.count
        if numMora <= 3 {
            return 1
        }
        if 4 < numMora && hasIngSuffix(pronHiragana) {
            return 0
        }
        var accentPosition = numMora - 3
        if pronHiragana.hasSuffix("ーん") != true && isNonAccentMora(moras[numMora - 1]) {
            accentPosition -= 1
        }
        while 1 <= accentPosition && isNonAccentMora(moras[accentPosition]) {
            accentPosition -= 1
        }
        let clamped = max(accentPosition, 0) + 1
        return UInt8(min(clamped, 255))
    }
}
