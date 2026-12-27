// Ported from google/mecari and marisa-trie (Apache License 2.0 / BSD-2-Clause).

/// Read-only succinct bit vector supporting zero-copy memory-mapped MARISA `RankIndex` / select tables or an `EliasFanoHighBits` fallback.
struct MarisaBitVector: @unchecked Sendable {
    // Packed bit shifts (0, 0, 7, 15, 23, 32, 41, 50) and widths (0, 7, 8, 8, 9, 9, 9, 9) for MARISA's 12-byte `RankIndex`.
    private static let rankRelShiftTable: UInt64 = 0x3229_2017_0F07_0000
    private static let rankRelWidthTable: UInt64 = 0x0909_0909_0808_0700

    let units: UnsafeRawBufferPointer
    let size: Int
    let onesCount: Int
    private let unitsBase: UnsafeRawPointer?
    private let unitsByteCount: Int
    private let ranksBase: UnsafeRawPointer?
    private let rankBlockCount: Int
    private let select1sBase: UnsafeRawPointer?
    private let select1Count: Int
    private let select0sBase: UnsafeRawPointer?
    private let select0Count: Int
    private let fallbackIndex: EliasFanoHighBits?

    init(units: UnsafeRawBufferPointer, size: Int, onesCount: Int) {
        self.units = units
        self.size = size
        self.onesCount = onesCount
        self.unitsBase = units.baseAddress
        self.unitsByteCount = units.count
        self.ranksBase = nil
        self.rankBlockCount = 0
        self.select1sBase = nil
        self.select1Count = 0
        self.select0sBase = nil
        self.select0Count = 0
        self.fallbackIndex = if size <= 0 {
            nil
        } else {
            EliasFanoHighBits(
                units: units,
                size: size,
                onesCount: onesCount
            )
        }
    }

    init(
        units: UnsafeRawBufferPointer,
        size: Int,
        onesCount: Int,
        mappedRanks: UnsafeRawBufferPointer,
        mappedSelect1s: UnsafeRawBufferPointer,
        mappedSelect0s: UnsafeRawBufferPointer
    ) {
        self.units = units
        self.size = size
        self.onesCount = onesCount
        self.unitsBase = units.baseAddress
        self.unitsByteCount = units.count
        if 12 <= mappedRanks.count, let rBase = mappedRanks.baseAddress {
            self.ranksBase = rBase
            self.rankBlockCount = mappedRanks.count / 12
            self.select1sBase = mappedSelect1s.baseAddress
            self.select1Count = mappedSelect1s.count >> 2
            self.select0sBase = mappedSelect0s.baseAddress
            self.select0Count = mappedSelect0s.count >> 2
            self.fallbackIndex = nil
        } else {
            self.ranksBase = nil
            self.rankBlockCount = 0
            self.select1sBase = nil
            self.select1Count = 0
            self.select0sBase = nil
            self.select0Count = 0
            self.fallbackIndex = if size <= 0 {
                nil
            } else {
                EliasFanoHighBits(
                    units: units,
                    size: size,
                    onesCount: onesCount
                )
            }
        }
    }

    @inline(__always)
    func bit(at index: Int) -> Bool {
        guard let base = unitsBase else {
            return false
        }
        let byteValue = base.load(fromByteOffset: index >> 3, as: UInt8.self)
        return ((byteValue >> UInt8(index & 7)) & 1) == 1
    }

    /// Number of 1-bits in `[0, index)`.
    @inline(__always)
    func rank1(_ index: Int) -> Int {
        if let rBase = ranksBase {
            let wordIndex = index >> 6
            let blockIndex = index >> 9
            let wordInBlock = wordIndex & 7
            let blockOffset = blockIndex * 12
            let absRank = Int(uncheckedLoadUInt32LE(rBase, at: blockOffset))
            let rel64 = uncheckedLoadUInt64LE(rBase, at: blockOffset + 4)
            let byteShift = UInt64(wordInBlock << 3)
            let bitShift = (Self.rankRelShiftTable >> byteShift) & 0xFF
            let bitWidth = (Self.rankRelWidthTable >> byteShift) & 0xFF
            let relMask = (UInt64(1) << bitWidth) &- 1
            let baseRank = absRank + Int((rel64 >> bitShift) & relMask)

            let bitInWord = index & 63
            if bitInWord == 0 {
                return baseRank
            }
            guard let uBase = unitsBase else {
                return baseRank
            }
            let wordMask = (UInt64(1) << UInt64(bitInWord)) - 1
            let maskedWord = EliasFanoHighBits.loadWord(uBase, byteCount: unitsByteCount, at: wordIndex) & wordMask
            return baseRank + maskedWord.nonzeroBitCount
        }
        if let fallback = fallbackIndex {
            return fallback.rank1(index)
        }
        return 0
    }

