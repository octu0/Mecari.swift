// Ported from google/mecari (Apache License 2.0).

/// Romaji conversion tables and invalid boundary bigram masks.
enum ForeignToKanaTables {
    static let romajiToHiragana: [String: String] = [
        "-": "ー", "a": "あ", "xa": "ぁ", "i": "い", "xi": "ぃ", "ye": "いぇ",
        "u": "う", "vu": "ゔ", "xu": "ぅ", "va": "ゔぁ", "vi": "ゔぃ", "wi": "うぃ",
        "ve": "ゔぇ", "we": "うぇ", "vo": "ゔぉ", "vya": "ゔゃ", "vyu": "ゔゅ", "vyo": "ゔょ",
        "e": "え", "xe": "ぇ", "o": "お", "xo": "ぉ", "ga": "が", "ka": "か",
        "gi": "ぎ", "ki": "き", "gya": "ぎゃ", "kya": "きゃ", "gyu": "ぎゅ", "kyu": "きゅ",
        "gyo": "ぎょ", "kyo": "きょ", "gu": "ぐ", "ku": "く", "gwa": "ぐぁ", "kwa": "くぁ",
        "gwi": "ぐぃ", "kwi": "くぃ", "gwe": "ぐぇ", "kwe": "くぇ", "gwo": "ぐぉ", "kwo": "くぉ",
        "ge": "げ", "ke": "け", "go": "ご", "ko": "こ", "sa": "さ", "za": "ざ",
        "ji": "じ", "shi": "し", "je": "じぇ", "she": "しぇ", "ja": "じゃ", "sha": "しゃ",
        "ju": "じゅ", "shu": "しゅ", "jo": "じょ", "sho": "しょ", "su": "す", "zu": "ず",
        "zwi": "ずぃ", "se": "せ", "ze": "ぜ", "so": "そ", "zo": "ぞ", "da": "だ",
        "ta": "た", "chi": "ち", "di": "ぢ", "che": "ちぇ", "cha": "ちゃ", "chu": "ちゅ",
        "cho": "ちょ", "'": "っ", "du": "づ", "tsu": "つ", "tsa": "つぁ", "tsi": "つぃ",
        "tse": "つぇ", "tso": "つぉ", "de": "で", "te": "て", "dhi": "でぃ", "thi": "てぃ",
        "dya": "でゃ", "tha": "てゃ", "dhu": "でゅ", "thu": "てゅ", "dyo": "でょ", "tho": "てょ",
        "do": "ど", "to": "と", "dwu": "どぅ", "twu": "とぅ", "na": "な", "ni": "に",
        "nya": "にゃ", "nyu": "にゅ", "nyo": "にょ", "nu": "ぬ", "ne": "ね", "no": "の",
        "ba": "ば", "ha": "は", "pa": "ぱ", "bi": "び", "hi": "ひ", "pi": "ぴ",
        "bya": "びゃ", "hya": "ひゃ", "pya": "ぴゃ", "byu": "びゅ", "hyu": "ひゅ", "pyu": "ぴゅ",
        "byo": "びょ", "hyo": "ひょ", "pyo": "ぴょ", "bu": "ぶ", "fu": "ふ", "pu": "ぷ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ", "fya": "ふゃ", "fyu": "ふゅ",
        "fyo": "ふょ", "be": "べ", "he": "へ", "pe": "ぺ", "bo": "ぼ", "ho": "ほ",
        "po": "ぽ", "ma": "ま", "mi": "み", "mya": "みゃ", "myu": "みゅ", "myo": "みょ",
        "mu": "む", "me": "め", "mo": "も", "ya": "や", "yu": "ゆ", "yo": "よ",
        "ra": "ら", "ri": "り", "rya": "りゃ", "ryu": "りゅ", "ryo": "りょ", "ru": "る",
        "re": "れ", "ro": "ろ", "wa": "わ", "wo": "を", "n": "ん"
    ]

