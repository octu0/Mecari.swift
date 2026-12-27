// Ported from google/mecari (Apache License 2.0).

/// Predicted pitch accent attached to a subword in `MJLL` models.
public struct MecariPitchAccent: Equatable, Sendable {
    /// True when a new accent phrase begins at this subword (`^` in `mcorpus`).
    public let phraseStart: Bool
    /// 1-based mora index immediately followed by a pitch drop (`!`), or `0` when flat (heiban).
    public let downPitchMora: UInt8

    public init(phraseStart: Bool, downPitchMora: UInt8) {
        self.phraseStart = phraseStart
        self.downPitchMora = downPitchMora
    }
}

/// Subword pronunciation paired with optional pitch-accent prediction.
public struct MecariSubword: Equatable, Sendable {
    public let pronunciation: String
    public let pitchAccent: MecariPitchAccent?

    public init(pronunciation: String, pitchAccent: MecariPitchAccent?) {
        self.pronunciation = pronunciation
        self.pitchAccent = pitchAccent
    }
}

/// Accent phrase boundary constraint between consecutive subnodes.
enum AccentPhraseBeginRule: Equatable, Sendable {
    case any
    case required
    case forbidden
}

/// Tracks preceding silence and yoon attachment constraints across subnodes.
struct AccentPhraseBeginRuleIterator: Sendable {
    var prevPron: String
    var isPrevSil: Bool

    init() {
        self.prevPron = ""
        self.isPrevSil = true
    }

    @inline(__always)
    static func isSilPron(_ pron: String) -> Bool {
        pron.hasPrefix("sil") || pron == SpecialPron.unknown
    }

    @inline(__always)
    static func isPhraseStartAllowedAfterNonSil(pron: String, prevPron: String) -> Bool {
        JapaneseUtil.startsWithHiraganaYoon(pron) != true || prevPron.hasSuffix("ん")
    }

    mutating func next(for pron: String) -> AccentPhraseBeginRule {
        if pron == SpecialPron.empty {
            return .forbidden
        }
        let previousPron = prevPron
        prevPron = pron
        let previousWasSil = isPrevSil
        isPrevSil = Self.isSilPron(pron)

        if previousWasSil {
            return .required
        }
        if previousPron.isEmpty != true
            && Self.isPhraseStartAllowedAfterNonSil(pron: pron, prevPron: previousPron) != true {
            return .forbidden
        }
        return .any
    }
}

/// Trellis state encoding `(downPitchMora, phraseStart)` in `0..63`, `afterDownPitch = 64`, and `null = 255`.
struct JapaneseAccentState: Equatable, Sendable {
    static let maxRepresentableMoraCount = 31
    static let afterDownPitchID: UInt8 = 64
    static let nullID: UInt8 = 255

    static let afterDownPitch = JapaneseAccentState(id: afterDownPitchID)
    static let null = JapaneseAccentState(id: nullID)

    let id: UInt8

    init(id: UInt8) {
        self.id = id
    }

    init(phraseStart: Bool, downPitchMora: UInt8, isAfterDownPitch: Bool) {
        if phraseStart != true && downPitchMora == 0 && isAfterDownPitch {
            self.id = Self.afterDownPitchID
        } else {
            let startBit: UInt8 = if phraseStart { 1 } else { 0 }
            self.id = (downPitchMora << 1) | startBit
        }
    }

    @inline(__always)
    static func numRegularStates(forMoraCount moraCount: Int) -> Int {
        2 * (moraCount + 1)
    }

    @inline(__always)
    static func decodePhraseStart(_ candidateIndex: Int) -> Bool {
        (candidateIndex & 1) != 0
    }

    @inline(__always)
    static func decodeDownPitch(_ candidateIndex: Int) -> UInt8 {
        UInt8(candidateIndex >> 1)
    }

    @inline(__always)
    func isNull() -> Bool {
        id == Self.nullID
    }

    @inline(__always)
    func isAfterDownPitch() -> Bool {
        id == Self.afterDownPitchID
    }

    @inline(__always)
    func isRegular() -> Bool {
        isNull() != true && isAfterDownPitch() != true
    }

    @inline(__always)
    func phraseStart() -> Bool {
        isRegular() && ((id & 1) != 0)
    }

    @inline(__always)
    func downPitchMora() -> UInt8 {
        if isRegular() {
            return id >> 1
        }
        return 0
    }

    @inline(__always)
    func hasDownPitchInPhrase() -> Bool {
        0 < downPitchMora() || isAfterDownPitch()
    }

    @inline(__always)
    func canTransition(to next: JapaneseAccentState) -> Bool {
        if next.phraseStart() {
            return true
        }
        if hasDownPitchInPhrase() {
            return next.isAfterDownPitch()
        }
        return next.isAfterDownPitch() != true
    }
}

/// Precomputed transition weight tables for `mora <= 7` (`88x88`) and `lexMora <= 5` (`175x175`).
struct AccentEdgeWeightCache: Sendable {
    static let maxCachedMoras = 7
    static let maxCachedLexMoras = 5
    static let maxRegularUniqueStates = 2 * (maxCachedMoras + 1)
    static let numUniqueStates = maxRegularUniqueStates + 2

