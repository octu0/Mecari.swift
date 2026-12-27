// Ported from google/mecari (Apache License 2.0).

/// Japanese regnal eras (`M/T/S/H/R` or `明/大/昭/平/令`).
enum RegnalEra: Equatable, Sendable {
    case none
    case meiji
    case taisho
    case showa
    case heisei
    case reiwa

    static func parseLatin(_ codePoint: UInt32) -> RegnalEra {
        switch codePoint {
        case 0x6D, 0x4D:
            return .meiji
        case 0x74, 0x54:
            return .taisho
        case 0x73, 0x53:
            return .showa
        case 0x68, 0x48:
            return .heisei
        case 0x72, 0x52:
            return .reiwa
        default:
            return .none
        }
    }

    static func parseJapanese(_ codePoint: UInt32) -> RegnalEra {
        switch codePoint {
        case 0x660E:
            return .meiji
        case 0x5927:
            return .taisho
        case 0x662D:
            return .showa
        case 0x5E73:
            return .heisei
        case 0x4EE4:
            return .reiwa
        default:
            return .none
        }
    }

    func verbalize(for outputType: MecariOutputType) -> VerbalPart? {
        switch self {
        case .none:
            return nil
        case .meiji:
            let pron = if outputType == .pronunciation { "めーじ" } else { "めいじ" }
            return VerbalPart.withAccent(pron, accent: 1, spelling: "明治")
        case .taisho:
            let pron = if outputType != .reading { "たいしょー" } else { "たいしょう" }
            return VerbalPart.withAccent(pron, accent: 0, spelling: "大正")
        case .showa:
            let pron = if outputType != .reading { "しょーわ" } else { "しょうわ" }
            return VerbalPart.withAccent(pron, accent: 0, spelling: "昭和")
        case .heisei:
            let pron = if outputType == .pronunciation { "へーせー" } else { "へいせい" }
            return VerbalPart.withAccent(pron, accent: 1, spelling: "平成")
        case .reiwa:
            let pron = if outputType == .pronunciation { "れーわ" } else { "れいわ" }
            return VerbalPart.withAccent(pron, accent: 1, spelling: "令和")
        }
    }
}

/// Candidate date component roles satisfied by a `NumericSpan`.
struct DateFieldRoles: OptionSet, Sendable {
    let rawValue: UInt8

    static let day = DateFieldRoles(rawValue: 1 << 0)
    static let month = DateFieldRoles(rawValue: 1 << 1)
    static let year = DateFieldRoles(rawValue: 1 << 2)
}

/// Verbalization of Japanese calendar dates, regnal years, and `、`-separated 4-digit year lists.
enum DateVerbalization {
    private static let monthGatsu = VerbalPart.withAccent("がつ", accent: 0, spelling: "月")
    private static let yearNen = VerbalPart.withAccent("ねん", accent: 0, spelling: "年")
    private static let dayKa = VerbalPart.withAccent("か", accent: 0, spelling: "日")
    private static let dayNichi = VerbalPart.withAccent("にち", accent: 0, spelling: "日")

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

    static func analyzeSpan(_ span: NumericSpan) -> DateFieldRoles {
        if span.digits.isEmpty || span.hasDecimalQuantity() {
            return []
        }
        var roles: DateFieldRoles = []
        let digits = span.digits
        if digits[0] == 0 {
            if digits.count == 2 && digits[1] != 0 {
                roles.insert(.day)
                roles.insert(.month)
                roles.insert(.year)
            }
            return roles
        }
        if digits.count < 5 {
            if 2 <= digits.count {
                roles.insert(.year)
            }
            if digits.count <= 2 {
                let value = span.asInt()
                if value <= 31 {
                    roles.insert(.day)
                    if value <= 12 {
                        roles.insert(.month)
                    }
                }
            }
        }
        return roles
    }

    static func verbalizeYear(_ year: Int, outputType: MecariOutputType) -> [VerbalPart]? {
        if year < 0 {
            return nil
        }
        var result = NumberVerbalization.unsafeCardinalFromDigits(
            cardinalDigits(of: year),
            outputType: outputType
        )
        if result[result.count - 1].pron == "よん" {
            result[result.count - 1] = VerbalPart.withAccent("よ", accent: 1, spelling: "")
        }
        result.append(yearNen)
        return result
    }

    static func verbalizeMonth(_ month: Int, outputType: MecariOutputType) -> [VerbalPart]? {
        if month < 1 || 12 < month {
            return nil
        }
        var result: [VerbalPart]
        switch month {
        case 4:
            result = [VerbalPart.withAccent("し", accent: 0, spelling: "四")]
        case 7:
            result = [VerbalPart.withAccent("しち", accent: 0, spelling: "七")]
        case 9:
            result = [VerbalPart.withAccent("く", accent: 1, spelling: "九")]
        default:
            result = NumberVerbalization.unsafeCardinalFromDigits(
                cardinalDigits(of: month),
                outputType: outputType
            )
        }
        result.append(monthGatsu)
        return result
    }

