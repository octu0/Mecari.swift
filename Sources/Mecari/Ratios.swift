// Ported from google/mecari (Apache License 2.0).

/// Japanese integer ratio verbalization (`A たい B` with `0 -> れー/れい` and sokuon before `たい`).
enum RatioVerbalization {
    private static let partTai = VerbalPart.withAccent("たい", accent: 1, spelling: "対")

    /// Rewrites trailing `いち -> いっ` and spoken `じゅー -> じゅっ` before `たい` (leaving `.reading` `じゅう` unchanged).
    static func applyTaiSokuon(_ parts: inout [VerbalPart]) {
        if parts.isEmpty {
            return
        }
        let lastIndex = parts.count - 1
        let lastPron = parts[lastIndex].pron
        if lastPron == "いち" {
            parts[lastIndex].pron = "いっ"
            return
        }
        if lastPron == NumberVerbalization.tenElongated.pron {
            parts[lastIndex].pron = "じゅっ"
        }
    }

    static func verbalize(
        numeratorDigits: [Int],
        denominatorDigits: [Int],
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        if numeratorDigits.isEmpty
            || denominatorDigits.isEmpty
            || NumberVerbalization.maxCardinalDigits < numeratorDigits.count
            || NumberVerbalization.maxCardinalDigits < denominatorDigits.count {
            return nil
        }
        var numeratorParts = NumberVerbalization.unsafeCardinalWithZeroRei(
            numeratorDigits,
            outputType: outputType
        )
        applyTaiSokuon(&numeratorParts)
        let denominatorParts = NumberVerbalization.unsafeCardinalWithZeroRei(
            denominatorDigits,
            outputType: outputType
        )
        var result = numeratorParts
        result.append(partTai)
        result.append(contentsOf: denominatorParts)
        return result
    }
}

/// Ratio span matching and lattice population.
extension Populator {
    @inline(__always)
    private static func isRatioSeparator(_ codePoint: UInt32) -> Bool {
        codePoint == 0x3A || codePoint == 0x2236 || codePoint == 0x2D
    }

    mutating func populateRatios(_ spans: [NumericSpan]) {
        if spans.count < 2 {
            return
        }
        var index = 0
        while index < (spans.count - 1) {
            let numerator = spans[index + 0]
            let denominator = spans[index + 1]
            if isValidRatioPair(numerator: numerator, denominator: denominator) {
                let merged = Span(
                    beginWS: numerator.span.beginWS,
                    begin: numerator.span.begin,
                    end: denominator.span.end
                )
                if let parts = RatioVerbalization.verbalize(
                    numeratorDigits: numerator.digits,
                    denominatorDigits: denominator.digits,
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.ratio, span: merged, parts: parts)
                }
                index += 2
                continue
            }
            index += 1
        }
    }

    private func isValidRatioPair(numerator: NumericSpan, denominator: NumericSpan) -> Bool {
        if numerator.isArabicCardinal() != true || denominator.isArabicCardinal() != true {
            return false
        }
        let text = lattice.text
        let scalars = text.scalars
        let gap = denominator.span.begin - numerator.span.end
        let validSeparator: Bool
        switch gap {
        case 1:
            validSeparator = Self.isRatioSeparator(scalars[numerator.span.end])
        case 3:
            validSeparator = scalars[numerator.span.end + 0] == 0x20
                && Self.isRatioSeparator(scalars[numerator.span.end + 1])
                && scalars[numerator.span.end + 2] == 0x20
        default:
            validSeparator = false
        }
        if validSeparator != true {
            return false
        }

        if 0 < numerator.span.beginWS && Self.isRatioSeparator(scalars[numerator.span.beginWS - 1]) {
            return false
        }
        let endPos = denominator.span.end
        if endPos < text.count() {
            let checkPos = if scalars[endPos] == 0x20 { endPos + 1 } else { endPos }
            if checkPos < text.count() {
                if Self.isRatioSeparator(scalars[checkPos]) {
                    return false
                }
                if scalars[checkPos] == 0x2E
                    && (checkPos + 1) < text.count()
                    && text.properties[checkPos + 1].generalCategory().isNumber() {
                    return false
                }
            }
        }
        return true
    }
}
