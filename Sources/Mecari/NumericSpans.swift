// Ported from google/mecari (Apache License 2.0).

/// Contiguous or separator-grouped numeric span extracted for semiotic verbalization.
struct NumericSpan: Equatable, Sendable {
    var span: Span
    var digits: [Int]
    var groupSeparator: UInt32
    var decimalQuantityStart: Int
    var hasKanjiDigit: Bool
    var hasKanjiPower: Bool
    var isDecimalInt: Bool

    init() {
        self.span = Span.notFound()
        self.digits = []
        self.groupSeparator = 0
        self.decimalQuantityStart = -1
        self.hasKanjiDigit = false
        self.hasKanjiPower = false
        self.isDecimalInt = false
    }

    init(span: Span) {
        self.span = span
        self.digits = []
        self.groupSeparator = 0
        self.decimalQuantityStart = -1
        self.hasKanjiDigit = false
        self.hasKanjiPower = false
        self.isDecimalInt = false
    }

    @inline(__always)
    func hasGroupSeparator() -> Bool {
        groupSeparator != 0
    }

    @inline(__always)
    func hasKanji() -> Bool {
        hasKanjiDigit || hasKanjiPower
    }

    @inline(__always)
    func isDecimalFrac() -> Bool {
        decimalQuantityStart != -1
    }

    @inline(__always)
    func isDecimalPart() -> Bool {
        isDecimalInt || isDecimalFrac()
    }

    @inline(__always)
    func hasDecimalQuantity() -> Bool {
        isDecimalFrac() && decimalQuantityStart != span.end
    }

    @inline(__always)
    func hasZero() -> Bool {
        digits.contains(0)
    }

    @inline(__always)
    func isTwoDigitsWithLeadingZero() -> Bool {
        digits.count == 2 && digits[0] == 0
    }

    @inline(__always)
    func isVerbalizableAsCardinal() -> Bool {
        digits.isEmpty != true
            && digits.count <= NumberVerbalization.maxCardinalDigits
            && (digits[0] != 0 || digits.count == 1)
    }

    @inline(__always)
    func isArabicCardinal() -> Bool {
        hasKanji() != true && isDecimalPart() != true && isVerbalizableAsCardinal()
    }

    @inline(__always)
    func asInt() -> Int {
        var result = 0
        for digit in digits {
            result = (result * 10) + digit
        }
        return result
    }

    @inline(__always)
    func prevCodePoint(in text: MecariText) -> UInt32 {
        if span.begin == 0 {
            return 0
        }
        return text.scalars[span.begin - 1]
    }

    @inline(__always)
    func nextCodePoint(in text: MecariText) -> UInt32 {
        if span.end == text.count() {
            return 0
        }
        return text.scalars[span.end]
    }
}

/// Extracts numeric spans from normalized text under full mixed-kanji (`kAll`) or Tenji sub-myriad (`kPureSubMyriadOnly`) rules.
enum NumericSpans {
    private static let subMyriadPowersOf10: [Int] = [1, 10, 100, 1000]

    @inline(__always)
    private static func isSubMyriadKanjiPower(_ codePoint: UInt32) -> Bool {
        let power = NumberVerbalization.kanjiPower(codePoint)
        return power != -1 && power < 4
    }

    @inline(__always)
    private static func isCombiningOrVariation(_ codePoint: UInt32) -> Bool {
        (0x20D0 <= codePoint && codePoint <= 0x20F0) || (0xFE00 <= codePoint && codePoint <= 0xFE0F)
    }

    /// Full Arabic + mixed-Kanji span extraction (`KanjiNumbersMode::kAll`) for `.pronunciation` and `.reading`.
    static func findAll(in text: MecariText) -> [NumericSpan] {
        var spans: [NumericSpan] = []
        var cursor = NumericSpan()
        let textLength = text.count()
        while true {
            cursor = findNextAllNumber(
                in: text,
                from: cursor.span.end,
                limit: textLength
            )
            if cursor.span.isFound() != true {
                break
            }
            if cursor.span.end < textLength && isCombiningOrVariation(text.scalars[cursor.span.end]) {
                continue
            }
            spans.append(cursor)
        }
        if spans.isEmpty {
            return spans
        }
        mergeAllDigitSeparatorGroups(in: text, spans: &spans)
        for index in 0..<spans.count {
            analyzeAllSpan(in: text, span: &spans[index])
        }
        splitOptionalKeiSpans(in: text, spans: &spans)
        sortSpans(&spans)
        detectAllDecimals(in: text, spans: &spans)
        deleteSpansStartingWithDecimalFraction(&spans)
        fixupAllMixedKanjiSpans(in: text, spans: &spans)
        return spans
    }