    static func verbalizeDay(_ day: Int, outputType: MecariOutputType) -> [VerbalPart]? {
        if day < 1 || 31 < day {
            return nil
        }
        let tenPronString = if outputType != .reading { "じゅー" } else { "じゅう" }
        let tenWord = VerbalPart.withAccent(
            tenPronString,
            accent: 0,
            spelling: "十"
        )
        let twoWord = VerbalPart.withAccent("に", accent: 0, spelling: "二")

        switch day {
        case 1:
            return [VerbalPart.withAccent("ついたち", accent: 4, spelling: "一日")]
        case 2:
            return [VerbalPart.withAccent("ふつ", accent: 1, spelling: "二"), dayKa]
        case 3:
            return [VerbalPart.withAccent("みっ", accent: 0, spelling: "三"), dayKa]
        case 4:
            return [VerbalPart.withAccent("よっ", accent: 0, spelling: "四"), dayKa]
        case 5:
            return [VerbalPart.withAccent("いつ", accent: 0, spelling: "五"), dayKa]
        case 6:
            return [VerbalPart.withAccent("むい", accent: 0, spelling: "六"), dayKa]
        case 7:
            return [VerbalPart.withAccent("なの", accent: 0, spelling: "七"), dayKa]
        case 8:
            let eightPron = if outputType != .reading { "よー" } else { "よう" }
            return [VerbalPart.withAccent(eightPron, accent: 0, spelling: "八"), dayKa]
        case 9:
            return [VerbalPart.withAccent("ここの", accent: 0, spelling: "九"), dayKa]
        case 10:
            let tenPron = if outputType != .reading { "とー" } else { "とう" }
            return [VerbalPart.withAccent(tenPron, accent: 0, spelling: "十"), dayKa]
        case 11:
            return [tenWord, VerbalPart.withAccent("いち", accent: 0, spelling: "一"), dayNichi]
        case 12:
            return [tenWord, twoWord, dayNichi]
        case 13:
            return [tenWord, VerbalPart.withAccent("さん", accent: 0, spelling: "三"), dayNichi]
        case 14:
            return [tenWord, VerbalPart.withAccent("よっ", accent: 0, spelling: "四"), dayKa]
        case 15:
            return [tenWord, VerbalPart.withAccent("ご", accent: 0, spelling: "五"), dayNichi]
        case 16:
            return [tenWord, VerbalPart.withAccent("ろく", accent: 0, spelling: "六"), dayNichi]
        case 17:
            return [tenWord, VerbalPart.withAccent("しち", accent: 0, spelling: "七"), dayNichi]
        case 18:
            return [tenWord, VerbalPart.withAccent("はち", accent: 0, spelling: "八"), dayNichi]
        case 19:
            return [tenWord, VerbalPart.withAccent("く", accent: 0, spelling: "九"), dayNichi]
        case 20:
            return [VerbalPart.withAccent("はつか", accent: 0, spelling: "二十日")]
        case 21:
            return [twoWord, tenWord, VerbalPart.withAccent("いち", accent: 0, spelling: "一"), dayNichi]
        case 22:
            return [twoWord, tenWord, twoWord, dayNichi]
        case 23:
            return [twoWord, tenWord, VerbalPart.withAccent("さん", accent: 0, spelling: "三"), dayNichi]
        case 24:
            return [twoWord, tenWord, VerbalPart.withAccent("よっ", accent: 0, spelling: "四"), dayKa]
        case 25:
            return [twoWord, tenWord, VerbalPart.withAccent("ご", accent: 0, spelling: "五"), dayNichi]
        case 26:
            return [twoWord, tenWord, VerbalPart.withAccent("ろく", accent: 0, spelling: "六"), dayNichi]
        case 27:
            return [twoWord, tenWord, VerbalPart.withAccent("しち", accent: 0, spelling: "七"), dayNichi]
        case 28:
            return [twoWord, tenWord, VerbalPart.withAccent("はち", accent: 0, spelling: "八"), dayNichi]
        case 29:
            return [twoWord, tenWord, VerbalPart.withAccent("く", accent: 0, spelling: "九"), dayNichi]
        case 30:
            return [VerbalPart.withAccent("さん", accent: 0, spelling: "三"), tenWord, dayNichi]
        default:
            return [
                VerbalPart.withAccent("さん", accent: 0, spelling: "三"),
                tenWord,
                VerbalPart.withAccent("いち", accent: 0, spelling: "一"),
                dayNichi
            ]
        }
    }

