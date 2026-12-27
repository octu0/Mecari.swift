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
        return encoded.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return [[PronPart.plain(SpecialPron.unknown)]]
            }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 256) { scratchBuf in
                let count = buffer.count
                var entries: [[PronPart]] = []
                var currentParts: [PronPart] = []
                var partStart = 0
                var cursor = 0
                while cursor < count {
                    let byte = base[cursor]
                    if byte == entrySeparator {
                        currentParts.append(
                            decodePartSlice(
                                base: base,
                                start: partStart,
                                end: cursor,
                                scratchBuf: scratchBuf
                            )
                        )
                        entries.append(currentParts)
                        currentParts = []
                        cursor += 1
                        partStart = cursor
                    } else {
                        if byte == partSeparator {
                            currentParts.append(
                                decodePartSlice(
                                    base: base,
                                    start: partStart,
                                    end: cursor,
                                    scratchBuf: scratchBuf
                                )
                            )
                            cursor += 1
                            partStart = cursor
                        } else {
                            cursor += 1
                        }
                    }
                }
                currentParts.append(
                    decodePartSlice(
                        base: base,
                        start: partStart,
                        end: count,
                        scratchBuf: scratchBuf
                    )
                )
                entries.append(currentParts)
                return entries
            }
        }
    }

    @inline(__always)
    private static func decodePartSlice(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        scratchBuf: UnsafeMutableBufferPointer<UInt8>
    ) -> PronPart {
        var index = start
        while index < end && base[index] <= maxPronCode && base[index] != spellingSeparator {
            index += 1
        }
        let pronCodeCount = index - start
        let pron: String = if pronCodeCount == 0 {
            ""
        } else {
            decodePronCodes(
                base: base,
                start: start,
                end: index,
                maxBytes: pronCodeCount * 5,
                scratchBuf: scratchBuf
            )
        }

        let accentStart = index
        while index < end && base[index] != spellingSeparator {
            index += 1
        }
        let accentCount = index - accentStart
        let accents: [UInt8] = if accentCount == 0 {
            []
        } else {
            Array<UInt8>(unsafeUninitializedCapacity: accentCount) { outBuf, initializedCount in
                if let outBase = outBuf.baseAddress {
                    for offset in 0..<accentCount {
                        outBase[offset] = base[accentStart + offset] - (maxPronCode + 1)
                    }
                }
                initializedCount = accentCount
            }
        }

        let spelling: String = if (index + 1) < end {
            String(
                decoding: UnsafeBufferPointer(
                    start: base.advanced(by: index + 1),
                    count: end - (index + 1)
                ),
                as: UTF8.self
            )
        } else {
            ""
        }
        return PronPart(
            pron: pron,
            accents: accents,
            spelling: spelling
        )
    }

    @inline(__always)
    private static func decodePronCodes(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        maxBytes: Int,
        scratchBuf: UnsafeMutableBufferPointer<UInt8>
    ) -> String {
        if maxBytes <= scratchBuf.count,
           let scratchPtr = scratchBuf.baseAddress {
            let written = writePronUTF8(base: base, start: start, end: end, into: scratchPtr)
            return String(
                decoding: UnsafeBufferPointer(start: scratchPtr, count: written),
                as: UTF8.self
            )
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maxBytes) { largeBuf in
            guard let largePtr = largeBuf.baseAddress else {
                return ""
            }
            let written = writePronUTF8(base: base, start: start, end: end, into: largePtr)
            return String(
                decoding: UnsafeBufferPointer(start: largePtr, count: written),
                as: UTF8.self
            )
        }
    }

    @inline(__always)
    private static func writePronUTF8(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        into dst: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var outOffset = 0
        for index in start..<end {
            outOffset = writeSymbolUTF8(code: base[index], into: dst, at: outOffset)
        }
        return outOffset
    }

    @inline(__always)
    private static func writeSymbolUTF8(
        code: UInt8,
        into dst: UnsafeMutablePointer<UInt8>,
        at offset: Int
    ) -> Int {
        switch code {
        case 4:
            dst[offset + 0] = 0xE2
            dst[offset + 1] = 0x88
            dst[offset + 2] = 0x85
            return offset + 3
        case 5:
            dst[offset + 0] = 0x73
            dst[offset + 1] = 0x69
            dst[offset + 2] = 0x6C
            dst[offset + 3] = 0x2D
            dst[offset + 4] = 0x73
            return offset + 5
        case 6:
            dst[offset + 0] = 0x73
            dst[offset + 1] = 0x69
            dst[offset + 2] = 0x6C
            dst[offset + 3] = 0x2D
            dst[offset + 4] = 0x6D
            return offset + 5
        case 7:
            dst[offset + 0] = 0x73
            dst[offset + 1] = 0x69
            dst[offset + 2] = 0x6C
            dst[offset + 3] = 0x2D
            dst[offset + 4] = 0x6C
            return offset + 5
        case 8:
            dst[offset + 0] = 0xE3
            dst[offset + 1] = 0x83
            dst[offset + 2] = 0xBC
            return offset + 3
        default:
            if 9 <= code && code < (9 + 63) {
                dst[offset + 0] = 0xE3
                dst[offset + 1] = 0x81
                dst[offset + 2] = 0x81 + (code - 9)
                return offset + 3
            }
            dst[offset + 0] = 0xE3
            dst[offset + 1] = 0x82
            dst[offset + 2] = 0x80 + (code - 9 - 63)
            return offset + 3
        }
    }
}