    /// Bit index of the `rank`-th 1-bit (0-indexed).
    @inline(__always)
    func select1(_ rank: Int) -> Int {
        if let rBase = ranksBase, let uBase = unitsBase {
            let sampleIndex = rank >> 9
            if let s1Base = select1sBase, sampleIndex < select1Count {
                if (rank & 511) == 0 {
                    return Int(uncheckedLoadUInt32LE(s1Base, at: sampleIndex << 2))
                }
            }
            var lowBlock = 0
            var highBlock = rankBlockCount - 1
            if let s1Base = select1sBase, (sampleIndex + 1) < select1Count {
                let beginBit = Int(uncheckedLoadUInt32LE(s1Base, at: sampleIndex << 2))
                let endBit = Int(uncheckedLoadUInt32LE(s1Base, at: (sampleIndex + 1) << 2))
                lowBlock = (beginBit + 1) >> 9
                highBlock = ((endBit - 1) >> 9) + 1
            }
            while (lowBlock + 1) < highBlock {
                let mid = (lowBlock + highBlock) >> 1
                let midAbs = Int(uncheckedLoadUInt32LE(rBase, at: mid * 12))
                if midAbs <= rank {
                    lowBlock = mid
                } else {
                    highBlock = mid
                }
            }

            let blockOffset = lowBlock * 12
            let absRank = Int(uncheckedLoadUInt32LE(rBase, at: blockOffset))
            let localRank = rank - absRank
            let rel64 = uncheckedLoadUInt64LE(rBase, at: blockOffset + 4)

            let rel4 = Int((rel64 >> 23) & 0x1FF)
            let (wordInBlock, wordRel): (Int, Int) = if rel4 <= localRank {
                Self.selectOneUpperHalf(rel64, rel4: rel4, localRank: localRank)
            } else {
                Self.selectOneLowerHalf(rel64, localRank: localRank)
            }

            let wordIndex = (lowBlock << 3) + wordInBlock
            let wordValue = EliasFanoHighBits.loadWord(uBase, byteCount: unitsByteCount, at: wordIndex)
            return (wordIndex << 6) + EliasFanoHighBits.selectBitInWord(wordValue, rank: localRank - wordRel)
        }
        if let fallback = fallbackIndex {
            return fallback.select1(rank)
        }
        return 0
    }

    @inline(__always)
    private static func selectOneUpperHalf(_ rel64: UInt64, rel4: Int, localRank: Int) -> (Int, Int) {
        let rel6 = Int((rel64 >> 41) & 0x1FF)
        if rel6 <= localRank {
            let rel7 = Int((rel64 >> 50) & 0x1FF)
            if rel7 <= localRank {
                return (7, rel7)
            }
            return (6, rel6)
        }
        let rel5 = Int((rel64 >> 32) & 0x1FF)
        if rel5 <= localRank {
            return (5, rel5)
        }
        return (4, rel4)
    }

    @inline(__always)
    private static func selectOneLowerHalf(_ rel64: UInt64, localRank: Int) -> (Int, Int) {
        let rel2 = Int((rel64 >> 7) & 0xFF)
        if rel2 <= localRank {
            let rel3 = Int((rel64 >> 15) & 0xFF)
            if rel3 <= localRank {
                return (3, rel3)
            }
            return (2, rel2)
        }
        let rel1 = Int(rel64 & 0x7F)
        if rel1 <= localRank {
            return (1, rel1)
        }
        return (0, 0)
    }