    static let moraBaseOffsets: [Int] = {
        var offsets = [Int](repeating: 0, count: maxCachedMoras + 2)
        var sum = 0
        for mora in 0...maxCachedMoras {
            offsets[mora] = sum
            sum += (2 * (mora + 1)) + 2
        }
        offsets[maxCachedMoras + 1] = sum
        return offsets
    }()

    static let numCachedMoraStates = moraBaseOffsets[maxCachedMoras + 1]

    static let lexMoraBaseOffsets: [Int] = {
        var offsets = [Int](repeating: 0, count: maxCachedLexMoras + 2)
        var sum = 0
        for mora in 1...maxCachedLexMoras {
            offsets[mora] = sum
            sum += (mora + 1) * ((2 * (mora + 1)) + 1)
        }
        offsets[maxCachedLexMoras + 1] = sum
        return offsets
    }()

    static let numCachedLexMoraStates = lexMoraBaseOffsets[maxCachedLexMoras + 1]

    let moraStateWeights: [Float]
    let lexMoraStateWeights: [Float]

    init(indexer: FeatureIndexer) {
        var uniqueStates: [JapaneseAccentState] = []
        uniqueStates.reserveCapacity(Self.numUniqueStates)
        for s in 0..<Self.maxRegularUniqueStates {
            uniqueStates.append(JapaneseAccentState(id: UInt8(s)))
        }
        uniqueStates.append(JapaneseAccentState.afterDownPitch)
        uniqueStates.append(JapaneseAccentState.null)

        var stateTrans = [Float](repeating: 0, count: Self.numUniqueStates * Self.numUniqueStates)
        for i in 0..<Self.numUniqueStates {
            for j in 0..<Self.numUniqueStates {
                let key = "\(uniqueStates[i].id):\(uniqueStates[j].id)"
                stateTrans[(i * Self.numUniqueStates) + j] = Self.lookupWeight(indexer: indexer, key: key)
            }
        }

        var moraEntries: [(mora: Int, state: JapaneseAccentState, uniqueIdx: Int)] = Array(
            repeating: (0, JapaneseAccentState.null, 0),
            count: Self.numCachedMoraStates
        )
        for mora in 0...Self.maxCachedMoras {
            for (uIdx, state) in uniqueStates.enumerated() {
                let cacheIdx = Self.cachedMoraStateIndex(moraCount: mora, state: state)
                if 0 <= cacheIdx {
                    moraEntries[cacheIdx] = (mora, state, uIdx)
                }
            }
        }

        var builtMoraWeights = [Float](
            repeating: 0,
            count: Self.numCachedMoraStates * Self.numCachedMoraStates
        )
        for i in 0..<Self.numCachedMoraStates {
            let from = moraEntries[i]
            let rowBase = i * Self.numCachedMoraStates
            let uRowBase = from.uniqueIdx * Self.numUniqueStates
            for j in 0..<Self.numCachedMoraStates {
                let to = moraEntries[j]
                let key = "\(from.mora)/\(from.state.id):\(to.mora)/\(to.state.id)"
                builtMoraWeights[rowBase + j] = stateTrans[uRowBase + to.uniqueIdx]
                    + Self.lookupWeight(indexer: indexer, key: key)
            }
        }

        var lexEntries: [(mora: Int, lex: UInt8, state: JapaneseAccentState)] = Array(
            repeating: (1, 0, JapaneseAccentState.null),
            count: Self.numCachedLexMoraStates
        )
        for mora in 1...Self.maxCachedLexMoras {
            for lex in 0...UInt8(mora) {
                for state in uniqueStates {
                    let cacheIdx = Self.cachedLexMoraStateIndex(
                        moraCount: mora,
                        lexAccent: lex,
                        state: state
                    )
                    if 0 <= cacheIdx {
                        lexEntries[cacheIdx] = (mora, lex, state)
                    }
                }
            }
        }

        var builtLexWeights = [Float](
            repeating: 0,
            count: Self.numCachedLexMoraStates * Self.numCachedLexMoraStates
        )
        for i in 0..<Self.numCachedLexMoraStates {
            let from = lexEntries[i]
            let rowBase = i * Self.numCachedLexMoraStates
            for j in 0..<Self.numCachedLexMoraStates {
                let to = lexEntries[j]
                let key = "\(from.mora)/\(from.lex)/\(from.state.id):\(to.mora)/\(to.lex)/\(to.state.id)"
                builtLexWeights[rowBase + j] = Self.lookupWeight(indexer: indexer, key: key)
            }
        }

        self.moraStateWeights = builtMoraWeights
        self.lexMoraStateWeights = builtLexWeights
    }

    @inline(__always)
    static func lookupWeight(indexer: FeatureIndexer, key: String) -> Float {
        guard let id = indexer.index(of: FarmHash.hash32String(key)) else {
            return 0
        }
        return indexer.weight(at: id)
    }

    @inline(__always)
    static func cachedMoraStateIndex(moraCount: Int, state: JapaneseAccentState) -> Int {
        if maxCachedMoras < moraCount {
            return -1
        }
        let base = moraBaseOffsets[moraCount]
        let numRegular = JapaneseAccentState.numRegularStates(forMoraCount: moraCount)
        if Int(state.id) < numRegular {
            return base + Int(state.id)
        }
        if state.isAfterDownPitch() {
            return base + numRegular
        }
        if state.isNull() {
            return base + numRegular + 1
        }
        return -1
    }