    /// Pure Arabic and pure sub-myriad Kanji span extraction (`KanjiNumbersMode::kPureSubMyriadOnly`) for `.tenji`.
    static func findPureSubMyriadOnly(in text: MecariText) -> [NumericSpan] {
        var spans: [NumericSpan] = []
        var cursor = NumericSpan()
        let textLength = text.count()
        while true {
            cursor = findNextPureSubMyriadNumber(
                in: text,
                from: cursor.span.end,
                limit: textLength
            )
            if cursor.span.isFound() != true {
                break
            }
            if cursor.span.end < textLength && isCombiningOrVariation(text.scalars[cursor.span.end]) {
                continue
            }
            spans.append(cursor)
        }
        if spans.isEmpty {
            return spans
        }
        mergePureSubMyriadDigitSeparatorGroups(in: text, spans: &spans)
        for index in 0..<spans.count {
            analyzePureSubMyriadSpan(in: text, span: &spans[index])
        }
        sortSpans(&spans)
        detectPureSubMyriadDecimals(in: text, spans: &spans)
        deleteSpansStartingWithDecimalFraction(&spans)
        fixupPureSubMyriadKanjiSpans(&spans)
        return spans
    }

    // MARK: Span Scanning

    static func findNextArabicNumber(
        in text: MecariText,
        from startIndex: Int,
        limit: Int
    ) -> NumericSpan {
        var result = NumericSpan()
        var begin = -1
        var index = startIndex
        while index < limit {
            if NumberVerbalization.isArabicDigit(text.scalars[index]) {
                begin = index
                break
            }
            index += 1
        }
        if begin == -1 {
            return result
        }
        result.span.begin = begin
        result.span.beginWS = text.findLastPrecedingSpace(before: begin)
        index = begin + 1
        while index < limit {
            if NumberVerbalization.isArabicDigit(text.scalars[index]) != true {
                result.span.end = index
                return result
            }
            index += 1
        }
        result.span.end = limit
        return result
    }

    static func findNextAllNumber(
        in text: MecariText,
        from startIndex: Int,
        limit: Int
    ) -> NumericSpan {
        var result = NumericSpan()
        var begin = -1
        var index = startIndex
        while index < limit {
            let cp = text.scalars[index]
            if NumberVerbalization.isArabicDigit(cp)
                || NumberVerbalization.isKanjiDigit(cp)
                || isSubMyriadKanjiPower(cp) {
                begin = index
                break
            }
            index += 1
        }
        if begin == -1 {
            return result
        }
        result.span.begin = begin
        result.span.beginWS = text.findLastPrecedingSpace(before: begin)

        var hasArabicDigit = false
        index = begin
        while index < limit {
            let cp = text.scalars[index]
            if NumberVerbalization.isArabicDigit(cp) {
                if result.hasKanjiDigit {
                    result.span.end = index
                    return result
                }
                hasArabicDigit = true
                index += 1
                continue
            }
            if NumberVerbalization.isKanjiDigit(cp) && (hasArabicDigit != true || result.hasKanjiDigit) {
                result.hasKanjiDigit = true
                index += 1
                continue
            }
            if NumberVerbalization.isKanjiPower(cp) {
                result.hasKanjiPower = true
                index += 1
                continue
            }
            result.span.end = index
            return result
        }
        result.span.end = limit
        return result
    }