    /// Bit index of the `rank`-th 0-bit (0-indexed).
    @inline(__always)
    func select0(_ rank: Int) -> Int {
        if let rBase = ranksBase, let uBase = unitsBase {
            let sampleIndex = rank >> 9
            if let s0Base = select0sBase, sampleIndex < select0Count {
                if (rank & 511) == 0 {
                    return Int(uncheckedLoadUInt32LE(s0Base, at: sampleIndex << 2))
                }
            }
            var lowBlock = 0
            var highBlock = rankBlockCount - 1
            if let s0Base = select0sBase, (sampleIndex + 1) < select0Count {
                let beginBit = Int(uncheckedLoadUInt32LE(s0Base, at: sampleIndex << 2))
                let endBit = Int(uncheckedLoadUInt32LE(s0Base, at: (sampleIndex + 1) << 2))
                lowBlock = (beginBit + 1) >> 9
                highBlock = ((endBit - 1) >> 9) + 1
            }
            while (lowBlock + 1) < highBlock {
                let mid = (lowBlock + highBlock) >> 1
                let zerosBeforeMid = (mid << 9) - Int(uncheckedLoadUInt32LE(rBase, at: mid * 12))
                if zerosBeforeMid <= rank {
                    lowBlock = mid
                } else {
                    highBlock = mid
                }
            }

            let blockOffset = lowBlock * 12
            let absOnes = Int(uncheckedLoadUInt32LE(rBase, at: blockOffset))
            let localZeroRank = rank - ((lowBlock << 9) - absOnes)
            let rel64 = uncheckedLoadUInt64LE(rBase, at: blockOffset + 4)

            let zeroRel4 = 256 - Int((rel64 >> 23) & 0x1FF)
            let (wordInBlock, wordZeroRel): (Int, Int) = if zeroRel4 <= localZeroRank {
                Self.selectZeroUpperHalf(rel64, zeroRel4: zeroRel4, localZeroRank: localZeroRank)
            } else {
                Self.selectZeroLowerHalf(rel64, localZeroRank: localZeroRank)
            }

            let wordIndex = (lowBlock << 3) + wordInBlock
            let invertedWord = ~EliasFanoHighBits.loadWord(uBase, byteCount: unitsByteCount, at: wordIndex)
            return (wordIndex << 6) + EliasFanoHighBits.selectBitInWord(invertedWord, rank: localZeroRank - wordZeroRel)
        }
        if let fallback = fallbackIndex {
            return fallback.select0(rank)
        }
        return 0
    }

    @inline(__always)
    private static func selectZeroUpperHalf(
        _ rel64: UInt64,
        zeroRel4: Int,
        localZeroRank: Int
    ) -> (Int, Int) {
        let zeroRel6 = 384 - Int((rel64 >> 41) & 0x1FF)
        if zeroRel6 <= localZeroRank {
            let zeroRel7 = 448 - Int((rel64 >> 50) & 0x1FF)
            if zeroRel7 <= localZeroRank {
                return (7, zeroRel7)
            }
            return (6, zeroRel6)
        }
        let zeroRel5 = 320 - Int((rel64 >> 32) & 0x1FF)
        if zeroRel5 <= localZeroRank {
            return (5, zeroRel5)
        }
        return (4, zeroRel4)
    }

    @inline(__always)
    private static func selectZeroLowerHalf(_ rel64: UInt64, localZeroRank: Int) -> (Int, Int) {
        let zeroRel2 = 128 - Int((rel64 >> 7) & 0xFF)
        if zeroRel2 <= localZeroRank {
            let zeroRel3 = 192 - Int((rel64 >> 15) & 0xFF)
            if zeroRel3 <= localZeroRank {
                return (3, zeroRel3)
            }
            return (2, zeroRel2)
        }
        let zeroRel1 = 64 - Int(rel64 & 0x7F)
        if zeroRel1 <= localZeroRank {
            return (1, zeroRel1)
        }
        return (0, 0)
    }
}

/// Sequential reader over MARISA's memory-mapped binary layout.
struct MarisaReader {
    let buffer: UnsafeRawBufferPointer
    var position: Int

    mutating func readUInt32() throws -> Int {
        guard (position + 4) <= buffer.count else {
            throw MecariError.invalidModelFormat("marisa truncated uint32")
        }
        let value = readUInt32LE(buffer, at: position)
        position += 4
        return Int(value)
    }

    mutating func skipUInt32() throws {
        guard (position + 4) <= buffer.count else {
            throw MecariError.invalidModelFormat("marisa truncated uint32")
        }
        position += 4
    }

