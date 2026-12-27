// Ported from google/mecari and marisa-trie (Apache License 2.0 / BSD-2-Clause).

/// Read-only succinct bit vector with 64-bit word rank acceleration for `rank1`, `select1`, and `select0`.
struct MarisaBitVector: @unchecked Sendable {
    let units: UnsafeRawBufferPointer
    let size: Int
    let onesCount: Int
    private let wordRanks: [UInt32]

    init(units: UnsafeRawBufferPointer, size: Int, onesCount: Int) {
        self.units = units
        self.size = size
        self.onesCount = onesCount
        let wordCount = (size + 63) / 64
        var ranks = [UInt32](repeating: 0, count: wordCount + 1)
        var runningOnes: UInt32 = 0
        for wordIndex in 0..<wordCount {
            ranks[wordIndex] = runningOnes
            var wordValue = Self.readWord(units, at: wordIndex)
            let validBitsInWord = size - (wordIndex * 64)
            if validBitsInWord < 64 {
                let mask = (UInt64(1) << UInt64(validBitsInWord)) - 1
                wordValue &= mask
            }
            runningOnes += UInt32(wordValue.nonzeroBitCount)
        }
        ranks[wordCount] = runningOnes
        self.wordRanks = ranks
    }

    @inline(__always)
    private static func readWord(_ units: UnsafeRawBufferPointer, at wordIndex: Int) -> UInt64 {
        let byteOffset = wordIndex * 8
        if (byteOffset + 8) <= units.count {
            return readUInt64LE(units, at: byteOffset)
        }
        var wordValue: UInt64 = 0
        let endOffset = min(units.count, byteOffset + 8)
        if byteOffset < endOffset {
            for index in byteOffset..<endOffset {
                let shift = UInt64(8 * (index - byteOffset))
                wordValue |= (UInt64(units[index]) << shift)
            }
        }
        return wordValue
    }

    @inline(__always)
    func bit(at index: Int) -> Bool {
        let byteValue = units[index >> 3]
        let shifted = byteValue >> UInt8(index & 7)
        return (shifted & 1) == 1
    }

    /// Number of 1-bits in `[0, index)`.
    @inline(__always)
    func rank1(_ index: Int) -> Int {
        let wordIndex = index >> 6
        let bitInWord = index & 63
        if bitInWord == 0 {
            return Int(wordRanks[wordIndex])
        }
        let mask = (UInt64(1) << UInt64(bitInWord)) - 1
        let maskedWord = Self.readWord(units, at: wordIndex) & mask
        return Int(wordRanks[wordIndex]) + maskedWord.nonzeroBitCount
    }

    /// Bit index of the `rank`-th 1-bit (0-indexed).
    @inline(__always)
    func select1(_ rank: Int) -> Int {
        var low = 0
        var high = wordRanks.count - 1
        while (low + 1) < high {
            let mid = (low + high) >> 1
            if Int(wordRanks[mid]) <= rank {
                low = mid
            } else {
                high = mid
            }
        }
        let localRank = rank - Int(wordRanks[low])
        let wordValue = Self.readWord(units, at: low)
        return (low * 64) + Self.selectBitInWord(wordValue, rank: localRank)
    }

    /// Bit index of the `rank`-th 0-bit (0-indexed).
    @inline(__always)
    func select0(_ rank: Int) -> Int {
        var low = 0
        var high = wordRanks.count - 1
        while (low + 1) < high {
            let mid = (low + high) >> 1
            let zerosBeforeMid = (mid * 64) - Int(wordRanks[mid])
            if zerosBeforeMid <= rank {
                low = mid
            } else {
                high = mid
            }
        }
        let zerosBeforeLow = (low * 64) - Int(wordRanks[low])
        let localRank = rank - zerosBeforeLow
        let invertedWord = ~Self.readWord(units, at: low)
        return (low * 64) + Self.selectBitInWord(invertedWord, rank: localRank)
    }