    static func findNextPureSubMyriadNumber(
        in text: MecariText,
        from startIndex: Int,
        limit: Int
    ) -> NumericSpan {
        var result = NumericSpan()
        var begin = -1
        var index = startIndex
        while index < limit {
            let cp = text.scalars[index]
            if NumberVerbalization.isArabicDigit(cp) || NumberVerbalization.isKanjiDigit(cp) {
                begin = index
                break
            }
            if isSubMyriadKanjiPower(cp) {
                // Skip sub-myriad powers immediately after an Arabic digit (such as `3千3百円`).
                if 0 < index && NumberVerbalization.isArabicDigit(text.scalars[index - 1]) {
                    index += 1
                    continue
                }
                begin = index
                break
            }
            index += 1
        }
        if begin == -1 {
            return result
        }
        result.span.begin = begin
        result.span.beginWS = text.findLastPrecedingSpace(before: begin)

        if NumberVerbalization.isArabicDigit(text.scalars[begin]) {
            var cursor = begin + 1
            while cursor < limit {
                if NumberVerbalization.isArabicDigit(text.scalars[cursor]) != true {
                    result.span.end = cursor
                    return result
                }
                cursor += 1
            }
            result.span.end = limit
            return result
        }

        var cursor = begin
        while cursor < limit {
            let cp = text.scalars[cursor]
            if NumberVerbalization.isKanjiDigit(cp) {
                result.hasKanjiDigit = true
                cursor += 1
                continue
            }
            if isSubMyriadKanjiPower(cp) {
                result.hasKanjiPower = true
                cursor += 1
                continue
            }
            result.span.end = cursor
            return result
        }
        result.span.end = limit
        return result
    }

    // MARK: Span Analysis

    private static func analyzeArabicSpan(in text: MecariText, span: inout NumericSpan) {
        for index in span.span.begin..<span.span.end {
            let cp = text.scalars[index]
            if NumberVerbalization.isDigitGroupSeparator(cp) {
                span.groupSeparator = cp
                continue
            }
            let digit = NumberVerbalization.arabicDigit(cp)
            if digit != -1 {
                span.digits.append(digit)
            }
        }
    }

    private static func analyzeAllSpan(in text: MecariText, span: inout NumericSpan) {
        if span.hasKanji() != true {
            analyzeArabicSpan(in: text, span: &span)
            return
        }
        for index in span.span.begin..<span.span.end {
            let cp = text.scalars[index]
            if NumberVerbalization.isDigitGroupSeparator(cp) {
                span.groupSeparator = cp
                continue
            }
            var digit = NumberVerbalization.arabicDigit(cp)
            if digit == -1 {
                digit = NumberVerbalization.kanjiDigit(cp)
                if digit != -1 {
                    span.hasKanjiDigit = true
                }
            }
            if digit == -1 {
                span.hasKanjiPower = true
            }
        }
        if let parsed = NumberVerbalization.parseMixedKanjiCardinal(Array(text.scalars[span.span.begin..<span.span.end])) {
            span.digits = parsed
        }
    }

    private static func analyzePureSubMyriadSpan(in text: MecariText, span: inout NumericSpan) {
        if span.hasKanji() != true {
            analyzeArabicSpan(in: text, span: &span)
            return
        }
        span.digits = parsePureSubMyriadKanjiDigits(in: text, span: span)
    }

    /// Parses pure Kanji digit runs (preserving leading zeroes such as `〇〇`, `〇三`) or strict sub-myriad place-value numerals in `[1, 9999]`.
    private static func parsePureSubMyriadKanjiDigits(in text: MecariText, span: NumericSpan) -> [Int] {
        if span.hasKanjiPower != true {
            var directDigits: [Int] = []
            for index in span.span.begin..<span.span.end {
                let digit = NumberVerbalization.kanjiDigit(text.scalars[index])
                if digit == -1 {
                    return []
                }
                directDigits.append(digit)
            }
            return directDigits
        }

        var totalValue = 0
        var lastPower = 4
        var pendingDigit = -1
        for index in span.span.begin..<span.span.end {
            let cp = text.scalars[index]
            let digit = NumberVerbalization.kanjiDigit(cp)
            if digit != -1 {
                if digit == 0 || pendingDigit != -1 {
                    return []
                }
                pendingDigit = digit
                continue
            }
            let power = NumberVerbalization.kanjiPower(cp)
            guard power != -1 && power < 4 && power < lastPower else {
                return []
            }
            let coefficient = if pendingDigit == -1 { 1 } else { pendingDigit }
            totalValue += (coefficient * subMyriadPowersOf10[power])
            pendingDigit = -1
            lastPower = power
        }
        if pendingDigit != -1 {
            totalValue += pendingDigit
        }
        if totalValue <= 0 {
            return []
        }
        var reversedDigits: [Int] = []
        var remaining = totalValue
        while 0 < remaining {
            reversedDigits.append(remaining % 10)
            remaining /= 10
        }
        return reversedDigits.reversed()
    }