    /// 26-bit row masks for `kInvalidBigrams[a][b]` where bit `(25 - b)` is 1 if letter `b` cannot follow letter `a`.
    static let invalidBigramMasks: [UInt32] = [
        0b00000000000100001000000000,
        0b00110111011111011111011101,
        0b11011110111111111111111111,
        0b01100110011111011111010101,
        0b00000000000100001000000000,
        0b01110011011111011111011101,
        0b01110101011111011111010101,
        0b01110110011111011111011101,
        0b00000000000100001000000000,
        0b01110111001111011111011111,
        0b01110111010111011111010101,
        0b11111111111111111111111111,
        0b01110111011101011111011101,
        0b00000000000100001000000000,
        0b00000000000100001000000000,
        0b01110111011111001111011101,
        0b11111111111111111111111111,
        0b01110111011111011011011101,
        0b01110110011111011101011111,
        0b01110110111111011100110111,
        0b00000000000100001000000000,
        0b01110111011111011111001101,
        0b01110111011111011111010111,
        0b01110111011111011111011111,
        0b01110111111111011111011111,
        0b01110111111111011111010110
    ]

    @inline(__always)
    static func isInvalidBigram(leftIndex: Int, rightIndex: Int) -> Bool {
        let mask = invalidBigramMasks[leftIndex]
        let shift = UInt32(25 - rightIndex)
        return ((mask >> shift) & 1) == 1
    }
}

/// Converts strict G2P model romaji output into Hiragana.
enum RomajiToKana {
    static let map: [[UInt8]: String] = {
        var built: [[UInt8]: String] = [:]
        for (romaji, kana) in ForeignToKanaTables.romajiToHiragana {
            built[Array(romaji.utf8)] = kana
        }
        return built
    }()

    static let maxKeyLength: Int = map.keys.map(\.count).max() ?? 0

    static let keyPrefixes: Set<[UInt8]> = {
        var prefixes = Set<[UInt8]>()
        for key in map.keys {
            for length in 1...key.count {
                prefixes.insert(Array(key.prefix(length)))
            }
        }
        return prefixes
    }()

    private static let geminatableConsonantMask: UInt32 = {
        var mask: UInt32 = 0
        for byte in "bcdfghjkmprstvwz".utf8 {
            mask |= (UInt32(1) << UInt32(byte - 0x61))
        }
        return mask
    }()

    static func longestPrefixMatch(_ input: ArraySlice<UInt8>) -> (value: String, length: Int)? {
        var length = min(maxKeyLength, input.count)
        while 0 < length {
            if let kana = map[Array(input.prefix(length))] {
                return (kana, length)
            }
            length -= 1
        }
        return nil
    }

    @inline(__always)
    static func isKeyPrefix(_ slice: ArraySlice<UInt8>) -> Bool {
        slice.isEmpty != true && slice.count <= maxKeyLength && keyPrefixes.contains(Array(slice))
    }

    @inline(__always)
    static func isVowel(_ byte: UInt8) -> Bool {
        byte == 0x61 || byte == 0x69 || byte == 0x75 || byte == 0x65 || byte == 0x6F
    }

    @inline(__always)
    static func isGeminatable(_ byte: UInt8) -> Bool {
        if byte < 0x61 || 0x7A < byte {
            return false
        }
        return ((geminatableConsonantMask >> UInt32(byte - 0x61)) & 1) == 1
    }

    static func convert(_ input: ArraySlice<UInt8>) -> String? {
        var romaji = input
        var output = ""
        let endsWithSmallTsu = romaji.last == UInt8(ascii: "'")
        if endsWithSmallTsu {
            romaji = romaji.dropLast()
        }
        while romaji.isEmpty != true {
            if romaji.first == UInt8(ascii: ".") {
                romaji = romaji.dropFirst()
                continue
            }
            var geminatePrefix = ""
            if 2 <= romaji.count
                && romaji[romaji.startIndex + 0] == romaji[romaji.startIndex + 1]
                && isGeminatable(romaji[romaji.startIndex + 0]) {
                romaji = romaji.dropFirst()
                geminatePrefix = "っ"
            }
            guard let match = longestPrefixMatch(romaji) else {
                return nil
            }
            output += geminatePrefix + match.value
            romaji = romaji.dropFirst(match.length)
        }
        if endsWithSmallTsu {
            output += "っ"
        }
        return output
    }

    @inline(__always)
    static func canConvert(_ input: ArraySlice<UInt8>) -> Bool {
        convert(input) != nil
    }
}

