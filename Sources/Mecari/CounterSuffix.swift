// Ported from google/mecari (Apache License 2.0).

/// Counter-suffix euphony rules and verbalizer.
struct SuffixWordVerbalizer: Sendable {
    struct Word: Sendable {
        var unidicCategory: String?
        var canonicalPron: String?
    }

    struct Replacements: Sendable {
        var num: String?
        var suf: String?
        var preserve: Bool
    }

    struct ExceptionRule: Sendable {
        var codePointBeforeNe: [String]?
        var num: [(codePointBefore: String?, eq: [Int], pron: Replacements)]?
        var lastDigit: [(eq: [Int], pron: Replacements)]?
        var numText: [(eq: [String], pron: Replacements)]?
        var otherwise: Replacements?
    }

    struct Matcher: Sendable {
        var val: Int
        var sokuon: Bool
        var replace: String?
        var suf: Int
        var sufReplace: String?
        var decimalFractionDigitsCountLt: Int
    }

    enum Change: Equatable, Sendable {
        case none
        case voice
        case devoice
        case replace(String)
    }

    struct Euphony: Sendable {
        var numberSuffixToReplace: String
        var numberSuffixReplacement: String
        var counterChange: Change
        var preserve: Bool

        init() {
            self.numberSuffixToReplace = ""
            self.numberSuffixReplacement = ""
            self.counterChange = .none
            self.preserve = false
        }

        func isFound() -> Bool {
            if numberSuffixReplacement.isEmpty != true || preserve {
                return true
            }
            if case .none = counterChange {
                return false
            }
            return true
        }
    }

    enum GeneralCategory: Int, Sendable {
        case none = 0
        case default1
        case default2
        case default3
        case default4
        case default5
        case default6
        case default7
        case default8
        case default9
        case default10
        case kilo
        case kaiFloor

        func fbsName() -> String {
            switch self {
            case .none:
                return "NONE"
            case .default1:
                return "DEFAULT_1"
            case .default2:
                return "DEFAULT_2"
            case .default3:
                return "DEFAULT_3"
            case .default4:
                return "DEFAULT_4"
            case .default5:
                return "DEFAULT_5"
            case .default6:
                return "DEFAULT_6"
            case .default7:
                return "DEFAULT_7"
            case .default8:
                return "DEFAULT_8"
            case .default9:
                return "DEFAULT_9"
            case .default10:
                return "DEFAULT_10"
            case .kilo:
                return "KILO"
            case .kaiFloor:
                return "KAI_FLOOR"
            }
        }
    }

    let words: [String: [String: Word]]
    let exceptionRules: [String: ExceptionRule]
    let unidicRules: [String: [Matcher]]
    let generalRules: [Int: [Matcher]]

