// Ported from google/mecari and subako-nlp (Apache License 2.0).

import Foundation

/// Non-owning UTF-8 byte slice avoiding reference-counting overhead during feature extraction.
struct FeatureByteSpan: @unchecked Sendable {
    static let empty = FeatureByteSpan.fromStatic("")

    let base: UnsafePointer<UInt8>
    let count: Int

    @inline(__always)
    static func fromStatic(_ literal: StaticString) -> FeatureByteSpan {
        FeatureByteSpan(
            base: literal.utf8Start,
            count: literal.utf8CodeUnitCount
        )
    }

    @inline(__always)
    func isEmpty() -> Bool {
        count == 0
    }
}

/// Byte-pointer feature accumulation sink so scoring hot paths never allocate intermediate key buffers or strings.
protocol FeatureAccumulating {
    mutating func addFeatureBytes(
        _ value: Float,
        keyBase: UnsafePointer<UInt8>,
        keyCount: Int
    )
    mutating func addPrehashedFeature(
        _ value: Float,
        hash: UInt32,
        keyBase: UnsafePointer<UInt8>,
        keyCount: Int
    )
}

/// Fast feature dot-product accumulator (`subako_nlp::FeatureIndexer::Dot`).
struct FeatureScoreAccumulator: FeatureAccumulating {
    let indexer: FeatureIndexer
    var score: Float

    init(indexer: FeatureIndexer) {
        self.indexer = indexer
        self.score = 0
    }

    @inline(__always)
    mutating func addWeight(_ value: Float, key: [UInt8]) {
        guard let index = indexer.index(of: FarmHash.hash32Bytes(key)) else {
            return
        }
        score += (indexer.weight(at: index) * value)
    }

    @inline(__always)
    mutating func addFeatureBytes(
        _ value: Float,
        keyBase: UnsafePointer<UInt8>,
        keyCount: Int
    ) {
        let rawBuffer = UnsafeRawBufferPointer(
            start: UnsafeRawPointer(keyBase),
            count: keyCount
        )
        guard let index = indexer.index(of: FarmHash.hash32(rawBuffer)) else {
            return
        }
        score += (indexer.weight(at: index) * value)
    }

    @inline(__always)
    mutating func addPrehashedFeature(
        _ value: Float,
        hash: UInt32,
        keyBase: UnsafePointer<UInt8>,
        keyCount: Int
    ) {
        guard let index = indexer.index(of: hash) else {
            return
        }
        score += (indexer.weight(at: index) * value)
    }
}

/// Diagnostic collector recording matched feature keys alongside their dot-product score for `dumpLattice`.
struct FeatureDebugCollector: FeatureAccumulating {
    let indexer: FeatureIndexer
    var score: Float
    var matchedKeys: [String]

    init(indexer: FeatureIndexer) {
        self.indexer = indexer
        self.score = 0
        self.matchedKeys = []
    }

    mutating func addWeight(_ value: Float, key: [UInt8]) {
        guard let index = indexer.index(of: FarmHash.hash32Bytes(key)) else {
            return
        }
        score += (indexer.weight(at: index) * value)
        matchedKeys.append(String(decoding: key, as: UTF8.self) + "\t" + String(value))
    }

    mutating func addFeatureBytes(
        _ value: Float,
        keyBase: UnsafePointer<UInt8>,
        keyCount: Int
    ) {
        let rawBuffer = UnsafeRawBufferPointer(
            start: UnsafeRawPointer(keyBase),
            count: keyCount
        )
        addPrehashedFeature(
            value,
            hash: FarmHash.hash32(rawBuffer),
            keyBase: keyBase,
            keyCount: keyCount
        )
    }

    mutating func addPrehashedFeature(
        _ value: Float,
        hash: UInt32,
        keyBase: UnsafePointer<UInt8>,
        keyCount: Int
    ) {
        guard let index = indexer.index(of: hash) else {
            return
        }
        score += (indexer.weight(at: index) * value)
        let keyBytes = UnsafeBufferPointer(
            start: keyBase,
            count: keyCount
        )
        matchedKeys.append(String(decoding: keyBytes, as: UTF8.self) + "\t" + String(value))
    }
}

/// Precomputed distances to the nearest matching code point on either side (`CodePointDistances`).
struct CodePointDistances: Sendable {
    var left: [Int?]
    var right: [Int?]

    init(count: Int, predicate: (Int) -> Bool) {
        if count == 0 {
            self.left = []
            self.right = []
            return
        }
        guard var matchPos = (0..<count).first(where: predicate) else {
            self.left = [Int?](repeating: nil, count: count + 1)
            self.right = [Int?](repeating: nil, count: count + 1)
            return
        }

        let firstMatch = matchPos
        let builtLeft = Array<Int?>(unsafeUninitializedCapacity: count + 1) { buffer, initializedCount in
            guard let base = buffer.baseAddress else {
                initializedCount = 0
                return
            }
            for index in 0..<firstMatch {
                base.advanced(by: index).initialize(to: nil)
            }
            base.advanced(by: firstMatch).initialize(to: 0)
            if (firstMatch + 1) < count {
                for index in (firstMatch + 1)..<count {
                    if predicate(index) {
                        matchPos = index
                    }
                    base.advanced(by: index).initialize(to: index - matchPos)
                }
            }
            base.advanced(by: count).initialize(to: count - matchPos)
            initializedCount = count + 1
        }

        let lastMatch = matchPos
        let builtRight = Array<Int?>(unsafeUninitializedCapacity: count + 1) { buffer, initializedCount in
            guard let base = buffer.baseAddress else {
                initializedCount = 0
                return
            }
            for index in (lastMatch + 1)...count {
                base.advanced(by: index).initialize(to: nil)
            }
            base.advanced(by: lastMatch).initialize(to: 0)
            var nextMatch = lastMatch
            var cursor = lastMatch
            while 0 < cursor {
                cursor -= 1
                if predicate(cursor) {
                    nextMatch = cursor
                }
                base.advanced(by: cursor).initialize(to: nextMatch - cursor)
            }
            initializedCount = count + 1
        }

        self.left = builtLeft
        self.right = builtRight
    }
}

/// Compact `-1`-sentinel nearest-letter distance tables avoiding `Optional<Int>` footprint on sentence scoring.
struct FastCodePointDistances: Sendable {
    let left: [Int32]
    let right: [Int32]

    init(text: MecariText) {
        let count = text.count()
        if count == 0 {
            self.left = []
            self.right = []
            return
        }
        let pair: ([Int32], [Int32]) = text.categories.withUnsafeBufferPointer { catBuffer in
            guard let catBase = catBuffer.baseAddress else {
                return ([], [])
            }
            var firstMatch = -1
            for index in 0..<count {
                if CharCategory.isLetter(catBase[index]) {
                    firstMatch = index
                    break
                }
            }
            if firstMatch < 0 {
                return ([], [])
            }

            var lastMatch = firstMatch
            let builtLeft = Array<Int32>(unsafeUninitializedCapacity: count + 1) { buffer, initializedCount in
                guard let base = buffer.baseAddress else {
                    initializedCount = 0
                    return
                }
                if 0 < firstMatch {
                    base.initialize(repeating: -1, count: firstMatch)
                }
                base[firstMatch] = 0
                if (firstMatch + 1) < count {
                    for index in (firstMatch + 1)..<count {
                        if CharCategory.isLetter(catBase[index]) {
                            lastMatch = index
                        }
                        base[index] = Int32(index - lastMatch)
                    }
                }
                base[count] = Int32(count - lastMatch)
                initializedCount = count + 1
            }

            let finalMatch = lastMatch
            let builtRight = Array<Int32>(unsafeUninitializedCapacity: count + 1) { buffer, initializedCount in
                guard let base = buffer.baseAddress else {
                    initializedCount = 0
                    return
                }
                let trailingCount = count - finalMatch
                base.advanced(by: finalMatch + 1).initialize(repeating: -1, count: trailingCount)
                base[finalMatch] = 0
                var nextMatch = finalMatch
                var cursor = finalMatch
                while 0 < cursor {
                    cursor -= 1
                    if CharCategory.isLetter(catBase[cursor]) {
                        nextMatch = cursor
                    }
                    base[cursor] = Int32(nextMatch - cursor)
                }
                initializedCount = count + 1
            }
            return (builtLeft, builtRight)
        }
        self.left = pair.0
        self.right = pair.1
    }

    @inline(__always)
    func isEmpty() -> Bool {
        left.isEmpty
    }
}

/// Salient dash token occurrences in first-appearance order (`SubstringDistances`).
struct SubstringDistances: Sendable {
    struct SubstringOccurrence: Sendable {
        var bytes: [UInt8]
        var indices: [Int]

        @inline(__always)
        func precedingDistance(from index: Int) -> Int? {
            var slot = indices.count - 1
            while 0 <= slot {
                let candidate = indices[slot]
                if candidate <= index {
                    return index - candidate
                }
                slot -= 1
            }
            return nil
        }

        @inline(__always)
        func followingDistance(from index: Int) -> Int? {
            for candidate in indices {
                if index <= candidate {
                    return candidate - index
                }
            }
            return nil
        }
    }

    var substrings: [SubstringOccurrence]

    init(trie: MarisaTrie?, text: MecariText) {
        guard let salientTrie = trie else {
            self.substrings = []
            return
        }
        let total = text.count()
        if total == 0 {
            self.substrings = []
            return
        }
        var found: [SubstringOccurrence] = []
        var seenKeyIDs: [Int] = []
        text.utf8.withUnsafeBytes { rawBuffer in
            for pos in 0..<total {
                let startByte = text.offsets[pos]
                let suffix = UnsafeRawBufferPointer(rebasing: rawBuffer[startByte...])
                let matches = salientTrie.commonPrefixSearch(suffix)
                for match in matches {
                    var existingSlot = -1
                    for slot in 0..<seenKeyIDs.count {
                        if seenKeyIDs[slot] == match.id {
                            existingSlot = slot
                            break
                        }
                    }
                    if 0 <= existingSlot {
                        found[existingSlot].indices.append(pos)
                    } else {
                        seenKeyIDs.append(match.id)
                        let tokenBytes = Array(text.utf8[startByte..<(startByte + match.length)])
                        found.append(
                            SubstringOccurrence(
                                bytes: tokenBytes,
                                indices: [pos]
                            )
                        )
                    }
                }
            }
        }
        self.substrings = found
    }
}

/// Pinned sentence buffers shared across all scored nodes in a sentence without per-feature bounds or retain overhead.
private struct PinnedFeatureContext {
    let utf8Base: UnsafePointer<UInt8>
    let offsetsBase: UnsafePointer<Int>
    let categoriesBase: UnsafePointer<UInt8>
    let lettersLeftBase: UnsafePointer<Int32>
    let lettersRightBase: UnsafePointer<Int32>
    let latticeSize: Int
    let hasLetters: Bool

    @inline(__always)
    func textSpan(from begin: Int, to end: Int) -> FeatureByteSpan {
        let startByte = offsetsBase[begin]
        let endByte = offsetsBase[end]
        return FeatureByteSpan(
            base: utf8Base.advanced(by: startByte),
            count: endByte - startByte
        )
    }

    @inline(__always)
    func categorySpan(from begin: Int, to end: Int) -> FeatureByteSpan {
        FeatureByteSpan(
            base: categoriesBase.advanced(by: begin),
            count: end - begin
        )
    }

