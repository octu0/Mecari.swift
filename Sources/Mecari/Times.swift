// Ported from google/mecari (Apache License 2.0).

/// Parsed UTC/GMT offset attached to a time-zone prefix match.
struct UTCOffsetMatch: Equatable, Sendable {
    var isPositive: Bool
    var hours: Int
    var minutes: Int?
}

/// Prefix match result against `TimeZoneData`, including optional UTC/GMT offset and trailing `Z`/`.Z`.
struct TimeZoneMatch: Equatable, Sendable {
    var symbol: String
    var entryIndex: Int
    var utcOffset: UTCOffsetMatch?
    var endByteOffset: Int
}

/// Time-zone trie and verbalization table (`TimeZoneDataBuffer`).
struct TimeZoneData: Sendable {
    let entries: [[VerbalPart]]
    let trie: MarisaTrie

    init(table: FlatTable) throws {
        guard let trieBytes = table.bytes(1) else {
            throw MecariError.invalidModelFormat("time zone data trie missing")
        }
        self.trie = try MarisaTrie(bytes: trieBytes)
        self.entries = table.tables(0).map { entryTable in
            let verbalizations = entryTable.strings(0)
            let spellings = entryTable.strings(1)
            var parts: [VerbalPart] = []
            for (index, rawToken) in verbalizations.enumerated() {
                let spellingPart = if index < spellings.count { spellings[index] } else { "" }
                if let underscoreIndex = rawToken.firstIndex(of: "_") {
                    let pron = String(rawToken[..<underscoreIndex])
                    let accentText = rawToken[rawToken.index(after: underscoreIndex)...]
                    if let accentValue = UInt32(accentText), accentValue < 0xFF {
                        parts.append(
                            VerbalPart.withAccent(
                                pron,
                                accent: UInt8(accentValue),
                                spelling: spellingPart
                            )
                        )
                    }
                } else {
                    parts.append(VerbalPart.make(rawToken, spellingPart))
                }
            }
            return parts
        }
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0B || byte == 0x0C || byte == 0x0D
    }

    @inline(__always)
    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        0x30 <= byte && byte <= 0x39
    }

    @inline(__always)
    private static func isASCIIAlnum(_ byte: UInt8) -> Bool {
        isASCIIDigit(byte)
            || (0x41 <= byte && byte <= 0x5A)
            || (0x61 <= byte && byte <= 0x7A)
    }

    /// Matches the longest time-zone symbol prefix starting at `startByte` in `utf8`.
    func matchPrefix(in utf8: [UInt8], from startByte: Int) -> TimeZoneMatch? {
        if utf8.count <= startByte {
            return nil
        }
        let matches = utf8.withUnsafeBytes { rawBuffer in
            trie.commonPrefixSearch(UnsafeRawBufferPointer(rebasing: rawBuffer[startByte...]))
        }
        var bestLength = 0
        var bestID = 0
        for item in matches where bestLength < item.length {
            bestLength = item.length
            bestID = item.id
        }
        if bestLength == 0 || entries.count <= bestID {
            return nil
        }

        let symbolEnd = startByte + bestLength
        let symbol = String(
            decoding: utf8[startByte..<symbolEnd],
            as: UTF8.self
        )
        var match = TimeZoneMatch(
            symbol: symbol,
            entryIndex: bestID,
            utcOffset: nil,
            endByteOffset: symbolEnd
        )

        var cursor = symbolEnd
        while cursor < utf8.count && Self.isASCIIWhitespace(utf8[cursor]) {
            cursor += 1
        }
        if cursor == utf8.count {
            return match
        }
        if Self.isASCIIAlnum(utf8[cursor]) {
            return nil
        }

        if symbol == "UTC" || symbol == "GMT" {
            if let (offset, afterOffset) = Self.matchUTCOffset(in: utf8, from: cursor) {
                cursor = afterOffset
                match.endByteOffset = cursor
                match.utcOffset = offset
            }
        }
        if cursor == utf8.count {
            return match
        }

        if (cursor + 2) <= utf8.count && utf8[cursor + 0] == 0x2E && utf8[cursor + 1] == 0x5A {
            let afterZ = cursor + 2
            if afterZ == utf8.count || Self.isASCIIAlnum(utf8[afterZ]) != true {
                match.endByteOffset = afterZ
            }
        } else {
            if utf8[cursor] == 0x5A {
                let afterZ = cursor + 1
                if afterZ == utf8.count || Self.isASCIIAlnum(utf8[afterZ]) != true {
                    match.endByteOffset = afterZ
                }
            }
        }
        return match
    }

    private static func matchUTCOffset(in utf8: [UInt8], from start: Int) -> (UTCOffsetMatch, Int)? {
        if utf8.count <= (start + 1) {
            return nil
        }
        let signByte = utf8[start]
        if signByte != 0x2B && signByte != 0x2D {
            return nil
        }
        let isPositive = signByte == 0x2B
        var cursor = start + 1
        if isASCIIDigit(utf8[cursor]) != true {
            return nil
        }

        let hours: Int
        if (cursor + 1) < utf8.count && isASCIIDigit(utf8[cursor + 1]) {
            hours = (Int(utf8[cursor + 0] - 0x30) * 10) + Int(utf8[cursor + 1] - 0x30)
            if 14 < hours {
                return nil
            }
            cursor += 2
        } else {
            hours = Int(utf8[cursor] - 0x30)
            cursor += 1
        }
        if cursor < utf8.count && isASCIIDigit(utf8[cursor]) {
            return nil
        }

        var minutes: Int? = nil
        if (cursor + 3) <= utf8.count && utf8[cursor] == 0x3A {
            let m0 = utf8[cursor + 1]
            let m1 = utf8[cursor + 2]
            if m0 == 0x30 && m1 == 0x30 {
                minutes = 0
                cursor += 3
            } else {
                if m0 == 0x33 && m1 == 0x30 {
                    minutes = 30
                    cursor += 3
                } else {
                    if m0 == 0x34 && m1 == 0x35 {
                        minutes = 45
                        cursor += 3
                    }
                }
            }
        }
        if cursor < utf8.count && isASCIIDigit(utf8[cursor]) {
            return nil
        }
        return (
            UTCOffsetMatch(
                isPositive: isPositive,
                hours: hours,
                minutes: minutes
            ),
            cursor
        )
    }
}