    @inline(__always)
    static func cachedLexMoraStateIndex(
        moraCount: Int,
        lexAccent: UInt8,
        state: JapaneseAccentState
    ) -> Int {
        if moraCount < 1 || maxCachedLexMoras < moraCount || moraCount < Int(lexAccent) {
            return -1
        }
        let numRegular = JapaneseAccentState.numRegularStates(forMoraCount: moraCount)
        let localState: Int
        if Int(state.id) < numRegular {
            localState = Int(state.id)
        } else {
            if state.isAfterDownPitch() {
                localState = numRegular
            } else {
                return -1
            }
        }
        let numStates = numRegular + 1
        return lexMoraBaseOffsets[moraCount] + (Int(lexAccent) * numStates) + localState
    }
}

/// Linear pitch-accent feature extractor and beam-pruned (`20.0`) Viterbi decoder.
struct AccentScorer: Sendable {
    static let latestVersion = 2
    static let beamWidth: Float = 20.0
    static let disallowedScore: Float = -1_000_000_000.0

    private struct FlatSubnode {
        var nodeIndex: Int
        var partIndex: Int
        var pron: String
        var lexAccents: [UInt8]
        var moraCount: Int
        var isLabeled: Bool
        var allowedMask: UInt64
        var numCandidates: Int
        var emissions: [Float]
    }

    private struct ViterbiState {
        var state: JapaneseAccentState
        var score: Float
        var bestPrevIndex: Int
    }

    private struct TrellisColumn {
        var flatSubnodeIndex: Int
        var offset: Int
        var size: Int
    }

    let version: Int
    let indexer: FeatureIndexer
    let edgeCache: AccentEdgeWeightCache?

    init(table: FlatTable) throws {
        guard let configTable = table.table(0),
              let indexerTable = table.table(1) else {
            throw MecariError.invalidModelFormat("accent feature extractor sections missing")
        }
        let loadedVersion = Int(configTable.uint32(0))
        let loadedIndexer = try FeatureIndexer(table: indexerTable)
        self.version = loadedVersion
        self.indexer = loadedIndexer
        self.edgeCache = if Self.latestVersion <= loadedVersion {
            AccentEdgeWeightCache(indexer: loadedIndexer)
        } else {
            nil
        }
    }

    @inline(__always)
    static func shouldConsiderPitchAccent(_ pron: String) -> Bool {
        if pron.hasPrefix("sil")
            || pron == SpecialPron.unknown
            || pron == SpecialPron.empty {
            return false
        }
        return pron.utf8.count <= (JapaneseAccentState.maxRepresentableMoraCount * 3)
    }

    @inline(__always)
    static func isPossibleDownPitchMora(_ mora: String) -> Bool {
        mora != "っ" && mora != "ー" && mora != "ん"
    }

    func scoreFeature(_ key: String) -> Float {
        AccentEdgeWeightCache.lookupWeight(indexer: indexer, key: key)
    }

    func scoreEdge(
        fromLexAccents: [UInt8],
        fromMoraCount: Int,
        fromState: JapaneseAccentState,
        toLexAccents: [UInt8],
        toMoraCount: Int,
        toState: JapaneseAccentState
    ) -> Float {
        var score: Float = 0
        if let cache = edgeCache {
            let fromIdx = AccentEdgeWeightCache.cachedMoraStateIndex(
                moraCount: fromMoraCount,
                state: fromState
            )
            let toIdx = if 0 <= fromIdx {
                AccentEdgeWeightCache.cachedMoraStateIndex(
                    moraCount: toMoraCount,
                    state: toState
                )
            } else {
                -1
            }
            if 0 <= fromIdx && 0 <= toIdx {
                score = cache.moraStateWeights[(fromIdx * AccentEdgeWeightCache.numCachedMoraStates) + toIdx]
            } else {
                score = scoreFeature("\(fromState.id):\(toState.id)")
                    + scoreFeature("\(fromMoraCount)/\(fromState.id):\(toMoraCount)/\(toState.id)")
            }
        } else {
            score = scoreFeature("\(fromState.id):\(toState.id)")
                + scoreFeature("\(fromMoraCount)/\(fromState.id):\(toMoraCount)/\(toState.id)")
        }

        if fromLexAccents.isEmpty || toLexAccents.isEmpty {
            return score
        }

        for lexFrom in fromLexAccents {
            let lexFromIdx: Int = if edgeCache != nil {
                AccentEdgeWeightCache.cachedLexMoraStateIndex(
                    moraCount: fromMoraCount,
                    lexAccent: lexFrom,
                    state: fromState
                )
            } else {
                -1
            }
            for lexTo in toLexAccents {
                if let cache = edgeCache, 0 <= lexFromIdx {
                    let lexToIdx = AccentEdgeWeightCache.cachedLexMoraStateIndex(
                        moraCount: toMoraCount,
                        lexAccent: lexTo,
                        state: toState
                    )
                    if 0 <= lexToIdx {
                        score += cache.lexMoraStateWeights[
                            (lexFromIdx * AccentEdgeWeightCache.numCachedLexMoraStates) + lexToIdx
                        ]
                        continue
                    }
                }
                score += scoreFeature(
                    "\(fromMoraCount)/\(lexFrom)/\(fromState.id):\(toMoraCount)/\(lexTo)/\(toState.id)"
                )
            }
        }
        return score
    }