    // MARK: Merging, Splitting, and Decimal Detection

    @inline(__always)
    private static func areConsecutiveWithSeparator(_ left: NumericSpan, _ right: NumericSpan) -> Bool {
        (left.span.end + 1) == right.span.begin
    }

    private static func digitGroupSeparatorsAreValid(in text: MecariText, spans: ArraySlice<NumericSpan>) -> Bool {
        let first = spans[spans.startIndex]
        if NumberVerbalization.digitArabicOrKanji(text.scalars[first.span.begin]) == 0 || 4 < first.span.size() {
            return false
        }
        var precedingHasKanjiDigit = first.hasKanjiDigit
        for item in spans.dropFirst() {
            let itemSize = item.span.size()
            if itemSize != 3 && itemSize != 4 {
                return false
            }
            if precedingHasKanjiDigit {
                if item.hasKanji() != true {
                    return false
                }
            } else {
                precedingHasKanjiDigit = item.hasKanjiDigit
            }
        }
        return true
    }

    private static func mergeSpanSlice(_ spans: ArraySlice<NumericSpan>) -> NumericSpan {
        var merged = NumericSpan(
            span: Span(
                beginWS: spans[spans.startIndex].span.beginWS,
                begin: spans[spans.startIndex].span.begin,
                end: spans[spans.endIndex - 1].span.end
            )
        )
        for item in spans {
            merged.hasKanjiDigit = merged.hasKanjiDigit || item.hasKanjiDigit
            merged.hasKanjiPower = merged.hasKanjiPower || item.hasKanjiPower
        }
        return merged
    }

    static func sortSpans(_ spans: inout [NumericSpan]) {
        spans.sort { left, right in
            left.span.end < right.span.end
                || (left.span.end == right.span.end && left.span.beginWS < right.span.beginWS)
        }
    }

    private static func deleteRemovedSpans(_ spans: inout [NumericSpan]) {
        spans.removeAll { $0.span.isFound() != true }
    }

    @inline(__always)
    private static func matchesDigitDashBefore(in text: MecariText, position: Int) -> Bool {
        2 <= position
            && text.scalars[position - 1] == 0x2D
            && NumberVerbalization.isArabicDigit(text.scalars[position - 2])
    }

    @inline(__always)
    private static func matchesDashDigitFrom(in text: MecariText, position: Int) -> Bool {
        (position + 1) < text.count()
            && text.scalars[position] == 0x2D
            && NumberVerbalization.isArabicDigit(text.scalars[position + 1])
    }

    private static func mergeAllDigitSeparatorGroups(in text: MecariText, spans: inout [NumericSpan]) {
        if spans.count <= 1 {
            return
        }
        func processConsecutive(begin: Int, end: Int, separator: UInt32, prevSeparator: UInt32) {
            if (begin + 1) == end {
                return
            }
            let sequence = spans[begin..<end]
            if separator != 0x20 && spans[begin].prevCodePoint(in: text) == separator {
                return
            }
            let spansBegin = sequence[sequence.startIndex].span.begin
            let spansEnd = sequence[sequence.endIndex - 1].span.end
            if 2 <= spansBegin
                && (spansEnd + 2) <= text.count()
                && matchesDigitDashBefore(in: text, position: spansBegin)
                && matchesDashDigitFrom(in: text, position: spansEnd) {
                return
            }
            if digitGroupSeparatorsAreValid(in: text, spans: sequence) != true {
                return
            }
            var mergedCandidate = mergeSpanSlice(sequence)
            analyzeAllSpan(in: text, span: &mergedCandidate)
            if mergedCandidate.digits.isEmpty {
                return
            }
            if separator == 0x20 || (prevSeparator != 0 && prevSeparator != 0x20 && prevSeparator != separator) {
                spans.append(mergeSpanSlice(sequence))
            } else {
                spans[begin] = mergeSpanSlice(sequence)
                for index in (begin + 1)..<end {
                    spans[index].span = Span.notFound()
                }
            }
        }

        var begin = 0
        var separator = spans[0].nextCodePoint(in: text)
        var prevSeparator: UInt32 = 0
        var end = 1
        while end < spans.count {
            defer {
                end += 1
            }
            let nextSeparator = spans[end - 1].nextCodePoint(in: text)
            let consecutive = areConsecutiveWithSeparator(spans[end - 1], spans[end])
            if consecutive != true
                || separator != nextSeparator
                || NumberVerbalization.isDigitGroupSeparator(separator) != true {
                processConsecutive(
                    begin: begin,
                    end: end,
                    separator: separator,
                    prevSeparator: prevSeparator
                )
                prevSeparator = if consecutive { nextSeparator } else { 0 }
                begin = end
                if consecutive != true || nextSeparator != 0x2E {
                    separator = spans[end].nextCodePoint(in: text)
                }
            }
        }
        processConsecutive(
            begin: begin,
            end: spans.count,
            separator: separator,
            prevSeparator: prevSeparator
        )
        deleteRemovedSpans(&spans)
    }

