// Ported from google/mecari (Apache License 2.0).

/// Output pronunciation representation stored in `JapaneseLatticePopulatorData.output_type`.
public enum MecariOutputType: UInt8, Sendable, Equatable {
    /// Spoken pronunciation with vowel elongation (`東京` -> `とーきょー`, particle `は` -> `わ`).
    case pronunciation = 0
    /// Traditional furigana reading (`東京` -> `とうきょう`, particle `は` -> `は`).
    case reading = 1
    /// Braille-compatible Tenji reading (`東京` -> `とーきょー`, `平成` -> `へいせい`, particle `は` -> `わ`, `を` -> `を`).
    case tenji = 2
}

/// One sub-word pronunciation entry inside a lattice node.
struct PronPart: Equatable, Sendable {
    var pron: String
    var accents: [UInt8]
    var spelling: String

    init(pron: String, accents: [UInt8], spelling: String) {
        self.pron = pron
        self.accents = accents
        self.spelling = spelling
    }

    @inline(__always)
    static func plain(_ pron: String) -> PronPart {
        PronPart(
            pron: pron,
            accents: [],
            spelling: ""
        )
    }

    @inline(__always)
    static func withSpelling(_ pron: String, spelling: String) -> PronPart {
        PronPart(
            pron: pron,
            accents: [],
            spelling: spelling
        )
    }

    /// Returns deduplicated lexical accent positions `<= 31` in ascending order, matching `LexicalAccentTypes`.
    func sortedUniqueLexicalAccents() -> [UInt8] {
        if accents.isEmpty {
            return []
        }
        var mask: UInt32 = 0
        for accent in accents where accent <= 31 {
            mask |= (UInt32(1) << UInt32(accent))
        }
        var sorted: [UInt8] = []
        while mask != 0 {
            sorted.append(UInt8(mask.trailingZeroBitCount))
            mask &= (mask &- 1)
        }
        return sorted
    }
}

/// Sentinel pronunciations for unannotated and empty lattice spans.
enum SpecialPron {
    static let unknown = "*"
    static let empty = "∅"

    @inline(__always)
    static func isSpecial(_ pron: String) -> Bool {
        pron == empty || pron == unknown || pron.hasPrefix("sil")
    }
}

/// Pronunciation lexicon (`HamlexJapaneseLexiconDataFb`) backed by two MARISA tries and a `ShrunkArray` mapping.
struct Lexicon: Sendable {
    static let entrySeparator: UInt8 = 1
    static let partSeparator: UInt8 = 2
    static let spellingSeparator: UInt8 = 3
    static let maxPronCode: UInt8 = 94

    let spellings: MarisaTrie
    let pronLists: MarisaTrie
    let spellingToPronList: ShrunkArray

    init(table: FlatTable) throws {
        guard let entryListTable = table.table(0),
              let spellingTrieBytes = entryListTable.bytes(0),
              let pronDataTable = table.table(1),
              let pronTrieBytes = pronDataTable.bytes(0),
              let mappingTable = pronDataTable.table(1) else {
            throw MecariError.invalidModelFormat("lexicon sections missing")
        }
        self.spellings = try MarisaTrie(bytes: spellingTrieBytes)
        self.pronLists = try MarisaTrie(bytes: pronTrieBytes)
        self.spellingToPronList = try ShrunkArray(table: mappingTable)
    }

    @inline(__always)
    func prefixSearch(_ text: UnsafeRawBufferPointer) -> [(length: Int, id: Int)] {
        spellings.commonPrefixSearch(text)
    }

    @inline(__always)
    func lookup(_ spelling: String) -> Int? {
        spellings.lookup(spelling)
    }

    func entries(for spellingID: Int) -> [[PronPart]] {
        let pronListID = spellingToPronList.value(at: spellingID)
        let encodedBytes = pronLists.reverseLookup(pronListID)
        return Self.decodeEntries(encodedBytes)
    }

    static func decodeEntries(_ encoded: [UInt8]) -> [[PronPart]] {
        if encoded.isEmpty {
            return [[PronPart.plain(SpecialPron.unknown)]]
        }
        return encoded.split(
            separator: entrySeparator,
            omittingEmptySubsequences: false
        ).map { rawEntry in
            rawEntry.split(
                separator: partSeparator,
                omittingEmptySubsequences: false
            ).map { rawPart in
                decodePart(Array(rawPart))
            }
        }
    }

    static func decodePart(_ encoded: [UInt8]) -> PronPart {
        var index = 0
        var pronUTF8: [UInt8] = []
        while index < encoded.count && encoded[index] <= maxPronCode && encoded[index] != spellingSeparator {
            pronUTF8.append(contentsOf: symbolUTF8(for: encoded[index]))
            index += 1
        }
        var accents: [UInt8] = []
        while index < encoded.count && encoded[index] != spellingSeparator {
            accents.append(encoded[index] - (maxPronCode + 1))
            index += 1
        }
        let spelling: String = if index < encoded.count {
            String(
                decoding: encoded[(index + 1)...],
                as: UTF8.self
            )
        } else {
            ""
        }
        let pron = String(
            decoding: pronUTF8,
            as: UTF8.self
        )
        return PronPart(
            pron: pron,
            accents: accents,
            spelling: spelling
        )
    }

    static func symbolUTF8(for code: UInt8) -> [UInt8] {
        switch code {
        case 4:
            return Array(SpecialPron.empty.utf8)
        case 5:
            return Array("sil-s".utf8)
        case 6:
            return Array("sil-m".utf8)
        case 7:
            return Array("sil-l".utf8)
        case 8:
            return [0xE3, 0x83, 0xBC]
        default:
            if 9 <= code && code < (9 + 63) {
                return [0xE3, 0x81, 0x81 + (code - 9)]
            }
            return [0xE3, 0x82, 0x80 + (code - 9 - 63)]
        }
    }
}