    @inline(__always)
    func surfaceSpan(of node: LatticeNode) -> FeatureByteSpan {
        textSpan(from: node.surfaceBegin, to: node.end)
    }

    @inline(__always)
    func skipWhitespaces(from startPosition: Int) -> Int {
        var current = startPosition
        while current < latticeSize {
            if categoriesBase[current] != CharCategory.whiteSpace {
                return current
            }
            current += 1
        }
        return latticeSize
    }

    @inline(__always)
    func codePointBefore(begin: Int) -> FeatureByteSpan {
        if begin <= 0 {
            return FeatureByteSpan.empty
        }
        return textSpan(from: begin - 1, to: begin)
    }

    @inline(__always)
    func codePointAfter(end: Int) -> FeatureByteSpan {
        if latticeSize <= end {
            return FeatureByteSpan.empty
        }
        return textSpan(from: end, to: end + 1)
    }
}

/// Three-part non-owning identity representation (`semioticType` or `<surface>/<plainPron>`).
private struct NodeIdentitySpans {
    let part0: FeatureByteSpan
    let part1: FeatureByteSpan
    let part2: FeatureByteSpan
}

/// Stack-resident context n-gram slots replacing heap-allocated slice arrays per node.
private struct NodeContextWindow {
    var leftID0: FeatureByteSpan
    var leftID1: FeatureByteSpan
    var leftCat1: FeatureByteSpan
    var rightID0: FeatureByteSpan
    var rightCat0: FeatureByteSpan
    var rightID1: FeatureByteSpan
    var rightID2: FeatureByteSpan

    @inline(__always)
    func isEmpty() -> Bool {
        leftID1.isEmpty() && rightID0.isEmpty()
    }
}

/// Japanese linear model feature extractor (`JapaneseFeatureExtractor`, version 3).
struct FeatureExtractor: Sendable {
    private static let scratchBufferCapacity = 1024
    private static let maxInlinePronBytes = 512
    private static let dummyInt32: Int32 = -1

    private static let spanSQL = FeatureByteSpan.fromStatic("SQL")
    private static let spanLL = FeatureByteSpan.fromStatic("LL")
    private static let spanSQRL = FeatureByteSpan.fromStatic("SQRL")
    private static let spanLRL = FeatureByteSpan.fromStatic("LRL")
    private static let spanCntSNum = FeatureByteSpan.fromStatic("CNT_S_NUM")
    private static let spanCntSSuf = FeatureByteSpan.fromStatic("CNT_S_SUF")
    private static let spanASWD = FeatureByteSpan.fromStatic("ASWD")
    private static let spanLSEQ = FeatureByteSpan.fromStatic("LSEQ")

    private static let hashSQL = FarmHash.hash32String("SQL")
    private static let hashLL = FarmHash.hash32String("LL")
    private static let hashSQRL = FarmHash.hash32String("SQRL")
    private static let hashLRL = FarmHash.hash32String("LRL")
    private static let hashCntSNum = FarmHash.hash32String("CNT_S_NUM")
    private static let hashCntSSuf = FarmHash.hash32String("CNT_S_SUF")
    private static let hashASWD = FarmHash.hash32String("ASWD")
    private static let hashLSEQ = FarmHash.hash32String("LSEQ")

    private static let spanColon = FeatureByteSpan.fromStatic(":")
    private static let spanSlash = FeatureByteSpan.fromStatic("/")
    private static let spanPlus = FeatureByteSpan.fromStatic("+")
    private static let spanPlusSandhi = FeatureByteSpan.fromStatic("+S")

    let indexer: FeatureIndexer
    let leftContextWidth: Int
    let version: Int
    let salientDashTokens: MarisaTrie?

    init(table: FlatTable) throws {
        guard let configTable = table.table(0),
              let indexerTable = table.table(1) else {
            throw MecariError.invalidModelFormat("feature extractor sections missing")
        }
        self.indexer = try FeatureIndexer(table: indexerTable)
        self.leftContextWidth = Int(configTable.uint32(0))
        self.version = Int(configTable.uint32(2))
        if let trieBytes = configTable.bytes(1), trieBytes.isEmpty != true {
            self.salientDashTokens = try MarisaTrie(bytes: trieBytes)
        } else {
            self.salientDashTokens = nil
        }
    }

    struct GlobalContext: Sendable {
        let letters: FastCodePointDistances
        let salient: SubstringDistances
    }

    func analyzeGlobal(_ lattice: Lattice) -> GlobalContext {
        let text = lattice.text
        return GlobalContext(
            letters: FastCodePointDistances(text: text),
            salient: SubstringDistances(trie: salientDashTokens, text: text)
        )
    }