    private static func mergePureSubMyriadDigitSeparatorGroups(in text: MecariText, spans: inout [NumericSpan]) {
        if spans.count <= 1 {
            return
        }
        func processConsecutive(begin: Int, end: Int, separator: UInt32, prevSeparator: UInt32) {
            if (begin + 1) == end {
                return
            }
            let sequence = spans[begin..<end]
            if separator != 0x20 && spans[begin].prevCodePoint(in: text) == separator {
                return
            }
            let spansBegin = sequence[sequence.startIndex].span.begin
            let spansEnd = sequence[sequence.endIndex - 1].span.end
            if 2 <= spansBegin
                && (spansEnd + 2) <= text.count()
                && matchesDigitDashBefore(in: text, position: spansBegin)
                && matchesDashDigitFrom(in: text, position: spansEnd) {
                return
            }
            if digitGroupSeparatorsAreValid(in: text, spans: sequence) != true {
                return
            }
            var mergedCandidate = mergeSpanSlice(sequence)
            analyzePureSubMyriadSpan(in: text, span: &mergedCandidate)
            if mergedCandidate.digits.isEmpty {
                return
            }
            if separator == 0x20 || (prevSeparator != 0 && prevSeparator != 0x20 && prevSeparator != separator) {
                spans.append(mergeSpanSlice(sequence))
            } else {
                spans[begin] = mergeSpanSlice(sequence)
                for index in (begin + 1)..<end {
                    spans[index].span = Span.notFound()
                }
            }
        }

        var begin = 0
        var separator = spans[0].nextCodePoint(in: text)
        var prevSeparator: UInt32 = 0
        var end = 1
        while end < spans.count {
            defer {
                end += 1
            }
            let nextSeparator = spans[end - 1].nextCodePoint(in: text)
            let consecutive = areConsecutiveWithSeparator(spans[end - 1], spans[end])
            let skipKanji = spans[end - 1].hasKanji() || spans[end].hasKanji()
            if consecutive != true
                || skipKanji
                || separator != nextSeparator
                || NumberVerbalization.isDigitGroupSeparator(separator) != true {
                processConsecutive(
                    begin: begin,
                    end: end,
                    separator: separator,
                    prevSeparator: prevSeparator
                )
                prevSeparator = if consecutive && skipKanji != true { nextSeparator } else { 0 }
                begin = end
                if consecutive != true || skipKanji || nextSeparator != 0x2E {
                    separator = spans[end].nextCodePoint(in: text)
                }
            }
        }
        processConsecutive(
            begin: begin,
            end: spans.count,
            separator: separator,
            prevSeparator: prevSeparator
        )
        deleteRemovedSpans(&spans)
    }