    static func verbalizeMonthAndDay(
        month: Int,
        day: Int,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        guard let monthParts = verbalizeMonth(month, outputType: outputType),
              let dayParts = verbalizeDay(day, outputType: outputType) else {
            return nil
        }
        return monthParts + dayParts
    }

    static func verbalizeYearAndMonth(
        year: Int,
        month: Int,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        guard let yearParts = verbalizeYear(year, outputType: outputType),
              let monthParts = verbalizeMonth(month, outputType: outputType) else {
            return nil
        }
        return yearParts + monthParts
    }

    static func verbalizeDate(
        year: Int,
        month: Int,
        day: Int,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        guard let yearParts = verbalizeYear(year, outputType: outputType),
              let monthParts = verbalizeMonth(month, outputType: outputType),
              let dayParts = verbalizeDay(day, outputType: outputType) else {
            return nil
        }
        return yearParts + monthParts + dayParts
    }

    static func verbalizeRegnalDate(
        era: RegnalEra,
        year: Int,
        month: Int,
        day: Int,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        guard let eraPart = era.verbalize(for: outputType),
              let dateParts = verbalizeDate(year: year, month: month, day: day, outputType: outputType) else {
            return nil
        }
        return [eraPart] + dateParts
    }

    static func verbalizeYearsList(_ digits: [Int], outputType: MecariOutputType) -> [VerbalPart] {
        var result: [VerbalPart] = []
        var offset = 0
        while offset < digits.count {
            let group = Array(digits[offset..<(offset + 4)])
            result.append(
                contentsOf: NumberVerbalization.unsafeCardinalFromDigits(
                    group,
                    outputType: outputType
                )
            )
            if (offset + 4) != digits.count {
                result.append(VerbalPart.make("sil-s", ""))
            }
            offset += 4
        }
        return result
    }
}

/// Date, regnal-era date, and year-list lattice population.
extension Populator {
    @inline(__always)
    private static func isDateSeparator(_ codePoint: UInt32) -> Bool {
        codePoint == 0x2F || codePoint == 0x2D || codePoint == 0x2E
    }

    @inline(__always)
    private static func isDisallowedSurroundingDateSeparator(_ codePoint: UInt32, separator: UInt32) -> Bool {
        codePoint == separator || codePoint == 0x2F || codePoint == 0x3A
    }

    mutating func populateDates(_ spans: [NumericSpan]) {
        populateThreePartDates(spans)
        populateTwoPartDates(spans)
        populateYearLists(spans)
    }

    private func isValidDateContext(span: Span, separator: UInt32) -> Bool {
        let scalars = lattice.text.scalars
        let total = lattice.text.count()
        if 2 <= span.begin
            && NumberVerbalization.isArabicDigit(scalars[span.begin - 2])
            && Self.isDisallowedSurroundingDateSeparator(scalars[span.begin - 1], separator: separator) {
            return false
        }
        if (span.end + 1) < total
            && Self.isDisallowedSurroundingDateSeparator(scalars[span.end + 0], separator: separator)
            && NumberVerbalization.isArabicDigit(scalars[span.end + 1]) {
            return false
        }
        return true
    }

    private func parseRegnalEra(yearSpan: NumericSpan, eraScalar: UInt32, leftIndex: Int) -> RegnalEra {
        if 2 < yearSpan.digits.count {
            return .none
        }
        let latinEra = RegnalEra.parseLatin(eraScalar)
        if latinEra != .none {
            if 0 <= leftIndex {
                let leftProps = lattice.text.properties[leftIndex]
                if leftProps.generalCategory() == .decimalDigitNumber || leftProps.hasLatin() {
                    return .none
                }
            }
            return latinEra
        }
        return RegnalEra.parseJapanese(eraScalar)
    }