    mutating func readUInt64() throws -> Int {
        guard (position + 8) <= buffer.count else {
            throw MecariError.invalidModelFormat("marisa truncated uint64")
        }
        let value = readUInt64LE(buffer, at: position)
        position += 8
        return Int(value)
    }

    mutating func skipUInt64() throws {
        guard (position + 8) <= buffer.count else {
            throw MecariError.invalidModelFormat("marisa truncated uint64")
        }
        position += 8
    }

    mutating func readVector() throws -> UnsafeRawBufferPointer {
        let byteCount = try readUInt64()
        let start = position
        let padding = (8 - (byteCount % 8)) % 8
        let nextPosition = start + byteCount + padding
        guard 0 <= byteCount && nextPosition <= buffer.count else {
            throw MecariError.invalidModelFormat("marisa vector out of bounds")
        }
        position = nextPosition
        return UnsafeRawBufferPointer(rebasing: buffer[start..<(start + byteCount)])
    }

    mutating func skipVector() throws {
        let byteCount = try readUInt64()
        let padding = (8 - (byteCount % 8)) % 8
        let nextPosition = position + byteCount + padding
        guard 0 <= byteCount && nextPosition <= buffer.count else {
            throw MecariError.invalidModelFormat("marisa vector out of bounds")
        }
        position = nextPosition
    }

    mutating func readBitVector() throws -> MarisaBitVector {
        let units = try readVector()
        let bitSize = try readUInt32()
        let onesCount = try readUInt32()
        let mappedRanks = try readVector()
        let mappedSelect0s = try readVector()
        let mappedSelect1s = try readVector()
        return MarisaBitVector(
            units: units,
            size: bitSize,
            onesCount: onesCount,
            mappedRanks: mappedRanks,
            mappedSelect1s: mappedSelect1s,
            mappedSelect0s: mappedSelect0s
        )
    }
}

/// Packed fixed-width integer vector inside a MARISA level.
struct MarisaFlatVector: @unchecked Sendable {
    let units: UnsafeRawBufferPointer
    let valueBitWidth: Int
    private let unitsBase: UnsafeRawPointer?
    private let unitsByteCount: Int
    private let valueMask: UInt64

    init(units: UnsafeRawBufferPointer, valueBitWidth: Int) {
        self.units = units
        self.valueBitWidth = valueBitWidth
        self.unitsBase = units.baseAddress
        self.unitsByteCount = units.count
        self.valueMask = if valueBitWidth == 0 {
            0
        } else {
            if 64 <= valueBitWidth { UInt64.max } else { (UInt64(1) << UInt64(valueBitWidth)) - 1 }
        }
    }

    @inline(__always)
    func value(at index: Int) -> Int {
        if valueBitWidth == 0 {
            return 0
        }
        guard let base = unitsBase else {
            return 0
        }
        let bitOffset = index * valueBitWidth
        let firstByte = bitOffset >> 3
        let bitInByte = bitOffset & 7
        if (firstByte + 8) <= unitsByteCount && (bitInByte + valueBitWidth) <= 64 {
            let window = uncheckedLoadUInt64LE(base, at: firstByte)
            return Int((window >> UInt64(bitInByte)) & valueMask)
        }
        return Int(
            uncheckedReadBits(
                base,
                byteCount: unitsByteCount,
                bitOffset: bitOffset,
                width: valueBitWidth
            )
        )
    }
}

struct MarisaSearchState {
    var queryPosition: Int
    var nodeID: Int

    @inline(__always)
    init() {
        self.queryPosition = 0
        self.nodeID = 0
    }
}

/// Single LOUDS level of a MARISA trie stored as a value type inside a flat level table.
struct MarisaLevel: @unchecked Sendable {
    let louds: MarisaBitVector
    let terminals: MarisaBitVector
    let links: MarisaBitVector
    let bases: UnsafeRawBufferPointer
    let basesBase: UnsafeRawPointer?
    let extras: MarisaFlatVector
    let tail: UnsafeRawBufferPointer
    let tailBase: UnsafeRawPointer?
    let tailEnds: MarisaBitVector?
    let nextLevelIndex: Int?
    let numL1Nodes: Int