    private static func validateDecimalFractionAndFindQuantity(in text: MecariText, span: NumericSpan) -> Int {
        if span.hasGroupSeparator() {
            return -1
        }
        let range = span.span
        if span.hasKanjiPower != true {
            return range.end
        }
        let firstScalar = text.scalars[range.begin]
        let isArabicStart = NumberVerbalization.isArabicDigit(firstScalar)
        if isArabicStart != true && NumberVerbalization.isKanjiDigit(firstScalar) != true {
            return -1
        }

        var firstPower = -1
        var firstPowerPosition = -1
        var cursor = range.begin + 1
        while cursor < range.end {
            let cp = text.scalars[cursor]
            let power = NumberVerbalization.kanjiPower(cp)
            if power != -1 {
                firstPower = power
                firstPowerPosition = cursor
                break
            }
            let validDigit = if isArabicStart {
                NumberVerbalization.isArabicDigit(cp)
            } else {
                NumberVerbalization.isKanjiDigit(cp)
            }
            if validDigit != true {
                return -1
            }
            cursor += 1
        }
        if firstPowerPosition == -1 {
            return range.end
        }
        if firstPower == 1 {
            return -1
        }
        if firstPowerPosition == (range.end - 1)
            || (firstPowerPosition == (range.end - 2) && firstPower < NumberVerbalization.kanjiPower(text.scalars[range.end - 1])) {
            return firstPowerPosition
        }
        return -1
    }

    private static func isFollowedBySameDecimalSeparatorAndDigit(
        in text: MecariText,
        endPosition: Int,
        separator: UInt32
    ) -> Bool {
        if endPosition < text.count() && text.scalars[endPosition] == separator {
            return (endPosition + 1) < text.count()
                && NumberVerbalization.isDigitArabicOrKanji(text.scalars[endPosition + 1])
        }
        return false
    }

    private static func detectAllDecimals(in text: MecariText, spans: inout [NumericSpan]) {
        if spans.count <= 1 {
            return
        }
        var fractionQuantityStarts = [Int](repeating: -1, count: spans.count)
        for index in 1..<spans.count {
            let current = spans[index]
            let quantityStart = validateDecimalFractionAndFindQuantity(in: text, span: current)
            if quantityStart == -1 {
                continue
            }
            let prev = current.prevCodePoint(in: text)
            let validDot = prev == 0x2E
                || (prev == 0x30FB && (current.hasKanjiDigit || current.nextCodePoint(in: text) == 0x25))
            if validDot != true {
                continue
            }
            if isFollowedBySameDecimalSeparatorAndDigit(in: text, endPosition: current.span.end, separator: prev) != true {
                fractionQuantityStarts[index] = quantityStart
            }
        }

        for index in 0..<(spans.count - 1) {
            let current = spans[index + 0]
            let next = spans[index + 1]
            let isDecimalInt = current.isVerbalizableAsCardinal()
                && fractionQuantityStarts[index + 0] == -1
                && fractionQuantityStarts[index + 1] != -1
                && areConsecutiveWithSeparator(current, next)
                && current.prevCodePoint(in: text) != current.nextCodePoint(in: text)
            if isDecimalInt != true {
                continue
            }
            spans[index + 0].isDecimalInt = true
            let quantityStart = fractionQuantityStarts[index + 1]
            spans[index + 1].decimalQuantityStart = quantityStart
            let fractionScalars = Array(text.scalars[next.span.begin..<quantityStart])
            if let parsedDigits = NumberVerbalization.parseFraction(
                fractionScalars,
                digitParser: NumberVerbalization.digitArabicOrKanji
            ) {
                spans[index + 1].digits = parsedDigits
            }
        }
    }

    private static func detectPureSubMyriadDecimals(in text: MecariText, spans: inout [NumericSpan]) {
        if spans.count <= 1 {
            return
        }
        var fractionQuantityStarts = [Int](repeating: -1, count: spans.count)
        for index in 1..<spans.count {
            let current = spans[index]
            if current.hasKanji() && (current.hasKanjiPower || current.prevCodePoint(in: text) != 0x30FB) {
                continue
            }
            let quantityStart = validateDecimalFractionAndFindQuantity(in: text, span: current)
            if quantityStart == -1 {
                continue
            }
            let prev = current.prevCodePoint(in: text)
            let validDot = prev == 0x2E
                || (prev == 0x30FB && (current.hasKanjiDigit || current.nextCodePoint(in: text) == 0x25))
            if validDot != true {
                continue
            }
            if isFollowedBySameDecimalSeparatorAndDigit(in: text, endPosition: current.span.end, separator: prev) != true {
                fractionQuantityStarts[index] = quantityStart
            }
        }

        for index in 0..<(spans.count - 1) {
            let current = spans[index + 0]
            let next = spans[index + 1]
            let isDecimalInt = current.hasKanji() == next.hasKanji()
                && current.isVerbalizableAsCardinal()
                && fractionQuantityStarts[index + 0] == -1
                && fractionQuantityStarts[index + 1] != -1
                && areConsecutiveWithSeparator(current, next)
                && current.prevCodePoint(in: text) != current.nextCodePoint(in: text)
            if isDecimalInt != true {
                continue
            }
            spans[index + 0].isDecimalInt = true
            let quantityStart = fractionQuantityStarts[index + 1]
            spans[index + 1].decimalQuantityStart = quantityStart
            let fractionScalars = Array(text.scalars[next.span.begin..<quantityStart])
            if let parsedDigits = NumberVerbalization.parseFraction(
                fractionScalars,
                digitParser: NumberVerbalization.digitArabicOrKanji
            ) {
                spans[index + 1].digits = parsedDigits
            }
        }
    }