    init(table: FlatTable) throws {
        guard let mapTable = table.table(0),
              let rulesTable = table.table(1) else {
            throw MecariError.invalidModelFormat("suffix word verbalizer sections missing")
        }

        var loadedWords: [String: [String: Word]] = [:]
        for entry in mapTable.tables(0) {
            var readingsMap: [String: Word] = [:]
            for wordEntry in entry.tables(1) {
                readingsMap[wordEntry.string(0) ?? ""] = Word(
                    unidicCategory: wordEntry.string(1),
                    canonicalPron: wordEntry.string(2)
                )
            }
            loadedWords[entry.string(0) ?? ""] = readingsMap
        }
        self.words = loadedWords

        func readReplacements(_ sub: FlatTable?) -> Replacements {
            Replacements(
                num: sub?.string(0),
                suf: sub?.string(1),
                preserve: sub?.uint8(2) == 1
            )
        }

        func readUInt8Array(_ sub: FlatTable, fieldID: Int) -> [Int] {
            guard let raw = sub.bytes(fieldID) else {
                return []
            }
            return raw.map { Int($0) }
        }

        let exceptionValues: [ExceptionRule] = rulesTable.tables(1).map { valueTable in
            let beforeNe: [String]? = if valueTable.hasField(0) { valueTable.strings(0) } else { nil }
            let numRules: [(codePointBefore: String?, eq: [Int], pron: Replacements)]? = if valueTable.hasField(1) {
                valueTable.tables(1).map { item in
                    (item.string(0), readUInt8Array(item, fieldID: 1), readReplacements(item.table(2)))
                }
            } else {
                nil
            }
            let lastDigitRules: [(eq: [Int], pron: Replacements)]? = if valueTable.hasField(2) {
                valueTable.tables(2).map { item in
                    (readUInt8Array(item, fieldID: 0), readReplacements(item.table(1)))
                }
            } else {
                nil
            }
            let numTextRules: [(eq: [String], pron: Replacements)]? = if valueTable.hasField(3) {
                valueTable.tables(3).map { item in
                    (item.strings(0), readReplacements(item.table(1)))
                }
            } else {
                nil
            }
            let otherwiseRule: Replacements? = if let otherTable = valueTable.table(4) {
                readReplacements(otherTable.table(0))
            } else {
                nil
            }
            return ExceptionRule(
                codePointBeforeNe: beforeNe,
                num: numRules,
                lastDigit: lastDigitRules,
                numText: numTextRules,
                otherwise: otherwiseRule
            )
        }

        var loadedExceptions: [String: ExceptionRule] = [:]
        for entry in rulesTable.tables(0) {
            loadedExceptions[entry.string(0) ?? ""] = exceptionValues[Int(entry.uint32(1))]
        }
        self.exceptionRules = loadedExceptions

        func readMatchers(_ sub: FlatTable, fieldID: Int) -> [Matcher] {
            sub.tables(fieldID).map { item in
                Matcher(
                    val: Int(item.uint8(0)),
                    sokuon: item.uint8(1) == 1,
                    replace: item.string(2),
                    suf: Int(item.uint8(3)),
                    sufReplace: item.string(4),
                    decimalFractionDigitsCountLt: Int(item.uint8(5))
                )
            }
        }

        let unidicValues = rulesTable.tables(3).map { readMatchers($0, fieldID: 0) }
        var loadedUnidic: [String: [Matcher]] = [:]
        for entry in rulesTable.tables(2) {
            loadedUnidic[entry.string(0) ?? ""] = unidicValues[Int(entry.uint32(1))]
        }
        self.unidicRules = loadedUnidic

        var loadedGeneral: [Int: [Matcher]] = [:]
        for entry in rulesTable.tables(4) {
            loadedGeneral[Int(entry.uint8(0))] = readMatchers(entry, fieldID: 1)
        }
        self.generalRules = loadedGeneral
    }

    static func asciiLower(_ text: String) -> String {
        let loweredBytes = text.utf8.map { byte -> UInt8 in
            if 0x41 <= byte && byte <= 0x5A {
                return byte + 0x20
            }
            return byte
        }
        return String(
            decoding: loweredBytes,
            as: UTF8.self
        )
    }

    func lookupWord(suffix: String, reading: String) -> Word? {
        words[Self.asciiLower(suffix)]?[reading]
    }

    func isCounterSuffix(suffix: String, reading: String) -> Bool {
        lookupWord(suffix: suffix, reading: reading) != nil
    }

    func counterSuffixType(suffix: String, reading: String) -> String? {
        if exceptionRules[suffix] != nil {
            return suffix
        }
        guard let info = lookupWord(suffix: suffix, reading: reading) else {
            return nil
        }
        if let unidic = info.unidicCategory {
            return unidic
        }
        return Self.generalCategory(suffix: suffix, reading: reading).fbsName()
    }