    init(
        louds: MarisaBitVector,
        terminals: MarisaBitVector,
        links: MarisaBitVector,
        bases: UnsafeRawBufferPointer,
        extras: MarisaFlatVector,
        tail: UnsafeRawBufferPointer,
        tailEnds: MarisaBitVector?,
        nextLevelIndex: Int?,
        numL1Nodes: Int
    ) {
        self.louds = louds
        self.terminals = terminals
        self.links = links
        self.bases = bases
        self.basesBase = bases.baseAddress
        self.extras = extras
        self.tail = tail
        self.tailBase = tail.baseAddress
        self.tailEnds = tailEnds
        self.nextLevelIndex = nextLevelIndex
        self.numL1Nodes = numL1Nodes
    }

    @inline(__always)
    func baseByte(at node: Int) -> UInt8 {
        guard let base = basesBase else {
            return 0
        }
        return base.load(fromByteOffset: node, as: UInt8.self)
    }

    @inline(__always)
    func linkTarget(for node: Int) -> Int {
        let rank = links.rank1(node)
        return Int(baseByte(at: node)) | (extras.value(at: rank) << 8)
    }

    @inline(__always)
    func linkTargetWithRank(for node: Int, linkRank: Int) -> Int {
        Int(baseByte(at: node)) | (extras.value(at: linkRank) << 8)
    }
}

/// Memory-mapped MARISA v0.2 trie supporting exact lookup, common-prefix search, and reverse ID lookup.
struct MarisaTrie: Sendable {
    private static let magicHeader: [UInt8] = Array("We love Marisa.".utf8) + [0]

    private let levels: [MarisaLevel]
    private let rootLevelIndex: Int

    init(bytes: UnsafeRawBufferPointer) throws {
        guard 16 <= bytes.count else {
            throw MecariError.invalidModelFormat("marisa header size")
        }
        let prefix = Array(bytes[0..<16])
        guard prefix == Self.magicHeader else {
            throw MecariError.invalidModelFormat("marisa magic header")
        }
        var reader = MarisaReader(
            buffer: bytes,
            position: 16
        )
        var parsedLevels: [MarisaLevel] = []
        let topIndex = try Self.parseLevel(
            from: &reader,
            into: &parsedLevels
        )
        guard reader.position == bytes.count else {
            throw MecariError.invalidModelFormat("marisa trailing bytes")
        }
        self.levels = parsedLevels
        self.rootLevelIndex = topIndex
    }

    private static func parseLevel(
        from reader: inout MarisaReader,
        into levels: inout [MarisaLevel]
    ) throws -> Int {
        let louds = try reader.readBitVector()
        let terminals = try reader.readBitVector()
        let links = try reader.readBitVector()
        let bases = try reader.readVector()
        let extraUnits = try reader.readVector()
        let valueBitWidth = try reader.readUInt32()
        try reader.skipUInt32()
        try reader.skipUInt64()
        let extras = MarisaFlatVector(
            units: extraUnits,
            valueBitWidth: valueBitWidth
        )
        let tail = try reader.readVector()
        let ends = try reader.readBitVector()
        let tailEnds: MarisaBitVector? = if ends.size == 0 { nil } else { ends }
        let nextLevelIndex: Int? = if links.onesCount != 0 && tail.count == 0 {
            try parseLevel(
                from: &reader,
                into: &levels
            )
        } else {
            nil
        }
        try reader.skipVector()
        let numL1Nodes = try reader.readUInt32()
        try reader.skipUInt32()

        let levelIndex = levels.count
        levels.append(
            MarisaLevel(
                louds: louds,
                terminals: terminals,
                links: links,
                bases: bases,
                extras: extras,
                tail: tail,
                tailEnds: tailEnds,
                nextLevelIndex: nextLevelIndex,
                numL1Nodes: numL1Nodes
            )
        )
        return levelIndex
    }

    @inline(__always)
    func keyCount() -> Int {
        levels[rootLevelIndex].terminals.onesCount
    }

    func lookupBytes(_ key: [UInt8]) -> Int? {
        key.withUnsafeBytes { query in
            lookupRaw(query)
        }
    }

    func lookup(_ key: String) -> Int? {
        var copy = key
        return copy.withUTF8 { utf8Buffer in
            lookupRaw(UnsafeRawBufferPointer(utf8Buffer))
        }
    }

