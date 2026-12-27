// Ported from google/mecari (Apache License 2.0).

/// Numerator and denominator digits for Unicode vulgar fraction characters (`¼`..`⅞`).
struct VulgarFraction: Equatable, Sendable {
    let numerator: Int
    let denominator: [Int]
}

/// Japanese fraction verbalization (`[整数 と] 分母 ぶん の 分子`).
enum FractionVerbalization {
    private static let partAnd = VerbalPart.withAccent("と", accent: 0, spelling: "")
    private static let partBun = VerbalPart.withAccent("ぶん", accent: 0, spelling: "分")
    private static let partNo = VerbalPart.withAccent("の", accent: 0, spelling: "")

    private static let numberFormFractions: [VulgarFraction] = [
        VulgarFraction(numerator: 1, denominator: [7]),
        VulgarFraction(numerator: 1, denominator: [9]),
        VulgarFraction(numerator: 1, denominator: [1, 0]),
        VulgarFraction(numerator: 1, denominator: [3]),
        VulgarFraction(numerator: 2, denominator: [3]),
        VulgarFraction(numerator: 1, denominator: [5]),
        VulgarFraction(numerator: 2, denominator: [5]),
        VulgarFraction(numerator: 3, denominator: [5]),
        VulgarFraction(numerator: 4, denominator: [5]),
        VulgarFraction(numerator: 1, denominator: [6]),
        VulgarFraction(numerator: 5, denominator: [6]),
        VulgarFraction(numerator: 1, denominator: [8]),
        VulgarFraction(numerator: 3, denominator: [8]),
        VulgarFraction(numerator: 5, denominator: [8]),
        VulgarFraction(numerator: 7, denominator: [8])
    ]

    static func vulgarFraction(for codePoint: UInt32) -> VulgarFraction? {
        switch codePoint {
        case 0x00BC:
            return VulgarFraction(numerator: 1, denominator: [4])
        case 0x00BD:
            return VulgarFraction(numerator: 1, denominator: [2])
        case 0x00BE:
            return VulgarFraction(numerator: 3, denominator: [4])
        default:
            if 0x2150 <= codePoint && codePoint <= 0x215E {
                return numberFormFractions[Int(codePoint - 0x2150)]
            }
            return nil
        }
    }

    static func verbalize(
        integerDigits: [Int]?,
        numeratorDigits: [Int],
        denominatorDigits: [Int],
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        if numeratorDigits.isEmpty || denominatorDigits.isEmpty {
            return nil
        }
        guard let numeratorWords = NumberVerbalization.cardinalFromDigits(
            numeratorDigits,
            outputType: outputType
        ),
              let denominatorWords = NumberVerbalization.cardinalFromDigits(
                  denominatorDigits,
                  outputType: outputType
              ) else {
            return nil
        }

        var result: [VerbalPart] = []
        if let intDigits = integerDigits, intDigits.isEmpty != true {
            guard let intWords = NumberVerbalization.cardinalFromDigits(
                intDigits,
                outputType: outputType
            ) else {
                return nil
            }
            result.append(contentsOf: intWords)
            result.append(partAnd)
        }
        result.append(contentsOf: denominatorWords)
        result.append(partBun)
        result.append(partNo)
        result.append(contentsOf: numeratorWords)
        return result
    }
}

/// Vulgar and slash-separated fraction lattice population.
extension Populator {
    @inline(__always)
    private static func isFractionSeparator(_ codePoint: UInt32) -> Bool {
        codePoint == 0x2F || codePoint == 0x2044
    }

    mutating func populateFractions(_ spans: [NumericSpan]) {
        populateVulgarFractions(spans)
        populateNonVulgarFractions(spans)
    }

    private func isValidFractionIntPart(_ numSpan: NumericSpan, fractionBegin: Int) -> Bool {
        if numSpan.isArabicCardinal() != true {
            return false
        }
        let text = lattice.text
        let afterInt = if numSpan.span.end < text.count() && text.scalars[numSpan.span.end] == 0x20 {
            numSpan.span.end + 1
        } else {
            numSpan.span.end
        }
        if afterInt != fractionBegin {
            return false
        }
        if 0 < numSpan.span.begin && Self.isFractionSeparator(text.scalars[numSpan.span.begin - 1]) {
            return false
        }
        return true
    }