    func verbalize(
        number: String,
        suffix: String,
        numberReading: String,
        suffixReading: String,
        decimalFractionDigits: Int,
        codePointBefore: String
    ) -> (String, String)? {
        var normalizedSuffixReading = suffixReading

        func formatChangedResult(_ match: Euphony, baseSuffix: String) -> (String, String)? {
            let keepBytes = numberReading.utf8.count - match.numberSuffixToReplace.utf8.count
            let outNumber: String = if match.numberSuffixReplacement.isEmpty != true {
                String(
                    decoding: Array(numberReading.utf8.prefix(keepBytes)),
                    as: UTF8.self
                ) + match.numberSuffixReplacement
            } else {
                numberReading
            }
            let outSuffix = Self.rewriteCounterReading(baseSuffix, change: match.counterChange)
            if outNumber != numberReading || outSuffix != suffixReading {
                return (outNumber, outSuffix)
            }
            return nil
        }

        func canonicalFallbackResult(_ baseSuffix: String) -> (String, String)? {
            if baseSuffix != suffixReading {
                return (numberReading, baseSuffix)
            }
            return nil
        }

        let exceptionRule = exceptionRules[suffix] ?? exceptionRules[suffix + "\t" + suffixReading]
        if let rule = exceptionRule {
            let match = Self.applyException(
                rule,
                numberInput: number,
                numberReading: numberReading,
                codePointBefore: codePointBefore
            )
            if match.isFound() {
                return formatChangedResult(match, baseSuffix: normalizedSuffixReading)
            }
        }

        if let wordInfo = lookupWord(suffix: suffix, reading: suffixReading) {
            if let canonical = wordInfo.canonicalPron {
                normalizedSuffixReading = canonical
            }
            if let category = wordInfo.unidicCategory,
               let matchers = unidicRules[category] {
                let match = Self.applyMatchers(
                    matchers,
                    decimalFractionDigits: decimalFractionDigits,
                    numberReading: numberReading
                )
                if match.isFound() {
                    return formatChangedResult(match, baseSuffix: normalizedSuffixReading)
                }
                return canonicalFallbackResult(normalizedSuffixReading)
            }
        }

        let generalCat = Self.generalCategory(suffix: suffix, reading: normalizedSuffixReading)
        if let matchers = generalRules[generalCat.rawValue] {
            let match = Self.applyMatchers(
                matchers,
                decimalFractionDigits: decimalFractionDigits,
                numberReading: numberReading
            )
            if match.isFound() {
                return formatChangedResult(match, baseSuffix: normalizedSuffixReading)
            }
        }
        return canonicalFallbackResult(normalizedSuffixReading)
    }

    static func rewriteCounterReading(_ reading: String, change: Change) -> String {
        switch change {
        case .none:
            return reading
        case .replace(let replacement):
            return replacement
        case .voice, .devoice:
            var scalarValues = Array(reading.unicodeScalars.map(\.value))
            if scalarValues.isEmpty {
                return ""
            }
            var head = scalarValues[0]
            if case .voice = change {
                let canDakuten = (0x304B <= head && head <= 0x3061 && (head % 2) == 1)
                    || (0x3064 <= head && head <= 0x3068 && (head % 2) == 0)
                    || (0x306F <= head && head <= 0x307B && (head % 3) == 0)
                if canDakuten {
                    head += 1
                }
                if head == 0x308F {
                    head = 0x3070
                }
            } else {
                if 0x306F <= head && head <= 0x307B && (head % 3) == 0 {
                    head += 2
                }
                if head == 0x308F {
                    head = 0x3071
                }
            }
            scalarValues[0] = head
            var output = String.UnicodeScalarView()
            for rawScalar in scalarValues {
                if let validScalar = Unicode.Scalar(rawScalar) {
                    output.append(validScalar)
                }
            }
            return String(output)
        }
    }

    private static func makeBaseEuphony(_ matcher: Matcher, decimalFractionDigits: Int) -> Euphony? {
        if matcher.decimalFractionDigitsCountLt != 0 && matcher.decimalFractionDigitsCountLt <= decimalFractionDigits {
            return nil
        }
        var result = Euphony()
        switch matcher.suf {
        case 1:
            result.counterChange = .voice
        case 2:
            result.counterChange = .devoice
        default:
            if let sufRep = matcher.sufReplace {
                result.counterChange = .replace(sufRep)
            }
        }
        return result
    }

    private static func makeEuphony(
        _ matcher: Matcher,
        decimalFractionDigits: Int,
        toReplace: String
    ) -> Euphony {
        guard var result = makeBaseEuphony(matcher, decimalFractionDigits: decimalFractionDigits) else {
            return Euphony()
        }
        if let explicitReplace = matcher.replace {
            result.numberSuffixToReplace = toReplace
            result.numberSuffixReplacement = explicitReplace
        }
        return result
    }

