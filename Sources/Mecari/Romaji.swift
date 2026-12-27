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

/// Converts strict G2P model romaji output into Hiragana using a flat open-addressed packed `UInt32` table.
enum RomajiToKana {
    struct PackedEntry: Sendable {
        var packedKey: UInt32
        var kanaUTF8: UInt64
        var kanaByteCount: UInt8
        var isExactKey: Bool
        var isValidPrefix: Bool

        static func empty() -> PackedEntry {
            PackedEntry(
                packedKey: 0,
                kanaUTF8: 0,
                kanaByteCount: 0,
                isExactKey: false,
                isValidPrefix: false
            )
        }
    }

    static let maxKeyLength: Int = 3
    private static let tableSize: Int = 1024
    private static let tableMask: Int = 1023

    @inline(__always)
    private static func hashSlot(_ packed: UInt32) -> Int {
        Int((packed &* 0x9E37_79B1) >> 22)
    }

    @inline(__always)
    private static func packBytes(_ bytes: [UInt8], length: Int) -> UInt32 {
        switch length {
        case 1:
            return UInt32(bytes[0])
        case 2:
            return UInt32(bytes[0]) | (UInt32(bytes[1]) << 8)
        case 3:
            return UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16)
        default:
            return 0
        }
    }

    private static let packedTable: [PackedEntry] = {
        var table = Array(
            repeating: PackedEntry.empty(),
            count: tableSize
        )

        func findOrAllocateSlot(_ packed: UInt32) -> Int {
            var slot = hashSlot(packed)
            while true {
                let current = table[slot].packedKey
                if current == 0 || current == packed {
                    return slot
                }
                slot = (slot + 1) & tableMask
            }
        }

        for (romaji, kana) in ForeignToKanaTables.romajiToHiragana {
            let keyBytes = Array(romaji.utf8)
            let kanaBytes = Array(kana.utf8)
            for prefixLen in 1...keyBytes.count {
                let prefixPacked = packBytes(
                    keyBytes,
                    length: prefixLen
                )
                let slot = findOrAllocateSlot(prefixPacked)
                table[slot].packedKey = prefixPacked
                table[slot].isValidPrefix = true
            }
            let fullPacked = packBytes(
                keyBytes,
                length: keyBytes.count
            )
            var packedKana: UInt64 = 0
            for index in 0..<kanaBytes.count {
                packedKana |= (UInt64(kanaBytes[index]) << UInt64(index << 3))
            }
            let fullSlot = findOrAllocateSlot(fullPacked)
            table[fullSlot].packedKey = fullPacked
            table[fullSlot].kanaUTF8 = packedKana
            table[fullSlot].kanaByteCount = UInt8(kanaBytes.count)
            table[fullSlot].isExactKey = true
            table[fullSlot].isValidPrefix = true
        }
        return table
    }()

    private static let geminatableConsonantMask: UInt32 = {
        var mask: UInt32 = 0
        for byte in "bcdfghjkmprstvwz".utf8 {
            mask |= (UInt32(1) << UInt32(byte - 0x61))
        }
        return mask
    }()

    @inline(__always)
    static func lookupExactPacked(_ packed: UInt32) -> PackedEntry? {
        if packed == 0 {
            return nil
        }
        var slot = hashSlot(packed)
        while true {
            let entry = packedTable[slot]
            if entry.packedKey == 0 {
                return nil
            }
            if entry.packedKey == packed {
                if entry.isExactKey {
                    return entry
                }
                return nil
            }
            slot = (slot + 1) & tableMask
        }
    }

    @inline(__always)
    static func isKeyPrefixPacked(_ packed: UInt32) -> Bool {
        if packed == 0 {
            return false
        }
        var slot = hashSlot(packed)
        while true {
            let entry = packedTable[slot]
            if entry.packedKey == 0 {
                return false
            }
            if entry.packedKey == packed {
                return entry.isValidPrefix
            }
            slot = (slot + 1) & tableMask
        }
    }

    @inline(__always)
    static func isKeyPrefixUTF8(_ base: UnsafePointer<UInt8>, count: Int) -> Bool {
        switch count {
        case 1:
            return isKeyPrefixPacked(UInt32(base[0]))
        case 2:
            return isKeyPrefixPacked(UInt32(base[0]) | (UInt32(base[1]) << 8))
        case 3:
            return isKeyPrefixPacked(UInt32(base[0]) | (UInt32(base[1]) << 8) | (UInt32(base[2]) << 16))
        default:
            return false
        }
    }

    @inline(__always)
    static func isKeyPrefix(_ slice: ArraySlice<UInt8>) -> Bool {
        let start = slice.startIndex
        switch slice.count {
        case 1:
            return isKeyPrefixPacked(UInt32(slice[start]))
        case 2:
            return isKeyPrefixPacked(UInt32(slice[start]) | (UInt32(slice[start + 1]) << 8))
        case 3:
            return isKeyPrefixPacked(
                UInt32(slice[start])
                    | (UInt32(slice[start + 1]) << 8)
                    | (UInt32(slice[start + 2]) << 16)
            )
        default:
            return false
        }
    }

    static func longestPrefixMatch(_ input: ArraySlice<UInt8>) -> (value: String, length: Int)? {
        let start = input.startIndex
        var length = min(maxKeyLength, input.count)
        while 0 < length {
            let packed: UInt32 = switch length {
            case 3:
                UInt32(input[start])
                    | (UInt32(input[start + 1]) << 8)
                    | (UInt32(input[start + 2]) << 16)
            case 2:
                UInt32(input[start]) | (UInt32(input[start + 1]) << 8)
            default:
                UInt32(input[start])
            }
            if let entry = lookupExactPacked(packed) {
                var rawLE = entry.kanaUTF8.littleEndian
                let kana = withUnsafeBytes(of: &rawLE) { rawBuffer in
                    String(
                        decoding: UnsafeRawBufferPointer(rebasing: rawBuffer[0..<Int(entry.kanaByteCount)]),
                        as: UTF8.self
                    )
                }
                return (kana, length)
            }
            length -= 1
        }
        return nil
    }

    @inline(__always)
    private static func matchExactAt(
        _ base: UnsafePointer<UInt8>,
        at offset: Int,
        end: Int
    ) -> (kanaUTF8: UInt64, kanaByteCount: Int, consumed: Int)? {
        let remaining = end - offset
        let b0 = UInt32(base[offset])
        if 3 <= remaining {
            let p3 = b0 | (UInt32(base[offset + 1]) << 8) | (UInt32(base[offset + 2]) << 16)
            if let entry = lookupExactPacked(p3) {
                return (entry.kanaUTF8, Int(entry.kanaByteCount), 3)
            }
        }
        if 2 <= remaining {
            let p2 = b0 | (UInt32(base[offset + 1]) << 8)
            if let entry = lookupExactPacked(p2) {
                return (entry.kanaUTF8, Int(entry.kanaByteCount), 2)
            }
        }
        if let entry = lookupExactPacked(b0) {
            return (entry.kanaUTF8, Int(entry.kanaByteCount), 1)
        }
        return nil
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

    static func canConvertUTF8(_ base: UnsafePointer<UInt8>, count: Int) -> Bool {
        let end = if 0 < count && base[count - 1] == 0x27 { count - 1 } else { count }
        var cursor = 0
        while cursor < end {
            let head = base[cursor]
            if head == 0x2E {
                cursor += 1
                continue
            }
            if (cursor + 2) <= end && head == base[cursor + 1] && isGeminatable(head) {
                cursor += 1
            }
            guard let match = matchExactAt(
                base,
                at: cursor,
                end: end
            ) else {
                return false
            }
            cursor += match.consumed
        }
        return true
    }

    static func convertUTF8(_ base: UnsafePointer<UInt8>, count: Int) -> String? {
        if count <= 0 {
            return ""
        }
        let endsWithSmallTsu = base[count - 1] == 0x27
        let end = if endsWithSmallTsu { count - 1 } else { count }
        let tempCapacity = max(256, (count * 3) + 16)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: tempCapacity) { tempBuffer in
            guard let outBase = tempBuffer.baseAddress else {
                return nil
            }
            var outCount = 0
            var cursor = 0
            while cursor < end {
                let head = base[cursor]
                if head == 0x2E {
                    cursor += 1
                    continue
                }
                if (cursor + 2) <= end && head == base[cursor + 1] && isGeminatable(head) {
                    cursor += 1
                    outBase[outCount + 0] = 0xE3
                    outBase[outCount + 1] = 0x81
                    outBase[outCount + 2] = 0xA3
                    outCount += 3
                }
                guard let match = matchExactAt(
                    base,
                    at: cursor,
                    end: end
                ) else {
                    return nil
                }
                let kBits = match.kanaUTF8
                outBase[outCount + 0] = UInt8(truncatingIfNeeded: kBits)
                outBase[outCount + 1] = UInt8(truncatingIfNeeded: kBits >> 8)
                outBase[outCount + 2] = UInt8(truncatingIfNeeded: kBits >> 16)
                if match.kanaByteCount == 6 {
                    outBase[outCount + 3] = UInt8(truncatingIfNeeded: kBits >> 24)
                    outBase[outCount + 4] = UInt8(truncatingIfNeeded: kBits >> 32)
                    outBase[outCount + 5] = UInt8(truncatingIfNeeded: kBits >> 40)
                }
                outCount += match.kanaByteCount
                cursor += match.consumed
            }
            if endsWithSmallTsu {
                outBase[outCount + 0] = 0xE3
                outBase[outCount + 1] = 0x81
                outBase[outCount + 2] = 0xA3
                outCount += 3
            }
            let validSlice = UnsafeBufferPointer(
                start: UnsafePointer(outBase),
                count: outCount
            )
            return String(
                decoding: validSlice,
                as: UTF8.self
            )
        }
    }

    static func convert(_ input: ArraySlice<UInt8>) -> String? {
        if input.isEmpty {
            return ""
        }
        return input.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return ""
            }
            return convertUTF8(
                base,
                count: buffer.count
            )
        }
    }

    @inline(__always)
    static func canConvert(_ input: ArraySlice<UInt8>) -> Bool {
        if input.isEmpty {
            return true
        }
        return input.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return true
            }
            return canConvertUTF8(
                base,
                count: buffer.count
            )
        }
    }
}