    func predictAccents(
        in lattice: Lattice,
        bestNodeIDs: [Int],
        suffixWords: SuffixWordVerbalizer?
    ) -> [[MecariPitchAccent?]] {
        var results: [[MecariPitchAccent?]] = bestNodeIDs.map { id in
            [MecariPitchAccent?](repeating: nil, count: lattice.nodes[id].parts.count)
        }
        if bestNodeIDs.isEmpty {
            return results
        }

        let surfaces = bestNodeIDs.map { lattice.surface(of: $0) }
        let questionIndex = Self.findQuestionNodeIndex(
            in: lattice,
            bestNodeIDs: bestNodeIDs,
            surfaces: surfaces
        )

        var flatSubnodes: [FlatSubnode] = []
        var flatIndexByNodePart: [[Int]] = []
        for (nodeIdx, nodeID) in bestNodeIDs.enumerated() {
            let parts = lattice.nodes[nodeID].parts
            var indicesForNode: [Int] = []
            for (partIdx, part) in parts.enumerated() {
                indicesForNode.append(flatSubnodes.count)
                flatSubnodes.append(
                    FlatSubnode(
                        nodeIndex: nodeIdx,
                        partIndex: partIdx,
                        pron: part.pron,
                        lexAccents: part.sortedUniqueLexicalAccents(),
                        moraCount: JapaneseMoras.countMoras(part.pron),
                        isLabeled: false,
                        allowedMask: 0,
                        numCandidates: 0,
                        emissions: []
                    )
                )
            }
            flatIndexByNodePart.append(indicesForNode)
        }

        var beginRuleIterator = AccentPhraseBeginRuleIterator()
        var labeledCount = 0
        for flatIdx in 0..<flatSubnodes.count {
            let pron = flatSubnodes[flatIdx].pron
            let beginRule = beginRuleIterator.next(for: pron)
            if Self.shouldConsiderPitchAccent(pron) != true {
                continue
            }
            let moras = JapaneseMoras.split(pron, nonMora: .omitNonMora)
            if moras.isEmpty {
                continue
            }
            let numMoras = moras.count
            let numCandidates = 2 * (numMoras + 1)
            var mask: UInt64 = 0
            for cand in 0..<numCandidates {
                let isStart = JapaneseAccentState.decodePhraseStart(cand)
                let beginAllowed: Bool
                switch beginRule {
                case .any:
                    beginAllowed = true
                case .required:
                    beginAllowed = isStart
                case .forbidden:
                    beginAllowed = isStart != true
                }
                if beginAllowed != true {
                    continue
                }
                let downPitch = Int(JapaneseAccentState.decodeDownPitch(cand))
                if downPitch == 0 || Self.isPossibleDownPitchMora(moras[downPitch - 1]) {
                    mask |= (UInt64(1) << UInt64(cand))
                }
            }
            if mask == 0 {
                continue
            }

            let baseFeatures = extractBaseFeatures(
                in: lattice,
                bestNodeIDs: bestNodeIDs,
                surfaces: surfaces,
                flatSubnodes: flatSubnodes,
                flatIndex: flatIdx,
                moras: moras,
                questionNodeIndex: questionIndex,
                suffixWords: suffixWords
            )

            var emissions = [Float](repeating: Self.disallowedScore, count: numCandidates)
            for cand in 0..<numCandidates {
                if ((mask >> UInt64(cand)) & 1) == 0 {
                    continue
                }
                let phraseStart = JapaneseAccentState.decodePhraseStart(cand)
                let downPitch = Int(JapaneseAccentState.decodeDownPitch(cand))
                let relPitch = if downPitch == 0 { 0 } else { downPitch - numMoras - 1 }
                let caret = if phraseStart { "^" } else { "" }
                let prefix = "AL:\(caret)\(relPitch):"
                var sum: Float = 0
                for feat in baseFeatures {
                    if let id = indexer.index(of: FarmHash.hash32String(prefix + feat)) {
                        sum += indexer.weight(at: id)
                    }
                }
                emissions[cand] = sum
            }

            flatSubnodes[flatIdx].isLabeled = true
            flatSubnodes[flatIdx].allowedMask = mask
            flatSubnodes[flatIdx].numCandidates = numCandidates
            flatSubnodes[flatIdx].emissions = emissions
            labeledCount += 1
        }

        if labeledCount == 0 {
            return results
        }

        let computeEdges = 2 <= version
        var columns: [TrellisColumn] = []
        columns.reserveCapacity(labeledCount)
        var states: [ViterbiState] = []

        var flatCursor = 0
        var firstNullIdx = -1
        var lastNullIdx = -1
        var prevHadNulls = Self.advanceToNextLabeled(
            flatSubnodes: flatSubnodes,
            cursor: &flatCursor,
            firstNull: &firstNullIdx,
            lastNull: &lastNullIdx
        )
        var prevLabeledFlatIdx = -1

        while flatCursor < flatSubnodes.count {
            let current = flatSubnodes[flatCursor]
            let colOffset = states.count

            if prevLabeledFlatIdx < 0 {
                for cand in 0..<current.numCandidates {
                    if ((current.allowedMask >> UInt64(cand)) & 1) != 0
                        && JapaneseAccentState.decodePhraseStart(cand) {
                        let st = JapaneseAccentState(
                            phraseStart: true,
                            downPitchMora: JapaneseAccentState.decodeDownPitch(cand),
                            isAfterDownPitch: false
                        )
                        states.append(
                            ViterbiState(
                                state: st,
                                score: current.emissions[cand],
                                bestPrevIndex: -1
                            )
                        )
                    }
                }
                if states.count == colOffset {
                    for cand in 0..<current.numCandidates {
                        if ((current.allowedMask >> UInt64(cand)) & 1) != 0 {
                            let st = JapaneseAccentState(
                                phraseStart: JapaneseAccentState.decodePhraseStart(cand),
                                downPitchMora: JapaneseAccentState.decodeDownPitch(cand),
                                isAfterDownPitch: false
                            )
                            states.append(
                                ViterbiState(
                                    state: st,
                                    score: current.emissions[cand],
                                    bestPrevIndex: -1
                                )
                            )
                        }
                    }
                }
            } else {
                let prevCol = columns[columns.count - 1]
                let prevSub = flatSubnodes[prevLabeledFlatIdx]
                var maxPrevScore = states[prevCol.offset].score
                for pIdx in 0..<prevCol.size {
                    let s = states[prevCol.offset + pIdx].score
                    if maxPrevScore < s {
                        maxPrevScore = s
                    }
                }
                let beamFloor = maxPrevScore - Self.beamWidth

                var toNullScores = [Float?](repeating: nil, count: prevCol.size)
                for cand in 0..<current.numCandidates {
                    if ((current.allowedMask >> UInt64(cand)) & 1) == 0 {
                        continue
                    }
                    let phraseStart = JapaneseAccentState.decodePhraseStart(cand)
                    let downPitch = JapaneseAccentState.decodeDownPitch(cand)
                    let emission = current.emissions[cand]

                    let afterVariants: [Bool] = if phraseStart || 0 < downPitch {
                        [false]
                    } else {
                        [false, true]
                    }

                    for isAfter in afterVariants {
                        let targetState = JapaneseAccentState(
                            phraseStart: phraseStart,
                            downPitchMora: downPitch,
                            isAfterDownPitch: isAfter
                        )
                        var bestScore = Self.disallowedScore
                        var bestPrev = -1
                        var fromNullScore: Float? = nil

                        for pIdx in 0..<prevCol.size {
                            let prevEntry = states[prevCol.offset + pIdx]
                            if prevEntry.state.canTransition(to: targetState) != true {
                                continue
                            }
                            if prevEntry.score < beamFloor {
                                continue
                            }

                            var edgeScore: Float = 0
                            if computeEdges {
                                if prevHadNulls != true {
                                    edgeScore = scoreEdge(
                                        fromLexAccents: prevSub.lexAccents,
                                        fromMoraCount: prevSub.moraCount,
                                        fromState: prevEntry.state,
                                        toLexAccents: current.lexAccents,
                                        toMoraCount: current.moraCount,
                                        toState: targetState
                                    )
                                } else {
                                    let firstNull = flatSubnodes[firstNullIdx]
                                    let lastNull = flatSubnodes[lastNullIdx]
                                    let leftNullScore: Float
                                    if let cachedLeft = toNullScores[pIdx] {
                                        leftNullScore = cachedLeft
                                    } else {
                                        let computedLeft = scoreEdge(
                                            fromLexAccents: prevSub.lexAccents,
                                            fromMoraCount: prevSub.moraCount,
                                            fromState: prevEntry.state,
                                            toLexAccents: firstNull.lexAccents,
                                            toMoraCount: firstNull.moraCount,
                                            toState: JapaneseAccentState.null
                                        )
                                        toNullScores[pIdx] = computedLeft
                                        leftNullScore = computedLeft
                                    }
                                    let rightNullScore: Float
                                    if let cachedRight = fromNullScore {
                                        rightNullScore = cachedRight
                                    } else {
                                        let computedRight = scoreEdge(
                                            fromLexAccents: lastNull.lexAccents,
                                            fromMoraCount: lastNull.moraCount,
                                            fromState: JapaneseAccentState.null,
                                            toLexAccents: current.lexAccents,
                                            toMoraCount: current.moraCount,
                                            toState: targetState
                                        )
                                        fromNullScore = computedRight
                                        rightNullScore = computedRight
                                    }
                                    edgeScore = leftNullScore + rightNullScore
                                }
                            }

                            let candidateTotal = prevEntry.score + edgeScore + emission
                            if bestPrev == -1 || bestScore < candidateTotal {
                                bestScore = candidateTotal
                                bestPrev = pIdx
                            }
                        }

                        if bestPrev != -1 {
                            states.append(
                                ViterbiState(
                                    state: targetState,
                                    score: bestScore,
                                    bestPrevIndex: bestPrev
                                )
                            )
                        }
                    }
                }
            }

            columns.append(
                TrellisColumn(
                    flatSubnodeIndex: flatCursor,
                    offset: colOffset,
                    size: states.count - colOffset
                )
            )
            prevLabeledFlatIdx = flatCursor
            firstNullIdx = -1
            lastNullIdx = -1
            flatCursor += 1
            prevHadNulls = Self.advanceToNextLabeled(
                flatSubnodes: flatSubnodes,
                cursor: &flatCursor,
                firstNull: &firstNullIdx,
                lastNull: &lastNullIdx
            )
        }

        let lastCol = columns[columns.count - 1]
        var bestFinalIdx = -1
        var bestFinalScore = Self.disallowedScore
        for idx in 0..<lastCol.size {
            let s = states[lastCol.offset + idx].score
            if bestFinalIdx == -1 || bestFinalScore < s {
                bestFinalScore = s
                bestFinalIdx = idx
            }
        }
        if bestFinalIdx == -1 {
            return results
        }

        var currentIdx = bestFinalIdx
        var colCursor = columns.count - 1
        while 0 <= colCursor && 0 <= currentIdx {
            let col = columns[colCursor]
            let chosen = states[col.offset + currentIdx]
            let flatSub = flatSubnodes[col.flatSubnodeIndex]
            results[flatSub.nodeIndex][flatSub.partIndex] = MecariPitchAccent(
                phraseStart: chosen.state.phraseStart(),
                downPitchMora: chosen.state.downPitchMora()
            )
            currentIdx = chosen.bestPrevIndex
            colCursor -= 1
        }
        return results
    }