    private static func makeEuphonyWithSokuon(
        _ matcher: Matcher,
        decimalFractionDigits: Int,
        toReplace: String,
        sokuon: String
    ) -> Euphony {
        guard var result = makeBaseEuphony(matcher, decimalFractionDigits: decimalFractionDigits) else {
            return Euphony()
        }
        if let explicitReplace = matcher.replace {
            result.numberSuffixToReplace = toReplace
            result.numberSuffixReplacement = explicitReplace
            return result
        }
        if matcher.sokuon {
            result.numberSuffixToReplace = toReplace
            result.numberSuffixReplacement = sokuon
        }
        return result
    }

    static func applyMatchers(
        _ matchers: [Matcher],
        decimalFractionDigits: Int,
        numberReading: String
    ) -> Euphony {
        let bytes = Array(numberReading.utf8)

        func endsWith(_ suffix: String) -> Bool {
            let suffixBytes = Array(suffix.utf8)
            return suffixBytes.count <= bytes.count && Array(bytes.suffix(suffixBytes.count)) == suffixBytes
        }

        func endsBeforeLastChar(_ target: String) -> Bool {
            let targetBytes = Array(target.utf8)
            return (targetBytes.count + 3) <= bytes.count
                && Array(bytes[(bytes.count - 3 - targetBytes.count)..<(bytes.count - 3)]) == targetBytes
        }

        for matcher in matchers {
            switch matcher.val {
            case 1:
                if endsWith("いち") {
                    return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "いち", sokuon: "いっ")
                }
            case 3:
                if endsWith("さん") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "さん")
                }
            case 4:
                if endsWith("よん") {
                    return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "よん", sokuon: "よっ")
                }
            case 6:
                if endsWith("ろく") {
                    return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "ろく", sokuon: "ろっ")
                }
            case 7:
                if endsWith("なな") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "なな")
                }
            case 8:
                if endsWith("はち") {
                    return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "はち", sokuon: "はっ")
                }
            case 9:
                if 9 <= bytes.count && endsBeforeLastChar("きゅ") {
                    if endsWith("ー") {
                        return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "きゅー")
                    }
                    if endsWith("う") {
                        return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "きゅう")
                    }
                }
            case 10:
                if 9 <= bytes.count && endsBeforeLastChar("じゅ") {
                    if endsWith("ー") {
                        return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "じゅー", sokuon: "じゅっ")
                    }
                    if endsWith("う") {
                        return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "じゅう", sokuon: "じゅっ")
                    }
                }
            case 100:
                if 9 <= bytes.count && endsWith("ゃく") {
                    let headKana = String(
                        decoding: bytes[(bytes.count - 9)..<(bytes.count - 6)],
                        as: UTF8.self
                    )
                    switch headKana {
                    case "ひ":
                        return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "ひゃく", sokuon: "ひゃっ")
                    case "び":
                        return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "びゃく", sokuon: "びゃっ")
                    case "ぴ":
                        return makeEuphonyWithSokuon(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "ぴゃく", sokuon: "ぴゃっ")
                    default:
                        break
                    }
                }
            case 101:
                if endsWith("せん") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "せん")
                }
                if endsWith("ぜん") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "ぜん")
                }
            case 102:
                if endsWith("まん") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "まん")
                }
            case 90:
                if endsWith("ぜろ") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "ぜろ")
                }
            case 91:
                if endsWith("なに") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "なに")
                }
            case 92:
                if endsWith("なん") {
                    return makeEuphony(matcher, decimalFractionDigits: decimalFractionDigits, toReplace: "なん")
                }
            default:
                return Euphony()
            }
        }
        return Euphony()
    }

    static func applyException(
        _ rule: ExceptionRule,
        numberInput: String,
        numberReading: String,
        codePointBefore: String
    ) -> Euphony {
        func buildResult(_ pron: Replacements) -> Euphony {
            var result = Euphony()
            if pron.preserve {
                result.preserve = true
                return result
            }
            if let numReplacement = pron.num {
                result.numberSuffixToReplace = numberReading
                result.numberSuffixReplacement = numReplacement
            }
            if let sufReplacement = pron.suf {
                result.counterChange = .replace(sufReplacement)
            }
            return result
        }

        if let disallowedBefore = rule.codePointBeforeNe,
           codePointBefore.isEmpty != true,
           disallowedBefore.contains(codePointBefore) {
            return Euphony()
        }

        var normalizedNumber = numberInput
        if let numEntries = rule.num {
            var parsedValue = -1
            switch normalizedNumber {
            case "10", "十":
                parsedValue = 10
            case "14", "十四":
                parsedValue = 14
            case "17", "十七":
                parsedValue = 17
            case "24", "二十四":
                parsedValue = 24
            case "27", "二十七":
                parsedValue = 27
            default:
                if 1 < normalizedNumber.utf8.count && normalizedNumber.utf8.first == 0x30 {
                    normalizedNumber = String(normalizedNumber.dropFirst())
                }
                let scalars = Array(normalizedNumber.unicodeScalars)
                if scalars.count == 1 {
                    parsedValue = NumberVerbalization.digitArabicOrKanji(scalars[0].value)
                }
            }
            if parsedValue != -1 {
                for item in numEntries where item.codePointBefore == nil || item.codePointBefore == codePointBefore {
                    if item.eq.contains(parsedValue) {
                        return buildResult(item.pron)
                    }
                }
            }
        }

        if let lastDigitEntries = rule.lastDigit,
           let finalScalar = normalizedNumber.unicodeScalars.last {
            let digit = NumberVerbalization.digitArabicOrKanji(finalScalar.value)
            if digit != -1 {
                for item in lastDigitEntries where item.eq.contains(digit) {
                    return buildResult(item.pron)
                }
            }
        }

        if let textEntries = rule.numText {
            for item in textEntries where item.eq.contains(normalizedNumber) {
                return buildResult(item.pron)
            }
        }

        if let fallback = rule.otherwise {
            return buildResult(fallback)
        }
        return Euphony()
    }

    static func generalCategory(suffix: String, reading: String) -> GeneralCategory {
        if (suffix == "F" || suffix == "階") && reading == "かい" {
            return .kaiFloor
        }
        if (suffix.hasPrefix("キロ") || suffix.hasPrefix("k") || suffix.hasPrefix("K")) && reading.hasPrefix("きろ") {
            return .kilo
        }
        let readingBytes = Array(reading.utf8)
        if readingBytes.count < 3 || readingBytes[0] != 0xE3 {
            return .none
        }
        let isX81 = readingBytes[1] == 0x81
        if isX81 != true && readingBytes[1] != 0x82 {
            return .none
        }
        let u2 = readingBytes[2]
        let secondKana: String = if 3 < readingBytes.count {
            String(
                decoding: readingBytes[3..<min(6, readingBytes.count)],
                as: UTF8.self
            )
        } else {
            ""
        }

        if isX81 {
            let isDefault1In81 = (0x82 <= u2 && u2 <= 0xA2 && (u2 % 2) == 0 && u2 != 0x98)
                || (0xB0 <= u2 && u2 <= 0xBC && (u2 % 3) == 2)
                || u2 == 0xA5
                || u2 == 0xA7
                || u2 == 0xA9
                || u2 == 0xBE
                || u2 == 0xBF
            if isDefault1In81 {
                return .default1
            }
        } else {
            if u2 == 0x80 || u2 == 0x81 || u2 == 0x82 || (0x89 <= u2 && u2 <= 0x8D) {
                return .default1
            }
        }

        if u2 == 0x98 {
            if secondKana == "ゃ" || secondKana == "ゅ" || secondKana == "ょ" {
                return .default2
            }
            return .default4
        }
        if isX81 && 0xAA <= u2 && u2 <= 0xAE {
            if (suffix.hasPrefix("ナノ") || suffix.hasPrefix("n")) && reading.hasPrefix("なの") {
                return .none
            }
            return .default3
        }

        let props = Array(suffix.unicodeScalars).map { UnicodeTable.propertiesOfScalar($0) }
        let isKaKiKuKeKo = isX81 && 0x8B <= u2 && u2 <= 0x93 && (u2 % 2) == 1
        let hasForeignOrSymbolHead: Bool = if let firstProp = props.first {
            firstProp.hasLatin()
                || suffix.hasPrefix("%")
                || (firstProp.hasKatakana() && (props.count == 1 || props[1].hasKatakana()))
        } else {
            false
        }

        if hasForeignOrSymbolHead {
            if isKaKiKuKeKo {
                return .default5
            }
            if isX81 && 0xB0 <= u2 && u2 <= 0xBD && (u2 % 3) != 1 {
                return .default6
            }
        }
        if isKaKiKuKeKo {
            return .default7
        }
        if isX81 && ((0x95 <= u2 && u2 <= 0xA1 && (u2 % 2) == 1) || u2 == 0xA4 || u2 == 0xA6 || u2 == 0xA8) {
            return .default8
        }
        if isX81 && 0xAF <= u2 && u2 <= 0xBB && (u2 % 3) == 1 && secondKana != "ー" && props.contains(where: { $0.hasHan() }) {
            return .default9
        }
        if suffix == "羽" && reading == "わ" {
            return .default10
        }
        return .none
    }
}