/// Converts human-typed Latin romaji tokens into Hiragana pronunciations.
struct RomajiToHiraganaPron {
    private enum Group: Int {
        case vowel = 0
        case k
        case g
        case s
        case z
        case t
        case d
        case n
        case h
        case b
        case p
        case m
        case r
    }

    private struct GroupVowel {
        var group: Group
        var vowel: Int

        static func none() -> GroupVowel {
            GroupVowel(group: .vowel, vowel: 1)
        }

        static func of(_ group: Group, vowel: Int) -> GroupVowel {
            GroupVowel(group: group, vowel: vowel)
        }

        @inline(__always)
        func hasValue() -> Bool {
            group != .vowel
        }
    }

    private struct ConsonantProps {
        var geminatable: Bool
        var allowsOhElongation: Bool
        var directVowel: GroupVowel
        var usesSmallVowel: Bool
        var usesYoonSmall: Bool
        var yGlide: GroupVowel
        var yUsesYoon: Bool
        var hDigraph: GroupVowel
        var wGlide: GroupVowel

        static func empty() -> ConsonantProps {
            ConsonantProps(
                geminatable: false,
                allowsOhElongation: false,
                directVowel: GroupVowel.none(),
                usesSmallVowel: false,
                usesYoonSmall: false,
                yGlide: GroupVowel.none(),
                yUsesYoon: true,
                hDigraph: GroupVowel.none(),
                wGlide: GroupVowel.none()
            )
        }
    }

    private static let moras: [[String]] = [
        ["あ", "い", "う", "え", "お"],
        ["か", "き", "く", "け", "こ"],
        ["が", "ぎ", "ぐ", "げ", "ご"],
        ["さ", "し", "す", "せ", "そ"],
        ["ざ", "じ", "ず", "ぜ", "ぞ"],
        ["た", "ち", "つ", "て", "と"],
        ["だ", "ぢ", "づ", "で", "ど"],
        ["な", "に", "ぬ", "ね", "の"],
        ["は", "ひ", "ふ", "へ", "ほ"],
        ["ば", "び", "ぶ", "べ", "ぼ"],
        ["ぱ", "ぴ", "ぷ", "ぺ", "ぽ"],
        ["ま", "み", "む", "め", "も"],
        ["ら", "り", "る", "れ", "ろ"]
    ]

    private static let smallKana: [String] = ["ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ゃ", "ゅ", "ょ"]
    private static let vowelA = 0
    private static let vowelI = 1
    private static let vowelU = 2
    private static let vowelE = 3
    private static let vowelO = 4

    @inline(__always)
    private static func toSmallYoonIndex(_ vowel: Int) -> Int {
        switch vowel {
        case vowelA:
            return 5
        case vowelU:
            return 6
        case vowelO:
            return 7
        default:
            return vowel
        }
    }

