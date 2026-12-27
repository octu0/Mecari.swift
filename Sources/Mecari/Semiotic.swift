// Ported from google/mecari (Apache License 2.0).

/// Japanese semiotic class identifiers.
enum SemioticType: Int, Sendable {
    case none = 0
    case integer
    case decimal
    case digits
    case digitsZeroRei
    case digitsZeroMaru
    case digitsEn
    case fraction
    case timeOfDay24
    case timeOfDay12
    case dateDM
    case dateMD
    case dateMY
    case dateYM
    case dateYMD
    case dateDMY
    case dateMDY
    case dateRYMD
    case ratio
    case money
    case moneyAsDecimal
    case moneyWithCountry
    case moneyWithCountryAsDecimal
    case digitsS
    case digitsZeroReiS
    case digitsZeroMaruS
    case decimalS
    case basePrefixedDigits
    case yearsList

    func featureName() -> String {
        switch self {
        case .none:
            return "NONE"
        case .integer:
            return "INTEGER"
        case .decimal:
            return "DECIMAL"
        case .digits:
            return "DIGITS"
        case .digitsZeroRei:
            return "DIGITS_ZERO_REI"
        case .digitsZeroMaru:
            return "DIGITS_ZERO_MARU"
        case .digitsEn:
            return "DIGITS_EN"
        case .fraction:
            return "FRACTION"
        case .timeOfDay24:
            return "TIME_OF_DAY_24"
        case .timeOfDay12:
            return "TIME_OF_DAY_12"
        case .dateDM:
            return "DATE_DM"
        case .dateMD:
            return "DATE_MD"
        case .dateMY:
            return "DATE_MY"
        case .dateYM:
            return "DATE_YM"
        case .dateYMD:
            return "DATE_YMD"
        case .dateDMY:
            return "DATE_DMY"
        case .dateMDY:
            return "DATE_MDY"
        case .dateRYMD:
            return "DATE_RYMD"
        case .ratio:
            return "RATIO"
        case .money:
            return "MONEY"
        case .moneyAsDecimal:
            return "MONEY_AS_DECIMAL"
        case .moneyWithCountry:
            return "MONEY_WITH_COUNTRY"
        case .moneyWithCountryAsDecimal:
            return "MONEY_WITH_COUNTRY_AS_DECIMAL"
        case .digitsS:
            return "DIGITS_S"
        case .digitsZeroReiS:
            return "DIGITS_ZERO_REI_S"
        case .digitsZeroMaruS:
            return "DIGITS_ZERO_MARU_S"
        case .decimalS:
            return "DECIMAL_S"
        case .basePrefixedDigits:
            return "BASE_PREFIXED_DIGITS"
        case .yearsList:
            return "YEARS_LIST"
        }
    }
}

/// Semiotic node insertion, cleanup, and number lattice population.
extension Populator {
    mutating func addOrUpdateSemiotic(_ type: SemioticType, span: Span, parts: [VerbalPart]) {
        let joinedPron = parts.map(\.pron).joined()
        var matchedExisting = false
        for id in lattice.beginNodes[span.beginWS] {
            let node = lattice.nodes[id]
            if node.end == span.end
                && node.hasSemioticType() != true
                && node.concatenatedPron() == joinedPron {
                lattice.nodes[id].parts = parts.map { $0.toPronPart() }
                lattice.nodes[id].semioticType = type.rawValue
                semioticSpans.append((node.begin, node.end))
                matchedExisting = true
            }
        }
        if matchedExisting != true {
            let id = lattice.insertSpan(span)
            lattice.nodes[id].parts = parts.map { $0.toPronPart() }
            lattice.nodes[id].semioticType = type.rawValue
            lattice.nodes[id].attributes.insert(.unknown)
            semioticSpans.append((span.beginWS, span.end))
        }
    }

    mutating func markNodeForDeletion(_ id: Int) {
        lattice.nodes[id].parts = [PronPart.plain(SpecialPron.unknown)]
    }