    private func isValidFractionNumeratorDenominator(
        numerator: NumericSpan,
        denominator: NumericSpan
    ) -> Bool {
        if numerator.isArabicCardinal() != true || denominator.isArabicCardinal() != true {
            return false
        }
        let text = lattice.text
        let scalars = text.scalars
        let gap = denominator.span.begin - numerator.span.end
        let validSeparator: Bool
        switch gap {
        case 1:
            validSeparator = Self.isFractionSeparator(scalars[numerator.span.end])
        case 3:
            validSeparator = scalars[numerator.span.end + 0] == 0x20
                && Self.isFractionSeparator(scalars[numerator.span.end + 1])
                && scalars[numerator.span.end + 2] == 0x20
        default:
            validSeparator = false
        }
        if validSeparator != true {
            return false
        }

        if 0 < numerator.span.beginWs && Self.isFractionSeparator(scalars[numerator.span.beginWs - 1]) {
            return false
        }
        let endPos = denominator.span.end
        if endPos < text.count() {
            let checkPos = if scalars[endPos] == 0x20 { endPos + 1 } else { endPos }
            if checkPos < text.count() && Self.isFractionSeparator(scalars[checkPos]) {
                return false
            }
        }
        return true
    }

    private mutating func populateVulgarFractions(_ spans: [NumericSpan]) {
        let text = lattice.text
        let total = text.count()
        var currentSpanIndex = 0
        for position in 0..<total {
            guard let vulgar = FractionVerbalization.vulgarFraction(for: text.scalars[position]) else {
                continue
            }
            var matchedIntSpan: NumericSpan? = nil
            while currentSpanIndex < spans.count {
                let candidate = spans[currentSpanIndex]
                if position < candidate.span.end {
                    break
                }
                if isValidFractionIntPart(candidate, fractionBegin: position) {
                    matchedIntSpan = candidate
                    break
                }
                currentSpanIndex += 1
            }

            let mergedSpan: Span = if let intSpan = matchedIntSpan {
                Span(
                    beginWs: intSpan.span.beginWs,
                    begin: intSpan.span.begin,
                    end: position + 1
                )
            } else {
                Span(
                    beginWs: text.findLastPrecedingSpace(before: position),
                    begin: position,
                    end: position + 1
                )
            }

            if let parts = FractionVerbalization.verbalize(
                integerDigits: matchedIntSpan?.digits,
                numeratorDigits: [vulgar.numerator],
                denominatorDigits: vulgar.denominator,
                outputType: outputType
            ) {
                addOrUpdateSemiotic(.fraction, span: mergedSpan, parts: parts)
            }
        }
    }

    private mutating func populateNonVulgarFractions(_ spans: [NumericSpan]) {
        if spans.count < 2 {
            return
        }
        var index = 0
        while index < (spans.count - 1) {
            if (index + 2) < spans.count
                && isValidFractionIntPart(spans[index + 0], fractionBegin: spans[index + 1].span.begin)
                && isValidFractionNumeratorDenominator(numerator: spans[index + 1], denominator: spans[index + 2]) {
                let intSpan = spans[index + 0]
                let numSpan = spans[index + 1]
                let denSpan = spans[index + 2]
                let merged = Span(
                    beginWs: intSpan.span.beginWs,
                    begin: intSpan.span.begin,
                    end: denSpan.span.end
                )
                if let parts = FractionVerbalization.verbalize(
                    integerDigits: intSpan.digits,
                    numeratorDigits: numSpan.digits,
                    denominatorDigits: denSpan.digits,
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.fraction, span: merged, parts: parts)
                }
                index += 3
                continue
            }

            if isValidFractionNumeratorDenominator(numerator: spans[index + 0], denominator: spans[index + 1]) {
                let numSpan = spans[index + 0]
                let denSpan = spans[index + 1]
                let merged = Span(
                    beginWs: numSpan.span.beginWs,
                    begin: numSpan.span.begin,
                    end: denSpan.span.end
                )
                if let parts = FractionVerbalization.verbalize(
                    integerDigits: nil,
                    numeratorDigits: numSpan.digits,
                    denominatorDigits: denSpan.digits,
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.fraction, span: merged, parts: parts)
                }
                index += 2
                continue
            }

            index += 1
        }
    }
}