/// Converts human-typed Latin romaji tokens into Hiragana pronunciations without intermediate heap allocations.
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
            GroupVowel(
                group: .vowel,
                vowel: 1
            )
        }

        static func of(_ group: Group, vowel: Int) -> GroupVowel {
            GroupVowel(
                group: group,
                vowel: vowel
            )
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

    private struct VowelMatch {
        let vowel: Int
        let isElongated: Bool
        let rest: RemainingInput
    }

    private struct ConsumedVowel {
        let vowel: Int
        let isElongated: Bool
    }

    @inline(__always)
    private static func packKana3(_ literal: StaticString) -> UInt32 {
        let ptr = literal.utf8Start
        return UInt32(ptr[0]) | (UInt32(ptr[1]) << 8) | (UInt32(ptr[2]) << 16)
    }

    private static let morasFlat: [UInt32] = [
        packKana3("あ"), packKana3("い"), packKana3("う"), packKana3("え"), packKana3("お"),
        packKana3("か"), packKana3("き"), packKana3("く"), packKana3("け"), packKana3("こ"),
        packKana3("が"), packKana3("ぎ"), packKana3("ぐ"), packKana3("げ"), packKana3("ご"),
        packKana3("さ"), packKana3("し"), packKana3("す"), packKana3("せ"), packKana3("そ"),
        packKana3("ざ"), packKana3("じ"), packKana3("ず"), packKana3("ぜ"), packKana3("ぞ"),
        packKana3("た"), packKana3("ち"), packKana3("つ"), packKana3("て"), packKana3("と"),
        packKana3("だ"), packKana3("ぢ"), packKana3("づ"), packKana3("で"), packKana3("ど"),
        packKana3("な"), packKana3("に"), packKana3("ぬ"), packKana3("ね"), packKana3("の"),
        packKana3("は"), packKana3("ひ"), packKana3("ふ"), packKana3("へ"), packKana3("ほ"),
        packKana3("ば"), packKana3("び"), packKana3("ぶ"), packKana3("べ"), packKana3("ぼ"),
        packKana3("ぱ"), packKana3("ぴ"), packKana3("ぷ"), packKana3("ぺ"), packKana3("ぽ"),
        packKana3("ま"), packKana3("み"), packKana3("む"), packKana3("め"), packKana3("も"),
        packKana3("ら"), packKana3("り"), packKana3("る"), packKana3("れ"), packKana3("ろ")
    ]

    private static let smallKana: [UInt32] = [
        packKana3("ぁ"), packKana3("ぃ"), packKana3("ぅ"), packKana3("ぇ"),
        packKana3("ぉ"), packKana3("ゃ"), packKana3("ゅ"), packKana3("ょ")
    ]

    private static let kanaChoonpu: UInt32 = packKana3("ー")
    private static let kanaSmallTsu: UInt32 = packKana3("っ")
    private static let kanaN: UInt32 = packKana3("ん")
    private static let kanaVu: UInt32 = packKana3("ゔ")
    private static let kanaYa: UInt32 = packKana3("や")
    private static let kanaYu: UInt32 = packKana3("ゆ")
    private static let kanaYo: UInt32 = packKana3("よ")
    private static let kanaI: UInt32 = packKana3("い")
    private static let kanaSmallE: UInt32 = packKana3("ぇ")
    private static let kanaWa: UInt32 = packKana3("わ")
    private static let kanaU: UInt32 = packKana3("う")
    private static let kanaSmallI: UInt32 = packKana3("ぃ")
    private static let kanaWo: UInt32 = packKana3("を")

    private static let vowelA = 0
    private static let vowelI = 1
    private static let vowelU = 2
    private static let vowelE = 3
    private static let vowelO = 4

    @inline(__always)
    private static func moraKana(group: Group, vowel: Int) -> UInt32 {
        morasFlat[(group.rawValue * 5) + vowel]
    }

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
        var table = Array(
            repeating: ConsonantProps.empty(),
            count: 26
        )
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
        let base: UnsafePointer<UInt8>
        let count: Int
        var position: Int

        @inline(__always)
        func peek(offset: Int) -> UInt8 {
            let target = position + offset
            if target < count {
                return RomajiToHiraganaPron.asciiLower(base[target])
            }
            return 0
        }

        @inline(__always)
        func isAtStart() -> Bool {
            position == 0
        }

        @inline(__always)
        func isEmpty() -> Bool {
            count <= position
        }

        @inline(__always)
        mutating func consume() -> UInt8 {
            let current = peek(offset: 0)
            if isEmpty() != true {
                position += 1
            }
            return current
        }

        @inline(__always)
        mutating func skipOne() {
            position += 1
        }
    }

    private var rest: RemainingInput
    private let outBase: UnsafeMutablePointer<UInt8>
    private var outCount: Int
    private var geminateNext: Bool

    private init(
        inBase: UnsafePointer<UInt8>,
        inCount: Int,
        outBase: UnsafeMutablePointer<UInt8>
    ) {
        self.rest = RemainingInput(
            base: inBase,
            count: inCount,
            position: 0
        )
        self.outBase = outBase
        self.outCount = 0
        self.geminateNext = false
    }

    static func convert(_ input: String) -> String? {
        if input.isEmpty {
            return ""
        }
        var copy = input
        return copy.withUTF8 { utf8Buffer in
            guard let inBase = utf8Buffer.baseAddress else {
                return ""
            }
            let inCount = utf8Buffer.count
            let tempCapacity = max(256, (inCount * 3) + 16)
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: tempCapacity) { tempBuffer in
                guard let outBase = tempBuffer.baseAddress else {
                    return nil
                }
                var converter = RomajiToHiraganaPron(
                    inBase: inBase,
                    inCount: inCount,
                    outBase: outBase
                )
                while converter.step() {
                }
                if converter.rest.isEmpty() != true || converter.geminateNext {
                    return nil
                }
                let validSlice = UnsafeBufferPointer(
                    start: UnsafePointer(outBase),
                    count: converter.outCount
                )
                return String(
                    decoding: validSlice,
                    as: UTF8.self
                )
            }
        }
    }

    @inline(__always)
    private static func makePlainVowel(_ vowel: Int, cursor: RemainingInput) -> VowelMatch {
        VowelMatch(
            vowel: vowel,
            isElongated: false,
            rest: cursor
        )
    }

    @inline(__always)
    private static func makeElongatedVowel(_ vowel: Int, skippingFrom cursor: RemainingInput) -> VowelMatch {
        var next = cursor
        next.skipOne()
        return VowelMatch(
            vowel: vowel,
            isElongated: true,
            rest: next
        )
    }

    private func parseVowel(_ inputState: RemainingInput) -> VowelMatch? {
        var cursor = inputState
        let startedAtZero = cursor.isAtStart()
        let byte = cursor.consume()

        func shouldElongateSameVowel() -> Bool {
            if cursor.peek(offset: 0) != byte {
                return false
            }
            return startedAtZero || cursor.peek(offset: 1) == 0
        }

        func buildASCIIVowel(_ vowel: Int) -> VowelMatch {
            if shouldElongateSameVowel() {
                return Self.makeElongatedVowel(
                    vowel,
                    skippingFrom: cursor
                )
            }
            return Self.makePlainVowel(
                vowel,
                cursor: cursor
            )
        }

        switch byte {
        case 0x61:
            return buildASCIIVowel(Self.vowelA)
        case 0x69:
            return buildASCIIVowel(Self.vowelI)
        case 0x75:
            return buildASCIIVowel(Self.vowelU)
        case 0x65:
            return buildASCIIVowel(Self.vowelE)
        case 0x6F:
            let ohElongated = cursor.peek(offset: 0) == 0x68
                && (cursor.peek(offset: 1) == 0 || Self.props(for: cursor.peek(offset: 1)).allowsOhElongation)
            if shouldElongateSameVowel() || ohElongated {
                return Self.makeElongatedVowel(
                    Self.vowelO,
                    skippingFrom: cursor
                )
            }
            return Self.makePlainVowel(
                Self.vowelO,
                cursor: cursor
            )
        case 0xC3:
            switch cursor.peek(offset: 0) {
            case 0x82, 0xA2:
                return Self.makeElongatedVowel(Self.vowelA, skippingFrom: cursor)
            case 0x8E, 0xAE:
                return Self.makeElongatedVowel(Self.vowelI, skippingFrom: cursor)
            case 0x9B, 0xBB:
                return Self.makeElongatedVowel(Self.vowelU, skippingFrom: cursor)
            case 0x8A, 0xAA:
                return Self.makeElongatedVowel(Self.vowelE, skippingFrom: cursor)
            case 0x94, 0xB4:
                return Self.makeElongatedVowel(Self.vowelO, skippingFrom: cursor)
            default:
                return nil
            }
        case 0xC4:
            switch cursor.peek(offset: 0) {
            case 0x80, 0x81:
                return Self.makeElongatedVowel(Self.vowelA, skippingFrom: cursor)
            case 0x92, 0x93:
                return Self.makeElongatedVowel(Self.vowelE, skippingFrom: cursor)
            case 0xAA, 0xAB:
                return Self.makeElongatedVowel(Self.vowelI, skippingFrom: cursor)
            default:
                return nil
            }
        case 0xC5:
            switch cursor.peek(offset: 0) {
            case 0x8C, 0x8D:
                return Self.makeElongatedVowel(Self.vowelO, skippingFrom: cursor)
            case 0xAA, 0xAB:
                return Self.makeElongatedVowel(Self.vowelU, skippingFrom: cursor)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    @inline(__always)
    private mutating func consumeVowel(_ inputState: RemainingInput) -> ConsumedVowel? {
        guard let parsed = parseVowel(inputState) else {
            return nil
        }
        rest = parsed.rest
        return ConsumedVowel(
            vowel: parsed.vowel,
            isElongated: parsed.isElongated
        )
    }

    @inline(__always)
    private mutating func consumeVowelAfter(_ expectedByte: UInt8, from inputState: RemainingInput) -> ConsumedVowel? {
        var cursor = inputState
        if cursor.consume() != expectedByte {
            return nil
        }
        return consumeVowel(cursor)
    }

    @inline(__always)
    private mutating func emitKana3(_ packedKana: UInt32) {
        outBase[outCount + 0] = UInt8(truncatingIfNeeded: packedKana)
        outBase[outCount + 1] = UInt8(truncatingIfNeeded: packedKana >> 8)
        outBase[outCount + 2] = UInt8(truncatingIfNeeded: packedKana >> 16)
        outCount += 3
    }

    @inline(__always)
    private mutating func emitGeminatableKana3(_ packedKana: UInt32) {
        if geminateNext {
            emitKana3(Self.kanaSmallTsu)
            geminateNext = false
        }
        emitKana3(packedKana)
    }

    @inline(__always)
    private mutating func emitSingleMora(group: Group, vowelInfo: ConsumedVowel) {
        emitGeminatableKana3(
            Self.moraKana(
                group: group,
                vowel: vowelInfo.vowel
            )
        )
        if vowelInfo.isElongated {
            emitKana3(Self.kanaChoonpu)
        }
    }

    @inline(__always)
    private mutating func emitDigraphMora(
        group: Group,
        baseVowel: Int,
        smallIndex: Int,
        vowelInfo: ConsumedVowel
    ) {
        emitGeminatableKana3(
            Self.moraKana(
                group: group,
                vowel: baseVowel
            )
        )
        emitKana3(Self.smallKana[smallIndex])
        if vowelInfo.isElongated {
            emitKana3(Self.kanaChoonpu)
        }
    }

    private mutating func step() -> Bool {
        var cursor = rest
        if cursor.peek(offset: 0) == cursor.peek(offset: 1) && cursor.peek(offset: 0) == cursor.peek(offset: 2) {
            return false
        }
        if let vowelInfo = consumeVowel(cursor) {
            emitKana3(
                Self.moraKana(
                    group: .vowel,
                    vowel: vowelInfo.vowel
                )
            )
            if vowelInfo.isElongated {
                emitKana3(Self.kanaChoonpu)
            }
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
                    vowelInfo: vowelInfo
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
                baseVowel: consonant.directVowel.vowel,
                smallIndex: smallIdx,
                vowelInfo: vowelInfo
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
                baseVowel: consonant.yGlide.vowel,
                smallIndex: smallIdx,
                vowelInfo: vowelInfo
            )
            return true
        }
        if consonant.hDigraph.hasValue(), let vowelInfo = consumeVowelAfter(0x68, from: cursor) {
            if vowelInfo.vowel == consonant.hDigraph.vowel {
                emitSingleMora(
                    group: consonant.hDigraph.group,
                    vowelInfo: vowelInfo
                )
                return true
            }
            emitDigraphMora(
                group: consonant.hDigraph.group,
                baseVowel: consonant.hDigraph.vowel,
                smallIndex: Self.toSmallYoonIndex(vowelInfo.vowel),
                vowelInfo: vowelInfo
            )
            return true
        }
        if consonant.wGlide.hasValue(), let vowelInfo = consumeVowelAfter(0x77, from: cursor) {
            emitDigraphMora(
                group: consonant.wGlide.group,
                baseVowel: consonant.wGlide.vowel,
                smallIndex: vowelInfo.vowel,
                vowelInfo: vowelInfo
            )
            return true
        }

        switch headByte {
        case 0x6E:
            emitKana3(Self.kanaN)
            rest = cursor
            return true
        case 0x74:
            guard let vowelInfo = consumeVowelAfter(0x73, from: cursor) else {
                return false
            }
            if vowelInfo.vowel == Self.vowelU {
                emitSingleMora(
                    group: .t,
                    vowelInfo: vowelInfo
                )
                return true
            }
            emitDigraphMora(
                group: .t,
                baseVowel: Self.vowelU,
                smallIndex: vowelInfo.vowel,
                vowelInfo: vowelInfo
            )
            return true
        case 0x79:
            guard let parsed = parseVowel(cursor) else {
                return false
            }
            switch parsed.vowel {
            case Self.vowelA:
                emitKana3(Self.kanaYa)
            case Self.vowelU:
                emitKana3(Self.kanaYu)
            case Self.vowelO:
                emitKana3(Self.kanaYo)
            case Self.vowelE:
                emitKana3(Self.kanaI)
                emitKana3(Self.kanaSmallE)
            default:
                return false
            }
            if parsed.isElongated {
                emitKana3(Self.kanaChoonpu)
            }
            rest = parsed.rest
            return true
        case 0x76:
            if let vowelInfo = consumeVowel(cursor) {
                emitGeminatableKana3(Self.kanaVu)
                if vowelInfo.vowel != Self.vowelU {
                    emitKana3(Self.smallKana[vowelInfo.vowel])
                }
                if vowelInfo.isElongated {
                    emitKana3(Self.kanaChoonpu)
                }
                return true
            }
            guard let vowelInfo = consumeVowelAfter(0x79, from: cursor) else {
                return false
            }
            emitGeminatableKana3(Self.kanaVu)
            emitKana3(Self.smallKana[Self.toSmallYoonIndex(vowelInfo.vowel)])
            if vowelInfo.isElongated {
                emitKana3(Self.kanaChoonpu)
            }
            return true
        case 0x77:
            guard let vowelInfo = consumeVowel(cursor) else {
                return false
            }
            switch vowelInfo.vowel {
            case Self.vowelA:
                emitKana3(Self.kanaWa)
            case Self.vowelI:
                emitKana3(Self.kanaU)
                emitKana3(Self.kanaSmallI)
            case Self.vowelU:
                emitKana3(Self.kanaU)
            case Self.vowelE:
                emitKana3(Self.kanaU)
                emitKana3(Self.kanaSmallE)
            default:
                emitKana3(Self.kanaWo)
            }
            if vowelInfo.isElongated {
                emitKana3(Self.kanaChoonpu)
            }
            return true
        default:
            return false
        }
    }
}