/// Applies number-counter sandhi across lattice boundaries.
extension Populator {
    private struct SandhiInfo {
        var existingLeft: Int?
        var existingRight: Int?
        var numPron: String
        var sufPron: String
    }

    /// Matches standalone Kanji power nodes (`十`/`百`/`千`/`万`) that remain dictionary tokens in Tenji mode (`2千本`, `3百本`, `一万本`).
    private func isStandaloneKanjiPowerNode(_ id: Int) -> Bool {
        let node = lattice.nodes[id]
        if node.parts.count != 1 {
            return false
        }
        let bytes = lattice.surfaceBytes(of: id)
        if bytes.count != 3 {
            return false
        }
        let start = bytes.startIndex
        if bytes[start + 0] == 0xE5 && bytes[start + 1] == 0x8D {
            if bytes[start + 2] == 0x81 {
                let pron = node.parts[0].pron
                return pron == "じゅー" || pron == "じゅっ"
            }
            if bytes[start + 2] == 0x83 {
                let pron = node.parts[0].pron
                return pron == "せん" || pron == "ぜん"
            }
            return false
        }
        if bytes[start + 0] == 0xE7 && bytes[start + 1] == 0x99 && bytes[start + 2] == 0xBE {
            let pron = node.parts[0].pron
            return pron == "ひゃく"
                || pron == "びゃく"
                || pron == "ぴゃく"
                || pron == "ひゃっ"
                || pron == "びゃっ"
                || pron == "ぴゃっ"
        }
        if bytes[start + 0] == 0xE4 && bytes[start + 1] == 0xB8 && bytes[start + 2] == 0x87 {
            return node.parts[0].pron == "まん"
        }
        return false
    }

