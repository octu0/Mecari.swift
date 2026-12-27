// Ported from google/mecari (Apache License 2.0).

/// Currency metadata and symbol lookup tables.
struct MonetaryData: Sendable {
    enum CountryType: Int, Sendable {
        case any = 0
        case withCountry = 1
        case withoutCountry = 2
    }

    struct Currency: Equatable, Sendable {
        var iso: String
        var subunitType: Int
        var unitWithCountry: String?
        var unitWithoutCountry: String?
        var subunitWithCountry: String?
        var subunitWithoutCountry: String?
        var eurozoneLegacy: Bool
    }

    struct Symbol: Sendable {
        var length: Int
        var currency: Currency
        var type: CountryType
    }

    let currencies: [Currency]
    let symbols: [(Int, CountryType)]
    let reverseSymbols: [(Int, CountryType)]
    let trie: MarisaTrie
    let reverseTrie: MarisaTrie
    let maxSymbolLength: Int

    init(table: FlatTable) throws {
        self.currencies = table.tables(0).map { entry in
            Currency(
                iso: entry.string(0) ?? "",
                subunitType: Int(entry.uint8(1)),
                unitWithCountry: entry.string(2),
                unitWithoutCountry: entry.string(3),
                subunitWithCountry: entry.string(4),
                subunitWithoutCountry: entry.string(5),
                eurozoneLegacy: entry.uint8(6) == 1
            )
        }

        func readSymbolStructs(fieldId: Int) -> [(Int, CountryType)] {
            guard let vec = table.vector(fieldId) else {
                return []
            }
            return (0..<vec.count).map { index in
                let offset = vec.start + (4 * index)
                let currencyIndex = Int(readUInt16LE(table.buffer, at: offset))
                let rawType = Int(table.buffer[offset + 2])
                let countryType = CountryType(rawValue: rawType) ?? .any
                return (currencyIndex, countryType)
            }
        }

        self.symbols = readSymbolStructs(fieldId: 1)
        self.reverseSymbols = readSymbolStructs(fieldId: 3)
        guard let trieBytes = table.bytes(2),
              let reverseTrieBytes = table.bytes(4) else {
            throw MecariError.invalidModelFormat("monetary data tries missing")
        }
        self.trie = try MarisaTrie(bytes: trieBytes)
        self.reverseTrie = try MarisaTrie(bytes: reverseTrieBytes)
        self.maxSymbolLength = Int(table.uint16(5))
    }

