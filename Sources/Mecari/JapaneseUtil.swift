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
}