    func lookupRaw(_ query: UnsafeRawBufferPointer) -> Int? {
        let top = levels[rootLevelIndex]
        let queryCount = query.count
        if queryCount == 0 {
            if top.terminals.bit(at: 0) != true {
                return nil
            }
            return top.terminals.rank1(0)
        }
        guard let queryBase = query.baseAddress else {
            return nil
        }
        var state = MarisaSearchState()
        while state.queryPosition < queryCount {
            if findChild(
                inLevel: rootLevelIndex,
                queryBase: queryBase,
                queryCount: queryCount,
                state: &state
            ) != true {
                return nil
            }
        }
        if top.terminals.bit(at: state.nodeID) != true {
            return nil
        }
        return top.terminals.rank1(state.nodeID)
    }

    /// All keys that match a prefix of `query`, ordered from shortest to longest: `(byteLength, keyID)`.
    func commonPrefixSearch(_ query: UnsafeRawBufferPointer) -> [(length: Int, id: Int)] {
        let top = levels[rootLevelIndex]
        var matches: [(length: Int, id: Int)] = []
        if top.terminals.bit(at: 0) {
            matches.append((length: 0, id: top.terminals.rank1(0)))
        }
        let queryCount = query.count
        guard 0 < queryCount, let queryBase = query.baseAddress else {
            return matches
        }
        var state = MarisaSearchState()
        while state.queryPosition < queryCount {
            if findChild(
                inLevel: rootLevelIndex,
                queryBase: queryBase,
                queryCount: queryCount,
                state: &state
            ) != true {
                return matches
            }
            if top.terminals.bit(at: state.nodeID) {
                matches.append((length: state.queryPosition, id: top.terminals.rank1(state.nodeID)))
            }
        }
        return matches
    }

    func commonPrefixSearchBytes(_ query: [UInt8]) -> [(length: Int, id: Int)] {
        query.withUnsafeBytes { rawQuery in
            commonPrefixSearch(rawQuery)
        }
    }

    /// Reconstructs the UTF-8 byte sequence of the key with `id`.
    func reverseLookup(_ id: Int) -> [UInt8] {
        let top = levels[rootLevelIndex]
        var nodeID = top.terminals.select1(id)
        if nodeID == 0 {
            return []
        }
        var restoredKey: [UInt8] = []
        while true {
            if top.links.bit(at: nodeID) {
                let startCount = restoredKey.count
                restoreLink(
                    inLevel: rootLevelIndex,
                    restoredKey: &restoredKey,
                    link: top.linkTarget(for: nodeID)
                )
                restoredKey[startCount...].reverse()
            } else {
                restoredKey.append(top.baseByte(at: nodeID))
            }
            if nodeID <= top.numL1Nodes {
                restoredKey.reverse()
                return restoredKey
            }
            nodeID = top.louds.select1(nodeID) - nodeID - 1
        }
    }

    private func findChild(
        inLevel levelIndex: Int,
        queryBase: UnsafeRawPointer,
        queryCount: Int,
        state: inout MarisaSearchState
    ) -> Bool {
        let level = levels[levelIndex]
        var loudsPosition = level.louds.select0(state.nodeID) + 1
        if level.louds.bit(at: loudsPosition) != true {
            return false
        }
        guard let basesBase = level.basesBase else {
            return false
        }
        state.nodeID = loudsPosition - state.nodeID - 1
        let targetByte = queryBase.load(fromByteOffset: state.queryPosition, as: UInt8.self)
        var linkRank = -1
        repeat {
            if level.links.bit(at: state.nodeID) {
                if linkRank < 0 {
                    linkRank = level.links.rank1(state.nodeID)
                } else {
                    linkRank += 1
                }
                let beforePosition = state.queryPosition
                let target = level.linkTargetWithRank(
                    for: state.nodeID,
                    linkRank: linkRank
                )
                if matchLink(
                    inLevel: levelIndex,
                    queryBase: queryBase,
                    queryCount: queryCount,
                    state: &state,
                    link: target
                ) {
                    return true
                }
                if state.queryPosition != beforePosition {
                    return false
                }
            } else {
                if basesBase.load(fromByteOffset: state.nodeID, as: UInt8.self) == targetByte {
                    state.queryPosition += 1
                    return true
                }
            }
            state.nodeID += 1
            loudsPosition += 1
        } while level.louds.bit(at: loudsPosition)
        return false
    }