    func isNumberNodeForSandhi(_ id: Int) -> Bool {
        let node = lattice.nodes[id]
        let semiotic = node.semioticType
        if semiotic == SemioticType.integer.rawValue
            || semiotic == SemioticType.fraction.rawValue
            || semiotic == SemioticType.decimal.rawValue {
            return true
        }
        let bytes = lattice.surfaceBytes(of: id)
        let byteCount = bytes.count
        if byteCount < 3 {
            return false
        }
        let start = bytes.startIndex
        if byteCount == 3
            && bytes[start + 0] == 0xE4
            && bytes[start + 1] == 0xBD
            && bytes[start + 2] == 0x95
            && node.parts.count == 1 {
            let pron = node.parts[0].pron
            if pron == "なに" || pron == "なん" {
                return true
            }
        }
        let end = bytes.endIndex
        var cursor = start
        while (cursor + 3) <= end {
            let b0 = bytes[cursor + 0]
            if b0 == 0xE6
                && bytes[cursor + 1] == 0x95
                && bytes[cursor + 2] == 0xB0 {
                return true
            }
            if b0 == 0xE3
                && (cursor + 6) <= end
                && bytes[cursor + 1] == 0x81
                && bytes[cursor + 2] == 0x84
                && bytes[cursor + 3] == 0xE3
                && bytes[cursor + 4] == 0x81
                && bytes[cursor + 5] == 0x8F {
                return true
            }
            cursor += 1
        }
        return outputType == .tenji && isStandaloneKanjiPowerNode(id)
    }