    @inline(__always)
    private static func selectBitInWord(_ initialWord: UInt64, rank: Int) -> Int {
        var wordValue = initialWord
        var remaining = rank
        while remaining != 0 {
            wordValue &= (wordValue &- 1)
            remaining -= 1
        }
        return wordValue.trailingZeroBitCount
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
        try skipVector()
        try skipVector()
        try skipVector()
        return MarisaBitVector(
            units: units,
            size: bitSize,
            onesCount: onesCount
        )
    }
}

/// Packed fixed-width integer vector inside a MARISA level.
struct MarisaFlatVector: @unchecked Sendable {
    let units: UnsafeRawBufferPointer
    let valueBitWidth: Int

    @inline(__always)
    func value(at index: Int) -> Int {
        Int(
            readBits(
                units,
                bitOffset: index * valueBitWidth,
                width: valueBitWidth
            )
        )
    }
}

struct MarisaSearchState {
    var queryPosition: Int
    var nodeId: Int
    var restoredKey: [UInt8]

    init() {
        self.queryPosition = 0
        self.nodeId = 0
        self.restoredKey = []
    }
}

/// Single LOUDS level of a MARISA trie stored as a value type inside a flat level table.
struct MarisaLevel: @unchecked Sendable {
    let louds: MarisaBitVector
    let terminals: MarisaBitVector
    let links: MarisaBitVector
    let bases: UnsafeRawBufferPointer
    let extras: MarisaFlatVector
    let tail: UnsafeRawBufferPointer
    let tailEnds: MarisaBitVector?
    let nextLevelIndex: Int?
    let numL1Nodes: Int

    @inline(__always)
    func linkTarget(for node: Int) -> Int {
        let rank = links.rank1(node)
        return Int(bases[node]) | (extras.value(at: rank) * 256)
    }

    @inline(__always)
    func linkTargetWithRank(for node: Int, linkRank: Int) -> Int {
        Int(bases[node]) | (extras.value(at: linkRank) * 256)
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
        var state = MarisaSearchState()
        while state.queryPosition < query.count {
            if findChild(inLevel: rootLevelIndex, query: query, state: &state) != true {
                return nil
            }
        }
        if top.terminals.bit(at: state.nodeId) != true {
            return nil
        }
        return top.terminals.rank1(state.nodeId)
    }