    private func matchLink(
        inLevel levelIndex: Int,
        queryBase: UnsafeRawPointer,
        queryCount: Int,
        state: inout MarisaSearchState,
        link: Int
    ) -> Bool {
        let level = levels[levelIndex]
        if let nextIndex = level.nextLevelIndex {
            return matchNode(
                inLevel: nextIndex,
                queryBase: queryBase,
                queryCount: queryCount,
                state: &state,
                startNode: link
            )
        }
        return matchTail(
            inLevel: levelIndex,
            queryBase: queryBase,
            queryCount: queryCount,
            state: &state,
            startOffset: link
        )
    }

    private func matchNode(
        inLevel levelIndex: Int,
        queryBase: UnsafeRawPointer,
        queryCount: Int,
        state: inout MarisaSearchState,
        startNode: Int
    ) -> Bool {
        let level = levels[levelIndex]
        guard let basesBase = level.basesBase else {
            return false
        }
        var node = startNode
        while true {
            if level.links.bit(at: node) {
                let target = level.linkTarget(for: node)
                if matchLink(
                    inLevel: levelIndex,
                    queryBase: queryBase,
                    queryCount: queryCount,
                    state: &state,
                    link: target
                ) != true {
                    return false
                }
            } else {
                let queryByte = queryBase.load(fromByteOffset: state.queryPosition, as: UInt8.self)
                if basesBase.load(fromByteOffset: node, as: UInt8.self) == queryByte {
                    state.queryPosition += 1
                } else {
                    return false
                }
            }
            if node <= level.numL1Nodes {
                return true
            }
            if queryCount <= state.queryPosition {
                return false
            }
            node = level.louds.select1(node) - node - 1
        }
    }

    private func matchTail(
        inLevel levelIndex: Int,
        queryBase: UnsafeRawPointer,
        queryCount: Int,
        state: inout MarisaSearchState,
        startOffset: Int
    ) -> Bool {
        let level = levels[levelIndex]
        guard let tailBase = level.tailBase else {
            return false
        }
        var offset = startOffset
        if let ends = level.tailEnds {
            repeat {
                let tailByte = tailBase.load(fromByteOffset: offset, as: UInt8.self)
                let queryByte = queryBase.load(fromByteOffset: state.queryPosition, as: UInt8.self)
                if tailByte != queryByte {
                    return false
                }
                state.queryPosition += 1
                let isEnd = ends.bit(at: offset)
                offset += 1
                if isEnd {
                    return true
                }
            } while state.queryPosition < queryCount
            return false
        }
        repeat {
            let tailByte = tailBase.load(fromByteOffset: offset, as: UInt8.self)
            let queryByte = queryBase.load(fromByteOffset: state.queryPosition, as: UInt8.self)
            if tailByte != queryByte {
                return false
            }
            state.queryPosition += 1
            offset += 1
            if tailBase.load(fromByteOffset: offset, as: UInt8.self) == 0 {
                return true
            }
        } while state.queryPosition < queryCount
        return false
    }

    private func restoreLink(
        inLevel levelIndex: Int,
        restoredKey: inout [UInt8],
        link: Int
    ) {
        let level = levels[levelIndex]
        if let nextIndex = level.nextLevelIndex {
            restoreNode(
                inLevel: nextIndex,
                restoredKey: &restoredKey,
                startNode: link
            )
            return
        }
        guard let tailBase = level.tailBase else {
            return
        }
        var offset = link
        if let ends = level.tailEnds {
            repeat {
                restoredKey.append(tailBase.load(fromByteOffset: offset, as: UInt8.self))
                offset += 1
            } while ends.bit(at: offset - 1) != true
            return
        }
        while true {
            let tailByte = tailBase.load(fromByteOffset: offset, as: UInt8.self)
            if tailByte == 0 {
                break
            }
            restoredKey.append(tailByte)
            offset += 1
        }
    }

    private func restoreNode(
        inLevel levelIndex: Int,
        restoredKey: inout [UInt8],
        startNode: Int
    ) {
        let level = levels[levelIndex]
        var node = startNode
        while true {
            if level.links.bit(at: node) {
                restoreLink(
                    inLevel: levelIndex,
                    restoredKey: &restoredKey,
                    link: level.linkTarget(for: node)
                )
            } else {
                restoredKey.append(level.baseByte(at: node))
            }
            if node <= level.numL1Nodes {
                return
            }
            node = level.louds.select1(node) - node - 1
        }
    }
}