    mutating func applyNumberSuffix(_ verbalizer: SuffixWordVerbalizer) {
        let length = lattice.size()
        if length < 2 {
            return
        }
        for boundary in 1..<length {
            var pairsByLeft: [Int: [(Int, SandhiInfo)]] = [:]
            var matchedLeftNodes: [Int] = []
            for numID in lattice.endNodes[boundary] where isNumberNodeForSandhi(numID) {
                var cachedNumSurface: String? = nil
                var cachedFractionDigits = -1
                for sufID in lattice.beginNodes[boundary] {
                    let sufNode = lattice.nodes[sufID]
                    if sufNode.hasSemioticType()
                        || sufNode.parts.count != 1
                        || lattice.isFullyConnectedLeft(sufID) != true {
                        continue
                    }
                    let sufSurface = lattice.surface(of: sufID)
                    if verbalizer.isCounterSuffix(suffix: sufSurface, reading: sufNode.parts[0].pron) != true {
                        continue
                    }
                    let numNode = lattice.nodes[numID]
                    let numPron = numNode.parts.last?.pron ?? ""
                    let sufPron = sufNode.parts[0].pron
                    let beforeChar: String = if 0 < numNode.begin {
                        lattice.text.string(from: numNode.begin - 1, to: numNode.begin)
                    } else {
                        ""
                    }
                    let numSurface: String = if let existingSurface = cachedNumSurface {
                        existingSurface
                    } else {
                        lattice.surface(of: numID)
                    }
                    cachedNumSurface = numSurface
                    if cachedFractionDigits < 0 {
                        cachedFractionDigits = countDecimalFractionDigits(of: numID)
                    }
                    guard let (outNum, outSuf) = verbalizer.verbalize(
                        number: numSurface,
                        suffix: sufSurface,
                        numberReading: numPron,
                        suffixReading: sufPron,
                        decimalFractionDigits: cachedFractionDigits,
                        codePointBefore: beforeChar
                    ) else {
                        continue
                    }

                    var info = SandhiInfo(
                        existingLeft: numID,
                        existingRight: sufID,
                        numPron: numPron,
                        sufPron: sufPron
                    )
                    if outNum != numPron {
                        info.existingLeft = findExistingSandhiNode(matching: numID, lastPron: outNum)
                        if let existingL = info.existingLeft {
                            lattice.nodes[existingL].attributes.insert(.counterSandhiNumber)
                        }
                        info.numPron = outNum
                    }
                    if outSuf != sufPron {
                        info.existingRight = findExistingSandhiNode(matching: sufID, lastPron: outSuf)
                        info.sufPron = outSuf
                        if let existingR = info.existingRight {
                            lattice.nodes[existingR].attributes.insert(.counterSandhiSuffix)
                            lattice.nodes[existingR].semioticType = sufNode.semioticType
                        }
                    }
                    pairsByLeft[numID, default: []].append((sufID, info))
                }
                if pairsByLeft[numID] != nil {
                    matchedLeftNodes.append(numID)
                }
            }
            if matchedLeftNodes.isEmpty != true {
                applySandhiAtBoundary(
                    boundary,
                    numNodes: matchedLeftNodes,
                    pairsByLeft: pairsByLeft
                )
            }
        }
    }

    private func countDecimalFractionDigits(of nodeID: Int) -> Int {
        let node = lattice.nodes[nodeID]
        if node.semioticType != SemioticType.decimal.rawValue {
            return 0
        }
        let scalars = lattice.text.scalars
        var separatorIndex = -1
        for index in node.surfaceBegin..<node.end {
            let cp = scalars[index]
            if cp == 0x2E || cp == 0x30FB {
                separatorIndex = index
                break
            }
        }
        if separatorIndex < 0 {
            return 0
        }
        var count = 0
        var cursor = separatorIndex + 1
        while cursor < node.end {
            let cp = scalars[cursor]
            if NumberVerbalization.isKanjiPower(cp) {
                break
            }
            if NumberVerbalization.isDigitArabicOrKanji(cp) != true {
                return 0
            }
            count += 1
            cursor += 1
        }
        return count
    }