    /// All keys that match a prefix of `query`, ordered from shortest to longest: `(byteLength, keyId)`.
    func commonPrefixSearch(_ query: UnsafeRawBufferPointer) -> [(length: Int, id: Int)] {
        let top = levels[rootLevelIndex]
        var matches: [(length: Int, id: Int)] = []
        var state = MarisaSearchState()
        if top.terminals.bit(at: 0) {
            matches.append((length: 0, id: top.terminals.rank1(0)))
        }
        while state.queryPosition < query.count {
            if findChild(inLevel: rootLevelIndex, query: query, state: &state) != true {
                return matches
            }
            if top.terminals.bit(at: state.nodeId) {
                matches.append((length: state.queryPosition, id: top.terminals.rank1(state.nodeId)))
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
        var state = MarisaSearchState()
        state.nodeId = top.terminals.select1(id)
        if state.nodeId == 0 {
            return []
        }
        while true {
            if top.links.bit(at: state.nodeId) {
                let startCount = state.restoredKey.count
                restoreLink(
                    inLevel: rootLevelIndex,
                    state: &state,
                    link: top.linkTarget(for: state.nodeId)
                )
                state.restoredKey[startCount...].reverse()
            } else {
                state.restoredKey.append(top.bases[state.nodeId])
            }
            if state.nodeId <= top.numL1Nodes {
                state.restoredKey.reverse()
                return state.restoredKey
            }
            state.nodeId = top.louds.select1(state.nodeId) - state.nodeId - 1
        }
    }

    private func findChild(
        inLevel levelIndex: Int,
        query: UnsafeRawBufferPointer,
        state: inout MarisaSearchState
    ) -> Bool {
        let level = levels[levelIndex]
        var loudsPosition = level.louds.select0(state.nodeId) + 1
        if level.louds.bit(at: loudsPosition) != true {
            return false
        }
        state.nodeId = loudsPosition - state.nodeId - 1
        var linkRank = -1
        repeat {
            if level.links.bit(at: state.nodeId) {
                if linkRank < 0 {
                    linkRank = level.links.rank1(state.nodeId)
                } else {
                    linkRank += 1
                }
                let beforePosition = state.queryPosition
                let target = level.linkTargetWithRank(
                    for: state.nodeId,
                    linkRank: linkRank
                )
                if matchLink(inLevel: levelIndex, query: query, state: &state, link: target) {
                    return true
                }
                if state.queryPosition != beforePosition {
                    return false
                }
            } else {
                if level.bases[state.nodeId] == query[state.queryPosition] {
                    state.queryPosition += 1
                    return true
                }
            }
            state.nodeId += 1
            loudsPosition += 1
        } while level.louds.bit(at: loudsPosition)
        return false
    }

    private func matchLink(
        inLevel levelIndex: Int,
        query: UnsafeRawBufferPointer,
        state: inout MarisaSearchState,
        link: Int
    ) -> Bool {
        let level = levels[levelIndex]
        if let nextIndex = level.nextLevelIndex {
            return matchNode(
                inLevel: nextIndex,
                query: query,
                state: &state,
                startNode: link
            )
        }
        return matchTail(
            inLevel: levelIndex,
            query: query,
            state: &state,
            startOffset: link
        )
    }

    private func matchNode(
        inLevel levelIndex: Int,
        query: UnsafeRawBufferPointer,
        state: inout MarisaSearchState,
        startNode: Int
    ) -> Bool {
        let level = levels[levelIndex]
        var node = startNode
        while true {
            if level.links.bit(at: node) {
                let target = level.linkTarget(for: node)
                if matchLink(inLevel: levelIndex, query: query, state: &state, link: target) != true {
                    return false
                }
            } else {
                if level.bases[node] == query[state.queryPosition] {
                    state.queryPosition += 1
                } else {
                    return false
                }
            }
            if node <= level.numL1Nodes {
                return true
            }
            if query.count <= state.queryPosition {
                return false
            }
            node = level.louds.select1(node) - node - 1
        }
    }

    private func matchTail(
        inLevel levelIndex: Int,
        query: UnsafeRawBufferPointer,
        state: inout MarisaSearchState,
        startOffset: Int
    ) -> Bool {
        let level = levels[levelIndex]
        var offset = startOffset
        if let ends = level.tailEnds {
            repeat {
                if level.tail[offset] != query[state.queryPosition] {
                    return false
                }
                state.queryPosition += 1
                let isEnd = ends.bit(at: offset)
                offset += 1
                if isEnd {
                    return true
                }
            } while state.queryPosition < query.count
            return false
        }
        repeat {
            if level.tail[offset] != query[state.queryPosition] {
                return false
            }
            state.queryPosition += 1
            offset += 1
            if level.tail[offset] == 0 {
                return true
            }
        } while state.queryPosition < query.count
        return false
    }

    private func restoreLink(
        inLevel levelIndex: Int,
        state: inout MarisaSearchState,
        link: Int
    ) {
        let level = levels[levelIndex]
        if let nextIndex = level.nextLevelIndex {
            restoreNode(
                inLevel: nextIndex,
                state: &state,
                startNode: link
            )
            return
        }
        var offset = link
        if let ends = level.tailEnds {
            repeat {
                state.restoredKey.append(level.tail[offset])
                offset += 1
            } while ends.bit(at: offset - 1) != true
            return
        }
        while level.tail[offset] != 0 {
            state.restoredKey.append(level.tail[offset])
            offset += 1
        }
    }

    private func restoreNode(
        inLevel levelIndex: Int,
        state: inout MarisaSearchState,
        startNode: Int
    ) {
        let level = levels[levelIndex]
        var node = startNode
        while true {
            if level.links.bit(at: node) {
                restoreLink(
                    inLevel: levelIndex,
                    state: &state,
                    link: level.linkTarget(for: node)
                )
            } else {
                state.restoredKey.append(level.bases[node])
            }
            if node <= level.numL1Nodes {
                return
            }
            node = level.louds.select1(node) - node - 1
        }
    }
}