/// Verbalization of 24-hour / 12-hour clock times and UTC offsets.
enum TimeVerbalization {
    static let maxTimeHour = 32
    static let periodAM = VerbalPart.withAccent("ごぜん", accent: 1, spelling: "午前")
    static let periodPM = VerbalPart.withAccent("ごご", accent: 1, spelling: "午後")

    private static let plusPron = VerbalPart.withAccent("ぷらす", accent: 0, spelling: "プラス")
    private static let minusPron = VerbalPart.withAccent("まいなす", accent: 0, spelling: "マイナス")
    private static let halfPron = VerbalPart.withAccent("はん", accent: 1, spelling: "半")
    private static let hoursJi = VerbalPart.withAccent("じ", accent: 0, spelling: "時")
    private static let funPron = VerbalPart.withAccent("ふん", accent: 0, spelling: "分")
    private static let punPron = VerbalPart.withAccent("ぷん", accent: 0, spelling: "分")
    private static let sevenShichi = VerbalPart.withAccent("しち", accent: 2, spelling: "七")

    private static func cardinalDigits(of number: Int) -> [Int] {
        if number == 0 {
            return [0]
        }
        var digits: [Int] = []
        var remaining = number
        while 0 < remaining {
            digits.append(remaining % 10)
            remaining /= 10
        }
        return digits.reversed()
    }

    static func verbalizeHours(_ hours: Int, outputType: MecariOutputType) -> [VerbalPart] {
        var result: [VerbalPart]
        if hours == 0 {
            result = [NumberVerbalization.zeroRei(for: outputType)]
        } else {
            result = NumberVerbalization.unsafeCardinalFromDigits(
                cardinalDigits(of: hours),
                outputType: outputType
            )
            switch hours % 10 {
            case 4:
                result[result.count - 1] = VerbalPart.withAccent("よ", accent: 0, spelling: "四")
            case 7:
                result[result.count - 1] = sevenShichi
            case 9:
                result[result.count - 1] = VerbalPart.withAccent("く", accent: 0, spelling: "九")
            default:
                break
            }
        }
        result.append(hoursJi)
        return result
    }