    private func findExistingSandhiNode(matching targetID: Int, lastPron: String) -> Int? {
        let target = lattice.nodes[targetID]
        for candidateID in lattice.beginNodes[target.begin] {
            let candidate = lattice.nodes[candidateID]
            if candidate.end != target.end
                || lattice.isFullyConnectedLeft(candidateID) != true
                || candidate.parts.last?.pron != lastPron
                || candidate.parts.count != target.parts.count {
                continue
            }
            if zip(candidate.parts.dropLast(), target.parts.dropLast()).allSatisfy({ $0.pron == $1.pron }) {
                return candidateID
            }
        }
        return nil
    }

    private mutating func applySandhiAtBoundary(
        _ boundary: Int,
        numNodes: [Int],
        pairsByLeft: [Int: [(Int, SandhiInfo)]]
    ) {
        let leftOriginalCount = lattice.endNodes[boundary].count
        let rightOriginalCount = lattice.beginNodes[boundary].count

        func fullPronKey(for id: Int, replacingLastWith lastPron: String) -> String {
            lattice.nodes[id].parts.dropLast().map(\.pron).joined(separator: " ") + lastPron
        }

        var insertedLeftByPron: [String: Int] = [:]
        var insertedRightByPron: [String: Int] = [:]
        var seenPairs = Set<[String]>()

        for leftID in numNodes {
            for (rightID, info) in pairsByLeft[leftID] ?? [] {
                if lattice.nodes[leftID].hasSemioticType(),
                   let existingL = info.existingLeft {
                    lattice.nodes[existingL].semioticType = lattice.nodes[leftID].semioticType
                }
                let fullLeft = fullPronKey(for: leftID, replacingLastWith: info.numPron)
                let fullRight = fullPronKey(for: rightID, replacingLastWith: info.sufPron)
                if seenPairs.insert([fullLeft, fullRight]).inserted != true {
                    continue
                }

                let leftTarget: Int
                if let existingL = info.existingLeft ?? insertedLeftByPron[fullLeft] {
                    leftTarget = existingL
                } else {
                    let cloned = lattice.cloneNode(leftID)
                    let lastPartIndex = lattice.nodes[cloned].parts.count - 1
                    lattice.nodes[cloned].parts[lastPartIndex].pron = info.numPron
                    insertedLeftByPron[fullLeft] = cloned
                    leftTarget = cloned
                }

                let rightTarget: Int
                if let existingR = info.existingRight ?? insertedRightByPron[fullRight] {
                    rightTarget = existingR
                } else {
                    let cloned = lattice.cloneNode(rightID)
                    lattice.nodes[cloned].parts = [PronPart.plain(info.sufPron)]
                    insertedRightByPron[fullRight] = cloned
                    rightTarget = cloned
                }

                lattice.addConstraint(from: leftTarget, to: rightTarget)
            }
        }

        let allLeftNodes = lattice.endNodes[boundary]
        let allRightNodes = lattice.beginNodes[boundary]
        for rightIndex in 0..<rightOriginalCount {
            let rightID = allRightNodes[rightIndex]
            for leftIndex in 0..<leftOriginalCount {
                lattice.addConstraint(from: allLeftNodes[leftIndex], to: rightID)
            }
            lattice.optimizePrevConstraints(of: rightID)
        }
        for leftIndex in leftOriginalCount..<allLeftNodes.count {
            lattice.nodes[allLeftNodes[leftIndex]].attributes.insert(.counterSandhiNumber)
        }
        for rightIndex in rightOriginalCount..<allRightNodes.count {
            lattice.nodes[allRightNodes[rightIndex]].attributes.insert(.counterSandhiSuffix)
        }
    }
}