    private static func advanceToNextLabeled(
        flatSubnodes: [FlatSubnode],
        cursor: inout Int,
        firstNull: inout Int,
        lastNull: inout Int
    ) -> Bool {
        var skipped = false
        while cursor < flatSubnodes.count && flatSubnodes[cursor].isLabeled != true {
            if skipped != true {
                firstNull = cursor
            }
            lastNull = cursor
            skipped = true
            cursor += 1
        }
        return skipped
    }

    private static func findQuestionNodeIndex(
        in lattice: Lattice,
        bestNodeIDs: [Int],
        surfaces: [String]
    ) -> Int {
        var index = bestNodeIDs.count - 1
        var questionIndex = 0
        while 0 <= index {
            let node = lattice.nodes[bestNodeIDs[index]]
            let isSinglePunct = (node.end - node.surfaceBegin) == 1
                && lattice.text.properties[node.surfaceBegin].generalCategory().isPunctuation()
            if isSinglePunct != true {
                break
            }
            let surf = surfaces[index]
            if 0 < questionIndex || surf == "?" || surf == "？" {
                questionIndex = index
            }
            index -= 1
        }
        if 0 < questionIndex {
            return questionIndex
        }
        if index < 0 {
            return 0
        }
        if surfaces[index] == "か"
            && 1 <= index
            && (surfaces[index - 1] == "ます" || surfaces[index - 1] == "です") {
            return index
        }
        return 0
    }