    /// Scores every non-deleted node in `lattice` for full diagnostic lattice dumps and direct unit tests.
    func scoreAll(_ lattice: inout Lattice) {
        let nodeCount = lattice.nodes.count
        if nodeCount <= 2 {
            return
        }
        let global = analyzeGlobal(lattice)
        let text = lattice.text
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.scratchBufferCapacity) { scratchBuffer in
            guard let scratchBase = scratchBuffer.baseAddress else {
                return
            }
            Self.withPinnedFeatureContext(text: text, letters: global.letters) { pinned in
                for nodeID in 2..<nodeCount where lattice.nodes[nodeID].deleted != true {
                    var accumulator = FeatureScoreAccumulator(indexer: indexer)
                    populateNodeFeatures(
                        in: lattice,
                        pinned: pinned,
                        nodeID: nodeID,
                        salient: global.salient,
                        scratchBase: scratchBase,
                        scratchCapacity: scratchBuffer.count,
                        into: &accumulator
                    )
                    lattice.nodes[nodeID].score = accumulator.score
                }
            }
        }
    }

    /// Scores only reachable nodes inside ambiguous cut-point spans (`UnreachableNodes` + `AmbiguousSpansRange`).
    func scoreAmbiguous(_ lattice: inout Lattice) {
        let latticeSize = lattice.size()
        let nodeCount = lattice.nodes.count
        if latticeSize == 0 || nodeCount <= 2 {
            return
        }
        let reachabilityCapacity = nodeCount + (latticeSize + 1)
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: reachabilityCapacity) { reachBuffer in
            guard let reachBase = reachBuffer.baseAddress else {
                return
            }
            let nodeReachable = reachBase
            let boundaryForwardReachable = reachBase.advanced(by: nodeCount)
            if Self.populateReachability(
                in: lattice,
                latticeSize: latticeSize,
                nodeCount: nodeCount,
                nodeReachable: nodeReachable,
                boundaryForwardReachable: boundaryForwardReachable
            ) != true {
                return
            }
            let ambiguousSpans = Self.collectAmbiguousSpans(
                in: lattice,
                latticeSize: latticeSize,
                nodeReachable: UnsafePointer(nodeReachable)
            )
            if ambiguousSpans.isEmpty {
                return
            }
            scoreReachableAmbiguousNodes(
                in: &lattice,
                ambiguousSpans: ambiguousSpans,
                nodeReachable: UnsafePointer(nodeReachable)
            )
        }
    }

    private func scoreReachableAmbiguousNodes(
        in lattice: inout Lattice,
        ambiguousSpans: [(Int, Int)],
        nodeReachable: UnsafePointer<UInt8>
    ) {
        let global = analyzeGlobal(lattice)
        let text = lattice.text
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.scratchBufferCapacity) { scratchBuffer in
            guard let scratchBase = scratchBuffer.baseAddress else {
                return
            }
            Self.withPinnedFeatureContext(text: text, letters: global.letters) { pinned in
                for span in ambiguousSpans {
                    for beginPos in span.0..<span.1 {
                        let countAtBegin = lattice.beginNodes[beginPos].count
                        for slot in 0..<countAtBegin {
                            let nodeID = lattice.beginNodes[beginPos][slot]
                            if nodeReachable[nodeID] == 0 || lattice.nodes[nodeID].deleted {
                                continue
                            }
                            var accumulator = FeatureScoreAccumulator(indexer: indexer)
                            populateNodeFeatures(
                                in: lattice,
                                pinned: pinned,
                                nodeID: nodeID,
                                salient: global.salient,
                                scratchBase: scratchBase,
                                scratchCapacity: scratchBuffer.count,
                                into: &accumulator
                            )
                            lattice.nodes[nodeID].score = accumulator.score
                        }
                    }
                }
            }
        }
    }

    // MARK: - Reachability & Ambiguous Span Pruning

    @inline(__always)
    private static func hasReachablePredecessor(
        in lattice: Lattice,
        rightID: Int,
        nodeReachable: UnsafePointer<UInt8>,
        boundaryForwardReachable: UnsafePointer<UInt8>
    ) -> Bool {
        if lattice.isFullyConnectedLeft(rightID) {
            let beginPos = lattice.nodes[rightID].begin
            return boundaryForwardReachable[beginPos] != 0
        }
        for leftID in lattice.nodes[rightID].prevConstraints {
            if nodeReachable[leftID] != 0 {
                return true
            }
        }
        return false
    }

    private static func populateReachability(
        in lattice: Lattice,
        latticeSize: Int,
        nodeCount: Int,
        nodeReachable: UnsafeMutablePointer<UInt8>,
        boundaryForwardReachable: UnsafeMutablePointer<UInt8>
    ) -> Bool {
        nodeReachable.initialize(repeating: 0, count: nodeCount)
        boundaryForwardReachable.initialize(repeating: 0, count: latticeSize + 1)
        if lattice.nodes[lattice.bos].deleted {
            return false
        }
        nodeReachable[lattice.bos] = 1
        boundaryForwardReachable[0] = 1

        for endPos in 1...latticeSize {
            let endingNodes = lattice.endNodes[endPos]
            var anyReachableAtEnd = false
            for rightID in endingNodes {
                if rightID == lattice.bos || lattice.nodes[rightID].deleted {
                    continue
                }
                if hasReachablePredecessor(
                    in: lattice,
                    rightID: rightID,
                    nodeReachable: UnsafePointer(nodeReachable),
                    boundaryForwardReachable: UnsafePointer(boundaryForwardReachable)
                ) {
                    nodeReachable[rightID] = 1
                    anyReachableAtEnd = true
                }
            }
            if anyReachableAtEnd {
                boundaryForwardReachable[endPos] = 1
            }
        }

        if lattice.nodes[lattice.eos].deleted {
            return false
        }
        if hasReachablePredecessor(
            in: lattice,
            rightID: lattice.eos,
            nodeReachable: UnsafePointer(nodeReachable),
            boundaryForwardReachable: UnsafePointer(boundaryForwardReachable)
        ) != true {
            return false
        }
        nodeReachable[lattice.eos] = 1

        var endPos = latticeSize
        while 0 <= endPos {
            let rightNodes = lattice.beginNodes[endPos]
            var hasUnconstrainedReachableRight = false
            for rightID in rightNodes {
                if nodeReachable[rightID] != 0 && lattice.isFullyConnectedLeft(rightID) {
                    hasUnconstrainedReachableRight = true
                    break
                }
            }
            if hasUnconstrainedReachableRight != true {
                for leftID in lattice.endNodes[endPos] where nodeReachable[leftID] != 0 {
                    var hasValidForwardEdge = false
                    for rightID in rightNodes {
                        if nodeReachable[rightID] != 0 && lattice.hasEdge(from: leftID, to: rightID) {
                            hasValidForwardEdge = true
                            break
                        }
                    }
                    if hasValidForwardEdge != true {
                        nodeReachable[leftID] = 0
                    }
                }
            }
            endPos -= 1
        }

        return nodeReachable[lattice.bos] != 0
    }

    @inline(__always)
    private static func hasMultipleReachableStarts(
        in lattice: Lattice,
        at position: Int,
        nodeReachable: UnsafePointer<UInt8>
    ) -> Bool {
        var foundFirst = false
        for nodeID in lattice.beginNodes[position] where nodeReachable[nodeID] != 0 {
            if foundFirst {
                return true
            }
            foundFirst = true
        }
        return false
    }

    private static func collectAmbiguousSpans(
        in lattice: Lattice,
        latticeSize: Int,
        nodeReachable: UnsafePointer<UInt8>
    ) -> [(Int, Int)] {
        var position = 0
        var internalFromPreceding = 0
        var internalFromHere = 0

        func verifyCutPointAndAdvance(at pos: Int) -> Bool {
            var isCutPoint = true
            var maxEnd = pos + 1
            for nodeID in lattice.beginNodes[pos] where nodeReachable[nodeID] != 0 {
                let nodeEnd = lattice.nodes[nodeID].end
                if maxEnd < nodeEnd {
                    maxEnd = nodeEnd
                }
                if isCutPoint && lattice.isFullyConnectedLeft(nodeID) != true {
                    isCutPoint = false
                }
            }
            internalFromHere = maxEnd - (pos + 1)
            return isCutPoint
        }

        func advanceToNextCutPoint() -> Int {
            while true {
                position += 1
                if latticeSize <= position {
                    return position
                }
                if internalFromPreceding == 0 && internalFromHere == 0 {
                    if verifyCutPointAndAdvance(at: position) {
                        return position
                    }
                } else {
                    if internalFromPreceding < internalFromHere {
                        internalFromPreceding = internalFromHere - 1
                    } else {
                        internalFromPreceding -= 1
                    }
                    var maxEnd = position + 1
                    for nodeID in lattice.beginNodes[position] where nodeReachable[nodeID] != 0 {
                        let nodeEnd = lattice.nodes[nodeID].end
                        if maxEnd < nodeEnd {
                            maxEnd = nodeEnd
                        }
                    }
                    internalFromHere = maxEnd - (position + 1)
                }
            }
        }

        let firstCutPoint = if verifyCutPointAndAdvance(at: 0) {
            0
        } else {
            advanceToNextCutPoint()
        }

        var spans: [(Int, Int)] = []
        var currentCut = firstCutPoint
        while currentCut < latticeSize {
            let nextCut = advanceToNextCutPoint()
            if hasMultipleReachableStarts(
                in: lattice,
                at: currentCut,
                nodeReachable: nodeReachable
            ) {
                let spanCount = spans.count
                if 0 < spanCount && spans[spanCount - 1].1 == currentCut {
                    spans[spanCount - 1].1 = nextCut
                } else {
                    spans.append((currentCut, nextCut))
                }
            }
            currentCut = nextCut
        }
        return spans
    }

    // MARK: - Pinned Buffer Borrowing

    @inline(__always)
    private static func withPinnedTextPointers<Result>(
        text: MecariText,
        _ body: (UnsafePointer<UInt8>, UnsafePointer<Int>, UnsafePointer<UInt8>) -> Result
    ) -> Result {
        text.utf8.withUnsafeBufferPointer { utf8Buffer in
            let utf8Ptr = if let base = utf8Buffer.baseAddress {
                base
            } else {
                FeatureByteSpan.empty.base
            }
            return text.offsets.withUnsafeBufferPointer { offsetsBuffer in
                guard let offsetsPtr = offsetsBuffer.baseAddress else {
                    fatalError("MecariText offsets buffer must contain sentinel entry")
                }
                return text.categories.withUnsafeBufferPointer { categoriesBuffer in
                    guard let categoriesPtr = categoriesBuffer.baseAddress else {
                        fatalError("MecariText categories buffer must contain sentinel entry")
                    }
                    return body(utf8Ptr, offsetsPtr, categoriesPtr)
                }
            }
        }
    }

    @inline(__always)
    private static func withPinnedLetterPointers<Result>(
        letters: FastCodePointDistances,
        _ body: (UnsafePointer<Int32>, UnsafePointer<Int32>, Bool) -> Result
    ) -> Result {
        if letters.isEmpty() {
            return withUnsafePointer(to: Self.dummyInt32) { dummyPtr in
                body(dummyPtr, dummyPtr, false)
            }
        }
        return letters.left.withUnsafeBufferPointer { leftBuffer in
            return letters.right.withUnsafeBufferPointer { rightBuffer in
                guard let leftPtr = leftBuffer.baseAddress,
                      let rightPtr = rightBuffer.baseAddress else {
                    return withUnsafePointer(to: Self.dummyInt32) { dummyPtr in
                        body(dummyPtr, dummyPtr, false)
                    }
                }
                return body(leftPtr, rightPtr, true)
            }
        }
    }

    @inline(__always)
    private static func withPinnedFeatureContext<Result>(
        text: MecariText,
        letters: FastCodePointDistances,
        _ body: (PinnedFeatureContext) -> Result
    ) -> Result {
        let total = text.count()
        return withPinnedTextPointers(text: text) { utf8Ptr, offsetsPtr, categoriesPtr in
            withPinnedLetterPointers(letters: letters) { leftPtr, rightPtr, hasLetters in
                let context = PinnedFeatureContext(
                    utf8Base: utf8Ptr,
                    offsetsBase: offsetsPtr,
                    categoriesBase: categoriesPtr,
                    lettersLeftBase: leftPtr,
                    lettersRightBase: rightPtr,
                    latticeSize: total,
                    hasLetters: hasLetters
                )
                return body(context)
            }
        }
    }

    // MARK: - Static Feature Labels

    @inline(__always)
    func longestPrev(_ lattice: Lattice, of nodeID: Int) -> Int? {
        let candidate = lattice.longestEnd[lattice.nodes[nodeID].begin]
        if candidate < 0 || candidate == lattice.bos {
            return nil
        }
        return candidate
    }

    @inline(__always)
    func longestNext(_ lattice: Lattice, of nodeID: Int) -> Int? {
        let candidate = lattice.longestBegin[lattice.nodes[nodeID].end]
        if candidate < 0 || candidate == lattice.eos {
            return nil
        }
        return candidate
    }

    @inline(__always)
    private func semioticTypeStatic(_ lattice: Lattice, nodeID: Int) -> StaticString {
        let node = lattice.nodes[nodeID]
        let type = SemioticType(rawValue: node.semioticType) ?? .none
        if 1 <= version
            && type == .integer
            && (node.end - node.surfaceBegin) == 1
            && NumberVerbalization.isDigitArabicOrKanji(lattice.text.scalars[node.surfaceBegin]) {
            return "INTEGER_OR_DIGIT"
        }
        switch type {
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
            return if 2 <= version { "DIGITS_S" } else { "DIGITS" }
        case .digitsZeroReiS:
            return if 2 <= version { "DIGITS_ZERO_REI_S" } else { "DIGITS_ZERO_REI" }
        case .digitsZeroMaruS:
            return if 2 <= version { "DIGITS_ZERO_MARU_S" } else { "DIGITS_ZERO_MARU" }
        case .decimalS:
            return if 2 <= version { "DECIMAL_S" } else { "DECIMAL" }
        case .basePrefixedDigits:
            return "BASE_PREFIXED_DIGITS"
        case .yearsList:
            return "YEARS_LIST"
        }
    }

    @inline(__always)
    private func semioticTypeSpan(_ lattice: Lattice, nodeID: Int) -> FeatureByteSpan {
        FeatureByteSpan.fromStatic(semioticTypeStatic(lattice, nodeID: nodeID))
    }

    func semioticTypeString(_ lattice: Lattice, nodeID: Int) -> String {
        let span = semioticTypeSpan(lattice, nodeID: nodeID)
        let bytes = UnsafeBufferPointer(
            start: span.base,
            count: span.count
        )
        return String(decoding: bytes, as: UTF8.self)
    }

    @inline(__always)
    private static func urlSpanTypeFeatureSpan(_ type: URLSpanType) -> FeatureByteSpan {
        switch type {
        case .none:
            return FeatureByteSpan.fromStatic("NONE")
        case .urlScheme:
            return FeatureByteSpan.fromStatic("URL_SCHEME")
        case .urlUser:
            return FeatureByteSpan.fromStatic("URL_USER")
        case .urlDomain:
            return FeatureByteSpan.fromStatic("URL_DOMAIN")
        case .urlIP:
            return FeatureByteSpan.fromStatic("URL_IP")
        case .urlMAC:
            return FeatureByteSpan.fromStatic("URL_MAC")
        case .urlPort:
            return FeatureByteSpan.fromStatic("URL_PORT")
        case .urlPathQueryFragment:
            return FeatureByteSpan.fromStatic("URL_PATH_QUERY_FRAGMENT")
        }
    }

    @inline(__always)
    private static func ratioBucketStatic(vowels: Int, consonants: Int) -> StaticString {
        if vowels == 0 {
            return "0"
        }
        if consonants == 0 {
            return "inf"
        }
        if vowels == consonants {
            return "1"
        }
        if consonants < vowels {
            let numerator = consonants
            let denominator = vowels
            switch true {
            case (numerator * 6) <= denominator:
                return "1 + (0, 1/6]"
            case (numerator * 5) <= denominator:
                return "1 + (1/6, 1/5]"
            case (numerator * 4) <= denominator:
                return "1 + (1/5, 1/4]"
            case (numerator * 3) <= denominator:
                return "1 + (1/4, 1/3]"
            case (numerator * 2) <= denominator:
                return "1 + (1/3, 1/2]"
            case (numerator * 3) <= (2 * denominator):
                return "1 + (1/2, 2/3]"
            case (numerator * 4) <= (3 * denominator):
                return "1 + (2/3, 3/4]"
            case (numerator * 5) <= (4 * denominator):
                return "1 + (3/4, 4/5]"
            case (numerator * 6) <= (5 * denominator):
                return "1 + (4/5, 5/6]"
            default:
                return "1 + (5/6, 1]"
            }
        }
        let numerator = vowels
        let denominator = consonants
        switch true {
        case (numerator * 6) <= denominator:
            return "(0, 1/6]"
        case (numerator * 5) <= denominator:
            return "(1/6, 1/5]"
        case (numerator * 4) <= denominator:
            return "(1/5, 1/4]"
        case (numerator * 3) <= denominator:
            return "(1/4, 1/3]"
        case (numerator * 2) <= denominator:
            return "(1/3, 1/2]"
        case (numerator * 3) <= (2 * denominator):
            return "(1/2, 2/3]"
        case (numerator * 4) <= (3 * denominator):
            return "(2/3, 3/4]"
        case (numerator * 5) <= (4 * denominator):
            return "(3/4, 4/5]"
        case (numerator * 6) <= (5 * denominator):
            return "(4/5, 5/6]"
        default:
            return "(5/6, 1]"
        }
    }

    static func ratioBucket(vowels: Int, consonants: Int) -> String {
        let span = FeatureByteSpan.fromStatic(
            ratioBucketStatic(
                vowels: vowels,
                consonants: consonants
            )
        )
        let bytes = UnsafeBufferPointer(
            start: span.base,
            count: span.count
        )
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Scratch Key Writers

    @inline(__always)
    private static func copySpan(
        _ dst: UnsafeMutablePointer<UInt8>,
        at offset: Int,
        _ span: FeatureByteSpan
    ) -> Int {
        if 0 < span.count {
            dst.advanced(by: offset).update(from: span.base, count: span.count)
        }
        return offset + span.count
    }

    @inline(never)
    private static func writeLargeNonNegativeDecimal(
        _ dst: UnsafeMutablePointer<UInt8>,
        at offset: Int,
        _ value: Int
    ) -> Int {
        var remaining = value
        var digitCount = 0
        while 0 < remaining {
            let next = remaining / 10
            let digit = remaining - (next * 10)
            dst[offset + digitCount] = UInt8(ascii: "0") + UInt8(digit)
            digitCount += 1
            remaining = next
        }
        var left = 0
        var right = digitCount - 1
        while left < right {
            let temp = dst[offset + left]
            dst[offset + left] = dst[offset + right]
            dst[offset + right] = temp
            left += 1
            right -= 1
        }
        return offset + digitCount
    }

    @inline(__always)
    private static func writeNonNegativeDecimal(
        _ dst: UnsafeMutablePointer<UInt8>,
        at offset: Int,
        _ value: Int
    ) -> Int {
        if value < 10 {
            dst[offset] = UInt8(ascii: "0") + UInt8(value)
            return offset + 1
        }
        if value < 100 {
            let tens = value / 10
            let ones = value - (tens * 10)
            dst[offset + 0] = UInt8(ascii: "0") + UInt8(tens)
            dst[offset + 1] = UInt8(ascii: "0") + UInt8(ones)
            return offset + 2
        }
        return writeLargeNonNegativeDecimal(dst, at: offset, value)
    }

    @inline(__always)
    private static func writeSignedDecimal(
        _ dst: UnsafeMutablePointer<UInt8>,
        at offset: Int,
        _ value: Int
    ) -> Int {
        if value < 0 {
            dst[offset] = UInt8(ascii: "-")
            return writeNonNegativeDecimal(dst, at: offset + 1, -1 * value)
        }
        return writeNonNegativeDecimal(dst, at: offset, value)
    }

    @inline(never)
    private static func emitOversized2<Accumulator: FeatureAccumulating>(
        _ value: Float,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count
        var fallback = [UInt8](repeating: 0, count: total)
        fallback.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return
            }
            var pos = copySpan(base, at: 0, p0)
            pos = copySpan(base, at: pos, p1)
            sink.addFeatureBytes(value, keyBase: UnsafePointer(base), keyCount: pos)
        }
    }

    @inline(never)
    private static func emitOversized3<Accumulator: FeatureAccumulating>(
        _ value: Float,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count
        var fallback = [UInt8](repeating: 0, count: total)
        fallback.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return
            }
            var pos = copySpan(base, at: 0, p0)
            pos = copySpan(base, at: pos, p1)
            pos = copySpan(base, at: pos, p2)
            sink.addFeatureBytes(value, keyBase: UnsafePointer(base), keyCount: pos)
        }
    }

    @inline(never)
    private static func emitOversized4<Accumulator: FeatureAccumulating>(
        _ value: Float,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        _ p3: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count + p3.count
        var fallback = [UInt8](repeating: 0, count: total)
        fallback.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return
            }
            var pos = copySpan(base, at: 0, p0)
            pos = copySpan(base, at: pos, p1)
            pos = copySpan(base, at: pos, p2)
            pos = copySpan(base, at: pos, p3)
            sink.addFeatureBytes(value, keyBase: UnsafePointer(base), keyCount: pos)
        }
    }

    @inline(never)
    private static func emitOversized6<Accumulator: FeatureAccumulating>(
        _ value: Float,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        _ p3: FeatureByteSpan,
        _ p4: FeatureByteSpan,
        _ p5: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count + p3.count + p4.count + p5.count
        var fallback = [UInt8](repeating: 0, count: total)
        fallback.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return
            }
            var pos = copySpan(base, at: 0, p0)
            pos = copySpan(base, at: pos, p1)
            pos = copySpan(base, at: pos, p2)
            pos = copySpan(base, at: pos, p3)
            pos = copySpan(base, at: pos, p4)
            pos = copySpan(base, at: pos, p5)
            sink.addFeatureBytes(value, keyBase: UnsafePointer(base), keyCount: pos)
        }
    }

    @inline(never)
    private static func emitOversized8<Accumulator: FeatureAccumulating>(
        _ value: Float,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        _ p3: FeatureByteSpan,
        _ p4: FeatureByteSpan,
        _ p5: FeatureByteSpan,
        _ p6: FeatureByteSpan,
        _ p7: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count + p3.count + p4.count + p5.count + p6.count + p7.count
        var fallback = [UInt8](repeating: 0, count: total)
        fallback.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return
            }
            var pos = copySpan(base, at: 0, p0)
            pos = copySpan(base, at: pos, p1)
            pos = copySpan(base, at: pos, p2)
            pos = copySpan(base, at: pos, p3)
            pos = copySpan(base, at: pos, p4)
            pos = copySpan(base, at: pos, p5)
            pos = copySpan(base, at: pos, p6)
            pos = copySpan(base, at: pos, p7)
            sink.addFeatureBytes(value, keyBase: UnsafePointer(base), keyCount: pos)
        }
    }

    @inline(__always)
    private static func emit2<Accumulator: FeatureAccumulating>(
        _ value: Float,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count
        if keyCapacity < total {
            emitOversized2(value, p0, p1, into: &sink)
            return
        }
        var pos = copySpan(keyBase, at: 0, p0)
        pos = copySpan(keyBase, at: pos, p1)
        sink.addFeatureBytes(value, keyBase: UnsafePointer(keyBase), keyCount: pos)
    }

    @inline(__always)
    private static func emit3<Accumulator: FeatureAccumulating>(
        _ value: Float,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count
        if keyCapacity < total {
            emitOversized3(value, p0, p1, p2, into: &sink)
            return
        }
        var pos = copySpan(keyBase, at: 0, p0)
        pos = copySpan(keyBase, at: pos, p1)
        pos = copySpan(keyBase, at: pos, p2)
        sink.addFeatureBytes(value, keyBase: UnsafePointer(keyBase), keyCount: pos)
    }

    @inline(__always)
    private static func emit4<Accumulator: FeatureAccumulating>(
        _ value: Float,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        _ p3: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count + p3.count
        if keyCapacity < total {
            emitOversized4(value, p0, p1, p2, p3, into: &sink)
            return
        }
        var pos = copySpan(keyBase, at: 0, p0)
        pos = copySpan(keyBase, at: pos, p1)
        pos = copySpan(keyBase, at: pos, p2)
        pos = copySpan(keyBase, at: pos, p3)
        sink.addFeatureBytes(value, keyBase: UnsafePointer(keyBase), keyCount: pos)
    }

    @inline(__always)
    private static func emit6<Accumulator: FeatureAccumulating>(
        _ value: Float,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        _ p3: FeatureByteSpan,
        _ p4: FeatureByteSpan,
        _ p5: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count + p3.count + p4.count + p5.count
        if keyCapacity < total {
            emitOversized6(value, p0, p1, p2, p3, p4, p5, into: &sink)
            return
        }
        var pos = copySpan(keyBase, at: 0, p0)
        pos = copySpan(keyBase, at: pos, p1)
        pos = copySpan(keyBase, at: pos, p2)
        pos = copySpan(keyBase, at: pos, p3)
        pos = copySpan(keyBase, at: pos, p4)
        pos = copySpan(keyBase, at: pos, p5)
        sink.addFeatureBytes(value, keyBase: UnsafePointer(keyBase), keyCount: pos)
    }

    @inline(__always)
    private static func emit8<Accumulator: FeatureAccumulating>(
        _ value: Float,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        _ p0: FeatureByteSpan,
        _ p1: FeatureByteSpan,
        _ p2: FeatureByteSpan,
        _ p3: FeatureByteSpan,
        _ p4: FeatureByteSpan,
        _ p5: FeatureByteSpan,
        _ p6: FeatureByteSpan,
        _ p7: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        let total = p0.count + p1.count + p2.count + p3.count + p4.count + p5.count + p6.count + p7.count
        if keyCapacity < total {
            emitOversized8(value, p0, p1, p2, p3, p4, p5, p6, p7, into: &sink)
            return
        }
        var pos = copySpan(keyBase, at: 0, p0)
        pos = copySpan(keyBase, at: pos, p1)
        pos = copySpan(keyBase, at: pos, p2)
        pos = copySpan(keyBase, at: pos, p3)
        pos = copySpan(keyBase, at: pos, p4)
        pos = copySpan(keyBase, at: pos, p5)
        pos = copySpan(keyBase, at: pos, p6)
        pos = copySpan(keyBase, at: pos, p7)
        sink.addFeatureBytes(value, keyBase: UnsafePointer(keyBase), keyCount: pos)
    }

    @inline(__always)
    private static func emitPrehashedConstant<Accumulator: FeatureAccumulating>(
        _ value: Float,
        hash: UInt32,
        span: FeatureByteSpan,
        into sink: inout Accumulator
    ) {
        sink.addPrehashedFeature(
            value,
            hash: hash,
            keyBase: span.base,
            keyCount: span.count
        )
    }

    // MARK: - Character N-Grams (Unrolled Inner vs Hoisted Boundary)

    @inline(__always)
    private static func emitCharacterNGramPair<Accumulator: FeatureAccumulating>(
        pinned: PinnedFeatureContext,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        surfacePrefix: StaticString,
        categoryPrefix: StaticString,
        begin: Int,
        end: Int,
        into sink: inout Accumulator
    ) {
        emit2(
            0.1,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            FeatureByteSpan.fromStatic(surfacePrefix),
            pinned.textSpan(from: begin, to: end),
            into: &sink
        )
        emit2(
            0.1,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            FeatureByteSpan.fromStatic(categoryPrefix),
            pinned.categorySpan(from: begin, to: end),
            into: &sink
        )
    }

    @inline(__always)
    private static func emitInnerBeginCharacterNGramsWidth2<Accumulator: FeatureAccumulating>(
        pinned: PinnedFeatureContext,
        nodeBegin: Int,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        let bM2 = nodeBegin - 2
        let bM1 = nodeBegin - 1
        let b0 = nodeBegin
        let bP1 = nodeBegin + 1
        let bP2 = nodeBegin + 2
        let bP3 = nodeBegin + 3

        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS-2_1:",
            categoryPrefix: "BCS-2_1:",
            begin: bM2,
            end: bM1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS-2_2:",
            categoryPrefix: "BCS-2_2:",
            begin: bM2,
            end: b0,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS-2_3:",
            categoryPrefix: "BCS-2_3:",
            begin: bM2,
            end: bP1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS-1_1:",
            categoryPrefix: "BCS-1_1:",
            begin: bM1,
            end: b0,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS-1_2:",
            categoryPrefix: "BCS-1_2:",
            begin: bM1,
            end: bP1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS-1_3:",
            categoryPrefix: "BCS-1_3:",
            begin: bM1,
            end: bP2,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS0_1:",
            categoryPrefix: "BCS0_1:",
            begin: b0,
            end: bP1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS0_2:",
            categoryPrefix: "BCS0_2:",
            begin: b0,
            end: bP2,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "BSS0_3:",
            categoryPrefix: "BCS0_3:",
            begin: b0,
            end: bP3,
            into: &sink
        )
    }

    @inline(__always)
    private static func emitInnerEndCharacterNGrams<Accumulator: FeatureAccumulating>(
        pinned: PinnedFeatureContext,
        nodeEnd: Int,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        let eM2 = nodeEnd - 2
        let eM1 = nodeEnd - 1
        let e0 = nodeEnd
        let eP1 = nodeEnd + 1
        let eP2 = nodeEnd + 2
        let eP3 = nodeEnd + 3

        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS-2_1:",
            categoryPrefix: "ECS-2_1:",
            begin: eM2,
            end: eM1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS-2_2:",
            categoryPrefix: "ECS-2_2:",
            begin: eM2,
            end: e0,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS-2_3:",
            categoryPrefix: "ECS-2_3:",
            begin: eM2,
            end: eP1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS-1_1:",
            categoryPrefix: "ECS-1_1:",
            begin: eM1,
            end: e0,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS-1_2:",
            categoryPrefix: "ECS-1_2:",
            begin: eM1,
            end: eP1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS-1_3:",
            categoryPrefix: "ECS-1_3:",
            begin: eM1,
            end: eP2,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS0_1:",
            categoryPrefix: "ECS0_1:",
            begin: e0,
            end: eP1,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS0_2:",
            categoryPrefix: "ECS0_2:",
            begin: e0,
            end: eP2,
            into: &sink
        )
        emitCharacterNGramPair(
            pinned: pinned,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            surfacePrefix: "ESS0_3:",
            categoryPrefix: "ECS0_3:",
            begin: e0,
            end: eP3,
            into: &sink
        )
    }

    private static func emitBoundaryCharacterNGrams<Accumulator: FeatureAccumulating>(
        pinned: PinnedFeatureContext,
        anchor: Int,
        minBegin: Int,
        leadByte: UInt8,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        let startBegin = max(minBegin, 0)
        let lastValidEnd = pinned.latticeSize - 1
        if lastValidEnd < (startBegin + 1) {
            return
        }
        var prefixBytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            leadByte, UInt8(ascii: "S"), UInt8(ascii: "S"), 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0
        )
        withUnsafeMutableBytes(of: &prefixBytes) { rawPrefix in
            guard let rawBase = rawPrefix.baseAddress else {
                return
            }
            let prefixPtr = rawBase.assumingMemoryBound(to: UInt8.self)
            for begin in startBegin...anchor {
                let maxEnd = min(begin + 3, lastValidEnd)
                if maxEnd < (begin + 1) {
                    continue
                }
                let afterRel = writeSignedDecimal(prefixPtr, at: 3, begin - anchor)
                prefixPtr[afterRel] = UInt8(ascii: "_")
                let lenPos = afterRel + 1
                prefixPtr[lenPos + 1] = UInt8(ascii: ":")
                let prefixLen = lenPos + 2
                for end in (begin + 1)...maxEnd {
                    prefixPtr[lenPos] = UInt8(ascii: "0") + UInt8(end - begin)
                    prefixPtr[1] = UInt8(ascii: "S")
                    let prefixSpan = FeatureByteSpan(
                        base: UnsafePointer(prefixPtr),
                        count: prefixLen
                    )
                    emit2(
                        0.1,
                        keyBase: keyBase,
                        keyCapacity: keyCapacity,
                        prefixSpan,
                        pinned.textSpan(from: begin, to: end),
                        into: &sink
                    )
                    prefixPtr[1] = UInt8(ascii: "C")
                    emit2(
                        0.1,
                        keyBase: keyBase,
                        keyCapacity: keyCapacity,
                        prefixSpan,
                        pinned.categorySpan(from: begin, to: end),
                        into: &sink
                    )
                }
            }
        }
    }

    // MARK: - Context Window Emission (In-Place Focus Reuse)

    @inline(__always)
    private func contextIdentitySpan(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        targetID: Int
    ) -> FeatureByteSpan {
        let target = lattice.nodes[targetID]
        if 3 <= version && target.hasSemioticType() && target.parts.count != 1 {
            return semioticTypeSpan(lattice, nodeID: targetID)
        }
        return pinned.surfaceSpan(of: target)
    }

    @inline(__always)
    private func buildContextWindow(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        nodeID: Int
    ) -> NodeContextWindow {
        var window = NodeContextWindow(
            leftID0: FeatureByteSpan.empty,
            leftID1: FeatureByteSpan.empty,
            leftCat1: FeatureByteSpan.empty,
            rightID0: FeatureByteSpan.empty,
            rightCat0: FeatureByteSpan.empty,
            rightID1: FeatureByteSpan.empty,
            rightID2: FeatureByteSpan.empty
        )

        if let prev1 = longestPrev(lattice, of: nodeID) {
            let prev1Node = lattice.nodes[prev1]
            window.leftID1 = contextIdentitySpan(in: lattice, pinned: pinned, targetID: prev1)
            window.leftCat1 = pinned.categorySpan(from: prev1Node.begin, to: prev1Node.end)
            if let prev2 = longestPrev(lattice, of: prev1) {
                window.leftID0 = contextIdentitySpan(in: lattice, pinned: pinned, targetID: prev2)
            }
        }

        if let next0 = longestNext(lattice, of: nodeID) {
            let next0Node = lattice.nodes[next0]
            window.rightID0 = contextIdentitySpan(in: lattice, pinned: pinned, targetID: next0)
            window.rightCat0 = pinned.categorySpan(from: next0Node.begin, to: next0Node.end)
            if let next1 = longestNext(lattice, of: next0) {
                window.rightID1 = contextIdentitySpan(in: lattice, pinned: pinned, targetID: next1)
                if let next2 = longestNext(lattice, of: next1) {
                    window.rightID2 = contextIdentitySpan(in: lattice, pinned: pinned, targetID: next2)
                }
            }
        }

        return window
    }

    @inline(__always)
    private static func emitPreparedContextWindow<Accumulator: FeatureAccumulating>(
        bufferBase: UnsafeMutablePointer<UInt8>,
        focusLen: Int,
        window: NodeContextWindow,
        into sink: inout Accumulator
    ) {
        bufferBase[5 + focusLen] = UInt8(ascii: "/")
        let tailStart = 6 + focusLen

        if window.leftID1.isEmpty() != true {
            bufferBase[1] = UInt8(ascii: "W")
            bufferBase[2] = UInt8(ascii: "-")
            bufferBase[3] = UInt8(ascii: "1")
            bufferBase[4] = UInt8(ascii: ":")
            let endW = copySpan(bufferBase, at: tailStart, window.leftID1)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase.advanced(by: 1)),
                keyCount: endW - 1
            )

            bufferBase[1] = UInt8(ascii: "C")
            let endC = copySpan(bufferBase, at: tailStart, window.leftCat1)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase.advanced(by: 1)),
                keyCount: endC - 1
            )
        }

        if window.rightID0.isEmpty() != true {
            bufferBase[1] = UInt8(ascii: "W")
            bufferBase[2] = UInt8(ascii: "+")
            bufferBase[3] = UInt8(ascii: "1")
            bufferBase[4] = UInt8(ascii: ":")
            let endW = copySpan(bufferBase, at: tailStart, window.rightID0)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase.advanced(by: 1)),
                keyCount: endW - 1
            )

            bufferBase[1] = UInt8(ascii: "C")
            let endC = copySpan(bufferBase, at: tailStart, window.rightCat0)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase.advanced(by: 1)),
                keyCount: endC - 1
            )
        }

        if window.leftID0.isEmpty() != true {
            bufferBase[0] = UInt8(ascii: "W")
            bufferBase[1] = UInt8(ascii: "2")
            bufferBase[2] = UInt8(ascii: "-")
            bufferBase[3] = UInt8(ascii: "1")
            bufferBase[4] = UInt8(ascii: ":")
            let afterL0 = copySpan(bufferBase, at: tailStart, window.leftID0)
            bufferBase[afterL0] = UInt8(ascii: "/")
            let endL = copySpan(bufferBase, at: afterL0 + 1, window.leftID1)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase),
                keyCount: endL
            )
        }

        if window.rightID1.isEmpty() != true {
            bufferBase[0] = UInt8(ascii: "W")
            bufferBase[1] = UInt8(ascii: "2")
            bufferBase[2] = UInt8(ascii: "+")
            bufferBase[3] = UInt8(ascii: "1")
            bufferBase[4] = UInt8(ascii: ":")
            let afterR0 = copySpan(bufferBase, at: tailStart, window.rightID0)
            bufferBase[afterR0] = UInt8(ascii: "/")
            let afterR1 = copySpan(bufferBase, at: afterR0 + 1, window.rightID1)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase),
                keyCount: afterR1
            )

            if window.rightID2.isEmpty() != true {
                bufferBase[1] = UInt8(ascii: "3")
                bufferBase[afterR1] = UInt8(ascii: "/")
                let afterR2 = copySpan(bufferBase, at: afterR1 + 1, window.rightID2)
                sink.addFeatureBytes(
                    0.5,
                    keyBase: UnsafePointer(bufferBase),
                    keyCount: afterR2
                )
            }
        } else {
            if window.rightID2.isEmpty() != true {
                bufferBase[0] = UInt8(ascii: "W")
                bufferBase[1] = UInt8(ascii: "3")
                bufferBase[2] = UInt8(ascii: "+")
                bufferBase[3] = UInt8(ascii: "1")
                bufferBase[4] = UInt8(ascii: ":")
                let afterR0 = copySpan(bufferBase, at: tailStart, window.rightID0)
                bufferBase[afterR0] = UInt8(ascii: "/")
                let afterR1 = copySpan(bufferBase, at: afterR0 + 1, window.rightID1)
                bufferBase[afterR1] = UInt8(ascii: "/")
                let afterR2 = copySpan(bufferBase, at: afterR1 + 1, window.rightID2)
                sink.addFeatureBytes(
                    0.5,
                    keyBase: UnsafePointer(bufferBase),
                    keyCount: afterR2
                )
            }
        }

        if window.leftID1.isEmpty() != true && window.rightID0.isEmpty() != true {
            bufferBase[0] = UInt8(ascii: "W")
            bufferBase[1] = UInt8(ascii: "2")
            bufferBase[2] = UInt8(ascii: "+")
            bufferBase[3] = UInt8(ascii: "0")
            bufferBase[4] = UInt8(ascii: ":")
            let afterL1 = copySpan(bufferBase, at: tailStart, window.leftID1)
            bufferBase[afterL1] = UInt8(ascii: "/")
            let endLR = copySpan(bufferBase, at: afterL1 + 1, window.rightID0)
            sink.addFeatureBytes(
                0.5,
                keyBase: UnsafePointer(bufferBase),
                keyCount: endLR
            )
        }
    }

    @inline(__always)
    private static func maxContextTailCount(_ window: NodeContextWindow) -> Int {
        let leftMax = window.leftID0.count + 1 + max(window.leftID1.count, window.leftCat1.count)
        let rightMax = max(window.rightID0.count, window.rightCat0.count) + 1 + window.rightID1.count + 1 + window.rightID2.count
        let surroundMax = window.leftID1.count + 1 + window.rightID0.count
        return max(leftMax, max(rightMax, surroundMax))
    }

    @inline(never)
    private static func emitOversizedContextWindow<Accumulator: FeatureAccumulating>(
        focus0: FeatureByteSpan,
        focus1: FeatureByteSpan,
        focus2: FeatureByteSpan,
        focus3: FeatureByteSpan,
        focus4: FeatureByteSpan,
        window: NodeContextWindow,
        into sink: inout Accumulator
    ) {
        let focusLen = focus0.count + focus1.count + focus2.count + focus3.count + focus4.count
        let needed = 6 + focusLen + maxContextTailCount(window)
        var fallback = [UInt8](repeating: 0, count: needed)
        fallback.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return
            }
            var pos = copySpan(base, at: 5, focus0)
            pos = copySpan(base, at: pos, focus1)
            pos = copySpan(base, at: pos, focus2)
            pos = copySpan(base, at: pos, focus3)
            pos = copySpan(base, at: pos, focus4)
            emitPreparedContextWindow(
                bufferBase: base,
                focusLen: focusLen,
                window: window,
                into: &sink
            )
        }
    }

    @inline(__always)
    private static func emitContextWindowSpans<Accumulator: FeatureAccumulating>(
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        focus0: FeatureByteSpan,
        focus1: FeatureByteSpan,
        focus2: FeatureByteSpan,
        focus3: FeatureByteSpan,
        focus4: FeatureByteSpan,
        window: NodeContextWindow,
        into sink: inout Accumulator
    ) {
        if window.isEmpty() {
            return
        }
        let focusLen = focus0.count + focus1.count + focus2.count + focus3.count + focus4.count
        let needed = 6 + focusLen + maxContextTailCount(window)
        if keyCapacity < needed {
            emitOversizedContextWindow(
                focus0: focus0,
                focus1: focus1,
                focus2: focus2,
                focus3: focus3,
                focus4: focus4,
                window: window,
                into: &sink
            )
            return
        }
        var pos = copySpan(keyBase, at: 5, focus0)
        pos = copySpan(keyBase, at: pos, focus1)
        pos = copySpan(keyBase, at: pos, focus2)
        pos = copySpan(keyBase, at: pos, focus3)
        pos = copySpan(keyBase, at: pos, focus4)
        emitPreparedContextWindow(
            bufferBase: keyBase,
            focusLen: focusLen,
            window: window,
            into: &sink
        )
    }

    // MARK: - Core Per-Node Feature Extraction

    func populateFeatures<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        global: GlobalContext,
        into sink: inout Accumulator
    ) {
        let text = lattice.text
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.scratchBufferCapacity) { scratchBuffer in
            guard let scratchBase = scratchBuffer.baseAddress else {
                return
            }
            Self.withPinnedFeatureContext(text: text, letters: global.letters) { pinned in
                populateNodeFeatures(
                    in: lattice,
                    pinned: pinned,
                    nodeID: nodeID,
                    salient: global.salient,
                    scratchBase: scratchBase,
                    scratchCapacity: scratchBuffer.count,
                    into: &sink
                )
            }
        }
    }

    private static func computePronByteCounts(_ parts: [PronPart]) -> (spaceBytes: Int, plainBytes: Int) {
        let partCount = parts.count
        if partCount == 0 {
            return (0, 0)
        }
        if partCount == 1 {
            let len = parts[0].pron.utf8.count
            return (len, len)
        }
        var plainTotal = 0
        for part in parts {
            plainTotal += part.pron.utf8.count
        }
        return (plainTotal + (partCount - 1), plainTotal)
    }

    private static func writePronBytes(
        _ parts: [PronPart],
        into arenaBase: UnsafeMutablePointer<UInt8>
    ) -> (spaceSpan: FeatureByteSpan, plainSpan: FeatureByteSpan, usedBytes: Int) {
        let partCount = parts.count
        if partCount == 0 {
            return (FeatureByteSpan.empty, FeatureByteSpan.empty, 0)
        }
        if partCount == 1 {
            var singlePron = parts[0].pron
            let written = singlePron.withUTF8 { utf8Buf -> Int in
                guard let src = utf8Buf.baseAddress else {
                    return 0
                }
                if 0 < utf8Buf.count {
                    arenaBase.update(from: src, count: utf8Buf.count)
                }
                return utf8Buf.count
            }
            let span = FeatureByteSpan(
                base: UnsafePointer(arenaBase),
                count: written
            )
            return (span, span, written)
        }

        var spaceOffset = 0
        for partIdx in 0..<partCount {
            if 0 < partIdx {
                arenaBase[spaceOffset] = UInt8(ascii: " ")
                spaceOffset += 1
            }
            var partPron = parts[partIdx].pron
            spaceOffset += partPron.withUTF8 { utf8Buf -> Int in
                guard let src = utf8Buf.baseAddress else {
                    return 0
                }
                if 0 < utf8Buf.count {
                    arenaBase.advanced(by: spaceOffset).update(from: src, count: utf8Buf.count)
                }
                return utf8Buf.count
            }
        }
        let plainStart = spaceOffset
        var plainOffset = plainStart
        for partIdx in 0..<partCount {
            var partPron = parts[partIdx].pron
            plainOffset += partPron.withUTF8 { utf8Buf -> Int in
                guard let src = utf8Buf.baseAddress else {
                    return 0
                }
                if 0 < utf8Buf.count {
                    arenaBase.advanced(by: plainOffset).update(from: src, count: utf8Buf.count)
                }
                return utf8Buf.count
            }
        }
        let spaceSpan = FeatureByteSpan(
            base: UnsafePointer(arenaBase),
            count: spaceOffset
        )
        let plainSpan = FeatureByteSpan(
            base: UnsafePointer(arenaBase.advanced(by: plainStart)),
            count: plainOffset - plainStart
        )
        return (spaceSpan, plainSpan, plainOffset)
    }

    @inline(never)
    private func populateNodeFeaturesWithHeapPron<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        nodeID: Int,
        salient: SubstringDistances,
        arenaCapacity: Int,
        scratchBase: UnsafeMutablePointer<UInt8>,
        scratchCapacity: Int,
        into sink: inout Accumulator
    ) {
        var pronArena = [UInt8](repeating: 0, count: arenaCapacity)
        pronArena.withUnsafeMutableBufferPointer { arenaBuf in
            guard let arenaBase = arenaBuf.baseAddress else {
                return
            }
            let prons = Self.writePronBytes(lattice.nodes[nodeID].parts, into: arenaBase)
            populateNodeFeaturesBody(
                in: lattice,
                pinned: pinned,
                nodeID: nodeID,
                salient: salient,
                spacePron: prons.spaceSpan,
                plainPron: prons.plainSpan,
                keyBase: scratchBase,
                keyCapacity: scratchCapacity,
                into: &sink
            )
        }
    }

    private func populateNodeFeatures<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        nodeID: Int,
        salient: SubstringDistances,
        scratchBase: UnsafeMutablePointer<UInt8>,
        scratchCapacity: Int,
        into sink: inout Accumulator
    ) {
        let parts = lattice.nodes[nodeID].parts
        let counts = Self.computePronByteCounts(parts)
        let neededPronArena = if parts.count <= 1 {
            counts.spaceBytes
        } else {
            counts.spaceBytes + counts.plainBytes
        }
        if Self.maxInlinePronBytes < neededPronArena {
            populateNodeFeaturesWithHeapPron(
                in: lattice,
                pinned: pinned,
                nodeID: nodeID,
                salient: salient,
                arenaCapacity: neededPronArena,
                scratchBase: scratchBase,
                scratchCapacity: scratchCapacity,
                into: &sink
            )
            return
        }
        let prons = Self.writePronBytes(parts, into: scratchBase)
        let keyBase = scratchBase.advanced(by: prons.usedBytes)
        let keyCapacity = scratchCapacity - prons.usedBytes
        populateNodeFeaturesBody(
            in: lattice,
            pinned: pinned,
            nodeID: nodeID,
            salient: salient,
            spacePron: prons.spaceSpan,
            plainPron: prons.plainSpan,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            into: &sink
        )
    }

    @inline(__always)
    private static func resolveNodeURLType(
        urlTypes: [URLSpanType],
        pinned: PinnedFeatureContext,
        nodeBegin: Int
    ) -> URLSpanType {
        if urlTypes.isEmpty {
            return .none
        }
        let nonWS = pinned.skipWhitespaces(from: nodeBegin)
        if nonWS < urlTypes.count {
            return urlTypes[nonWS]
        }
        return .none
    }

    private func populateNodeFeaturesBody<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        nodeID: Int,
        salient: SubstringDistances,
        spacePron: FeatureByteSpan,
        plainPron: FeatureByteSpan,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        let node = lattice.nodes[nodeID]
        let surface = pinned.surfaceSpan(of: node)
        let nodeCategories = pinned.categorySpan(from: node.begin, to: node.end)

        Self.emit2(
            1.0,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            FeatureByteSpan.fromStatic("W:"),
            surface,
            into: &sink
        )
        Self.emit2(
            1.0,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            FeatureByteSpan.fromStatic("C:"),
            nodeCategories,
            into: &sink
        )

        let codePoints = node.end - node.begin
        keyBase[0] = UInt8(ascii: "W")
        keyBase[1] = UInt8(ascii: "L")
        keyBase[2] = UInt8(ascii: ":")
        let wlLen = Self.writeNonNegativeDecimal(keyBase, at: 3, codePoints)
        sink.addFeatureBytes(1.0, keyBase: UnsafePointer(keyBase), keyCount: wlLen)

        Self.emitPrehashedConstant(
            Float(Double(codePoints).squareRoot()),
            hash: Self.hashSQL,
            span: Self.spanSQL,
            into: &sink
        )
        Self.emitPrehashedConstant(
            Float(0.5 * Double(codePoints)),
            hash: Self.hashLL,
            span: Self.spanLL,
            into: &sink
        )

        if node.parts.count == 1 || node.hasSemioticType() != true {
            Self.emit2(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("R:"),
                spacePron,
                into: &sink
            )
            Self.emit4(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("WR:"),
                surface,
                Self.spanSlash,
                spacePron,
                into: &sink
            )
            Self.emitPrehashedConstant(
                Float((Double(spacePron.count) / 3.0).squareRoot()),
                hash: Self.hashSQRL,
                span: Self.spanSQRL,
                into: &sink
            )
            Self.emitPrehashedConstant(
                Float((0.5 * Double(spacePron.count)) / 3.0),
                hash: Self.hashLRL,
                span: Self.spanLRL,
                into: &sink
            )
        }

        let latticeSize = pinned.latticeSize
        if leftContextWidth <= node.begin {
            if leftContextWidth == 2 && (node.begin + 4) <= latticeSize {
                Self.emitInnerBeginCharacterNGramsWidth2(
                    pinned: pinned,
                    nodeBegin: node.begin,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    into: &sink
                )
            } else {
                Self.emitBoundaryCharacterNGrams(
                    pinned: pinned,
                    anchor: node.begin,
                    minBegin: node.begin - leftContextWidth,
                    leadByte: UInt8(ascii: "B"),
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    into: &sink
                )
            }
        }
        if 2 <= node.end {
            if (node.end + 4) <= latticeSize {
                Self.emitInnerEndCharacterNGrams(
                    pinned: pinned,
                    nodeEnd: node.end,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    into: &sink
                )
            } else {
                Self.emitBoundaryCharacterNGrams(
                    pinned: pinned,
                    anchor: node.end,
                    minBegin: node.end - 2,
                    leadByte: UInt8(ascii: "E"),
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    into: &sink
                )
            }
        }

        let contextWindow = buildContextWindow(
            in: lattice,
            pinned: pinned,
            nodeID: nodeID
        )

        let nodeURLType = Self.resolveNodeURLType(
            urlTypes: lattice.text.urlTypes,
            pinned: pinned,
            nodeBegin: node.begin
        )

        if node.hasSemioticType() {
            let semioticSpan = semioticTypeSpan(lattice, nodeID: nodeID)
            Self.emitContextWindowSpans(
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                focus0: semioticSpan,
                focus1: FeatureByteSpan.empty,
                focus2: FeatureByteSpan.empty,
                focus3: FeatureByteSpan.empty,
                focus4: FeatureByteSpan.empty,
                window: contextWindow,
                into: &sink
            )
            Self.emitContextWindowSpans(
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                focus0: surface,
                focus1: Self.spanPlus,
                focus2: semioticSpan,
                focus3: FeatureByteSpan.empty,
                focus4: FeatureByteSpan.empty,
                window: contextWindow,
                into: &sink
            )
            if node.attributes.contains(.counterSandhiNumber) {
                Self.emitContextWindowSpans(
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    focus0: semioticSpan,
                    focus1: Self.spanPlusSandhi,
                    focus2: FeatureByteSpan.empty,
                    focus3: FeatureByteSpan.empty,
                    focus4: FeatureByteSpan.empty,
                    window: contextWindow,
                    into: &sink
                )
                Self.emitContextWindowSpans(
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    focus0: surface,
                    focus1: Self.spanPlus,
                    focus2: semioticSpan,
                    focus3: Self.spanPlusSandhi,
                    focus4: FeatureByteSpan.empty,
                    window: contextWindow,
                    into: &sink
                )
            }
            if 3 <= version && nodeURLType != .none {
                let urlSpan = Self.urlSpanTypeFeatureSpan(nodeURLType)
                Self.emitContextWindowSpans(
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    focus0: semioticSpan,
                    focus1: Self.spanPlus,
                    focus2: urlSpan,
                    focus3: FeatureByteSpan.empty,
                    focus4: FeatureByteSpan.empty,
                    window: contextWindow,
                    into: &sink
                )
                Self.emitContextWindowSpans(
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    focus0: surface,
                    focus1: Self.spanPlus,
                    focus2: semioticSpan,
                    focus3: Self.spanPlus,
                    focus4: urlSpan,
                    window: contextWindow,
                    into: &sink
                )
            }
            if spacePron.isEmpty() != true && nodeURLType != .none {
                let urlSpan = Self.urlSpanTypeFeatureSpan(nodeURLType)
                Self.emit6(
                    0.5,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    surface,
                    Self.spanSlash,
                    spacePron,
                    Self.spanColon,
                    urlSpan,
                    FeatureByteSpan.empty,
                    into: &sink
                )
            }
            Self.emit2(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("S:"),
                semioticSpan,
                into: &sink
            )
            if nodeURLType != .none {
                let urlSpan = Self.urlSpanTypeFeatureSpan(nodeURLType)
                Self.emit3(
                    0.5,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    semioticSpan,
                    Self.spanColon,
                    urlSpan,
                    into: &sink
                )
            }
            if 1 <= version && salient.substrings.isEmpty != true {
                populateSalientContext(
                    pinned: pinned,
                    nodeBegin: node.begin,
                    salient: salient,
                    idPart0: semioticSpan,
                    idPart1: FeatureByteSpan.empty,
                    idPart2: FeatureByteSpan.empty,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    into: &sink
                )
            }
        } else {
            if spacePron.isEmpty() != true {
                Self.emitContextWindowSpans(
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    focus0: surface,
                    focus1: Self.spanPlus,
                    focus2: spacePron,
                    focus3: FeatureByteSpan.empty,
                    focus4: FeatureByteSpan.empty,
                    window: contextWindow,
                    into: &sink
                )
                if nodeURLType != .none {
                    let urlSpan = Self.urlSpanTypeFeatureSpan(nodeURLType)
                    Self.emit6(
                        0.5,
                        keyBase: keyBase,
                        keyCapacity: keyCapacity,
                        surface,
                        Self.spanSlash,
                        spacePron,
                        Self.spanColon,
                        urlSpan,
                        FeatureByteSpan.empty,
                        into: &sink
                    )
                }
            } else {
                Self.emitContextWindowSpans(
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    focus0: surface,
                    focus1: FeatureByteSpan.empty,
                    focus2: FeatureByteSpan.empty,
                    focus3: FeatureByteSpan.empty,
                    focus4: FeatureByteSpan.empty,
                    window: contextWindow,
                    into: &sink
                )
            }
        }

        populateCounterSandhi(
            in: lattice,
            pinned: pinned,
            node: node,
            nodeID: nodeID,
            surface: surface,
            plainPron: plainPron,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            into: &sink
        )
        populateContextSemiotic(
            in: lattice,
            pinned: pinned,
            node: node,
            nodeID: nodeID,
            surface: surface,
            plainPron: plainPron,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            into: &sink
        )
        populateLSEQASWD(
            node: node,
            surface: surface,
            nodeURLType: nodeURLType,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            into: &sink
        )
        populateContextLetters(
            in: lattice,
            pinned: pinned,
            node: node,
            nodeID: nodeID,
            surface: surface,
            plainPron: plainPron,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            into: &sink
        )
        populateDash(
            pinned: pinned,
            node: node,
            surface: surface,
            plainPron: plainPron,
            salient: salient,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            into: &sink
        )
    }

    private func populateSalientContext<Accumulator: FeatureAccumulating>(
        pinned: PinnedFeatureContext,
        nodeBegin: Int,
        salient: SubstringDistances,
        idPart0: FeatureByteSpan,
        idPart1: FeatureByteSpan,
        idPart2: FeatureByteSpan,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        let index = pinned.skipWhitespaces(from: nodeBegin)
        for token in salient.substrings {
            let preceding = token.precedingDistance(from: index)
            let following = token.followingDistance(from: index)
            let matchLeft: Bool = if let dist = preceding { dist <= 32 } else { false }
            let matchRight: Bool = if let dist = following { dist <= 16 } else { false }
            if matchLeft != true && matchRight != true {
                continue
            }
            token.bytes.withUnsafeBufferPointer { tokenBuf in
                let tokenSpan = if let base = tokenBuf.baseAddress {
                    FeatureByteSpan(base: base, count: tokenBuf.count)
                } else {
                    FeatureByteSpan.empty
                }
                if matchLeft {
                    Self.emit6(
                        1.0,
                        keyBase: keyBase,
                        keyCapacity: keyCapacity,
                        FeatureByteSpan.fromStatic("SALIENT:>=-32:"),
                        tokenSpan,
                        Self.spanColon,
                        idPart0,
                        idPart1,
                        idPart2,
                        into: &sink
                    )
                }
                if matchRight {
                    Self.emit6(
                        1.0,
                        keyBase: keyBase,
                        keyCapacity: keyCapacity,
                        FeatureByteSpan.fromStatic("SALIENT:<=16:"),
                        tokenSpan,
                        Self.spanColon,
                        idPart0,
                        idPart1,
                        idPart2,
                        into: &sink
                    )
                }
            }
        }
    }

    @inline(__always)
    private func populateDash<Accumulator: FeatureAccumulating>(
        pinned: PinnedFeatureContext,
        node: LatticeNode,
        surface: FeatureByteSpan,
        plainPron: FeatureByteSpan,
        salient: SubstringDistances,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        if node.begin == 0 || node.end == pinned.latticeSize {
            return
        }
        let isASCIIHyphen = surface.count == 1 && surface.base[0] == 0x2D
        let isMiddleDot = surface.count == 3
            && surface.base[0] == 0xE3
            && surface.base[1] == 0x83
            && surface.base[2] == 0xBB
        if isASCIIHyphen != true && isMiddleDot != true {
            return
        }
        if salient.substrings.isEmpty {
            return
        }
        if pinned.categoriesBase[node.begin - 1] == CharCategory.decimalDigit
            && pinned.categoriesBase[pinned.skipWhitespaces(from: node.end)] == CharCategory.decimalDigit {
            populateSalientContext(
                pinned: pinned,
                nodeBegin: node.begin,
                salient: salient,
                idPart0: surface,
                idPart1: Self.spanSlash,
                idPart2: plainPron,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                into: &sink
            )
        }
    }

    @inline(__always)
    private func nodeIdentitySpans(
        in lattice: Lattice,
        node: LatticeNode,
        nodeID: Int,
        surface: FeatureByteSpan,
        plainPron: FeatureByteSpan
    ) -> NodeIdentitySpans {
        if node.hasSemioticType() {
            return NodeIdentitySpans(
                part0: semioticTypeSpan(lattice, nodeID: nodeID),
                part1: FeatureByteSpan.empty,
                part2: FeatureByteSpan.empty
            )
        }
        return NodeIdentitySpans(
            part0: surface,
            part1: Self.spanSlash,
            part2: plainPron
        )
    }

    private func populateContextSemiotic<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        node: LatticeNode,
        nodeID: Int,
        surface: FeatureByteSpan,
        plainPron: FeatureByteSpan,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        var leftShortest = -1
        var leftLongest = -1
        if lattice.isFullyConnectedLeft(nodeID) {
            for leftID in lattice.endNodes[node.begin] where lattice.nodes[leftID].hasSemioticType() {
                if leftShortest < 0 {
                    leftShortest = leftID
                    leftLongest = leftID
                    continue
                }
                if lattice.nodes[leftShortest].begin < lattice.nodes[leftID].begin {
                    leftShortest = leftID
                    continue
                }
                if lattice.nodes[leftID].begin < lattice.nodes[leftLongest].begin {
                    leftLongest = leftID
                }
            }
        } else {
            for leftID in node.prevConstraints where lattice.nodes[leftID].hasSemioticType() {
                if leftShortest < 0 {
                    leftShortest = leftID
                    leftLongest = leftID
                    continue
                }
                if lattice.nodes[leftShortest].begin < lattice.nodes[leftID].begin {
                    leftShortest = leftID
                    continue
                }
                if lattice.nodes[leftID].begin < lattice.nodes[leftLongest].begin {
                    leftLongest = leftID
                }
            }
        }

        var rightShortest = -1
        var rightLongest = -1
        for rightID in lattice.beginNodes[node.end]
        where lattice.hasEdge(from: nodeID, to: rightID) && lattice.nodes[rightID].hasSemioticType() {
            if rightShortest < 0 {
                rightShortest = rightID
                rightLongest = rightID
                continue
            }
            if lattice.nodes[rightID].end < lattice.nodes[rightShortest].end {
                rightShortest = rightID
                continue
            }
            if lattice.nodes[rightLongest].end < lattice.nodes[rightID].end {
                rightLongest = rightID
            }
        }

        if leftShortest < 0 && rightShortest < 0 {
            return
        }

        let identity = nodeIdentitySpans(
            in: lattice,
            node: node,
            nodeID: nodeID,
            surface: surface,
            plainPron: plainPron
        )

        if 0 <= leftShortest {
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":LS_MIN:"),
                semioticTypeSpan(lattice, nodeID: leftShortest),
                FeatureByteSpan.empty,
                into: &sink
            )
            Self.emit6(
                0.5,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":LS_MAX:"),
                semioticTypeSpan(lattice, nodeID: leftLongest),
                FeatureByteSpan.empty,
                into: &sink
            )
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":LS_MIN-1:"),
                pinned.codePointBefore(begin: lattice.nodes[leftShortest].begin),
                FeatureByteSpan.empty,
                into: &sink
            )
            Self.emit6(
                0.5,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":LS_MAX-1:"),
                pinned.codePointBefore(begin: lattice.nodes[leftLongest].begin),
                FeatureByteSpan.empty,
                into: &sink
            )
        }
        if 0 <= rightShortest {
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":RS_MIN:"),
                semioticTypeSpan(lattice, nodeID: rightShortest),
                FeatureByteSpan.empty,
                into: &sink
            )
            Self.emit6(
                0.5,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":RS_MAX:"),
                semioticTypeSpan(lattice, nodeID: rightLongest),
                FeatureByteSpan.empty,
                into: &sink
            )
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":RS_MIN+1:"),
                pinned.codePointAfter(end: lattice.nodes[rightShortest].end),
                FeatureByteSpan.empty,
                into: &sink
            )
            Self.emit6(
                0.5,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                identity.part0,
                identity.part1,
                identity.part2,
                FeatureByteSpan.fromStatic(":RS_MAX+1:"),
                pinned.codePointAfter(end: lattice.nodes[rightLongest].end),
                FeatureByteSpan.empty,
                into: &sink
            )
        }
    }

    private func populateCounterSandhi<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        node: LatticeNode,
        nodeID: Int,
        surface: FeatureByteSpan,
        plainPron: FeatureByteSpan,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        if node.attributes.isDisjoint(with: [.counterSandhiNumber, .counterSandhiSuffix]) {
            return
        }
        let before = pinned.codePointBefore(begin: node.begin)
        let after = pinned.codePointAfter(end: node.end)

        if node.attributes.contains(.counterSandhiNumber) {
            let lastPronOffset: Int = if node.parts.isEmpty {
                0
            } else {
                plainPron.count - node.parts[node.parts.count - 1].pron.utf8.count
            }
            let lastPron = FeatureByteSpan(
                base: plainPron.base.advanced(by: lastPronOffset),
                count: plainPron.count - lastPronOffset
            )
            Self.emitPrehashedConstant(
                1.0,
                hash: Self.hashCntSNum,
                span: Self.spanCntSNum,
                into: &sink
            )
            Self.emit2(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_NUM_S:"),
                surface,
                into: &sink
            )
            Self.emit2(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_NUM_PN:"),
                lastPron,
                into: &sink
            )
            Self.emit4(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_NUM_L1+PN:"),
                before,
                Self.spanPlus,
                lastPron,
                into: &sink
            )
            Self.emit4(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_NUM_PN+R1:"),
                lastPron,
                Self.spanPlus,
                after,
                into: &sink
            )
            Self.emit8(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_NUM_L1+SPN+R1:"),
                before,
                Self.spanPlus,
                surface,
                Self.spanSlash,
                lastPron,
                Self.spanPlus,
                after,
                into: &sink
            )
            return
        }

        Self.emitPrehashedConstant(
            1.0,
            hash: Self.hashCntSSuf,
            span: Self.spanCntSSuf,
            into: &sink
        )
        Self.emit4(
            1.0,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            FeatureByteSpan.fromStatic("CNT_S_SUF_SP:"),
            surface,
            Self.spanSlash,
            plainPron,
            into: &sink
        )
        if after.isEmpty() != true {
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_SUF_SP+R1:"),
                surface,
                Self.spanSlash,
                plainPron,
                Self.spanPlus,
                after,
                into: &sink
            )
        }

        var earliestNum = -1
        if lattice.isFullyConnectedLeft(nodeID) {
            for leftID in lattice.endNodes[node.begin]
            where lattice.nodes[leftID].semioticType == SemioticType.integer.rawValue {
                if earliestNum < 0 || lattice.nodes[leftID].begin < lattice.nodes[earliestNum].begin {
                    earliestNum = leftID
                }
            }
        } else {
            for leftID in node.prevConstraints
            where lattice.nodes[leftID].semioticType == SemioticType.integer.rawValue {
                if earliestNum < 0 || lattice.nodes[leftID].begin < lattice.nodes[earliestNum].begin {
                    earliestNum = leftID
                }
            }
        }
        if earliestNum < 0 {
            return
        }

        let numNode = lattice.nodes[earliestNum]
        let numSurface = pinned.surfaceSpan(of: numNode)
        Self.emit6(
            1.0,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            FeatureByteSpan.fromStatic("CNT_S_SUF_L1+SP:"),
            numSurface,
            Self.spanPlus,
            surface,
            Self.spanSlash,
            plainPron,
            into: &sink
        )
        let beforeNum = pinned.codePointBefore(begin: numNode.begin)
        if beforeNum.isEmpty() != true {
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("CNT_S_SUF_L2+SP:"),
                beforeNum,
                Self.spanPlus,
                surface,
                Self.spanSlash,
                plainPron,
                into: &sink
            )
            if after.isEmpty() != true {
                Self.emit8(
                    1.0,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    FeatureByteSpan.fromStatic("CNT_S_SUF_L2+SP+R1:"),
                    beforeNum,
                    Self.spanPlus,
                    surface,
                    Self.spanSlash,
                    plainPron,
                    Self.spanPlus,
                    after,
                    into: &sink
                )
            }
        }
    }

    private func populateLSEQASWD<Accumulator: FeatureAccumulating>(
        node: LatticeNode,
        surface: FeatureByteSpan,
        nodeURLType: URLSpanType,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        if node.attributes.isDisjoint(with: [.aswd, .lseq]) {
            return
        }
        let isASWD = node.attributes.contains(.aswd)
        let tagSpan = if isASWD { Self.spanASWD } else { Self.spanLSEQ }
        let tagHash = if isASWD { Self.hashASWD } else { Self.hashLSEQ }

        Self.emitPrehashedConstant(
            1.0,
            hash: tagHash,
            span: tagSpan,
            into: &sink
        )
        if nodeURLType != .none {
            let urlSpan = Self.urlSpanTypeFeatureSpan(nodeURLType)
            Self.emit3(
                0.5,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                tagSpan,
                Self.spanColon,
                urlSpan,
                into: &sink
            )
        }

        var vowels = 0
        var consonants = 0
        var maxConsonants = 0
        var maxVowels = 0
        var runConsonants = 0
        var runVowels = 0

        for idx in 0..<surface.count {
            let byte = surface.base[idx]
            if 0x80 <= byte {
                if maxConsonants < runConsonants {
                    maxConsonants = runConsonants
                }
                runConsonants = 0
                if maxVowels < runVowels {
                    maxVowels = runVowels
                }
                runVowels = 0
                continue
            }
            if Populator.isASCIIVowel(byte) {
                vowels += 1
                runVowels += 1
                if maxConsonants < runConsonants {
                    maxConsonants = runConsonants
                }
                runConsonants = 0
                continue
            }
            consonants += 1
            runConsonants += 1
            if maxVowels < runVowels {
                maxVowels = runVowels
            }
            runVowels = 0
        }
        if maxConsonants < runConsonants {
            maxConsonants = runConsonants
        }
        if maxVowels < runVowels {
            maxVowels = runVowels
        }

        if 0 < maxConsonants {
            let consBucket: StaticString = switch maxConsonants {
            case 1:
                "1"
            case 2:
                "2"
            case 3:
                "3"
            default:
                ">=4"
            }
            Self.emit3(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                tagSpan,
                FeatureByteSpan.fromStatic(":MAX_CONSECUTIVE_CONSONANTS:"),
                FeatureByteSpan.fromStatic(consBucket),
                into: &sink
            )
        }
        if 0 < maxVowels {
            let vowelBucket: StaticString = switch maxVowels {
            case 1:
                "1"
            case 2:
                "2"
            default:
                ">=3"
            }
            Self.emit3(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                tagSpan,
                FeatureByteSpan.fromStatic(":MAX_CONSECUTIVE_VOWELS:"),
                FeatureByteSpan.fromStatic(vowelBucket),
                into: &sink
            )
        }
        if vowels != 0 || consonants != 0 {
            let ratioStatic = Self.ratioBucketStatic(
                vowels: vowels,
                consonants: consonants
            )
            Self.emit3(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                tagSpan,
                FeatureByteSpan.fromStatic(":VOWEL_TO_CONSONANT_RATIO:"),
                FeatureByteSpan.fromStatic(ratioStatic),
                into: &sink
            )
        }
        let lenStatic: StaticString = switch surface.count {
        case 0:
            "0"
        case 1:
            "1"
        case 2:
            "2"
        case 3:
            "3"
        case 4:
            "4"
        case 5:
            "5"
        default:
            "6+"
        }
        Self.emit3(
            1.0,
            keyBase: keyBase,
            keyCapacity: keyCapacity,
            tagSpan,
            FeatureByteSpan.fromStatic(":LEN"),
            FeatureByteSpan.fromStatic(lenStatic),
            into: &sink
        )
    }

    private func populateContextLetters<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        pinned: PinnedFeatureContext,
        node: LatticeNode,
        nodeID: Int,
        surface: FeatureByteSpan,
        plainPron: FeatureByteSpan,
        keyBase: UnsafeMutablePointer<UInt8>,
        keyCapacity: Int,
        into sink: inout Accumulator
    ) {
        if pinned.hasLetters != true {
            return
        }
        let window = 20
        let rawLeft: Int32 = if 0 < node.begin {
            pinned.lettersLeftBase[node.begin - 1]
        } else {
            -1
        }
        let precedingDist: Int = if 0 <= rawLeft && (Int(rawLeft) + 1) <= window {
            Int(rawLeft) + 1
        } else {
            0
        }

        let rawRight = pinned.lettersRightBase[node.end]
        let followingDist: Int = if 0 <= rawRight && (Int(rawRight) + 1) <= window {
            Int(rawRight) + 1
        } else {
            0
        }
        if precedingDist == 0 && followingDist == 0 {
            return
        }

        let identity = nodeIdentitySpans(
            in: lattice,
            node: node,
            nodeID: nodeID,
            surface: surface,
            plainPron: plainPron
        )

        let firstCat = pinned.categoriesBase[node.surfaceBegin]
        let includeAdjacentLetter = node.hasSemioticType()
            || CharCategory.isPunctuation(firstCat)
            || CharCategory.isSymbol(firstCat)

        if 0 < precedingDist {
            let pos = node.begin - precedingDist
            if includeAdjacentLetter || precedingDist != 1 {
                Self.emit6(
                    1.0,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    FeatureByteSpan.fromStatic("LEFT_LETTER:"),
                    pinned.textSpan(from: pos, to: pos + 1),
                    Self.spanSlash,
                    identity.part0,
                    identity.part1,
                    identity.part2,
                    into: &sink
                )
            }
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("LEFT_LETTER_CATEGORY:"),
                pinned.categorySpan(from: pos, to: pos + 1),
                Self.spanSlash,
                identity.part0,
                identity.part1,
                identity.part2,
                into: &sink
            )
        }
        if 0 < followingDist {
            let pos = (node.end + followingDist) - 1
            if includeAdjacentLetter || followingDist != 1 {
                Self.emit6(
                    1.0,
                    keyBase: keyBase,
                    keyCapacity: keyCapacity,
                    FeatureByteSpan.fromStatic("RIGHT_LETTER:"),
                    pinned.textSpan(from: pos, to: pos + 1),
                    Self.spanSlash,
                    identity.part0,
                    identity.part1,
                    identity.part2,
                    into: &sink
                )
            }
            Self.emit6(
                1.0,
                keyBase: keyBase,
                keyCapacity: keyCapacity,
                FeatureByteSpan.fromStatic("RIGHT_LETTER_CATEGORY:"),
                pinned.categorySpan(from: pos, to: pos + 1),
                Self.spanSlash,
                identity.part0,
                identity.part1,
                identity.part2,
                into: &sink
            )
        }
    }
}
