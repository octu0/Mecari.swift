// Ported from google/mecari (Apache License 2.0).

/// Policy for characters outside Hiragana, Katakana, and prolonged-sound-mark ranges when splitting moras.
public enum NonMoraHandling: Sendable {
    case omitNonMora
    case individualCodePoints
    case contiguousSpans
}

/// Japanese mora segmentation and mora counting.
public enum JapaneseMoras {
    @inline(__always)
    public static func isKana(_ codePoint: UInt32) -> Bool {
        (0x3041 <= codePoint && codePoint <= 0x3096)
            || (0x30A1 <= codePoint && codePoint <= 0x30FA)
            || codePoint == 0x30FC
    }

    @inline(__always)
    public static func isYoon(_ codePoint: UInt32) -> Bool {
        switch codePoint {
        case 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x308E, 0x3083, 0x3085, 0x3087,
             0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30EE, 0x30E3, 0x30E5, 0x30E7:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    public static func isNoYoonAfter(_ codePoint: UInt32) -> Bool {
        isYoon(codePoint)
            || codePoint == 0x30FC
            || codePoint == 0x30C3
            || codePoint == 0x30F3
            || codePoint == 0x3063
            || codePoint == 0x3093
    }

    /// Splits `text` into moras, merging a full-size kana followed immediately by a small yoon kana into one mora.
    public static func split(_ text: String, nonMora: NonMoraHandling) -> [String] {
        if text.isEmpty {
            return []
        }
        let scalars = Array(text.unicodeScalars)
        var result: [String] = []
        var index = 0
        while index < scalars.count {
            let current = scalars[index]
            let cp = current.value
            if isKana(cp) {
                if isNoYoonAfter(cp) != true
                    && (index + 1) < scalars.count
                    && isYoon(scalars[index + 1].value) {
                    var pair = String.UnicodeScalarView()
                    pair.append(current)
                    pair.append(scalars[index + 1])
                    result.append(String(pair))
                    index += 2
                } else {
                    result.append(String(current))
                    index += 1
                }
                continue
            }

            switch nonMora {
            case .omitNonMora:
                index += 1
            case .individualCodePoints:
                result.append(String(current))
                index += 1
            case .contiguousSpans:
                var end = index + 1
                while end < scalars.count && isKana(scalars[end].value) != true {
                    end += 1
                }
                var span = String.UnicodeScalarView()
                for pos in index..<end {
                    span.append(scalars[pos])
                }
                result.append(String(span))
                index = end
            }
        }
        return result
    }

    /// Counts moras in `text` while omitting non-kana code points.
    public static func countMoras(_ text: String) -> Int {
        if text.isEmpty {
            return 0
        }
        let scalars = Array(text.unicodeScalars)
        var count = 0
        var index = 0
        while index < scalars.count {
            let cp = scalars[index].value
            if isKana(cp) {
                count += 1
                if isNoYoonAfter(cp) != true
                    && (index + 1) < scalars.count
                    && isYoon(scalars[index + 1].value) {
                    index += 2
                } else {
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return count
    }
}