    private static func subnodeSpellingOrPron(
        in lattice: Lattice,
        surfaceNodeID: Int,
        part: PronPart
    ) -> String {
        if part.spelling.isEmpty != true {
            return part.spelling
        }
        if lattice.nodes[surfaceNodeID].parts.count == 1 {
            return lattice.surface(of: surfaceNodeID)
        }
        if SpecialPron.isSpecial(part.pron) != true {
            return part.pron
        }
        return ""
    }

    private static func normalizedContextPron(_ pron: String) -> String {
        if pron.hasPrefix("sil") {
            return "sil"
        }
        return pron
    }

    private func extractBaseFeatures(
        in lattice: Lattice,
        bestNodeIDs: [Int],
        surfaces: [String],
        flatSubnodes: [FlatSubnode],
        flatIndex: Int,
        moras: [String],
        questionNodeIndex: Int,
        suffixWords: SuffixWordVerbalizer?
    ) -> [String] {
        let currentFlat = flatSubnodes[flatIndex]
        let nodeIndex = currentFlat.nodeIndex
        let partIndex = currentFlat.partIndex
        let nodeID = bestNodeIDs[nodeIndex]
        let node = lattice.nodes[nodeID]
        let subnode = node.parts[partIndex]
        let surface = surfaces[nodeIndex]
        let numMoras = moras.count
        var features: [String] = []

        if 0 < questionNodeIndex {
            let concatPron = node.concatenatedPron()
            func addQuestionFeature(tag: String, qIndex: Int) {
                if nodeIndex < 6 {
                    features.append("\(tag)\(nodeIndex)_W:\(surface)_P:\(concatPron)")
                }
                if (qIndex - 6) <= nodeIndex {
                    features.append("\(tag)\(nodeIndex - qIndex)_W:\(surface)_P:\(concatPron)")
                }
            }
            let qSurface = surfaces[questionNodeIndex]
            if qSurface == "?" || qSurface == "？" {
                addQuestionFeature(tag: "Q", qIndex: questionNodeIndex)
                if 1 <= questionNodeIndex && (questionNodeIndex - 1) < bestNodeIDs.count {
                    addQuestionFeature(
                        tag: "Q(\(surfaces[questionNodeIndex - 1]))",
                        qIndex: questionNodeIndex
                    )
                }
            } else {
                addQuestionFeature(tag: "Q", qIndex: questionNodeIndex + 1)
                addQuestionFeature(
                    tag: "Q(\(qSurface))",
                    qIndex: questionNodeIndex + 1
                )
            }
        }

        if JapaneseUtil.isAccentNumber(surface) {
            features.append("N")
        }

        if let verbalizer = suffixWords, node.parts.count == 1 {
            if let counterType = verbalizer.counterSuffixType(
                suffix: surface,
                reading: node.parts[0].pron
            ) {
                features.append("C")
                features.append("C:\(counterType)")
            }
        }

        if JapaneseUtil.isSpecialSound(subnode.pron) {
            features.append("SP")
        }

        let lexAccents = currentFlat.lexAccents
        for lex in lexAccents {
            let lexInt = Int(lex)
            switch true {
            case lexInt == 0:
                features.append("LA:0")
            case lexInt == numMoras:
                features.append("LA:-1")
            case lexInt == (numMoras - 1) && 2 <= numMoras:
                features.append("LA:-2_\(moras[numMoras - 2])\(moras[numMoras - 1])")
            case lexInt == (numMoras - 2) && 3 <= numMoras:
                features.append("LA:-3_\(moras[numMoras - 3])\(moras[numMoras - 2])")
            default:
                break
            }
        }

        for i in 0..<numMoras {
            features.append("M-\(numMoras - i):\(moras[i])")
        }
        if 2 < numMoras {
            features.append("M-2..-1:\(moras[numMoras - 2])\(moras[numMoras - 1])")
        }

        let nmFeature = "NM:\(numMoras)"
        for i in 0..<numMoras {
            features.append("\(nmFeature)_M\(i + 1):\(moras[i])")
        }
        for lex in lexAccents where Int(lex) <= numMoras {
            features.append("\(nmFeature)_LEX:\(lex)")
        }
        features.append(nmFeature)

        let nodeSurfaceFeature = "W:\(surface)"
        let leftSurface = if 0 < nodeIndex { surfaces[nodeIndex - 1] } else { "" }
        let rightSurface = if (nodeIndex + 1) < surfaces.count { surfaces[nodeIndex + 1] } else { "" }
        let wl1Feature = "WL1:\(leftSurface)"
        let wr1Feature = "WR1:\(rightSurface)"

        features.append(wl1Feature)
        features.append(nodeSurfaceFeature)
        features.append(wr1Feature)

        let subnodePronFeature = "P:\(subnode.pron)"
        let subnodeSpellingFeature = "S:\(Self.subnodeSpellingOrPron(in: lattice, surfaceNodeID: nodeID, part: subnode))"

        // Reverse subnode iteration evaluates the parent node at the underlying forward iterator position (`targetFlat + 1` for `0 < offset`),
        // which trained pitch-accent weights rely on when resolving single-subnode surface spellings for `SL2`.
        var leftProns: [String] = ["sil", "sil"]
        var leftSpellings: [String] = ["sil", "sil"]
        for offset in 0..<2 {
            let targetFlat = flatIndex - 1 - offset
            if 0 <= targetFlat {
                let target = flatSubnodes[targetFlat]
                let targetPart = lattice.nodes[bestNodeIDs[target.nodeIndex]].parts[target.partIndex]
                let surfaceNodeIndex: Int = if offset == 0 {
                    target.nodeIndex
                } else {
                    flatSubnodes[targetFlat + 1].nodeIndex
                }
                leftProns[offset] = Self.normalizedContextPron(target.pron)
                leftSpellings[offset] = Self.subnodeSpellingOrPron(
                    in: lattice,
                    surfaceNodeID: bestNodeIDs[surfaceNodeIndex],
                    part: targetPart
                )
            }
        }

        var rightProns: [String] = ["sil", "sil"]
        var rightSpellings: [String] = ["sil", "sil"]
        for offset in 0..<2 {
            let targetFlat = flatIndex + 1 + offset
            if targetFlat < flatSubnodes.count {
                let target = flatSubnodes[targetFlat]
                let targetNodeID = bestNodeIDs[target.nodeIndex]
                let targetPart = lattice.nodes[targetNodeID].parts[target.partIndex]
                rightProns[offset] = Self.normalizedContextPron(target.pron)
                rightSpellings[offset] = Self.subnodeSpellingOrPron(
                    in: lattice,
                    surfaceNodeID: targetNodeID,
                    part: targetPart
                )
            }
        }

        let pl1Feature = "PL1:\(leftProns[0])"
        let pl2Feature = "PL2:\(leftProns[1])"
        let pl1BytesFeature = "PL1:\(leftProns[0].utf8.count)"
        let sl1Feature = "SL1:\(leftSpellings[0])"
        let sl2Feature = "SL2:\(leftSpellings[1])"

        let pr1Feature = "PR1:\(rightProns[0])"
        let pr2Feature = "PR2:\(rightProns[1])"
        let pr1BytesFeature = "PR1NM:\(rightProns[0].utf8.count)"
        let sr1Feature = "SR1:\(rightSpellings[0])"
        let sr2Feature = "SR2:\(rightSpellings[1])"

        for lex in lexAccents where Int(lex) <= numMoras {
            features.append("\(nmFeature)_LEX:\(lex)_\(pl1Feature)")
            features.append("\(nmFeature)_LEX:\(lex)_\(pr1Feature)")
        }

        features.append("\(nodeSurfaceFeature)_\(subnodePronFeature)")
        features.append("\(wr1Feature)_\(pr1Feature)")
        features.append(pl1BytesFeature)
        features.append(pr1BytesFeature)
        features.append("\(pl1Feature)_\(subnodePronFeature)_\(pr1Feature)")

        if (pl1Feature.hasSuffix("sil") && pl2Feature.hasSuffix("sil")) != true {
            features.append("\(pl2Feature)_\(pl1Feature)")
        }

        features.append("\(pl1Feature)_\(subnodePronFeature)")

        if 1 <= version {
            features.append("\(sl2Feature)_\(pl2Feature)_\(sl1Feature)_\(pl1Feature)_\(subnodeSpellingFeature)_\(subnodePronFeature)")
            features.append("\(subnodeSpellingFeature)_\(subnodePronFeature)_\(sr1Feature)_\(pr1Feature)_\(sr2Feature)_\(pr2Feature)")
            features.append("\(sl2Feature)_\(pl2Feature)_\(sl1Feature)_\(pl1Feature)_\(subnodeSpellingFeature)_\(subnodePronFeature)_\(sr1Feature)_\(pr1Feature)")
            features.append("\(sl2Feature)_\(pl2Feature)_\(sl1Feature)_\(pl1Feature)_\(subnodeSpellingFeature)_\(subnodePronFeature)_\(sr1Feature)_\(pr1Feature)_\(sr2Feature)_\(pr2Feature)")
        }

        features.append(pl1Feature)
        features.append(pl2Feature)
        features.append("\(pr1Feature)_\(pr2Feature)")
        features.append("\(subnodePronFeature)_\(pr1Feature)")
        features.append(pr1Feature)
        features.append(pr2Feature)
        features.append(subnodePronFeature)

        let text = lattice.text
        let categories = text.categories
        func catString(_ begin: Int, _ end: Int) -> String {
            String(decoding: categories[begin..<end], as: UTF8.self)
        }

        var c0: String? = nil
        var ch0: String? = nil
        var chm1: String? = nil
        if node.begin < node.end {
            let builtC0 = "C0:\(catString(node.begin, node.begin + 1))"
            let builtCh0 = "CH0:\(text.string(from: node.begin, to: node.begin + 1))"
            let builtCm1 = "C-1:\(catString(node.end - 1, node.end))"
            let builtChm1 = "CH-1:\(text.string(from: node.end - 1, to: node.end))"
            c0 = builtC0
            ch0 = builtCh0
            chm1 = builtChm1
            features.append(builtC0)
            features.append("\(builtC0)_\(nmFeature)")
            features.append("\(builtCm1)_\(nmFeature)")
        }
        features.append("WC:\(catString(node.begin, node.end))")

        var l1Cm1: String? = nil
        var l1Chm1: String? = nil
        if 0 < nodeIndex {
            let prevNode = lattice.nodes[bestNodeIDs[nodeIndex - 1]]
            let prevSurfBegin = text.skipWhitespaces(from: prevNode.begin)
            if prevSurfBegin < prevNode.end {
                l1Cm1 = "L1C-1:\(catString(prevNode.end - 1, prevNode.end))"
                l1Chm1 = "L1CH-1:\(text.string(from: prevNode.end - 1, to: prevNode.end))"
            }
            features.append("WL1C:\(catString(prevSurfBegin, prevNode.end))")
        }

        if let curC0 = c0, let prevCm1 = l1Cm1 {
            features.append("\(prevCm1)_\(curC0)")
            features.append("\(prevCm1)_\(nodeSurfaceFeature)")
        }
        if let curCh0 = ch0, let prevChm1 = l1Chm1 {
            features.append("\(prevChm1)_\(curCh0)")
            features.append(prevChm1)
        }

        var r1C0: String? = nil
        var r1Ch0: String? = nil
        if (nodeIndex + 1) < bestNodeIDs.count {
            let nextNode = lattice.nodes[bestNodeIDs[nodeIndex + 1]]
            let nextSurfBegin = text.skipWhitespaces(from: nextNode.begin)
            if nextSurfBegin < nextNode.end {
                r1C0 = "R1C0:\(catString(nextSurfBegin, nextSurfBegin + 1))"
                r1Ch0 = "R1CH0:\(text.string(from: nextSurfBegin, to: nextSurfBegin + 1))"
            }
            features.append("WR1C:\(catString(nextSurfBegin, nextNode.end))")
        }

        if let curChm1 = chm1, let nextCh0 = r1Ch0 {
            features.append("\(curChm1)_\(nextCh0)")
            features.append(nextCh0)
        }
        if let curC0 = c0, let nextC0 = r1C0 {
            features.append("\(curC0)_\(nextC0)")
            features.append("\(nodeSurfaceFeature)_\(nextC0)")
        }

        var r2C0: String? = nil
        if (nodeIndex + 2) < bestNodeIDs.count {
            let next2Node = lattice.nodes[bestNodeIDs[nodeIndex + 2]]
            let next2SurfBegin = text.skipWhitespaces(from: next2Node.begin)
            if next2SurfBegin < next2Node.end {
                r2C0 = "R2C0:\(catString(next2SurfBegin, next2SurfBegin + 1))"
            }
        }

        if let curC0 = c0, let next2C0 = r2C0 {
            features.append("\(curC0)_\(next2C0)")
        }
        if let nextC0 = r1C0, let next2C0 = r2C0 {
            features.append("\(nextC0)_\(next2C0)")
            features.append("\(wr1Feature)_\(next2C0)")
        }

        return features
    }
}