    static func verbalizeMinutes(_ minutes: Int, outputType: MecariOutputType) -> [VerbalPart] {
        if minutes == 0 {
            return [NumberVerbalization.zeroRei(for: outputType), funPron]
        }
        var result: [VerbalPart] = []
        let firstDigit = minutes / 10
        let lastDigit = minutes % 10
        if 10 <= minutes {
            if firstDigit != 1 {
                result.append(NumberVerbalization.nativeDigitShort(firstDigit, outputType: outputType))
            }
            if lastDigit == 0 {
                result.append(VerbalPart.withAccent("じゅっ", accent: 0, spelling: "十"))
                result.append(punPron)
                return result
            }
            result.append(NumberVerbalization.ten(for: outputType))
        }
        switch lastDigit {
        case 1:
            result.append(VerbalPart.withAccent("いっ", accent: 1, spelling: "一"))
            result.append(punPron)
        case 3, 4:
            result.append(NumberVerbalization.nativeDigitShort(lastDigit, outputType: outputType))
            result.append(punPron)
        case 6:
            result.append(VerbalPart.withAccent("ろっ", accent: 1, spelling: "六"))
            result.append(punPron)
        case 8:
            result.append(VerbalPart.withAccent("はっ", accent: 1, spelling: "八"))
            result.append(punPron)
        default:
            result.append(NumberVerbalization.nativeDigitShort(lastDigit, outputType: outputType))
            result.append(funPron)
        }
        return result
    }

    static func verbalizeUTCOffset(_ offset: UTCOffsetMatch, outputType: MecariOutputType) -> [VerbalPart] {
        let signPart = if offset.isPositive { plusPron } else { minusPron }
        var result: [VerbalPart] = [signPart]
        if let mins = offset.minutes, mins != 0 {
            result.append(contentsOf: verbalizeHours(offset.hours, outputType: outputType))
            if mins == 30 {
                result.append(halfPron)
            } else {
                if mins < 60 {
                    result.append(contentsOf: verbalizeMinutes(mins, outputType: outputType))
                }
            }
        } else {
            result.append(
                contentsOf: NumberVerbalization.unsafeCardinalFromDigits(
                    cardinalDigits(of: offset.hours),
                    outputType: outputType
                )
            )
        }
        return result
    }

    static func verbalize24HourClock(
        hours: Int,
        minutes: Int,
        seconds: Int?,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        if hours < 0 || maxTimeHour < hours || minutes < 0 || 60 < minutes {
            return nil
        }
        if let sec = seconds, sec < 0 || 60 < sec {
            return nil
        }
        var result = verbalizeHours(hours, outputType: outputType)
        if 0 < minutes {
            result.append(contentsOf: verbalizeMinutes(minutes, outputType: outputType))
        }
        if let sec = seconds {
            result.append(
                contentsOf: NumberVerbalization.unsafeCardinalFromDigits(
                    cardinalDigits(of: sec),
                    outputType: outputType
                )
            )
            let secPart = if outputType != .reading {
                VerbalPart.withAccent("びょー", accent: 1, spelling: "秒")
            } else {
                VerbalPart.withAccent("びょう", accent: 1, spelling: "秒")
            }
            result.append(secPart)
        }
        return result
    }

    static func verbalize12HourClock(
        hours: Int,
        minutes: Int,
        seconds: Int?,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        if hours < 0 || maxTimeHour < hours || minutes < 0 || 60 < minutes {
            return nil
        }
        if let sec = seconds, sec < 0 || 60 < sec {
            return nil
        }
        var adjusted = hours % 24
        let periodPart = if adjusted < 13 { periodAM } else { periodPM }
        var result: [VerbalPart] = [periodPart]
        if adjusted == 0 {
            adjusted = 12
        } else {
            if 12 < adjusted {
                adjusted -= 12
            }
        }
        result.append(contentsOf: verbalizeHours(adjusted, outputType: outputType))
        if 0 < minutes {
            result.append(contentsOf: verbalizeMinutes(minutes, outputType: outputType))
        }
        if let sec = seconds {
            result.append(
                contentsOf: NumberVerbalization.unsafeCardinalFromDigits(
                    cardinalDigits(of: sec),
                    outputType: outputType
                )
            )
            let secPart = if outputType != .reading {
                VerbalPart.withAccent("びょー", accent: 1, spelling: "秒")
            } else {
                VerbalPart.withAccent("びょう", accent: 1, spelling: "秒")
            }
            result.append(secPart)
        }
        return result
    }
}

/// Time-of-day and time-zone lattice population.
extension Populator {
    private static let amVariants: [[UInt32]] = [
        [0x61, 0x6D], [0x61, 0x2E, 0x6D], [0x61, 0x20, 0x6D], [0x61, 0x2E, 0x20, 0x6D],
        [0x61, 0x6D, 0x2E], [0x61, 0x2E, 0x6D, 0x2E], [0x61, 0x20, 0x6D, 0x2E], [0x61, 0x2E, 0x20, 0x6D, 0x2E],
        [0x41, 0x4D], [0x41, 0x2E, 0x4D], [0x41, 0x20, 0x4D], [0x41, 0x2E, 0x20, 0x4D],
        [0x41, 0x4D, 0x2E], [0x41, 0x2E, 0x4D, 0x2E], [0x41, 0x20, 0x4D, 0x2E], [0x41, 0x2E, 0x20, 0x4D, 0x2E]
    ]