    private mutating func populateTwoPartDates(_ spans: [NumericSpan]) {
        if spans.count < 2 {
            return
        }
        let scalars = lattice.text.scalars
        for index in 0..<(spans.count - 1) {
            let first = spans[index + 0]
            let second = spans[index + 1]
            if (first.span.end + 1) != second.span.begin {
                continue
            }
            let separator = scalars[first.span.end]
            if Self.isDateSeparator(separator) != true {
                continue
            }
            let merged = Span(
                beginWS: first.span.beginWS,
                begin: first.span.begin,
                end: second.span.end
            )
            if isValidDateContext(span: merged, separator: separator) != true {
                continue
            }

            let firstRoles = DateVerbalization.analyzeSpan(first)
            let secondRoles = DateVerbalization.analyzeSpan(second)
            if firstRoles.contains(.month) && secondRoles.contains(.day) {
                if let parts = DateVerbalization.verbalizeMonthAndDay(
                    month: first.asInt(),
                    day: second.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateMD, span: merged, parts: parts)
                }
            }
            if first.digits.count == 1 && second.digits.count == 1 {
                continue
            }
            if firstRoles.contains(.day) && secondRoles.contains(.month) {
                if let parts = DateVerbalization.verbalizeMonthAndDay(
                    month: second.asInt(),
                    day: first.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateDM, span: merged, parts: parts)
                }
            }
            if firstRoles.contains(.month) && secondRoles.contains(.year) {
                if let parts = DateVerbalization.verbalizeYearAndMonth(
                    year: second.asInt(),
                    month: first.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateMY, span: merged, parts: parts)
                }
            }
            if firstRoles.contains(.year) && 2 < first.digits.count && secondRoles.contains(.month) {
                if let parts = DateVerbalization.verbalizeYearAndMonth(
                    year: first.asInt(),
                    month: second.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateYM, span: merged, parts: parts)
                }
            }
        }
    }

    private mutating func populateThreePartDates(_ spans: [NumericSpan]) {
        if spans.count < 3 {
            return
        }
        let text = lattice.text
        let scalars = text.scalars
        for index in 0..<(spans.count - 2) {
            let first = spans[index + 0]
            let second = spans[index + 1]
            let third = spans[index + 2]
            if (first.span.end + 1) != second.span.begin || (second.span.end + 1) != third.span.begin {
                continue
            }
            let separator = scalars[first.span.end]
            if Self.isDateSeparator(separator) != true || scalars[second.span.end] != separator {
                continue
            }
            let merged = Span(
                beginWS: first.span.beginWS,
                begin: first.span.begin,
                end: third.span.end
            )
            if isValidDateContext(span: merged, separator: separator) != true {
                continue
            }

            let firstRoles = DateVerbalization.analyzeSpan(first)
            let secondRoles = DateVerbalization.analyzeSpan(second)
            let thirdRoles = DateVerbalization.analyzeSpan(third)

            let eraScalar = first.prevCodePoint(in: text)
            let era = parseRegnalEra(
                yearSpan: first,
                eraScalar: eraScalar,
                leftIndex: first.span.begin - 2
            )
            if era == .none
                && first.digits.count <= 1
                && second.digits.count <= 1
                && third.digits.count <= 1 {
                continue
            }

            if era != .none
                && secondRoles.contains(.month)
                && thirdRoles.contains(.day)
                && separator != 0x2F {
                let eraBegin = first.span.begin - 1
                let regnalSpan = Span(
                    beginWS: text.findLastPrecedingSpace(before: eraBegin),
                    begin: eraBegin,
                    end: third.span.end
                )
                if let parts = DateVerbalization.verbalizeRegnalDate(
                    era: era,
                    year: first.asInt(),
                    month: second.asInt(),
                    day: third.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateRYMD, span: regnalSpan, parts: parts)
                }
            }

            if firstRoles.contains(.year) && secondRoles.contains(.month) && thirdRoles.contains(.day) {
                if let parts = DateVerbalization.verbalizeDate(
                    year: first.asInt(),
                    month: second.asInt(),
                    day: third.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateYMD, span: merged, parts: parts)
                }
            }
            if firstRoles.contains(.day) && secondRoles.contains(.month) && thirdRoles.contains(.year) {
                if let parts = DateVerbalization.verbalizeDate(
                    year: third.asInt(),
                    month: second.asInt(),
                    day: first.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateDMY, span: merged, parts: parts)
                }
            }
            if firstRoles.contains(.month) && secondRoles.contains(.day) && thirdRoles.contains(.year) {
                if let parts = DateVerbalization.verbalizeDate(
                    year: third.asInt(),
                    month: first.asInt(),
                    day: second.asInt(),
                    outputType: outputType
                ) {
                    addOrUpdateSemiotic(.dateMDY, span: merged, parts: parts)
                }
            }
        }
    }

    private static func isYearListSequence(_ span: NumericSpan) -> Bool {
        if span.groupSeparator != 0x3001
            || (span.digits.count % 4) != 0
            || span.hasDecimalQuantity()
            || span.hasKanji()
            || span.isDecimalPart() {
            return false
        }
        var offset = 0
        while offset < span.digits.count {
            let head = span.digits[offset]
            if head != 1 && head != 2 {
                return false
            }
            offset += 4
        }
        return true
    }

    private mutating func populateYearLists(_ spans: [NumericSpan]) {
        for span in spans where Self.isYearListSequence(span) {
            let parts = DateVerbalization.verbalizeYearsList(
                span.digits,
                outputType: outputType
            )
            addOrUpdateSemiotic(.yearsList, span: span.span, parts: parts)
        }
    }
}