    private static let consonantTable: [ConsonantProps] = {
        var table = Array(repeating: ConsonantProps.empty(), count: 26)
        func configure(_ asciiLetter: UInt8, _ update: (inout ConsonantProps) -> Void) {
            update(&table[Int(asciiLetter - 0x61)])
        }

        configure(UInt8(ascii: "b")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.b, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.b, vowel: vowelI)
        }
        configure(UInt8(ascii: "c")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.k, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.t, vowel: vowelI)
            $0.hDigraph = GroupVowel.of(.t, vowel: vowelI)
        }
        configure(UInt8(ascii: "d")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.d, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.d, vowel: vowelI)
            $0.hDigraph = GroupVowel.of(.d, vowel: vowelE)
            $0.wGlide = GroupVowel.of(.d, vowel: vowelO)
        }
        configure(UInt8(ascii: "f")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.h, vowel: vowelU)
            $0.usesSmallVowel = true
            $0.yGlide = GroupVowel.of(.h, vowel: vowelU)
        }
        configure(UInt8(ascii: "g")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.g, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.g, vowel: vowelI)
            $0.wGlide = GroupVowel.of(.g, vowel: vowelU)
        }
        configure(UInt8(ascii: "h")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.h, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.h, vowel: vowelI)
        }
        configure(UInt8(ascii: "j")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.z, vowel: vowelI)
            $0.usesSmallVowel = true
            $0.usesYoonSmall = true
            $0.yGlide = GroupVowel.of(.z, vowel: vowelI)
        }
        configure(UInt8(ascii: "k")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.k, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.k, vowel: vowelI)
            $0.wGlide = GroupVowel.of(.k, vowel: vowelU)
        }
        configure(UInt8(ascii: "l")) {
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.r, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.r, vowel: vowelI)
        }
        configure(UInt8(ascii: "m")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.m, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.m, vowel: vowelI)
        }
        configure(UInt8(ascii: "n")) {
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.n, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.n, vowel: vowelI)
        }
        configure(UInt8(ascii: "p")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.p, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.p, vowel: vowelI)
        }
        configure(UInt8(ascii: "q")) {
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.k, vowel: vowelU)
            $0.usesSmallVowel = true
            $0.yGlide = GroupVowel.of(.k, vowel: vowelU)
            $0.wGlide = GroupVowel.of(.k, vowel: vowelU)
        }
        configure(UInt8(ascii: "r")) {
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.r, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.r, vowel: vowelI)
        }
        configure(UInt8(ascii: "s")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.s, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.s, vowel: vowelI)
            $0.hDigraph = GroupVowel.of(.s, vowel: vowelI)
            $0.wGlide = GroupVowel.of(.s, vowel: vowelU)
        }
        configure(UInt8(ascii: "t")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.t, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.t, vowel: vowelI)
            $0.hDigraph = GroupVowel.of(.t, vowel: vowelE)
            $0.wGlide = GroupVowel.of(.t, vowel: vowelO)
        }
        configure(UInt8(ascii: "v")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
        }
        configure(UInt8(ascii: "w")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
        }
        configure(UInt8(ascii: "z")) {
            $0.geminatable = true
            $0.allowsOhElongation = true
            $0.directVowel = GroupVowel.of(.z, vowel: vowelI)
            $0.yGlide = GroupVowel.of(.z, vowel: vowelI)
        }
        return table
    }()

    @inline(__always)
    private static func props(for byte: UInt8) -> ConsonantProps {
        if byte < 0x61 || 0x7A < byte {
            return ConsonantProps.empty()
        }
        return consonantTable[Int(byte - 0x61)]
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        if 0x41 <= byte && byte <= 0x5A {
            return byte + 0x20
        }
        return byte
    }

    private struct RemainingInput {
        let input: [UInt8]
        var position: Int

        @inline(__always)
        func peek(offset: Int) -> UInt8 {
            let target = position + offset
            if target < input.count {
                return RomajiToHiraganaPron.asciiLower(input[target])
            }
            return 0
        }

        @inline(__always)
        func isAtStart() -> Bool {
            position == 0
        }

        @inline(__always)
        func isEmpty() -> Bool {
            input.count <= position
        }

        mutating func consume() -> UInt8 {
            let current = peek(offset: 0)
            if isEmpty() != true {
                position += 1
            }
            return current
        }

        mutating func skipOne() {
            position += 1
        }
    }

    private var rest: RemainingInput
    private var output: String
    private var geminateNext: Bool

    private init(_ input: String) {
        self.rest = RemainingInput(
            input: Array(input.utf8),
            position: 0
        )
        self.output = ""
        self.geminateNext = false
    }

    static func convert(_ input: String) -> String? {
        var converter = RomajiToHiraganaPron(input)
        while converter.step() {
        }
        if converter.rest.isEmpty() != true || converter.geminateNext {
            return nil
        }
        return converter.output
    }

    private func parseVowel(_ inputState: RemainingInput) -> (vowel: Int, elongated: Bool, rest: RemainingInput)? {
        var cursor = inputState
        let startedAtZero = cursor.isAtStart()
        let byte = cursor.consume()

        func shouldElongateSameVowel() -> Bool {
            if cursor.peek(offset: 0) != byte {
                return false
            }
            return startedAtZero || cursor.peek(offset: 1) == 0
        }

        func makeVowelResult(_ vowel: Int, elongated: Bool) -> (Int, Bool, RemainingInput) {
            if elongated {
                cursor.skipOne()
            }
            return (vowel, elongated, cursor)
        }

        switch byte {
        case 0x61:
            return makeVowelResult(Self.vowelA, elongated: shouldElongateSameVowel())
        case 0x69:
            return makeVowelResult(Self.vowelI, elongated: shouldElongateSameVowel())
        case 0x75:
            return makeVowelResult(Self.vowelU, elongated: shouldElongateSameVowel())
        case 0x65:
            return makeVowelResult(Self.vowelE, elongated: shouldElongateSameVowel())
        case 0x6F:
            let ohElongated = cursor.peek(offset: 0) == 0x68
                && (cursor.peek(offset: 1) == 0 || Self.props(for: cursor.peek(offset: 1)).allowsOhElongation)
            return makeVowelResult(Self.vowelO, elongated: shouldElongateSameVowel() || ohElongated)
        case 0xC3:
            switch cursor.peek(offset: 0) {
            case 0x82, 0xA2:
                return makeVowelResult(Self.vowelA, elongated: true)
            case 0x8E, 0xAE:
                return makeVowelResult(Self.vowelI, elongated: true)
            case 0x9B, 0xBB:
                return makeVowelResult(Self.vowelU, elongated: true)
            case 0x8A, 0xAA:
                return makeVowelResult(Self.vowelE, elongated: true)
            case 0x94, 0xB4:
                return makeVowelResult(Self.vowelO, elongated: true)
            default:
                return nil
            }
        case 0xC4:
            switch cursor.peek(offset: 0) {
            case 0x80, 0x81:
                return makeVowelResult(Self.vowelA, elongated: true)
            case 0x92, 0x93:
                return makeVowelResult(Self.vowelE, elongated: true)
            case 0xAA, 0xAB:
                return makeVowelResult(Self.vowelI, elongated: true)
            default:
                return nil
            }
        case 0xC5:
            switch cursor.peek(offset: 0) {
            case 0x8C, 0x8D:
                return makeVowelResult(Self.vowelO, elongated: true)
            case 0xAA, 0xAB:
                return makeVowelResult(Self.vowelU, elongated: true)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private mutating func consumeVowel(_ inputState: RemainingInput) -> (vowel: Int, elongated: Bool)? {
        guard let parsed = parseVowel(inputState) else {
            return nil
        }
        rest = parsed.rest
        return (parsed.vowel, parsed.elongated)
    }

    private mutating func consumeVowelAfter(_ expectedByte: UInt8, from inputState: RemainingInput) -> (vowel: Int, elongated: Bool)? {
        var cursor = inputState
        if cursor.consume() != expectedByte {
            return nil
        }
        return consumeVowel(cursor)
    }

    private mutating func emitPlain(_ kana: String) {
        output += kana
    }

    private mutating func emitMaybeElongated(_ kana: String, elongated: Bool) {
        output += kana
        if elongated {
            output += "ー"
        }
    }

    private mutating func emitGeminatable(_ kana: String) {
        if geminateNext {
            output += "っ"
            geminateNext = false
        }
        output += kana
    }

    private mutating func emitSingleMora(group: Group, vowel: Int, elongated: Bool) {
        emitGeminatable(Self.moras[group.rawValue][vowel])
        if elongated {
            output += "ー"
        }
    }

    private mutating func emitDigraphMora(group: Group, vowel: Int, smallIndex: Int, elongated: Bool) {
        emitSingleMora(group: group, vowel: vowel, elongated: false)
        emitMaybeElongated(Self.smallKana[smallIndex], elongated: elongated)
    }

    private mutating func step() -> Bool {
        var cursor = rest
        if cursor.peek(offset: 0) == cursor.peek(offset: 1) && cursor.peek(offset: 0) == cursor.peek(offset: 2) {
            return false
        }
        if let vowelInfo = consumeVowel(cursor) {
            emitMaybeElongated(Self.moras[0][vowelInfo.vowel], elongated: vowelInfo.elongated)
            return true
        }

        let headByte = cursor.consume()
        let consonant = Self.props(for: headByte)
        if consonant.geminatable && cursor.peek(offset: 0) == headByte {
            geminateNext = true
            rest = cursor
            return true
        }
        if consonant.directVowel.hasValue(), let vowelInfo = consumeVowel(cursor) {
            if consonant.usesSmallVowel != true || vowelInfo.vowel == consonant.directVowel.vowel {
                emitSingleMora(
                    group: consonant.directVowel.group,
                    vowel: vowelInfo.vowel,
                    elongated: vowelInfo.elongated
                )
                return true
            }
            let smallIdx = if consonant.usesYoonSmall {
                Self.toSmallYoonIndex(vowelInfo.vowel)
            } else {
                vowelInfo.vowel
            }
            emitDigraphMora(
                group: consonant.directVowel.group,
                vowel: consonant.directVowel.vowel,
                smallIndex: smallIdx,
                elongated: vowelInfo.elongated
            )
            return true
        }
        if consonant.yGlide.hasValue(), let vowelInfo = consumeVowelAfter(0x79, from: cursor) {
            let smallIdx = if consonant.yUsesYoon {
                Self.toSmallYoonIndex(vowelInfo.vowel)
            } else {
                vowelInfo.vowel
            }
            emitDigraphMora(
                group: consonant.yGlide.group,
                vowel: consonant.yGlide.vowel,
                smallIndex: smallIdx,
                elongated: vowelInfo.elongated
            )
            return true
        }
        if consonant.hDigraph.hasValue(), let vowelInfo = consumeVowelAfter(0x68, from: cursor) {
            if vowelInfo.vowel == consonant.hDigraph.vowel {
                emitSingleMora(
                    group: consonant.hDigraph.group,
                    vowel: consonant.hDigraph.vowel,
                    elongated: vowelInfo.elongated
                )
                return true
            }
            emitDigraphMora(
                group: consonant.hDigraph.group,
                vowel: consonant.hDigraph.vowel,
                smallIndex: Self.toSmallYoonIndex(vowelInfo.vowel),
                elongated: vowelInfo.elongated
            )
            return true
        }
        if consonant.wGlide.hasValue(), let vowelInfo = consumeVowelAfter(0x77, from: cursor) {
            emitDigraphMora(
                group: consonant.wGlide.group,
                vowel: consonant.wGlide.vowel,
                smallIndex: vowelInfo.vowel,
                elongated: vowelInfo.elongated
            )
            return true
        }

        switch headByte {
        case 0x6E:
            emitPlain("ん")
            rest = cursor
            return true
        case 0x74:
            guard let vowelInfo = consumeVowelAfter(0x73, from: cursor) else {
                return false
            }
            if vowelInfo.vowel == Self.vowelU {
                emitSingleMora(group: .t, vowel: Self.vowelU, elongated: vowelInfo.elongated)
                return true
            }
            emitDigraphMora(
                group: .t,
                vowel: Self.vowelU,
                smallIndex: vowelInfo.vowel,
                elongated: vowelInfo.elongated
            )
            return true
        case 0x79:
            guard let parsed = parseVowel(cursor) else {
                return false
            }
            switch parsed.vowel {
            case Self.vowelA:
                emitMaybeElongated("や", elongated: parsed.elongated)
            case Self.vowelU:
                emitMaybeElongated("ゆ", elongated: parsed.elongated)
            case Self.vowelO:
                emitMaybeElongated("よ", elongated: parsed.elongated)
            case Self.vowelE:
                emitMaybeElongated("いぇ", elongated: parsed.elongated)
            default:
                return false
            }
            rest = parsed.rest
            return true
        case 0x76:
            if let vowelInfo = consumeVowel(cursor) {
                emitGeminatable("ゔ")
                if vowelInfo.vowel != Self.vowelU {
                    emitPlain(Self.smallKana[vowelInfo.vowel])
                }
                if vowelInfo.elongated {
                    output += "ー"
                }
                return true
            }
            guard let vowelInfo = consumeVowelAfter(0x79, from: cursor) else {
                return false
            }
            emitGeminatable("ゔ")
            emitMaybeElongated(
                Self.smallKana[Self.toSmallYoonIndex(vowelInfo.vowel)],
                elongated: vowelInfo.elongated
            )
            return true
        case 0x77:
            guard let vowelInfo = consumeVowel(cursor) else {
                return false
            }
            let wSyllables = ["わ", "うぃ", "う", "うぇ", "を"]
            emitMaybeElongated(wSyllables[vowelInfo.vowel], elongated: vowelInfo.elongated)
            return true
        default:
            return false
        }
    }
}