    private static func deleteSpansStartingWithDecimalFraction(_ spans: inout [NumericSpan]) {
        var index = 0
        outerLoop: while index < spans.count {
            while spans[index].isDecimalFrac() {
                let beginWS = spans[index].span.beginWS
                let end = spans[index].span.end
                while true {
                    index += 1
                    if index == spans.count {
                        break outerLoop
                    }
                    if spans[index].span.beginWS != beginWS || spans[index].span.end < end {
                        break
                    }
                    spans[index].span = Span.notFound()
                }
            }
            index += 1
        }
        deleteRemovedSpans(&spans)
    }

    private static func splitOptionalKeiSpans(in text: MecariText, spans: inout [NumericSpan]) {
        let initialCount = spans.count
        for index in 0..<initialCount {
            let current = spans[index]
            if text.scalars[current.span.end - 1] != 0x4EAC {
                continue
            }
            var splitSpan = findNextAllNumber(
                in: text,
                from: current.span.beginWS,
                limit: current.span.end - 1
            )
            if splitSpan.span.isFound() != true {
                continue
            }
            analyzeAllSpan(in: text, span: &splitSpan)
            spans.append(splitSpan)
        }
    }

    private static func fixupAllMixedKanjiSpans(in text: MecariText, spans: inout [NumericSpan]) {
        let originalCount = spans.count
        var changed = false
        for index in 0..<originalCount {
            if spans[index].hasKanji() != true
                || spans[index].digits.isEmpty != true
                || spans[index].isDecimalFrac() {
                continue
            }
            let limit = spans[index].span.end
            var cursor = NumericSpan()
            cursor.span.end = spans[index].span.beginWS
            while true {
                cursor = findNextArabicNumber(
                    in: text,
                    from: cursor.span.end,
                    limit: limit
                )
                if cursor.span.isFound() != true {
                    break
                }
                if cursor.span.end < limit && isCombiningOrVariation(text.scalars[cursor.span.end]) {
                    continue
                }
                spans.append(cursor)
            }
            spans[index].span = Span.notFound()
            changed = true
        }
        if changed != true {
            return
        }
        sortSpans(&spans)
        if 2 <= spans.count {
            for index in 0..<(spans.count - 1) {
                if spans[index + 0].span.beginWS == spans[index + 1].span.beginWS
                    && spans[index + 0].span.end == spans[index + 1].span.end {
                    spans[index + 0].span = Span.notFound()
                }
            }
        }
        deleteRemovedSpans(&spans)
        if spans.isEmpty {
            return
        }
        mergeAllDigitSeparatorGroups(in: text, spans: &spans)
        for index in 0..<spans.count where spans[index].span.isFound() && spans[index].digits.isEmpty {
            analyzeAllSpan(in: text, span: &spans[index])
        }
        detectAllDecimals(in: text, spans: &spans)
        deleteSpansStartingWithDecimalFraction(&spans)
        sortSpans(&spans)
    }

    /// Drops malformed pure-Kanji spans (such as `百千`) that produced empty digit lists in Tenji mode.
    private static func fixupPureSubMyriadKanjiSpans(_ spans: inout [NumericSpan]) {
        var changed = false
        for index in 0..<spans.count {
            if spans[index].hasKanji()
                && spans[index].digits.isEmpty
                && spans[index].isDecimalFrac() != true {
                spans[index].span = Span.notFound()
                changed = true
            }
        }
        if changed {
            deleteRemovedSpans(&spans)
        }
    }
}