    mutating func finishSemiotics() {
        var uniqueSpans: [(Int, Int)] = []
        for entry in semioticSpans where uniqueSpans.contains(where: { $0 == entry }) != true {
            uniqueSpans.append(entry)
        }
        var starNodes: [Int] = []
        for (begin, end) in uniqueSpans {
            for pos in begin..<end {
                for id in lattice.beginNodes[pos] {
                    let node = lattice.nodes[id]
                    if node.end <= end
                        && node.parts.count == 1
                        && node.parts[0].pron == SpecialPron.unknown
                        && starNodes.contains(id) != true {
                        starNodes.append(id)
                    }
                }
            }
        }
        lattice.deleteNodes(starNodes)

        for (begin, end) in uniqueSpans {
            func deleteIncomplete(at position: Int, lattice: inout Lattice) {
                var toRemove: [Int] = []
                for id in lattice.beginNodes[position] {
                    let node = lattice.nodes[id]
                    if (node.begin == begin && node.end == end) != true
                        && node.end <= end
                        && (lattice.hasPrevNode(id) != true || lattice.hasNextNode(id) != true) {
                        toRemove.append(id)
                    }
                }
                lattice.deleteNodes(toRemove)
            }

            for pos in begin..<end {
                deleteIncomplete(at: pos, lattice: &lattice)
            }
            var reversePos = end - 1
            while begin <= reversePos {
                deleteIncomplete(at: reversePos, lattice: &lattice)
                reversePos -= 1
            }
        }
    }

    // MARK: Number Population

    mutating func populateNumbers(_ spans: [NumericSpan]) {
        var index = 0
        while index < spans.count {
            let current = spans[index]
            defer {
                index += 1
            }
            if current.isDecimalInt {
                if index == (spans.count - 1) {
                    continue
                }
                let fracSpan = spans[index + 1]
                if fracSpan.isDecimalFrac() != true {
                    continue
                }
                if populateDecimal(intSpan: current, fracSpan: fracSpan) {
                    // In Tenji mode, pure Kanji middle-dot decimals (such as `二・二六事件`, `〇・〇五`)
                    // retain both the merged DECIMAL node and separate integer/fraction paths.
                    if outputType == .tenji
                        && current.hasKanji()
                        && fracSpan.hasKanjiPower != true
                        && current.nextCodePoint(in: lattice.text) == 0x30FB {
                        populateCardinalAndDigits(current)
                        populateCardinalAndDigits(fracSpan)
                    }
                    index += 1
                }
                continue
            }
            if current.digits.isEmpty != true {
                populateCardinalAndDigits(current)
            }
        }
    }

    private mutating func populateCardinalAndDigits(_ span: NumericSpan) {
        if span.isVerbalizableAsCardinal() || (span.hasKanji() != true && span.isTwoDigitsWithLeadingZero()) {
            populateCardinal(span)
        }
        if span.hasKanjiPower || span.groupSeparator == 0x20 {
            return
        }
        if 1 < span.digits.count {
            populateDigitSequence(
                type: .digits,
                shortType: .digitsS,
                span: span,
                zeroPart: NumberVerbalization.zero
            )
        } else {
            if span.digits[0] == 2 {
                addOrUpdateSemiotic(.digits, span: span.span, parts: [NumberVerbalization.twoLong])
            }
            if span.digits[0] == 5 {
                addOrUpdateSemiotic(.digits, span: span.span, parts: [NumberVerbalization.fiveLong])
            }
        }
        if span.hasZero() {
            populateDigitSequence(
                type: .digitsZeroRei,
                shortType: .digitsZeroReiS,
                span: span,
                zeroPart: NumberVerbalization.zeroRei(for: outputType)
            )
            populateDigitSequence(
                type: .digitsZeroMaru,
                shortType: .digitsZeroMaruS,
                span: span,
                zeroPart: NumberVerbalization.zeroMaru
            )
        }
        if outputType != .tenji && span.hasKanjiDigit != true && (1 < span.digits.count || span.digits[0] != 0) {
            let englishParts = span.digits.map { NumberVerbalization.englishDigits[$0] }
            addOrUpdateSemiotic(.digitsEn, span: span.span, parts: englishParts)
        }
    }