    private static func longestMatch(_ matches: [(length: Int, id: Int)]) -> (length: Int, id: Int)? {
        var best: (length: Int, id: Int)? = nil
        for candidate in matches {
            if let existing = best {
                if existing.length < candidate.length {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    func longestPrefix(_ bytes: ArraySlice<UInt8>) -> Symbol? {
        guard let match = Self.longestMatch(trie.commonPrefixSearchBytes(Array(bytes))) else {
            return nil
        }
        let (currencyIndex, countryType) = symbols[match.id]
        return Symbol(
            length: match.length,
            currency: currencies[currencyIndex],
            type: countryType
        )
    }

    func longestSuffix(_ bytes: ArraySlice<UInt8>) -> Symbol? {
        let tail = bytes.suffix(maxSymbolLength)
        guard let match = Self.longestMatch(reverseTrie.commonPrefixSearchBytes(Array(tail.reversed()))) else {
            return nil
        }
        let (currencyIndex, countryType) = reverseSymbols[match.id]
        return Symbol(
            length: match.length,
            currency: currencies[currencyIndex],
            type: countryType
        )
    }
}

/// Monetary unit and subunit verbalization with counter sandhi.
enum MonetaryVerbalization {
    static func parseParts(_ raw: String?) -> [VerbalPart] {
        guard let rawValue = raw else {
            return []
        }
        return rawValue.split(separator: " ").map { token in
            let text = String(token)
            guard let underscore = text.firstIndex(of: "_") else {
                return VerbalPart.make(text, "")
            }
            let pron = String(text[..<underscore])
            let accentText = text[text.index(after: underscore)...]
            if let parsedAccent = UInt32(accentText), parsedAccent < 0xFF {
                return VerbalPart.withAccent(
                    pron,
                    accent: UInt8(parsedAccent),
                    spelling: ""
                )
            }
            return VerbalPart.make(pron, "")
        }
    }

    static func unitParts(for currency: MonetaryData.Currency, countryType: MonetaryData.CountryType) -> [VerbalPart]? {
        let selectedPron: String? = if countryType == .withCountry {
            currency.unitWithCountry ?? currency.unitWithoutCountry
        } else {
            currency.unitWithoutCountry ?? currency.unitWithCountry
        }
        if selectedPron != nil {
            var parts = parseParts(selectedPron)
            if parts.count == 1 {
                let spellings: [String: String] = if currency.iso == "JPY" {
                    ["にほんえん": "日本円", "えん": "円"]
                } else {
                    ["どる": "ドル", "ぽんど": "ポンド", "ゆーろ": "ユーロ"]
                }
                if let spelling = spellings[parts[0].pron] {
                    parts[0].spelling = spelling
                }
            }
            return parts
        }
        if currency.iso.isEmpty != true && currency.iso.utf8.allSatisfy({ Populator.isAsciiAlpha($0) }) {
            return currency.iso.utf8.map { byte in
                let upper = byte & 0xDF
                let pron = Populator.asciiLetters[Int(upper - UInt8(ascii: "A"))]
                let spelling = String(UnicodeScalar(upper))
                return VerbalPart.withAccent(pron, accent: 1, spelling: spelling)
            }
        }
        return nil
    }

    static func subunitParts(for currency: MonetaryData.Currency, countryType: MonetaryData.CountryType) -> [VerbalPart] {
        let rawPron: String? = if countryType == .withCountry {
            currency.subunitWithCountry ?? currency.subunitWithoutCountry
        } else {
            currency.subunitWithoutCountry ?? currency.subunitWithCountry
        }
        var parts = parseParts(rawPron)
        if parts.count == 1 {
            if currency.iso == "JPY" {
                parts[0].spelling = "銭"
            } else {
                let spellings = ["せんと": "セント", "ぺんす": "ペンス"]
                if let spelling = spellings[parts[0].pron] {
                    parts[0].spelling = spelling
                }
            }
        }
        return parts
    }

    static func asSubunits(_ currency: MonetaryData.Currency, fracPart: [Int]) -> [Int]? {
        let width: Int
        switch currency.subunitType {
        case 0:
            width = 2
        case 1:
            width = 3
        default:
            return nil
        }
        var digits = NumberVerbalization.removeZeroesTail(fracPart)
        if width < digits.count {
            return nil
        }
        while digits.count < width {
            digits.append(0)
        }
        while let first = digits.first, first == 0 {
            digits.removeFirst()
        }
        return digits
    }

    private static func appendUnit(
        currency: MonetaryData.Currency,
        countryType: MonetaryData.CountryType,
        into out: inout [VerbalPart]
    ) -> Bool {
        guard let words = unitParts(for: currency, countryType: countryType),
              let firstUnit = words.first else {
            return false
        }
        if let lastNum = out.last {
            if firstUnit.pron == "えん" && lastNum.pron == "よん" {
                out[out.count - 1].pron = "よ"
            }
            if firstUnit.pron == "ぽんど" && (lastNum.pron == "じゅー" || lastNum.pron == "じゅう") {
                out[out.count - 1].pron = "じゅっ"
            }
        }
        out.append(contentsOf: words)
        return true
    }

    private static func appendSubunitWithAmount(
        digits: [Int],
        currency: MonetaryData.Currency,
        countryType: MonetaryData.CountryType,
        outputType: MecariOutputType,
        into out: inout [VerbalPart]
    ) -> Bool {
        guard let cardinal = NumberVerbalization.cardinalFromDigits(digits, outputType: outputType) else {
            return false
        }
        out.append(contentsOf: cardinal)
        var sub = subunitParts(for: currency, countryType: countryType)
        if let firstSub = sub.first, out.isEmpty != true {
            if digits == [1] && firstSub.pron == "ぺんす" {
                sub[0].pron = "ぺにー"
                sub[0].spelling = "ペニー"
            }
            if firstSub.pron == "せん" || firstSub.pron == "せんと" {
                let lastIndex = out.count - 1
                switch out[lastIndex].pron {
                case "いち":
                    out[lastIndex].pron = "いっ"
                case "はち":
                    out[lastIndex].pron = "はっ"
                case "じゅー", "じゅう":
                    out[lastIndex].pron = "じゅっ"
                default:
                    break
                }
            }
        }
        out.append(contentsOf: sub)
        return true
    }

    /// Verbalizes a monetary amount expanding fractional digits into subunits when defined.
    static func verbalizeWithSubunits(
        currency: MonetaryData.Currency,
        countryType: MonetaryData.CountryType,
        intPart: [Int],
        fracPart: [Int],
        quantity: String,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        let hasSubunitLexicon = currency.subunitWithCountry != nil || currency.subunitWithoutCountry != nil
        let zeroFrac = NumberVerbalization.isEmptyOrAllZero(fracPart)
        if hasSubunitLexicon && zeroFrac != true && quantity.isEmpty,
           let subunitDigits = asSubunits(currency, fracPart: fracPart) {
            var result: [VerbalPart] = []
            if NumberVerbalization.isEmptyOrAllZero(intPart) {
                let ok = appendSubunitWithAmount(
                    digits: subunitDigits,
                    currency: currency,
                    countryType: countryType,
                    outputType: outputType,
                    into: &result
                )
                return if ok { result } else { nil }
            }
            guard let cardinal = NumberVerbalization.cardinalFromDigits(intPart, outputType: outputType) else {
                return nil
            }
            result.append(contentsOf: cardinal)
            let unitAppended = appendUnit(
                currency: currency,
                countryType: countryType,
                into: &result
            )
            let subAppended = appendSubunitWithAmount(
                digits: subunitDigits,
                currency: currency,
                countryType: countryType,
                outputType: outputType,
                into: &result
            )
            if unitAppended != true || subAppended != true {
                return nil
            }
            return result
        }
        return verbalizeAsDecimal(
            currency: currency,
            countryType: countryType,
            intPart: intPart,
            fracPart: fracPart,
            quantity: quantity,
            outputType: outputType
        )
    }

    /// Verbalizes a monetary amount strictly as a decimal or cardinal followed by the main currency unit.
    static func verbalizeAsDecimal(
        currency: MonetaryData.Currency,
        countryType: MonetaryData.CountryType,
        intPart: [Int],
        fracPart: [Int],
        quantity: String,
        outputType: MecariOutputType
    ) -> [VerbalPart]? {
        guard var result = NumberVerbalization.decimalForMoney(
            intPart: intPart,
            fracPart: fracPart,
            quantity: quantity,
            outputType: outputType
        ) else {
            return nil
        }
        let ok = appendUnit(
            currency: currency,
            countryType: countryType,
            into: &result
        )
        return if ok { result } else { nil }
    }
}

/// Monetary span matching and lattice population.
extension Populator {
    private enum MoneySubunitMode {
        case expandSubunits
        case decimalOnly
    }

    private struct MoneyAmount {
        var span: Span
        var intPart: [Int]
        var fracPart: [Int]
        var quantity: String
    }

    private struct SymbolMatch {
        var symbol: MonetaryData.Symbol
        var span: Span
    }

    private struct MoneyOption {
        var semioticType: SemioticType
        var countryType: MonetaryData.CountryType
        var subunitMode: MoneySubunitMode
    }

    private func matchWord(at position: Int, candidates: [String]) -> Int? {
        let text = lattice.text
        let total = text.count()
        for word in candidates {
            let wordScalars = Array(word.unicodeScalars.map(\.value))
            if (position + wordScalars.count) <= total
                && Array(text.scalars[position..<(position + wordScalars.count)]) == wordScalars {
                return position + wordScalars.count
            }
        }
        return nil
    }

    private func isValidCurrencyBoundary(at index: Int) -> Bool {
        if lattice.text.isWhitespace(at: index) {
            return true
        }
        let cat = lattice.text.categories[index]
        return cat != UInt8(ascii: "A") && cat != UInt8(ascii: "H") && cat != UInt8(ascii: "I")
    }

    private func matchEnglishQuantity(advancing end: inout Int) -> String {
        let text = lattice.text
        var cursor = text.skipWhitespaces(from: end)
        if cursor == text.count() {
            return ""
        }
        let rules: [(String, [String], [String])] = [
            ("千", ["k", "THOUSAND", "Thousand", "thousand"], []),
            ("百万", ["M", "m"], ["illion", "ILLION"]),
            ("十億", ["B", "b"], ["n", "N", "illion", "ILLION"]),
            ("兆", ["T", "t"], ["n", "N", "rillion", "RILLION"])
        ]
        var matchedQuantity = ""
        for (kanjiQuantity, heads, tails) in rules {
            guard let afterHead = matchWord(at: cursor, candidates: heads) else {
                continue
            }
            cursor = matchWord(at: afterHead, candidates: tails) ?? afterHead
            matchedQuantity = kanjiQuantity
            break
        }
        if matchedQuantity.isEmpty {
            return ""
        }
        if cursor < text.count() && isValidCurrencyBoundary(at: cursor) != true {
            return ""
        }
        end = cursor
        return matchedQuantity
    }

    private func matchMoneyAmount(in spans: [NumericSpan], at index: Int) -> MoneyAmount {
        let intSpan = spans[index + 0]
        if intSpan.isDecimalInt && (index + 1) < spans.count && spans[index + 1].isDecimalFrac() {
            let fracSpan = spans[index + 1]
            var endPos = fracSpan.span.end
            let quantity: String = if fracSpan.hasDecimalQuantity() {
                lattice.text.string(from: fracSpan.decimalQuantityStart, to: fracSpan.span.end)
            } else {
                matchEnglishQuantity(advancing: &endPos)
            }
            return MoneyAmount(
                span: Span(
                    beginWs: intSpan.span.beginWs,
                    begin: intSpan.span.begin,
                    end: endPos
                ),
                intPart: intSpan.digits,
                fracPart: fracSpan.digits,
                quantity: quantity
            )
        }
        var span = intSpan.span
        let quantity = matchEnglishQuantity(advancing: &span.end)
        return MoneyAmount(
            span: span,
            intPart: intSpan.digits,
            fracPart: [],
            quantity: quantity
        )
    }

    private func findSymbolBefore(money: MonetaryData, span: Span) -> SymbolMatch? {
        if span.beginWs == 0 {
            return nil
        }
        let text = lattice.text
        let beforeUTF8 = text.utf8[0..<text.offsets[span.beginWs]]
        guard let symbol = money.longestSuffix(beforeUTF8) else {
            return nil
        }
        let symbolBegin = text.codePointIndex(forUTF8Offset: beforeUTF8.count - symbol.length)
        if 0 < symbolBegin && isValidCurrencyBoundary(at: symbolBegin - 1) != true {
            return nil
        }
        let symbolSpan = Span(
            beginWs: text.findLastPrecedingSpace(before: symbolBegin),
            begin: symbolBegin,
            end: span.beginWs
        )
        return SymbolMatch(symbol: symbol, span: symbolSpan)
    }

    private func findSymbolAfter(money: MonetaryData, span: Span) -> SymbolMatch? {
        let text = lattice.text
        if span.end == text.count() {
            return nil
        }
        var startByte = text.offsets[span.end]
        let asciiWhitespace: [UInt8] = [0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D]
        while startByte < text.utf8.count && asciiWhitespace.contains(text.utf8[startByte]) {
            startByte += 1
        }
        guard let symbol = money.longestPrefix(text.utf8[startByte...]) else {
            return nil
        }
        let symbolBegin = text.codePointIndex(forUTF8Offset: startByte)
        let symbolEnd = text.codePointIndex(forUTF8Offset: startByte + symbol.length)
        if symbolEnd < text.count() && isValidCurrencyBoundary(at: symbolEnd) != true {
            return nil
        }
        let symbolSpan = Span(
            beginWs: span.end,
            begin: symbolBegin,
            end: symbolEnd
        )
        return SymbolMatch(symbol: symbol, span: symbolSpan)
    }

    private func moneyOptionsAllowingSubunits(amount: MoneyAmount, symbol: MonetaryData.Symbol) -> [MoneyOption] {
        let hasFrac = NumberVerbalization.isEmptyOrAllZero(amount.fracPart) != true
        let canExpandSubunits = hasFrac
            && amount.quantity.isEmpty
            && MonetaryVerbalization.asSubunits(symbol.currency, fracPart: amount.fracPart) != nil
        return buildMoneyOptions(
            amount: amount,
            symbol: symbol,
            hasSubunits: canExpandSubunits
        )
    }

    private func moneyOptionsWithoutSubunits(amount: MoneyAmount, symbol: MonetaryData.Symbol) -> [MoneyOption] {
        buildMoneyOptions(
            amount: amount,
            symbol: symbol,
            hasSubunits: false
        )
    }

    private func buildMoneyOptions(
        amount: MoneyAmount,
        symbol: MonetaryData.Symbol,
        hasSubunits: Bool
    ) -> [MoneyOption] {
        var options: [MoneyOption] = []
        let nonZeroInt = NumberVerbalization.isEmptyOrAllZero(amount.intPart) != true
        let hasFrac = NumberVerbalization.isEmptyOrAllZero(amount.fracPart) != true
        let hasInt = if nonZeroInt != true && hasFrac != true { true } else { nonZeroInt }

        let currency = symbol.currency
        let unitHasCountry = currency.unitWithCountry != nil
        let subunitHasCountry = currency.subunitWithCountry != nil

        if symbol.type != .withCountry || unitHasCountry != true {
            if hasSubunits || hasFrac != true {
                options.append(
                    MoneyOption(
                        semioticType: .money,
                        countryType: .withoutCountry,
                        subunitMode: .expandSubunits
                    )
                )
            }
            if hasFrac {
                options.append(
                    MoneyOption(
                        semioticType: .moneyAsDecimal,
                        countryType: .withoutCountry,
                        subunitMode: .decimalOnly
                    )
                )
            }
        }
        if symbol.type != .withoutCountry {
            let countrySubunits = if hasInt { unitHasCountry } else { subunitHasCountry }
            if (hasSubunits && countrySubunits) || (hasFrac != true && unitHasCountry) {
                options.append(
                    MoneyOption(
                        semioticType: .moneyWithCountry,
                        countryType: .withCountry,
                        subunitMode: .expandSubunits
                    )
                )
            }
            if unitHasCountry && hasFrac {
                options.append(
                    MoneyOption(
                        semioticType: .moneyWithCountryAsDecimal,
                        countryType: .withCountry,
                        subunitMode: .decimalOnly
                    )
                )
            }
        }
        return options
    }

    private func verbalizeMoneyOption(
        _ option: MoneyOption,
        currency: MonetaryData.Currency,
        amount: MoneyAmount
    ) -> [VerbalPart]? {
        let trimmedInt = NumberVerbalization.removeLeadingZeroes(amount.intPart)
        switch option.subunitMode {
        case .expandSubunits:
            return MonetaryVerbalization.verbalizeWithSubunits(
                currency: currency,
                countryType: option.countryType,
                intPart: trimmedInt,
                fracPart: amount.fracPart,
                quantity: amount.quantity,
                outputType: outputType
            )
        case .decimalOnly:
            return MonetaryVerbalization.verbalizeAsDecimal(
                currency: currency,
                countryType: option.countryType,
                intPart: trimmedInt,
                fracPart: amount.fracPart,
                quantity: amount.quantity,
                outputType: outputType
            )
        }
    }

    private mutating func populateSingleMoney(
        span: Span,
        amount: MoneyAmount,
        symbol: MonetaryData.Symbol
    ) {
        for option in moneyOptionsAllowingSubunits(amount: amount, symbol: symbol) {
            if let parts = verbalizeMoneyOption(option, currency: symbol.currency, amount: amount) {
                addOrUpdateSemiotic(option.semioticType, span: span, parts: parts)
            }
        }
    }

    private mutating func populateMoneyRange(
        in spans: [NumericSpan],
        at index: Int,
        beginAmountInput: MoneyAmount,
        symbolMatch: SymbolMatch
    ) {
        var beginAmount = beginAmountInput
        if beginAmount.span.end == lattice.text.count() {
            return
        }
        let nextIndex = if beginAmount.fracPart.isEmpty != true { index + 2 } else { index + 1 }
        if spans.count <= nextIndex {
            return
        }
        var cursor = beginAmount.span.end
        cursor = matchWord(at: cursor, candidates: [" "]) ?? cursor
        guard let afterDash = matchWord(at: cursor, candidates: ["-", "~", "〜"]) else {
            return
        }
        cursor = matchWord(at: afterDash, candidates: [" "]) ?? afterDash
        if spans[nextIndex].span.begin != cursor {
            return
        }

        let endAmount = matchMoneyAmount(in: spans, at: nextIndex)
        let fullSpan = Span(
            beginWs: symbolMatch.span.beginWs,
            begin: symbolMatch.span.begin,
            end: endAmount.span.end
        )
        if endAmount.quantity.isEmpty != true && beginAmount.quantity.isEmpty {
            beginAmount.quantity = endAmount.quantity
        }
        guard let headParts = NumberVerbalization.decimalForNumberPopulator(
            intPart: beginAmount.intPart,
            fracPart: beginAmount.fracPart,
            quantity: beginAmount.quantity,
            outputType: outputType
        ) else {
            return
        }
        for option in moneyOptionsWithoutSubunits(amount: endAmount, symbol: symbolMatch.symbol) {
            if let tailParts = verbalizeMoneyOption(option, currency: symbolMatch.symbol.currency, amount: endAmount) {
                let combined = headParts + [VerbalPart.withAccent("から", accent: 0, spelling: "")] + tailParts
                addOrUpdateSemiotic(option.semioticType, span: fullSpan, parts: combined)
            }
        }
    }

    mutating func populateMoney(_ money: MonetaryData, spans: [NumericSpan]) {
        var index = 0
        while index < spans.count {
            defer {
                index += 1
            }
            if spans[index].isDecimalFrac() {
                continue
            }
            let amount = matchMoneyAmount(in: spans, at: index)
            if let afterMatch = findSymbolAfter(money: money, span: amount.span) {
                let fullSpan = Span(
                    beginWs: amount.span.beginWs,
                    begin: amount.span.begin,
                    end: afterMatch.span.end
                )
                populateSingleMoney(
                    span: fullSpan,
                    amount: amount,
                    symbol: afterMatch.symbol
                )
            }
            if let beforeMatch = findSymbolBefore(money: money, span: amount.span),
               beforeMatch.symbol.currency.eurozoneLegacy != true {
                let fullSpan = Span(
                    beginWs: beforeMatch.span.beginWs,
                    begin: beforeMatch.span.begin,
                    end: amount.span.end
                )
                populateSingleMoney(
                    span: fullSpan,
                    amount: amount,
                    symbol: beforeMatch.symbol
                )
                populateMoneyRange(
                    in: spans,
                    at: index,
                    beginAmountInput: amount,
                    symbolMatch: beforeMatch
                )
            }
            if amount.fracPart.isEmpty != true {
                index += 1
            }
        }
    }
}
