// Ported from google/mecari (Apache License 2.0).

/// Verbalization for `0b` binary, `0o` octal, and `0x` hexadecimal digit literals, plus shared ASCII letter spell-out.
enum BasePrefixedDigitsVerbalization {
    private static let basePrefix2 = VerbalPart.withAccent("に", accent: 0, spelling: "二")
    private static let basePrefix8 = VerbalPart.withAccent("はっ", accent: 0, spelling: "八")
    private static let basePrefix16Elongated = VerbalPart.withAccent("じゅーろく", accent: 0, spelling: "十六")
    private static let basePrefix16Reading = VerbalPart.withAccent("じゅうろく", accent: 0, spelling: "十六")
    private static let baseSuffixElongated = VerbalPart.withAccent("しんすー", accent: 0, spelling: "進数")
    private static let baseSuffixReading = VerbalPart.withAccent("しんすう", accent: 0, spelling: "進数")

    static func verbalizeAsciiLetter(_ codePoint: UInt32) -> VerbalPart? {
        let upper: UInt32
        if 0x41 <= codePoint && codePoint <= 0x5A {
            upper = codePoint
        } else {
            if 0x61 <= codePoint && codePoint <= 0x7A {
                upper = codePoint - 0x20
            } else {
                return nil
            }
        }
        let pron = Populator.asciiLetters[Int(upper - 0x41)]
        let spelling = if let scalar = Unicode.Scalar(upper) { String(scalar) } else { "" }
        return VerbalPart.withAccent(pron, accent: 1, spelling: spelling)
    }

    static func verbalizeAsciiLetters(_ text: String) -> [VerbalPart] {
        var result: [VerbalPart] = []
        for scalar in text.unicodeScalars {
            if let part = verbalizeAsciiLetter(scalar.value) {
                result.append(part)
            }
        }
        if result.count == 1 {
            result[0].spelling = ""
        }
        return result
    }

    static func verbalizeBinary(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart]? {
        if digits.isEmpty {
            return nil
        }
        let suffix = if outputType != .reading { baseSuffixElongated } else { baseSuffixReading }
        var result: [VerbalPart] = [basePrefix2, suffix]
        for digit in digits {
            if digit < 0 || 2 <= digit {
                return nil
            }
            result.append(NumberVerbalization.nativeDigitLong(digit, outputType: outputType))
        }
        return result
    }

    static func verbalizeOctal(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart]? {
        if digits.isEmpty {
            return nil
        }
        let suffix = if outputType != .reading { baseSuffixElongated } else { baseSuffixReading }
        var result: [VerbalPart] = [basePrefix8, suffix]
        for digit in digits {
            if digit < 0 || 8 <= digit {
                return nil
            }
            result.append(NumberVerbalization.nativeDigitLong(digit, outputType: outputType))
        }
        return result
    }

    static func verbalizeHexadecimal(
        _ hexScalars: ArraySlice<UInt32>,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        if hexScalars.isEmpty {
            return nil
        }
        let prefix = if outputType != .reading { basePrefix16Elongated } else { basePrefix16Reading }
        let suffix = if outputType != .reading { baseSuffixElongated } else { baseSuffixReading }
        var result: [VerbalPart] = [prefix, suffix]
        for cp in hexScalars {
            if 0x30 <= cp && cp <= 0x39 {
                let digit = Int(cp - 0x30)
                result.append(NumberVerbalization.nativeDigitLong(digit, outputType: outputType))
                continue
            }
            let isHexLetter = (0x41 <= cp && cp <= 0x46) || (0x61 <= cp && cp <= 0x66)
            if isHexLetter, let letterPart = verbalizeAsciiLetter(cp) {
                result.append(letterPart)
                continue
            }
            return nil
        }
        return result
    }
}

/// Binary, octal, and hexadecimal base-prefixed digit lattice population.
extension Populator {
    @inline(__always)
    private static func isAsciiAlphanumericScalar(_ cp: UInt32) -> Bool {
        (0x30 <= cp && cp <= 0x39)
            || (0x41 <= cp && cp <= 0x5A)
            || (0x61 <= cp && cp <= 0x7A)
    }

    private func isValidBasePrefixZeroBegin(_ span: NumericSpan) -> Bool {
        if span.digits.count != 1
            || span.digits[0] != 0
            || span.hasKanjiDigit
            || span.isDecimalPart() {
            return false
        }
        if span.span.beginWs == 0 || span.span.beginWs != span.span.begin {
            return true
        }
        let prev = lattice.text.scalars[span.span.begin - 1]
        return 0xFF < prev || Self.isAsciiAlphanumericScalar(prev) != true
    }