    private func isTenjiIssenAdjacentToMyriadPower(_ numSpan: NumericSpan) -> Bool {
        if outputType != .tenji || numSpan.hasKanji() {
            return false
        }
        if numSpan.digits != [1, 0, 0, 0] {
            return false
        }
        let text = lattice.text
        if 4 <= NumberVerbalization.kanjiPower(numSpan.nextCodePoint(in: text)) {
            return true
        }
        if 4 <= NumberVerbalization.kanjiPower(numSpan.prevCodePoint(in: text)) && 2 <= numSpan.span.begin {
            // Require the preceding myriad kanji to follow a numeral (`2万1000`, `十万1000`)
            // so ordinary words like `東京1000円` or `前兆1000` do not emit `いっせん`.
            let beforeMyriad = text.scalars[numSpan.span.begin - 2]
            let beforeMyriadPower = NumberVerbalization.kanjiPower(beforeMyriad)
            return NumberVerbalization.isDigitArabicOrKanji(beforeMyriad)
                || (1 <= beforeMyriadPower && beforeMyriadPower < 4)
        }
        return false
    }

    private mutating func populateCardinal(_ numSpan: NumericSpan) {
        let digits: [Int] = if numSpan.isTwoDigitsWithLeadingZero() {
            Array(numSpan.digits.dropFirst())
        } else {
            numSpan.digits
        }
        let parts = NumberVerbalization.unsafeCardinalFromDigits(digits, outputType: outputType)
        addOrUpdateSemiotic(.integer, span: numSpan.span, parts: parts)
        if isTenjiIssenAdjacentToMyriadPower(numSpan) {
            addOrUpdateSemiotic(.integer, span: numSpan.span, parts: [NumberVerbalization.issen])
        }
    }

    private mutating func populateDigitSequence(
        type: SemioticType,
        shortType: SemioticType,
        span: NumericSpan,
        zeroPart: VerbalPart
    ) {
        let currentOutputType = outputType
        let parts = span.digits.map { digit in
            if digit == 0 {
                return zeroPart
            }
            return NumberVerbalization.nativeDigitLong(digit, outputType: currentOutputType)
        }
        addOrUpdateWithOptionalTwoFiveElongation(
            type: type,
            shortType: shortType,
            span: span.span,
            parts: parts
        )
    }

    private mutating func populateDecimal(intSpan: NumericSpan, fracSpan: NumericSpan) -> Bool {
        let quantity = lattice.text.string(
            from: fracSpan.decimalQuantityStart,
            to: fracSpan.span.end
        )
        guard let parts = NumberVerbalization.decimalForNumberPopulator(
            intPart: intSpan.digits,
            fracPart: fracSpan.digits,
            quantity: quantity,
            outputType: outputType
        ) else {
            return false
        }

        for id in lattice.beginNodes[fracSpan.span.begin - 1] {
            let node = lattice.nodes[id]
            if lattice.surface(of: id) == "."
                && node.parts.count == 1
                && node.parts[0].pron == NumberVerbalization.dotTen.pron {
                markNodeForDeletion(id)
            }
        }

        let mergedSpan = Span(
            beginWS: intSpan.span.beginWS,
            begin: intSpan.span.begin,
            end: fracSpan.span.end
        )
        addOrUpdateWithOptionalTwoFiveElongation(
            type: .decimal,
            shortType: .decimalS,
            span: mergedSpan,
            parts: parts
        )
        return true
    }

    mutating func addOrUpdateWithOptionalTwoFiveElongation(
        type: SemioticType,
        shortType: SemioticType,
        span: Span,
        parts: [VerbalPart]
    ) {
        addOrUpdateSemiotic(type, span: span, parts: parts)
        var shortened = parts
        let lastIndex = shortened.count - 1
        if shortened[lastIndex].pron == NumberVerbalization.twoLong.pron {
            shortened[lastIndex] = NumberVerbalization.twoShort
            addOrUpdateSemiotic(shortType, span: span, parts: shortened)
        } else {
            if shortened[lastIndex].pron == NumberVerbalization.fiveLong.pron {
                shortened[lastIndex] = NumberVerbalization.fiveShort
                addOrUpdateSemiotic(shortType, span: span, parts: shortened)
            }
        }
    }
}