    private static let pmVariants: [[UInt32]] = [
        [0x70, 0x6D], [0x70, 0x2E, 0x6D], [0x70, 0x20, 0x6D], [0x70, 0x2E, 0x20, 0x6D],
        [0x70, 0x6D, 0x2E], [0x70, 0x2E, 0x6D, 0x2E], [0x70, 0x20, 0x6D, 0x2E], [0x70, 0x2E, 0x20, 0x6D, 0x2E],
        [0x50, 0x4D], [0x50, 0x2E, 0x4D], [0x50, 0x20, 0x4D], [0x50, 0x2E, 0x20, 0x4D],
        [0x50, 0x4D, 0x2E], [0x50, 0x2E, 0x4D, 0x2E], [0x50, 0x20, 0x4D, 0x2E], [0x50, 0x2E, 0x20, 0x4D, 0x2E]
    ]

    mutating func populateTimes(_ timeZoneData: TimeZoneData?, spans: [NumericSpan]) {
        if spans.count < 2 {
            return
        }
        let text = lattice.text
        let total = text.count()
        var index = 1
        while index < spans.count {
            let hoursSpan = spans[index - 1]
            let minutesSpan = spans[index + 0]
            if areTimeOfDaySpans(hoursSpan: hoursSpan, minutesSpan: minutesSpan) != true {
                index += 1
                continue
            }
            let hours = hoursSpan.asInt()
            let minutes = minutesSpan.asInt()
            if TimeVerbalization.maxTimeHour < hours || 60 <= minutes {
                index += 1
                continue
            }

            var mergedSpan = Span(
                beginWS: hoursSpan.span.beginWS,
                begin: hoursSpan.span.begin,
                end: minutesSpan.span.end
            )

            var seconds: Int? = nil
            if (index + 1) < spans.count {
                let candidateSec = spans[index + 1]
                let adjacentSec = (minutesSpan.span.end + 1) == candidateSec.span.begin
                    && (text.scalars[minutesSpan.span.end] == 0x3A || text.scalars[minutesSpan.span.end] == 0x2E)
                    && candidateSec.hasKanji() != true
                if adjacentSec {
                    if 2 < candidateSec.digits.count {
                        index += 1
                        continue
                    }
                    let secValue = candidateSec.asInt()
                    if 60 < secValue {
                        index += 1
                        continue
                    }
                    seconds = secValue
                    mergedSpan.end = candidateSec.span.end
                }
            }

            let amPrefix = findLatinPeriodPrefix(before: hoursSpan.span.beginWS, variants: Self.amVariants)
            let pmPrefix = findLatinPeriodPrefix(before: hoursSpan.span.beginWS, variants: Self.pmVariants)
            let amSuffix = findLatinPeriodSuffix(from: minutesSpan.span.end, variants: Self.amVariants)
            let pmSuffix = findLatinPeriodSuffix(from: minutesSpan.span.end, variants: Self.pmVariants)

            switch true {
            case amPrefix != nil:
                if let start = amPrefix {
                    mergedSpan.begin = start
                    mergedSpan.beginWS = text.findLastPrecedingSpace(before: start)
                }
            case pmPrefix != nil:
                if let start = pmPrefix {
                    mergedSpan.begin = start
                    mergedSpan.beginWS = text.findLastPrecedingSpace(before: start)
                }
            case amSuffix != nil:
                if let endPos = amSuffix {
                    mergedSpan.end = endPos
                }
            case pmSuffix != nil:
                if let endPos = pmSuffix {
                    mergedSpan.end = endPos
                }
            default:
                break
            }

            let hasAMPMAffix = amPrefix != nil || pmPrefix != nil || amSuffix != nil || pmSuffix != nil

            var tzMatch: TimeZoneMatch? = nil
            if hasAMPMAffix != true, let tzData = timeZoneData, mergedSpan.end != total {
                var byteStart = text.offsets[mergedSpan.end]
                while byteStart < text.utf8.count {
                    let b = text.utf8[byteStart]
                    let isASCIIWhitespace = b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0B || b == 0x0C || b == 0x0D
                    if isASCIIWhitespace != true {
                        break
                    }
                    byteStart += 1
                }
                if let matchedTZ = tzData.matchPrefix(in: text.utf8, from: byteStart) {
                    tzMatch = matchedTZ
                    mergedSpan.end = text.codePointIndex(forUTF8Offset: matchedTZ.endByteOffset)
                }
            }

            if hasAMPMAffix != true {
                var parts: [VerbalPart] = []
                var hasTZVerbalization = false
                if let matchedTZ = tzMatch, let tzData = timeZoneData {
                    let tzParts = tzData.entries[matchedTZ.entryIndex]
                    hasTZVerbalization = tzParts.isEmpty != true
                    parts.append(contentsOf: tzParts)
                    if let utcOffset = matchedTZ.utcOffset {
                        parts.append(
                            contentsOf: TimeVerbalization.verbalizeUTCOffset(
                                utcOffset,
                                outputType: outputType
                            )
                        )
                    }
                }
                if let clockParts = TimeVerbalization.verbalize24HourClock(
                    hours: hours,
                    minutes: minutes,
                    seconds: seconds,
                    outputType: outputType
                ) {
                    parts.append(contentsOf: clockParts)
                    if let matchedTZ = tzMatch, hasTZVerbalization != true {
                        parts.append(
                            contentsOf: BasePrefixedDigitsVerbalization.verbalizeASCIILetters(matchedTZ.symbol)
                        )
                    }
                    addOrUpdateSemiotic(.timeOfDay24, span: mergedSpan, parts: parts)
                }
            }

            if precededByJapanesePeriod(before: hoursSpan.span.beginWS) != true && tzMatch == nil {
                let isExplicitPM = pmPrefix != nil || pmSuffix != nil
                let hoursFor12 = if isExplicitPM && hours < 12 { hours + 12 } else { hours }
                if let parts12 = TimeVerbalization.verbalize12HourClock(
                    hours: hoursFor12,
                    minutes: minutes,
                    seconds: seconds,
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.timeOfDay12, span: mergedSpan, parts: parts12)
                }
            }

            index += 2
            if seconds != nil {
                index += 1
            }
        }
    }

    private func areTimeOfDaySpans(hoursSpan: NumericSpan, minutesSpan: NumericSpan) -> Bool {
        if hoursSpan.hasKanji() || minutesSpan.hasKanji() {
            return false
        }
        let text = lattice.text
        if (hoursSpan.span.end + 1) != minutesSpan.span.begin || text.scalars[hoursSpan.span.end] != 0x3A {
            return false
        }
        if hoursSpan.prevCodePoint(in: text) == 0x3A
            && 2 <= hoursSpan.span.begin
            && text.categories[hoursSpan.span.begin - 2] == CharCategory.decimalDigit {
            return false
        }
        return hoursSpan.digits.count <= 2 && minutesSpan.digits.count == 2
    }

    private func findLatinPeriodPrefix(before endPos: Int, variants: [[UInt32]]) -> Int? {
        let text = lattice.text
        for pattern in variants {
            if endPos < pattern.count {
                continue
            }
            let startPos = endPos - pattern.count
            if Array(text.scalars[startPos..<endPos]) != pattern {
                continue
            }
            if 0 < startPos && text.properties[startPos - 1].hasLatin() {
                continue
            }
            return startPos
        }
        return nil
    }

    private func findLatinPeriodSuffix(from startPos: Int, variants: [[UInt32]]) -> Int? {
        let text = lattice.text
        let total = text.count()
        var cursor = startPos
        while cursor < total && text.scalars[cursor] == 0x20 {
            cursor += 1
        }
        // Check longer dot-terminated variants first so trailing `.` in `p.m.` is consumed.
        for pattern in variants.reversed() {
            let endPos = cursor + pattern.count
            if total < endPos {
                continue
            }
            if Array(text.scalars[cursor..<endPos]) != pattern {
                continue
            }
            if endPos < total && text.properties[endPos].hasLatin() {
                continue
            }
            return endPos
        }
        return nil
    }

    private func precededByJapanesePeriod(before pos: Int) -> Bool {
        let scalars = lattice.text.scalars
        if 3 <= pos
            && scalars[pos - 3] == 0x3054
            && scalars[pos - 2] == 0x305C
            && scalars[pos - 1] == 0x3093 {
            return true
        }
        if 2 <= pos
            && scalars[pos - 2] == 0x3054
            && scalars[pos - 1] == 0x3054 {
            return true
        }
        return false
    }
}