    private func isValidBasePrefixedEnd(_ endPosition: Int) -> Bool {
        let text = lattice.text
        if endPosition == text.count() {
            return true
        }
        let next = text.scalars[endPosition]
        return 0xFF < next || Self.isAsciiAlphanumericScalar(next) != true
    }

    mutating func populateBasePrefixedDigits(_ spans: [NumericSpan]) {
        if spans.isEmpty {
            return
        }
        if 1 < spans.count {
            for index in 0..<(spans.count - 1) {
                let current = spans[index + 0]
                if isValidBasePrefixZeroBegin(current) != true {
                    continue
                }
                let nextSpan = spans[index + 1]
                populateBinaryMatch(zeroSpan: current, digitsSpan: nextSpan)
                populateOctalMatch(zeroSpan: current, digitsSpan: nextSpan)
                populateHexadecimalMatch(zeroSpan: current)
            }
        }
        let lastSpan = spans[spans.count - 1]
        if isValidBasePrefixZeroBegin(lastSpan) {
            populateHexadecimalMatch(zeroSpan: lastSpan)
        }
    }

    private mutating func populateBinaryMatch(zeroSpan: NumericSpan, digitsSpan: NumericSpan) {
        if digitsSpan.span.begin != (zeroSpan.span.end + 1) {
            return
        }
        let scalars = lattice.text.scalars
        let total = lattice.text.count()
        let prefixPos = zeroSpan.span.end
        if total <= (prefixPos + 1) || scalars[prefixPos] != 0x62 {
            return
        }
        var cursor = prefixPos + 1
        while cursor < total && (scalars[cursor] == 0x30 || scalars[cursor] == 0x31) {
            cursor += 1
        }
        if cursor == (prefixPos + 1)
            || cursor != digitsSpan.span.end
            || isValidBasePrefixedEnd(cursor) != true {
            return
        }
        if let parts = BasePrefixedDigitsVerbalization.verbalizeBinary(
            digitsSpan.digits,
            outputType: outputType
        ) {
            let merged = Span(
                beginWs: zeroSpan.span.beginWs,
                begin: zeroSpan.span.begin,
                end: digitsSpan.span.end
            )
            addOrUpdateSemiotic(.basePrefixedDigits, span: merged, parts: parts)
        }
    }

    private mutating func populateOctalMatch(zeroSpan: NumericSpan, digitsSpan: NumericSpan) {
        if digitsSpan.span.begin != (zeroSpan.span.end + 1) {
            return
        }
        let scalars = lattice.text.scalars
        let total = lattice.text.count()
        let prefixPos = zeroSpan.span.end
        if total <= (prefixPos + 1) || scalars[prefixPos] != 0x6F {
            return
        }
        var cursor = prefixPos + 1
        while cursor < total && 0x30 <= scalars[cursor] && scalars[cursor] < 0x38 {
            cursor += 1
        }
        if cursor == (prefixPos + 1)
            || cursor != digitsSpan.span.end
            || isValidBasePrefixedEnd(cursor) != true {
            return
        }
        if let parts = BasePrefixedDigitsVerbalization.verbalizeOctal(
            digitsSpan.digits,
            outputType: outputType
        ) {
            let merged = Span(
                beginWs: zeroSpan.span.beginWs,
                begin: zeroSpan.span.begin,
                end: digitsSpan.span.end
            )
            addOrUpdateSemiotic(.basePrefixedDigits, span: merged, parts: parts)
        }
    }

    private mutating func populateHexadecimalMatch(zeroSpan: NumericSpan) {
        let scalars = lattice.text.scalars
        let total = lattice.text.count()
        let prefixPos = zeroSpan.span.end
        if total <= (prefixPos + 1) || scalars[prefixPos] != 0x78 {
            return
        }
        var cursor = prefixPos + 1
        while cursor < total {
            let cp = scalars[cursor]
            let isHex = (0x30 <= cp && cp <= 0x39)
                || (0x41 <= cp && cp <= 0x46)
                || (0x61 <= cp && cp <= 0x66)
            if isHex != true {
                break
            }
            cursor += 1
        }
        if cursor == (prefixPos + 1) || isValidBasePrefixedEnd(cursor) != true {
            return
        }
        if let parts = BasePrefixedDigitsVerbalization.verbalizeHexadecimal(
            scalars[(prefixPos + 1)..<cursor],
            outputType: outputType
        ) {
            let merged = Span(
                beginWs: zeroSpan.span.beginWs,
                begin: zeroSpan.span.begin,
                end: cursor
            )
            addOrUpdateSemiotic(.basePrefixedDigits, span: merged, parts: parts)
        }
    }
}
