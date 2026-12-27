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

/// Non-owning UTF-8 byte span pinned for the duration of a single `predictAccents` call.
private struct PitchByteSpan {
    let base: UnsafePointer<UInt8>
    let count: Int

    @inline(__always)
    func isEmpty() -> Bool {
        count == 0
    }

    @inline(__always)
    func hasSilPrefix() -> Bool {
        3 <= count
            && base[0] == 0x73
            && base[1] == 0x69
            && base[2] == 0x6C
    }

    @inline(__always)
    func hasSilSuffix() -> Bool {
        3 <= count
            && base[count - 3] == 0x73
            && base[count - 2] == 0x69
            && base[count - 1] == 0x6C
    }

    @inline(__always)
    func isUnknownSpecial() -> Bool {
        count == 1 && base[0] == 0x2A
    }

    @inline(__always)
    func isEmptySpecial() -> Bool {
        count == 3
            && base[0] == 0xE2
            && base[1] == 0x88
            && base[2] == 0x85
    }

    @inline(__always)
    func isSpecialPron() -> Bool {
        isEmptySpecial() || isUnknownSpecial() || hasSilPrefix()
    }

    @inline(__always)
    func startsWithHiraganaYoon() -> Bool {
        if count < 3 || base[0] != 0xE3 {
            return false
        }
        let firstCodePoint = JapaneseMoras.decodeE3Scalar(base, at: 0)
        return JapaneseUtil.isHiraganaYoon(firstCodePoint)
    }

    @inline(__always)
    func endsWithHiraganaN() -> Bool {
        3 <= count
            && base[count - 3] == 0xE3
            && base[count - 2] == 0x82
            && base[count - 1] == 0x93
    }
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

/// Non-allocating UTF-8 counterpart of `AccentPhraseBeginRuleIterator` used on pinned subnode spans.
private struct AccentPhraseBeginRuleSpanIterator {
    var prevPron: PitchByteSpan
    var hasPrevPron: Bool
    var isPrevSil: Bool

    @inline(__always)
    init(emptySpan: PitchByteSpan) {
        self.prevPron = emptySpan
        self.hasPrevPron = false
        self.isPrevSil = true
    }

    @inline(__always)
    mutating func next(for pron: PitchByteSpan) -> AccentPhraseBeginRule {
        if pron.isEmptySpecial() {
            return .forbidden
        }
        let previousPron = prevPron
        let hadPrevious = hasPrevPron
        prevPron = pron
        hasPrevPron = pron.isEmpty() != true
        let previousWasSil = isPrevSil
        isPrevSil = pron.hasSilPrefix() || pron.isUnknownSpecial()

        if previousWasSil {
            return .required
        }
        if hadPrevious
            && (pron.startsWithHiraganaYoon() != true || previousPron.endsWithHiraganaN()) != true {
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

/// ASCII integer formatting helpers writing directly into raw scratch buffers.
private enum PitchASCII {
    @inline(__always)
    static func writeUInt(
        _ value: Int,
        to dst: UnsafeMutablePointer<UInt8>,
        at offset: Int
    ) -> Int {
        if value < 10 {
            dst[offset] = UInt8(0x30 + value)
            return offset + 1
        }
        if value < 100 {
            let tens = value / 10
            let ones = value - (tens * 10)
            dst[offset + 0] = UInt8(0x30 + tens)
            dst[offset + 1] = UInt8(0x30 + ones)
            return offset + 2
        }
        if value < 1000 {
            let hundreds = value / 100
            let rem = value - (hundreds * 100)
            let tens = rem / 10
            let ones = rem - (tens * 10)
            dst[offset + 0] = UInt8(0x30 + hundreds)
            dst[offset + 1] = UInt8(0x30 + tens)
            dst[offset + 2] = UInt8(0x30 + ones)
            return offset + 3
        }
        var remaining = value
        var end = offset
        while 0 < remaining {
            let next = remaining / 10
            let digit = remaining - (next * 10)
            dst[end] = UInt8(0x30 + digit)
            end += 1
            remaining = next
        }
        var left = offset
        var right = end - 1
        while left < right {
            let tmp = dst[left]
            dst[left] = dst[right]
            dst[right] = tmp
            left += 1
            right -= 1
        }
        return end
    }

    @inline(__always)
    static func writeInt(
        _ value: Int,
        to dst: UnsafeMutablePointer<UInt8>,
        at offset: Int
    ) -> Int {
        if value < 0 {
            dst[offset] = 0x2D
            return writeUInt(
                -1 * value,
                to: dst,
                at: offset + 1
            )
        }
        return writeUInt(
            value,
            to: dst,
            at: offset
        )
    }

    @inline(__always)
    static func packLE8(_ src: UnsafePointer<UInt8>, count: Int) -> UInt64 {
        var packed: UInt64 = 0
        for idx in 0..<count {
            packed |= (UInt64(src[idx]) << UInt64(8 * idx))
        }
        return packed
    }
}

/// Precomputed transition weight tables for `mora <= 7` (`88x88`) and `lexMora <= 5` (`175x175`),
/// stored in target-major layout (`[(toIdx * dimension) + fromIdx]`) for contiguous Viterbi predecessor sweeps.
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

    private struct PackedKeyPart {
        var packedLE: UInt64
        var length: Int
        var uniqueIdx: Int
    }

    let moraStateWeightsByTarget: [Float]
    let lexMoraStateWeightsByTarget: [Float]

    init(indexer: FeatureIndexer) {
        let totalPairBufferElements = (Self.numUniqueStates * Self.numUniqueStates)
        var builtMoraWeights: [Float] = []
        var builtLexWeights: [Float] = []

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { keyBuf in
            guard let bufPtr = keyBuf.baseAddress else {
                return
            }
            let rawBuf = UnsafeMutableRawPointer(bufPtr)

            var uniqueStates = [JapaneseAccentState](
                repeating: JapaneseAccentState.null,
                count: Self.numUniqueStates
            )
            var uniqueParts = [PackedKeyPart](
                repeating: PackedKeyPart(packedLE: 0, length: 0, uniqueIdx: 0),
                count: Self.numUniqueStates
            )
            for s in 0..<Self.maxRegularUniqueStates {
                uniqueStates[s] = JapaneseAccentState(id: UInt8(s))
            }
            uniqueStates[Self.maxRegularUniqueStates] = JapaneseAccentState.afterDownPitch
            uniqueStates[Self.maxRegularUniqueStates + 1] = JapaneseAccentState.null

            for uIdx in 0..<Self.numUniqueStates {
                let len = PitchASCII.writeUInt(
                    Int(uniqueStates[uIdx].id),
                    to: bufPtr,
                    at: 0
                )
                uniqueParts[uIdx] = PackedKeyPart(
                    packedLE: PitchASCII.packLE8(UnsafePointer(bufPtr), count: len),
                    length: len,
                    uniqueIdx: uIdx
                )
            }

            withUnsafeTemporaryAllocation(of: Float.self, capacity: totalPairBufferElements) { stateTransBuf in
                guard let stateTrans = stateTransBuf.baseAddress else {
                    return
                }
                for i in 0..<Self.numUniqueStates {
                    let fromPart = uniqueParts[i]
                    rawBuf.storeBytes(
                        of: fromPart.packedLE.littleEndian,
                        toByteOffset: 0,
                        as: UInt64.self
                    )
                    bufPtr[fromPart.length] = 0x3A
                    let rhsStart = fromPart.length + 1
                    let rowBase = i * Self.numUniqueStates
                    for j in 0..<Self.numUniqueStates {
                        let toPart = uniqueParts[j]
                        rawBuf.storeBytes(
                            of: toPart.packedLE.littleEndian,
                            toByteOffset: rhsStart,
                            as: UInt64.self
                        )
                        stateTrans[rowBase + j] = Self.lookupWeightPointer(
                            indexer: indexer,
                            base: UnsafePointer(bufPtr),
                            count: rhsStart + toPart.length
                        )
                    }
                }

                var moraParts = [PackedKeyPart](
                    repeating: PackedKeyPart(packedLE: 0, length: 0, uniqueIdx: 0),
                    count: Self.numCachedMoraStates
                )
                for mora in 0...Self.maxCachedMoras {
                    for uIdx in 0..<Self.numUniqueStates {
                        let state = uniqueStates[uIdx]
                        let cacheIdx = Self.cachedMoraStateIndex(
                            moraCount: mora,
                            state: state
                        )
                        if 0 <= cacheIdx {
                            var pos = PitchASCII.writeUInt(mora, to: bufPtr, at: 0)
                            bufPtr[pos] = 0x2F
                            pos += 1
                            pos = PitchASCII.writeUInt(Int(state.id), to: bufPtr, at: pos)
                            moraParts[cacheIdx] = PackedKeyPart(
                                packedLE: PitchASCII.packLE8(UnsafePointer(bufPtr), count: pos),
                                length: pos,
                                uniqueIdx: uIdx
                            )
                        }
                    }
                }

                let moraMatrixCount = Self.numCachedMoraStates * Self.numCachedMoraStates
                builtMoraWeights = Array<Float>(unsafeUninitializedCapacity: moraMatrixCount) { outBuf, initializedCount in
                    if let outPtr = outBuf.baseAddress {
                        for fromIdx in 0..<Self.numCachedMoraStates {
                            let fromPart = moraParts[fromIdx]
                            rawBuf.storeBytes(
                                of: fromPart.packedLE.littleEndian,
                                toByteOffset: 0,
                                as: UInt64.self
                            )
                            bufPtr[fromPart.length] = 0x3A
                            let rhsStart = fromPart.length + 1
                            let uRowBase = fromPart.uniqueIdx * Self.numUniqueStates
                            for toIdx in 0..<Self.numCachedMoraStates {
                                let toPart = moraParts[toIdx]
                                rawBuf.storeBytes(
                                    of: toPart.packedLE.littleEndian,
                                    toByteOffset: rhsStart,
                                    as: UInt64.self
                                )
                                let moraWeight = Self.lookupWeightPointer(
                                    indexer: indexer,
                                    base: UnsafePointer(bufPtr),
                                    count: rhsStart + toPart.length
                                )
                                outPtr[(toIdx * Self.numCachedMoraStates) + fromIdx] =
                                    stateTrans[uRowBase + toPart.uniqueIdx] + moraWeight
                            }
                        }
                    }
                    initializedCount = moraMatrixCount
                }
            }

            var lexParts = [PackedKeyPart](
                repeating: PackedKeyPart(packedLE: 0, length: 0, uniqueIdx: 0),
                count: Self.numCachedLexMoraStates
            )
            for mora in 1...Self.maxCachedLexMoras {
                for lex in 0...UInt8(mora) {
                    for uIdx in 0..<Self.numUniqueStates {
                        let state = uniqueStates[uIdx]
                        let cacheIdx = Self.cachedLexMoraStateIndex(
                            moraCount: mora,
                            lexAccent: lex,
                            state: state
                        )
                        if 0 <= cacheIdx {
                            var pos = PitchASCII.writeUInt(mora, to: bufPtr, at: 0)
                            bufPtr[pos] = 0x2F
                            pos += 1
                            pos = PitchASCII.writeUInt(Int(lex), to: bufPtr, at: pos)
                            bufPtr[pos] = 0x2F
                            pos += 1
                            pos = PitchASCII.writeUInt(Int(state.id), to: bufPtr, at: pos)
                            lexParts[cacheIdx] = PackedKeyPart(
                                packedLE: PitchASCII.packLE8(UnsafePointer(bufPtr), count: pos),
                                length: pos,
                                uniqueIdx: 0
                            )
                        }
                    }
                }
            }

            let lexMatrixCount = Self.numCachedLexMoraStates * Self.numCachedLexMoraStates
            builtLexWeights = Array<Float>(unsafeUninitializedCapacity: lexMatrixCount) { outBuf, initializedCount in
                if let outPtr = outBuf.baseAddress {
                    for fromIdx in 0..<Self.numCachedLexMoraStates {
                        let fromPart = lexParts[fromIdx]
                        rawBuf.storeBytes(
                            of: fromPart.packedLE.littleEndian,
                            toByteOffset: 0,
                            as: UInt64.self
                        )
                        bufPtr[fromPart.length] = 0x3A
                        let rhsStart = fromPart.length + 1
                        for toIdx in 0..<Self.numCachedLexMoraStates {
                            let toPart = lexParts[toIdx]
                            rawBuf.storeBytes(
                                of: toPart.packedLE.littleEndian,
                                toByteOffset: rhsStart,
                                as: UInt64.self
                            )
                            outPtr[(toIdx * Self.numCachedLexMoraStates) + fromIdx] = Self.lookupWeightPointer(
                                indexer: indexer,
                                base: UnsafePointer(bufPtr),
                                count: rhsStart + toPart.length
                            )
                        }
                    }
                }
                initializedCount = lexMatrixCount
            }
        }

        self.moraStateWeightsByTarget = builtMoraWeights
        self.lexMoraStateWeightsByTarget = builtLexWeights
    }

    @inline(__always)
    static func lookupWeightPointer(
        indexer: FeatureIndexer,
        base: UnsafePointer<UInt8>,
        count: Int
    ) -> Float {
        let fingerprint = FarmHash.hash32(
            UnsafeRawBufferPointer(
                start: UnsafeRawPointer(base),
                count: count
            )
        )
        guard let id = indexer.index(of: fingerprint) else {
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
    func withPointers<Result>(
        _ body: (UnsafePointer<Float>, UnsafePointer<Float>) -> Result
    ) -> Result {
        moraStateWeightsByTarget.withUnsafeBufferPointer { moraBuf in
            lexMoraStateWeightsByTarget.withUnsafeBufferPointer { lexBuf in
                guard let moraBase = moraBuf.baseAddress,
                      let lexBase = lexBuf.baseAddress else {
                    fatalError("AccentEdgeWeightCache buffers must be non-empty")
                }
                return body(moraBase, lexBase)
            }
        }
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
        let localState: Int = if Int(state.id) < numRegular {
            Int(state.id)
        } else {
            if state.isAfterDownPitch() {
                numRegular
            } else {
                -1
            }
        }
        if localState < 0 {
            return -1
        }
        let numStates = numRegular + 1
        return lexMoraBaseOffsets[moraCount] + (Int(lexAccent) * numStates) + localState
    }
}

/// Pinned raw pointers to `MecariText` buffers for zero-ARC feature construction.
private struct PinnedLatticeText {
    let utf8Base: UnsafePointer<UInt8>
    let utf8Count: Int
    let offsetsBase: UnsafePointer<Int>
    let offsetsCount: Int
    let categoriesBase: UnsafePointer<UInt8>
    let categoriesCount: Int
    let scalarsBase: UnsafePointer<UInt32>
    let scalarsCount: Int

    @inline(__always)
    func textSpan(from begin: Int, to end: Int) -> PitchByteSpan {
        let byteBegin = offsetsBase[begin]
        let byteEnd = offsetsBase[end]
        return PitchByteSpan(
            base: utf8Base + byteBegin,
            count: byteEnd - byteBegin
        )
    }

    @inline(__always)
    func categorySpan(from begin: Int, to end: Int) -> PitchByteSpan {
        PitchByteSpan(
            base: categoriesBase + begin,
            count: end - begin
        )
    }

    @inline(__always)
    func skipWhitespaces(from startPosition: Int) -> Int {
        var current = startPosition
        while current < scalarsCount {
            if categoriesBase[current] != CharCategory.whiteSpace {
                return current
            }
            current += 1
        }
        return scalarsCount
    }
}

/// Flattens the 4 `withUnsafeBufferPointer` borrows of `MecariText` into a single non-nested call.
@inline(__always)
private func withPinnedLatticeText<Result>(
    _ text: MecariText,
    _ body: (PinnedLatticeText) -> Result
) -> Result {
    var fallbackByte: UInt8 = 0
    var fallbackOffset: Int = 0
    var fallbackScalar: UInt32 = 0
    return withUnsafePointer(to: &fallbackByte) { fbByte in
        withUnsafePointer(to: &fallbackOffset) { fbOffset in
            withUnsafePointer(to: &fallbackScalar) { fbScalar in
                text.utf8.withUnsafeBufferPointer { utf8Buf in
                    text.offsets.withUnsafeBufferPointer { offsetsBuf in
                        text.categories.withUnsafeBufferPointer { catBuf in
                            text.scalars.withUnsafeBufferPointer { scalarsBuf in
                                let utf8Ptr = if let base = utf8Buf.baseAddress { base } else { fbByte }
                                let offsetsPtr = if let base = offsetsBuf.baseAddress { base } else { fbOffset }
                                let catPtr = if let base = catBuf.baseAddress { base } else { fbByte }
                                let scalarsPtr = if let base = scalarsBuf.baseAddress { base } else { fbScalar }
                                let pinned = PinnedLatticeText(
                                    utf8Base: utf8Ptr,
                                    utf8Count: utf8Buf.count,
                                    offsetsBase: offsetsPtr,
                                    offsetsCount: offsetsBuf.count,
                                    categoriesBase: catPtr,
                                    categoriesCount: catBuf.count,
                                    scalarsBase: scalarsPtr,
                                    scalarsCount: scalarsBuf.count
                                )
                                return body(pinned)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Linear pitch-accent feature extractor and beam-pruned (`20.0`) Viterbi decoder.
struct AccentScorer: Sendable {
    static let latestVersion = 2
    static let beamWidth: Float = 20.0
    static let disallowedScore: Float = -1_000_000_000.0
    private static let prefixHeadroom = 8

    private struct StaticPrefixEntry: Sendable {
        let packedLE: UInt64
        let startOffset: Int
        let length: Int
    }

    private struct ActiveCandidate {
        var cand: Int
        var packedLE: UInt64
        var startOffset: Int
        var length: Int
    }

    private struct NodeMeta {
        var nodeID: Int
        var begin: Int
        var surfaceBegin: Int
        var end: Int
        var partCount: Int
        var surfaceOffset: Int
        var surfaceCount: Int
        var concatPronOffset: Int
        var concatPronCount: Int
    }

    private struct FlatSubnode {
        var nodeIndex: Int
        var partIndex: Int
        var pronOffset: Int
        var pronCount: Int
        var spellingOffset: Int
        var spellingCount: Int
        var lexAccentMask: UInt32
        var moraCount: Int
        var isLabeled: Bool
        var allowedMask: UInt64
        var numCandidates: Int
        var emissionOffset: Int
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

    /// Pre-encoded 8-byte right-aligned prefixes `"AL:<^?><relPitch>:"` indexed by `(absRelPitch << 1) | startBit`.
    private static let prefixTable: [StaticPrefixEntry] = {
        var entries: [StaticPrefixEntry] = []
        entries.reserveCapacity(64)
        for absRel in 0...JapaneseAccentState.maxRepresentableMoraCount {
            for startBit in 0...1 {
                var raw = [UInt8](repeating: 0, count: 8)
                var tmp = [UInt8](repeating: 0, count: 8)
                tmp[0] = 0x41
                tmp[1] = 0x4C
                tmp[2] = 0x3A
                var len = 3
                if startBit == 1 {
                    tmp[len] = 0x5E
                    len += 1
                }
                if absRel == 0 {
                    tmp[len] = 0x30
                    len += 1
                } else {
                    tmp[len] = 0x2D
                    len += 1
                    if 10 <= absRel {
                        let tens = absRel / 10
                        let ones = absRel - (tens * 10)
                        tmp[len] = UInt8(0x30 + tens)
                        tmp[len + 1] = UInt8(0x30 + ones)
                        len += 2
                    } else {
                        tmp[len] = UInt8(0x30 + absRel)
                        len += 1
                    }
                }
                tmp[len] = 0x3A
                len += 1
                let startOffset = 8 - len
                for idx in 0..<len {
                    raw[startOffset + idx] = tmp[idx]
                }
                var packed: UInt64 = 0
                for idx in 0..<8 {
                    packed |= (UInt64(raw[idx]) << UInt64(8 * idx))
                }
                entries.append(
                    StaticPrefixEntry(
                        packedLE: packed,
                        startOffset: startOffset,
                        length: len
                    )
                )
            }
        }
        return entries
    }()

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
    private static func shouldConsiderPitchAccent(_ pron: PitchByteSpan) -> Bool {
        if pron.isSpecialPron() {
            return false
        }
        return pron.count <= (JapaneseAccentState.maxRepresentableMoraCount * 3)
    }

    @inline(__always)
    private static func lexAccentMask(of part: PronPart) -> UInt32 {
        if part.accents.isEmpty {
            return 0
        }
        var mask: UInt32 = 0
        for accent in part.accents where accent <= 31 {
            mask |= (UInt32(1) << UInt32(accent))
        }
        return mask
    }

    private func scoreEdge(
        fromLexAccentMask: UInt32,
        fromMoraCount: Int,
        fromState: JapaneseAccentState,
        toLexAccentMask: UInt32,
        toMoraCount: Int,
        toState: JapaneseAccentState,
        edgeScratch: UnsafeMutablePointer<UInt8>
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
                score = cache.moraStateWeightsByTarget[
                    (toIdx * AccentEdgeWeightCache.numCachedMoraStates) + fromIdx
                ]
            } else {
                score = scoreUncachedMoraEdge(
                    fromMoraCount: fromMoraCount,
                    fromState: fromState,
                    toMoraCount: toMoraCount,
                    toState: toState,
                    edgeScratch: edgeScratch
                )
            }
        } else {
            score = scoreUncachedMoraEdge(
                fromMoraCount: fromMoraCount,
                fromState: fromState,
                toMoraCount: toMoraCount,
                toState: toState,
                edgeScratch: edgeScratch
            )
        }

        if fromLexAccentMask == 0 || toLexAccentMask == 0 {
            return score
        }

        var fromBits = fromLexAccentMask
        while fromBits != 0 {
            let lexFrom = UInt8(fromBits.trailingZeroBitCount)
            fromBits &= (fromBits &- 1)
            let lexFromIdx: Int = if edgeCache != nil {
                AccentEdgeWeightCache.cachedLexMoraStateIndex(
                    moraCount: fromMoraCount,
                    lexAccent: lexFrom,
                    state: fromState
                )
            } else {
                -1
            }
            var toBits = toLexAccentMask
            while toBits != 0 {
                let lexTo = UInt8(toBits.trailingZeroBitCount)
                toBits &= (toBits &- 1)
                if let cache = edgeCache, 0 <= lexFromIdx {
                    let lexToIdx = AccentEdgeWeightCache.cachedLexMoraStateIndex(
                        moraCount: toMoraCount,
                        lexAccent: lexTo,
                        state: toState
                    )
                    if 0 <= lexToIdx {
                        score += cache.lexMoraStateWeightsByTarget[
                            (lexToIdx * AccentEdgeWeightCache.numCachedLexMoraStates) + lexFromIdx
                        ]
                        continue
                    }
                }
                score += scoreUncachedLexEdge(
                    fromMoraCount: fromMoraCount,
                    lexFrom: lexFrom,
                    fromState: fromState,
                    toMoraCount: toMoraCount,
                    lexTo: lexTo,
                    toState: toState,
                    edgeScratch: edgeScratch
                )
            }
        }
        return score
    }

    @inline(never)
    private func scoreUncachedMoraEdge(
        fromMoraCount: Int,
        fromState: JapaneseAccentState,
        toMoraCount: Int,
        toState: JapaneseAccentState,
        edgeScratch: UnsafeMutablePointer<UInt8>
    ) -> Float {
        var pos1 = PitchASCII.writeUInt(Int(fromState.id), to: edgeScratch, at: 0)
        edgeScratch[pos1] = 0x3A
        pos1 += 1
        pos1 = PitchASCII.writeUInt(Int(toState.id), to: edgeScratch, at: pos1)
        let s1 = AccentEdgeWeightCache.lookupWeightPointer(
            indexer: indexer,
            base: UnsafePointer(edgeScratch),
            count: pos1
        )

        var pos2 = PitchASCII.writeUInt(fromMoraCount, to: edgeScratch, at: 0)
        edgeScratch[pos2] = 0x2F
        pos2 += 1
        pos2 = PitchASCII.writeUInt(Int(fromState.id), to: edgeScratch, at: pos2)
        edgeScratch[pos2] = 0x3A
        pos2 += 1
        pos2 = PitchASCII.writeUInt(toMoraCount, to: edgeScratch, at: pos2)
        edgeScratch[pos2] = 0x2F
        pos2 += 1
        pos2 = PitchASCII.writeUInt(Int(toState.id), to: edgeScratch, at: pos2)
        let s2 = AccentEdgeWeightCache.lookupWeightPointer(
            indexer: indexer,
            base: UnsafePointer(edgeScratch),
            count: pos2
        )
        return s1 + s2
    }

    @inline(never)
    private func scoreUncachedLexEdge(
        fromMoraCount: Int,
        lexFrom: UInt8,
        fromState: JapaneseAccentState,
        toMoraCount: Int,
        lexTo: UInt8,
        toState: JapaneseAccentState,
        edgeScratch: UnsafeMutablePointer<UInt8>
    ) -> Float {
        var pos = PitchASCII.writeUInt(fromMoraCount, to: edgeScratch, at: 0)
        edgeScratch[pos] = 0x2F
        pos += 1
        pos = PitchASCII.writeUInt(Int(lexFrom), to: edgeScratch, at: pos)
        edgeScratch[pos] = 0x2F
        pos += 1
        pos = PitchASCII.writeUInt(Int(fromState.id), to: edgeScratch, at: pos)
        edgeScratch[pos] = 0x3A
        pos += 1
        pos = PitchASCII.writeUInt(toMoraCount, to: edgeScratch, at: pos)
        edgeScratch[pos] = 0x2F
        pos += 1
        pos = PitchASCII.writeUInt(Int(lexTo), to: edgeScratch, at: pos)
        edgeScratch[pos] = 0x2F
        pos += 1
        pos = PitchASCII.writeUInt(Int(toState.id), to: edgeScratch, at: pos)
        return AccentEdgeWeightCache.lookupWeightPointer(
            indexer: indexer,
            base: UnsafePointer(edgeScratch),
            count: pos
        )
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

        var totalSubnodes = 0
        var totalPronBytes = 0
        var totalSpellingBytes = 0
        for nodeID in bestNodeIDs {
            let parts = lattice.nodes[nodeID].parts
            totalSubnodes += parts.count
            for part in parts {
                totalPronBytes += part.pron.utf8.count
                totalSpellingBytes += part.spelling.utf8.count
            }
        }
        if totalSubnodes == 0 {
            return results
        }

        withPinnedLatticeText(lattice.text) { pinnedText in
            predictAccentsWithPinnedText(
                in: lattice,
                pinnedText: pinnedText,
                bestNodeIDs: bestNodeIDs,
                totalSubnodes: totalSubnodes,
                totalPronBytes: totalPronBytes,
                totalSpellingBytes: totalSpellingBytes,
                suffixWords: suffixWords,
                results: &results
            )
        }
        return results
    }

    private func predictAccentsWithPinnedText(
        in lattice: Lattice,
        pinnedText: PinnedLatticeText,
        bestNodeIDs: [Int],
        totalSubnodes: Int,
        totalPronBytes: Int,
        totalSpellingBytes: Int,
        suffixWords: SuffixWordVerbalizer?,
        results: inout [[MecariPitchAccent?]]
    ) {
        let nodeCount = bestNodeIDs.count
        let arenaSize = 3 + totalPronBytes + totalSpellingBytes
        let alignedScratchOffset = ((arenaSize + 32 + 7) >> 3) << 3
        let rawFeatureScratchCap = 256 + (10 * (pinnedText.utf8Count + arenaSize + pinnedText.categoriesCount))
        let featureScratchCap = if 1024 < rawFeatureScratchCap { rawFeatureScratchCap } else { 1024 }
        let totalByteBufferCap = alignedScratchOffset + featureScratchCap

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: totalByteBufferCap) { byteBuf in
            guard let byteBase = byteBuf.baseAddress else {
                return
            }
            byteBase[0] = 0x73
            byteBase[1] = 0x69
            byteBase[2] = 0x6C
            let arenaPtr = UnsafePointer(byteBase)
            let edgeScratchPtr = byteBase + arenaSize
            let featureScratchPtr = byteBase + alignedScratchOffset

            withUnsafeTemporaryAllocation(of: NodeMeta.self, capacity: nodeCount) { nodeMetaBuf in
                guard let nodeMetas = nodeMetaBuf.baseAddress else {
                    return
                }
                withUnsafeTemporaryAllocation(of: FlatSubnode.self, capacity: totalSubnodes) { flatBuf in
                    guard let flatSubnodes = flatBuf.baseAddress else {
                        return
                    }
                    runSubnodePipeline(
                        in: lattice,
                        pinnedText: pinnedText,
                        bestNodeIDs: bestNodeIDs,
                        nodeCount: nodeCount,
                        totalSubnodes: totalSubnodes,
                        totalPronBytes: totalPronBytes,
                        arenaMutableBase: byteBase,
                        arenaBase: arenaPtr,
                        edgeScratch: edgeScratchPtr,
                        featureScratch: featureScratchPtr,
                        nodeMetas: nodeMetas,
                        flatSubnodes: flatSubnodes,
                        suffixWords: suffixWords,
                        results: &results
                    )
                }
            }
        }
    }

    private func runSubnodePipeline(
        in lattice: Lattice,
        pinnedText: PinnedLatticeText,
        bestNodeIDs: [Int],
        nodeCount: Int,
        totalSubnodes: Int,
        totalPronBytes: Int,
        arenaMutableBase: UnsafeMutablePointer<UInt8>,
        arenaBase: UnsafePointer<UInt8>,
        edgeScratch: UnsafeMutablePointer<UInt8>,
        featureScratch: UnsafeMutablePointer<UInt8>,
        nodeMetas: UnsafeMutablePointer<NodeMeta>,
        flatSubnodes: UnsafeMutablePointer<FlatSubnode>,
        suffixWords: SuffixWordVerbalizer?,
        results: inout [[MecariPitchAccent?]]
    ) {
        var pronCursor = 3
        var spellingCursor = 3 + totalPronBytes
        var flatCount = 0

        for nodeIdx in 0..<nodeCount {
            let nodeID = bestNodeIDs[nodeIdx]
            let node = lattice.nodes[nodeID]
            let parts = node.parts
            let surfStart = pinnedText.offsetsBase[node.surfaceBegin]
            let surfEnd = pinnedText.offsetsBase[node.end]
            let concatStart = pronCursor

            for partIdx in 0..<parts.count {
                let part = parts[partIdx]
                let pStart = pronCursor
                var pronCopy = part.pron
                let pLen: Int = pronCopy.withUTF8 { utf8 in
                    let len = utf8.count
                    if 0 < len, let src = utf8.baseAddress {
                        (arenaMutableBase + pStart).update(from: src, count: len)
                    }
                    return len
                }
                pronCursor += pLen

                let sStart = spellingCursor
                var sLen = 0
                if part.spelling.isEmpty != true {
                    var spellCopy = part.spelling
                    sLen = spellCopy.withUTF8 { utf8 in
                        let len = utf8.count
                        if 0 < len, let src = utf8.baseAddress {
                            (arenaMutableBase + sStart).update(from: src, count: len)
                        }
                        return len
                    }
                    spellingCursor += sLen
                }

                flatSubnodes[flatCount] = FlatSubnode(
                    nodeIndex: nodeIdx,
                    partIndex: partIdx,
                    pronOffset: pStart,
                    pronCount: pLen,
                    spellingOffset: sStart,
                    spellingCount: sLen,
                    lexAccentMask: Self.lexAccentMask(of: part),
                    moraCount: 0,
                    isLabeled: false,
                    allowedMask: 0,
                    numCandidates: 0,
                    emissionOffset: 0
                )
                flatCount += 1
            }

            nodeMetas[nodeIdx] = NodeMeta(
                nodeID: nodeID,
                begin: node.begin,
                surfaceBegin: node.surfaceBegin,
                end: node.end,
                partCount: parts.count,
                surfaceOffset: surfStart,
                surfaceCount: surfEnd - surfStart,
                concatPronOffset: concatStart,
                concatPronCount: pronCursor - concatStart
            )
        }

        let emptySpan = PitchByteSpan(base: arenaBase, count: 0)
        var beginIter = AccentPhraseBeginRuleSpanIterator(emptySpan: emptySpan)
        var labeledCount = 0
        var totalEmissionFloats = 0
        var maxTrellisStates = 0
        var maxSingleColumnStates = 4

        withUnsafeTemporaryAllocation(of: MoraUTF8Range.self, capacity: 32) { moraBuf in
            guard let moraRanges = moraBuf.baseAddress else {
                return
            }
            for flatIdx in 0..<totalSubnodes {
                let pronBase = arenaBase + flatSubnodes[flatIdx].pronOffset
                let pronCount = flatSubnodes[flatIdx].pronCount
                let pronSpan = PitchByteSpan(base: pronBase, count: pronCount)
                let beginRule = beginIter.next(for: pronSpan)

                if Self.shouldConsiderPitchAccent(pronSpan) != true {
                    flatSubnodes[flatIdx].moraCount = JapaneseMoras.countMorasPointer(
                        pronBase,
                        count: pronCount
                    )
                    continue
                }

                let numMoras = JapaneseMoras.splitOmitNonMoraUTF8Pointer(
                    pronBase,
                    count: pronCount,
                    into: moraRanges,
                    capacity: 32
                )
                flatSubnodes[flatIdx].moraCount = numMoras
                if numMoras == 0 {
                    continue
                }

                let numCandidates = 2 * (numMoras + 1)
                var mask: UInt64 = 0
                var colMaxStates = 0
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
                    let moraRange = if 0 < downPitch {
                        moraRanges[downPitch - 1]
                    } else {
                        MoraUTF8Range(start: 0, end: 0)
                    }
                    if downPitch == 0
                        || JapaneseMoras.isPossibleDownPitchMoraUTF8(
                            pronBase,
                            start: moraRange.start,
                            end: moraRange.end
                        ) {
                        mask |= (UInt64(1) << UInt64(cand))
                        if isStart || 0 < downPitch {
                            colMaxStates += 1
                        } else {
                            colMaxStates += 2
                        }
                    }
                }
                if mask == 0 {
                    continue
                }

                flatSubnodes[flatIdx].isLabeled = true
                flatSubnodes[flatIdx].allowedMask = mask
                flatSubnodes[flatIdx].numCandidates = numCandidates
                flatSubnodes[flatIdx].emissionOffset = totalEmissionFloats
                totalEmissionFloats += numCandidates
                maxTrellisStates += colMaxStates
                if maxSingleColumnStates < colMaxStates {
                    maxSingleColumnStates = colMaxStates
                }
                labeledCount += 1
            }

            if labeledCount == 0 {
                return
            }

            withUnsafeTemporaryAllocation(of: Float.self, capacity: totalEmissionFloats) { emissionsBuf in
                guard let allEmissions = emissionsBuf.baseAddress else {
                    return
                }
                scoreAllSubnodesAndDecode(
                    in: lattice,
                    pinnedText: pinnedText,
                    nodeMetas: UnsafePointer(nodeMetas),
                    nodeCount: nodeCount,
                    flatSubnodes: UnsafePointer(flatSubnodes),
                    totalSubnodes: totalSubnodes,
                    labeledCount: labeledCount,
                    maxTrellisStates: maxTrellisStates,
                    maxSingleColumnStates: maxSingleColumnStates,
                    arenaBase: arenaBase,
                    edgeScratch: edgeScratch,
                    featureScratch: featureScratch,
                    moraRanges: moraRanges,
                    allEmissions: allEmissions,
                    suffixWords: suffixWords,
                    results: &results
                )
            }
        }
    }

    private func scoreAllSubnodesAndDecode(
        in lattice: Lattice,
        pinnedText: PinnedLatticeText,
        nodeMetas: UnsafePointer<NodeMeta>,
        nodeCount: Int,
        flatSubnodes: UnsafePointer<FlatSubnode>,
        totalSubnodes: Int,
        labeledCount: Int,
        maxTrellisStates: Int,
        maxSingleColumnStates: Int,
        arenaBase: UnsafePointer<UInt8>,
        edgeScratch: UnsafeMutablePointer<UInt8>,
        featureScratch: UnsafeMutablePointer<UInt8>,
        moraRanges: UnsafeMutablePointer<MoraUTF8Range>,
        allEmissions: UnsafeMutablePointer<Float>,
        suffixWords: SuffixWordVerbalizer?,
        results: inout [[MecariPitchAccent?]]
    ) {
        let questionIndex = Self.findQuestionNodeIndex(
            in: lattice,
            pinnedText: pinnedText,
            nodeMetas: nodeMetas,
            nodeCount: nodeCount
        )

        withUnsafeTemporaryAllocation(of: ActiveCandidate.self, capacity: 64) { activeBuf in
            guard let activeCandidates = activeBuf.baseAddress else {
                return
            }
            for flatIdx in 0..<totalSubnodes {
                let sub = flatSubnodes[flatIdx]
                if sub.isLabeled != true {
                    continue
                }
                let pronBase = arenaBase + sub.pronOffset
                let numMoras = JapaneseMoras.splitOmitNonMoraUTF8Pointer(
                    pronBase,
                    count: sub.pronCount,
                    into: moraRanges,
                    capacity: 32
                )
                let subEmissions = allEmissions + sub.emissionOffset
                var activeCount = 0
                for cand in 0..<sub.numCandidates {
                    if ((sub.allowedMask >> UInt64(cand)) & 1) == 0 {
                        subEmissions[cand] = Self.disallowedScore
                        continue
                    }
                    subEmissions[cand] = 0
                    let downPitch = Int(JapaneseAccentState.decodeDownPitch(cand))
                    let absRelPitch = if downPitch == 0 { 0 } else { (numMoras + 1) - downPitch }
                    let prefixEntry = Self.prefixTable[(absRelPitch << 1) | (cand & 1)]
                    activeCandidates[activeCount] = ActiveCandidate(
                        cand: cand,
                        packedLE: prefixEntry.packedLE,
                        startOffset: prefixEntry.startOffset,
                        length: prefixEntry.length
                    )
                    activeCount += 1
                }

                scoreBaseFeaturesForSubnode(
                    in: lattice,
                    pinnedText: pinnedText,
                    nodeMetas: nodeMetas,
                    nodeCount: nodeCount,
                    flatSubnodes: flatSubnodes,
                    totalSubnodes: totalSubnodes,
                    flatIndex: flatIdx,
                    moraRanges: UnsafePointer(moraRanges),
                    numMoras: numMoras,
                    questionNodeIndex: questionIndex,
                    suffixWords: suffixWords,
                    arenaBase: arenaBase,
                    featureScratch: featureScratch,
                    activeCandidates: UnsafePointer(activeCandidates),
                    activeCount: activeCount,
                    emissions: subEmissions
                )
            }
        }

        decodeViterbiTrellis(
            flatSubnodes: flatSubnodes,
            totalSubnodes: totalSubnodes,
            labeledCount: labeledCount,
            maxTrellisStates: maxTrellisStates,
            maxSingleColumnStates: maxSingleColumnStates,
            allEmissions: UnsafePointer(allEmissions),
            edgeScratch: edgeScratch,
            results: &results
        )
    }

    // MARK: - Trellis Decoding (`SIMD4<Float>` + Branch-Hoisted SoA Partitioning)

    private enum ColumnEdgeMode {
        case fastNoLex
        case fastSingleLex
        case general
    }

    private func decodeViterbiTrellis(
        flatSubnodes: UnsafePointer<FlatSubnode>,
        totalSubnodes: Int,
        labeledCount: Int,
        maxTrellisStates: Int,
        maxSingleColumnStates: Int,
        allEmissions: UnsafePointer<Float>,
        edgeScratch: UnsafeMutablePointer<UInt8>,
        results: inout [[MecariPitchAccent?]]
    ) {
        let groupCap = maxSingleColumnStates
        let soaCount = 3 * groupCap

        withUnsafeTemporaryAllocation(of: TrellisColumn.self, capacity: labeledCount) { colBuf in
            guard let columns = colBuf.baseAddress else {
                return
            }
            withUnsafeTemporaryAllocation(of: ViterbiState.self, capacity: maxTrellisStates) { stateBuf in
                guard let states = stateBuf.baseAddress else {
                    return
                }
                withUnsafeTemporaryAllocation(of: Float.self, capacity: soaCount + groupCap) { floatBuf in
                    guard let floatScratch = floatBuf.baseAddress else {
                        return
                    }
                    withUnsafeTemporaryAllocation(of: Int32.self, capacity: (3 * soaCount) + groupCap) { intBuf in
                        guard let intScratch = intBuf.baseAddress else {
                            return
                        }
                        if let cache = edgeCache {
                            cache.withPointers { moraBase, lexBase in
                                runViterbiTrellisBody(
                                    flatSubnodes: flatSubnodes,
                                    totalSubnodes: totalSubnodes,
                                    allEmissions: allEmissions,
                                    edgeScratch: edgeScratch,
                                    moraWeightsBase: moraBase,
                                    lexWeightsBase: lexBase,
                                    columns: columns,
                                    states: states,
                                    groupCap: groupCap,
                                    soaScores: floatScratch,
                                    toNullScores: floatScratch + soaCount,
                                    soaMoraIdx: intScratch,
                                    soaLexIdx: intScratch + soaCount,
                                    soaPrevIdx: intScratch + (2 * soaCount),
                                    toNullValid: intScratch + (3 * soaCount),
                                    results: &results
                                )
                            }
                        } else {
                            let unusedWeights = UnsafePointer(floatScratch)
                            runViterbiTrellisBody(
                                flatSubnodes: flatSubnodes,
                                totalSubnodes: totalSubnodes,
                                allEmissions: allEmissions,
                                edgeScratch: edgeScratch,
                                moraWeightsBase: unusedWeights,
                                lexWeightsBase: unusedWeights,
                                columns: columns,
                                states: states,
                                groupCap: groupCap,
                                soaScores: floatScratch,
                                toNullScores: floatScratch + soaCount,
                                soaMoraIdx: intScratch,
                                soaLexIdx: intScratch + soaCount,
                                soaPrevIdx: intScratch + (2 * soaCount),
                                toNullValid: intScratch + (3 * soaCount),
                                results: &results
                            )
                        }
                    }
                }
            }
        }
    }

    private func runViterbiTrellisBody(
        flatSubnodes: UnsafePointer<FlatSubnode>,
        totalSubnodes: Int,
        allEmissions: UnsafePointer<Float>,
        edgeScratch: UnsafeMutablePointer<UInt8>,
        moraWeightsBase: UnsafePointer<Float>,
        lexWeightsBase: UnsafePointer<Float>,
        columns: UnsafeMutablePointer<TrellisColumn>,
        states: UnsafeMutablePointer<ViterbiState>,
        groupCap: Int,
        soaScores: UnsafeMutablePointer<Float>,
        toNullScores: UnsafeMutablePointer<Float>,
        soaMoraIdx: UnsafeMutablePointer<Int32>,
        soaLexIdx: UnsafeMutablePointer<Int32>,
        soaPrevIdx: UnsafeMutablePointer<Int32>,
        toNullValid: UnsafeMutablePointer<Int32>,
        results: inout [[MecariPitchAccent?]]
    ) {
        let computeEdges = 2 <= version
        var columnsCount = 0
        var statesCount = 0

        var flatCursor = 0
        var firstNullIdx = -1
        var lastNullIdx = -1
        var prevHadNulls = Self.advanceToNextLabeled(
            flatSubnodes: flatSubnodes,
            totalSubnodes: totalSubnodes,
            cursor: &flatCursor,
            firstNull: &firstNullIdx,
            lastNull: &lastNullIdx
        )
        var prevLabeledFlatIdx = -1

        let allBase = 0
        let beforeBase = groupCap
        let hasDownBase = 2 * groupCap

        while flatCursor < totalSubnodes {
            let current = flatSubnodes[flatCursor]
            let currentEmissions = allEmissions + current.emissionOffset
            let colOffset = statesCount

            if prevLabeledFlatIdx < 0 {
                for cand in 0..<current.numCandidates {
                    if ((current.allowedMask >> UInt64(cand)) & 1) != 0
                        && JapaneseAccentState.decodePhraseStart(cand) {
                        let st = JapaneseAccentState(
                            phraseStart: true,
                            downPitchMora: JapaneseAccentState.decodeDownPitch(cand),
                            isAfterDownPitch: false
                        )
                        states[statesCount] = ViterbiState(
                            state: st,
                            score: currentEmissions[cand],
                            bestPrevIndex: -1
                        )
                        statesCount += 1
                    }
                }
                if statesCount == colOffset {
                    for cand in 0..<current.numCandidates {
                        if ((current.allowedMask >> UInt64(cand)) & 1) != 0 {
                            let st = JapaneseAccentState(
                                phraseStart: JapaneseAccentState.decodePhraseStart(cand),
                                downPitchMora: JapaneseAccentState.decodeDownPitch(cand),
                                isAfterDownPitch: false
                            )
                            states[statesCount] = ViterbiState(
                                state: st,
                                score: currentEmissions[cand],
                                bestPrevIndex: -1
                            )
                            statesCount += 1
                        }
                    }
                }
            } else {
                let prevCol = columns[columnsCount - 1]
                let prevSub = flatSubnodes[prevLabeledFlatIdx]
                var maxPrevScore = states[prevCol.offset].score
                if 1 < prevCol.size {
                    for pIdx in 1..<prevCol.size {
                        let s = states[prevCol.offset + pIdx].score
                        if maxPrevScore < s {
                            maxPrevScore = s
                        }
                    }
                }
                let beamFloor = maxPrevScore - Self.beamWidth

                let prevMoraCount = prevSub.moraCount
                let currMoraCount = current.moraCount
                let prevLexMask = prevSub.lexAccentMask
                let currLexMask = current.lexAccentMask

                var edgeMode: ColumnEdgeMode = .general
                var prevSingleLex: UInt8 = 0
                var currSingleLex: UInt8 = 0
                if computeEdges && prevHadNulls != true && edgeCache != nil {
                    if (prevLexMask == 0 || currLexMask == 0)
                        && prevMoraCount <= AccentEdgeWeightCache.maxCachedMoras
                        && currMoraCount <= AccentEdgeWeightCache.maxCachedMoras {
                        edgeMode = .fastNoLex
                    } else {
                        if prevLexMask.nonzeroBitCount == 1
                            && currLexMask.nonzeroBitCount == 1
                            && 1 <= prevMoraCount
                            && prevMoraCount <= AccentEdgeWeightCache.maxCachedLexMoras
                            && 1 <= currMoraCount
                            && currMoraCount <= AccentEdgeWeightCache.maxCachedLexMoras {
                            let pLex = UInt8(prevLexMask.trailingZeroBitCount)
                            let cLex = UInt8(currLexMask.trailingZeroBitCount)
                            if Int(pLex) <= prevMoraCount && Int(cLex) <= currMoraCount {
                                prevSingleLex = pLex
                                currSingleLex = cLex
                                edgeMode = .fastSingleLex
                            }
                        }
                    }
                }

                var allCount = 0
                var beforeCount = 0
                var hasDownCount = 0
                for pIdx in 0..<prevCol.size {
                    let prevEntry = states[prevCol.offset + pIdx]
                    if prevEntry.score < beamFloor {
                        continue
                    }
                    let (mIdx, lIdx): (Int32, Int32) = switch edgeMode {
                    case .fastNoLex:
                        (
                            Int32(
                                AccentEdgeWeightCache.cachedMoraStateIndex(
                                    moraCount: prevMoraCount,
                                    state: prevEntry.state
                                )
                            ),
                            0
                        )
                    case .fastSingleLex:
                        (
                            Int32(
                                AccentEdgeWeightCache.cachedMoraStateIndex(
                                    moraCount: prevMoraCount,
                                    state: prevEntry.state
                                )
                            ),
                            Int32(
                                AccentEdgeWeightCache.cachedLexMoraStateIndex(
                                    moraCount: prevMoraCount,
                                    lexAccent: prevSingleLex,
                                    state: prevEntry.state
                                )
                            )
                        )
                    case .general:
                        (0, 0)
                    }

                    let pIdx32 = Int32(pIdx)
                    soaScores[allBase + allCount] = prevEntry.score
                    soaMoraIdx[allBase + allCount] = mIdx
                    soaLexIdx[allBase + allCount] = lIdx
                    soaPrevIdx[allBase + allCount] = pIdx32
                    allCount += 1

                    if prevEntry.state.hasDownPitchInPhrase() {
                        soaScores[hasDownBase + hasDownCount] = prevEntry.score
                        soaMoraIdx[hasDownBase + hasDownCount] = mIdx
                        soaLexIdx[hasDownBase + hasDownCount] = lIdx
                        soaPrevIdx[hasDownBase + hasDownCount] = pIdx32
                        hasDownCount += 1
                    } else {
                        soaScores[beforeBase + beforeCount] = prevEntry.score
                        soaMoraIdx[beforeBase + beforeCount] = mIdx
                        soaLexIdx[beforeBase + beforeCount] = lIdx
                        soaPrevIdx[beforeBase + beforeCount] = pIdx32
                        beforeCount += 1
                    }
                }

                if computeEdges && prevHadNulls {
                    toNullValid.initialize(repeating: 0, count: prevCol.size)
                }

                func relaxAndAppendTarget(
                    targetState: JapaneseAccentState,
                    emission: Float
                ) {
                    let (groupOffset, groupCount): (Int, Int) = switch true {
                    case targetState.phraseStart():
                        (allBase, allCount)
                    case targetState.isAfterDownPitch():
                        (hasDownBase, hasDownCount)
                    default:
                        (beforeBase, beforeCount)
                    }
                    if groupCount == 0 {
                        return
                    }

                    var bestScore = Self.disallowedScore
                    var bestPrev = -1

                    switch edgeMode {
                    case .fastNoLex:
                        let toMoraIdx = AccentEdgeWeightCache.cachedMoraStateIndex(
                            moraCount: currMoraCount,
                            state: targetState
                        )
                        let result = Self.relaxNoLexSIMD(
                            count: groupCount,
                            scores: UnsafePointer(soaScores + groupOffset),
                            moraIndices: UnsafePointer(soaMoraIdx + groupOffset),
                            prevIndices: UnsafePointer(soaPrevIdx + groupOffset),
                            moraRow: moraWeightsBase + (toMoraIdx * AccentEdgeWeightCache.numCachedMoraStates),
                            emission: emission
                        )
                        bestScore = result.bestScore
                        bestPrev = result.bestPrev
                    case .fastSingleLex:
                        let toMoraIdx = AccentEdgeWeightCache.cachedMoraStateIndex(
                            moraCount: currMoraCount,
                            state: targetState
                        )
                        let toLexIdx = AccentEdgeWeightCache.cachedLexMoraStateIndex(
                            moraCount: currMoraCount,
                            lexAccent: currSingleLex,
                            state: targetState
                        )
                        let result = Self.relaxSingleLexSIMD(
                            count: groupCount,
                            scores: UnsafePointer(soaScores + groupOffset),
                            moraIndices: UnsafePointer(soaMoraIdx + groupOffset),
                            lexIndices: UnsafePointer(soaLexIdx + groupOffset),
                            prevIndices: UnsafePointer(soaPrevIdx + groupOffset),
                            moraRow: moraWeightsBase + (toMoraIdx * AccentEdgeWeightCache.numCachedMoraStates),
                            lexRow: lexWeightsBase + (toLexIdx * AccentEdgeWeightCache.numCachedLexMoraStates),
                            emission: emission
                        )
                        bestScore = result.bestScore
                        bestPrev = result.bestPrev
                    case .general:
                        var hasFromNullScore = false
                        var cachedFromNullScore: Float = 0
                        for k in 0..<groupCount {
                            let pIdx = Int(soaPrevIdx[groupOffset + k])
                            let prevEntry = states[prevCol.offset + pIdx]
                            var edgeScore: Float = 0
                            if computeEdges {
                                if prevHadNulls != true {
                                    edgeScore = scoreEdge(
                                        fromLexAccentMask: prevLexMask,
                                        fromMoraCount: prevMoraCount,
                                        fromState: prevEntry.state,
                                        toLexAccentMask: currLexMask,
                                        toMoraCount: currMoraCount,
                                        toState: targetState,
                                        edgeScratch: edgeScratch
                                    )
                                } else {
                                    let firstNull = flatSubnodes[firstNullIdx]
                                    let lastNull = flatSubnodes[lastNullIdx]
                                    let leftNullScore: Float
                                    if toNullValid[pIdx] != 0 {
                                        leftNullScore = toNullScores[pIdx]
                                    } else {
                                        let computedLeft = scoreEdge(
                                            fromLexAccentMask: prevLexMask,
                                            fromMoraCount: prevMoraCount,
                                            fromState: prevEntry.state,
                                            toLexAccentMask: firstNull.lexAccentMask,
                                            toMoraCount: firstNull.moraCount,
                                            toState: JapaneseAccentState.null,
                                            edgeScratch: edgeScratch
                                        )
                                        toNullScores[pIdx] = computedLeft
                                        toNullValid[pIdx] = 1
                                        leftNullScore = computedLeft
                                    }
                                    let rightNullScore: Float
                                    if hasFromNullScore {
                                        rightNullScore = cachedFromNullScore
                                    } else {
                                        let computedRight = scoreEdge(
                                            fromLexAccentMask: lastNull.lexAccentMask,
                                            fromMoraCount: lastNull.moraCount,
                                            fromState: JapaneseAccentState.null,
                                            toLexAccentMask: currLexMask,
                                            toMoraCount: currMoraCount,
                                            toState: targetState,
                                            edgeScratch: edgeScratch
                                        )
                                        cachedFromNullScore = computedRight
                                        hasFromNullScore = true
                                        rightNullScore = computedRight
                                    }
                                    edgeScore = leftNullScore + rightNullScore
                                }
                            }
                            let candidateTotal = (prevEntry.score + edgeScore) + emission
                            if bestPrev == -1 || bestScore < candidateTotal {
                                bestScore = candidateTotal
                                bestPrev = pIdx
                            }
                        }
                    }

                    if bestPrev != -1 {
                        states[statesCount] = ViterbiState(
                            state: targetState,
                            score: bestScore,
                            bestPrevIndex: bestPrev
                        )
                        statesCount += 1
                    }
                }

                for cand in 0..<current.numCandidates {
                    if ((current.allowedMask >> UInt64(cand)) & 1) == 0 {
                        continue
                    }
                    let phraseStart = JapaneseAccentState.decodePhraseStart(cand)
                    let downPitch = JapaneseAccentState.decodeDownPitch(cand)
                    let emission = currentEmissions[cand]

                    if phraseStart || 0 < downPitch {
                        relaxAndAppendTarget(
                            targetState: JapaneseAccentState(
                                phraseStart: phraseStart,
                                downPitchMora: downPitch,
                                isAfterDownPitch: false
                            ),
                            emission: emission
                        )
                    } else {
                        relaxAndAppendTarget(
                            targetState: JapaneseAccentState(
                                phraseStart: false,
                                downPitchMora: 0,
                                isAfterDownPitch: false
                            ),
                            emission: emission
                        )
                        relaxAndAppendTarget(
                            targetState: JapaneseAccentState.afterDownPitch,
                            emission: emission
                        )
                    }
                }
            }

            columns[columnsCount] = TrellisColumn(
                flatSubnodeIndex: flatCursor,
                offset: colOffset,
                size: statesCount - colOffset
            )
            columnsCount += 1
            prevLabeledFlatIdx = flatCursor
            firstNullIdx = -1
            lastNullIdx = -1
            flatCursor += 1
            prevHadNulls = Self.advanceToNextLabeled(
                flatSubnodes: flatSubnodes,
                totalSubnodes: totalSubnodes,
                cursor: &flatCursor,
                firstNull: &firstNullIdx,
                lastNull: &lastNullIdx
            )
        }

        let lastCol = columns[columnsCount - 1]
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
            return
        }

        var currentIdx = bestFinalIdx
        var colCursor = columnsCount - 1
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
    }

    @inline(__always)
    private static func relaxNoLexSIMD(
        count: Int,
        scores: UnsafePointer<Float>,
        moraIndices: UnsafePointer<Int32>,
        prevIndices: UnsafePointer<Int32>,
        moraRow: UnsafePointer<Float>,
        emission: Float
    ) -> (bestScore: Float, bestPrev: Int) {
        var bestScore = disallowedScore
        var bestPrev = -1
        let emissionVec = SIMD4<Float>(repeating: emission)
        var idx = 0
        while (idx + 4) <= count {
            let scores4 = SIMD4<Float>(
                scores[idx + 0],
                scores[idx + 1],
                scores[idx + 2],
                scores[idx + 3]
            )
            let edges4 = SIMD4<Float>(
                moraRow[Int(moraIndices[idx + 0])],
                moraRow[Int(moraIndices[idx + 1])],
                moraRow[Int(moraIndices[idx + 2])],
                moraRow[Int(moraIndices[idx + 3])]
            )
            let totals4 = (scores4 + edges4) + emissionVec
            let t0 = totals4[0]
            if bestPrev == -1 || bestScore < t0 {
                bestScore = t0
                bestPrev = Int(prevIndices[idx + 0])
            }
            let t1 = totals4[1]
            if bestScore < t1 {
                bestScore = t1
                bestPrev = Int(prevIndices[idx + 1])
            }
            let t2 = totals4[2]
            if bestScore < t2 {
                bestScore = t2
                bestPrev = Int(prevIndices[idx + 2])
            }
            let t3 = totals4[3]
            if bestScore < t3 {
                bestScore = t3
                bestPrev = Int(prevIndices[idx + 3])
            }
            idx += 4
        }
        while idx < count {
            let candidateTotal = (scores[idx] + moraRow[Int(moraIndices[idx])]) + emission
            if bestPrev == -1 || bestScore < candidateTotal {
                bestScore = candidateTotal
                bestPrev = Int(prevIndices[idx])
            }
            idx += 1
        }
        return (bestScore, bestPrev)
    }

    @inline(__always)
    private static func relaxSingleLexSIMD(
        count: Int,
        scores: UnsafePointer<Float>,
        moraIndices: UnsafePointer<Int32>,
        lexIndices: UnsafePointer<Int32>,
        prevIndices: UnsafePointer<Int32>,
        moraRow: UnsafePointer<Float>,
        lexRow: UnsafePointer<Float>,
        emission: Float
    ) -> (bestScore: Float, bestPrev: Int) {
        var bestScore = disallowedScore
        var bestPrev = -1
        let emissionVec = SIMD4<Float>(repeating: emission)
        var idx = 0
        while (idx + 4) <= count {
            let scores4 = SIMD4<Float>(
                scores[idx + 0],
                scores[idx + 1],
                scores[idx + 2],
                scores[idx + 3]
            )
            let moraEdges4 = SIMD4<Float>(
                moraRow[Int(moraIndices[idx + 0])],
                moraRow[Int(moraIndices[idx + 1])],
                moraRow[Int(moraIndices[idx + 2])],
                moraRow[Int(moraIndices[idx + 3])]
            )
            let lexEdges4 = SIMD4<Float>(
                lexRow[Int(lexIndices[idx + 0])],
                lexRow[Int(lexIndices[idx + 1])],
                lexRow[Int(lexIndices[idx + 2])],
                lexRow[Int(lexIndices[idx + 3])]
            )
            let edges4 = moraEdges4 + lexEdges4
            let totals4 = (scores4 + edges4) + emissionVec
            let t0 = totals4[0]
            if bestPrev == -1 || bestScore < t0 {
                bestScore = t0
                bestPrev = Int(prevIndices[idx + 0])
            }
            let t1 = totals4[1]
            if bestScore < t1 {
                bestScore = t1
                bestPrev = Int(prevIndices[idx + 1])
            }
            let t2 = totals4[2]
            if bestScore < t2 {
                bestScore = t2
                bestPrev = Int(prevIndices[idx + 2])
            }
            let t3 = totals4[3]
            if bestScore < t3 {
                bestScore = t3
                bestPrev = Int(prevIndices[idx + 3])
            }
            idx += 4
        }
        while idx < count {
            let edgeScore = moraRow[Int(moraIndices[idx])] + lexRow[Int(lexIndices[idx])]
            let candidateTotal = (scores[idx] + edgeScore) + emission
            if bestPrev == -1 || bestScore < candidateTotal {
                bestScore = candidateTotal
                bestPrev = Int(prevIndices[idx])
            }
            idx += 1
        }
        return (bestScore, bestPrev)
    }

    private static func advanceToNextLabeled(
        flatSubnodes: UnsafePointer<FlatSubnode>,
        totalSubnodes: Int,
        cursor: inout Int,
        firstNull: inout Int,
        lastNull: inout Int
    ) -> Bool {
        var skipped = false
        while cursor < totalSubnodes && flatSubnodes[cursor].isLabeled != true {
            if skipped != true {
                firstNull = cursor
            }
            lastNull = cursor
            skipped = true
            cursor += 1
        }
        return skipped
    }

    // MARK: - Zero-Allocation Base Feature Emission Scoring

    @inline(__always)
    private static func isQuestionMarkSpan(_ span: PitchByteSpan) -> Bool {
        if span.count == 1 && span.base[0] == 0x3F {
            return true
        }
        return span.count == 3
            && span.base[0] == 0xEF
            && span.base[1] == 0xBC
            && span.base[2] == 0x9F
    }

    @inline(__always)
    private static func isHiraganaKaSpan(_ span: PitchByteSpan) -> Bool {
        span.count == 3
            && span.base[0] == 0xE3
            && span.base[1] == 0x81
            && span.base[2] == 0x8B
    }

    @inline(__always)
    private static func isHiraganaMasuOrDesuSpan(_ span: PitchByteSpan) -> Bool {
        if span.count != 6 {
            return false
        }
        if span.base[0] != 0xE3
            || span.base[1] != 0x81
            || span.base[3] != 0xE3
            || span.base[4] != 0x81
            || span.base[5] != 0x99 {
            return false
        }
        return span.base[2] == 0xBE || span.base[2] == 0xA7
    }

    private static func findQuestionNodeIndex(
        in lattice: Lattice,
        pinnedText: PinnedLatticeText,
        nodeMetas: UnsafePointer<NodeMeta>,
        nodeCount: Int
    ) -> Int {
        var index = nodeCount - 1
        var questionIndex = 0
        while 0 <= index {
            let meta = nodeMetas[index]
            let isSinglePunct = (meta.end - meta.surfaceBegin) == 1
                && lattice.text.properties[meta.surfaceBegin].generalCategory().isPunctuation()
            if isSinglePunct != true {
                break
            }
            let surf = PitchByteSpan(
                base: pinnedText.utf8Base + meta.surfaceOffset,
                count: meta.surfaceCount
            )
            if 0 < questionIndex || isQuestionMarkSpan(surf) {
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
        let endSurf = PitchByteSpan(
            base: pinnedText.utf8Base + nodeMetas[index].surfaceOffset,
            count: nodeMetas[index].surfaceCount
        )
        if isHiraganaKaSpan(endSurf) && 1 <= index {
            let prevSurf = PitchByteSpan(
                base: pinnedText.utf8Base + nodeMetas[index - 1].surfaceOffset,
                count: nodeMetas[index - 1].surfaceCount
            )
            if isHiraganaMasuOrDesuSpan(prevSurf) {
                return index
            }
        }
        return 0
    }

    @inline(__always)
    private static func isAccentNumberScalars(
        _ scalars: UnsafePointer<UInt32>,
        begin: Int,
        end: Int
    ) -> Bool {
        if end <= begin {
            return false
        }
        for pos in begin..<end {
            let codePoint = scalars[pos]
            if 0x30 <= codePoint && codePoint <= 0x39 {
                continue
            }
            switch codePoint {
            case 0x96F6, 0x3007, 0x4E00, 0x4E8C, 0x4E09, 0x56DB, 0x4E94, 0x516D,
                 0x4E03, 0x516B, 0x4E5D, 0x5341, 0x767E, 0x5343, 0x4E07, 0x5104,
                 0x5146, 0x53C2, 0x58F1, 0x5F10, 0x62FE, 0x9621, 0x842C:
                continue
            default:
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func isSpecialSoundUTF8(_ pron: PitchByteSpan) -> Bool {
        let count = pron.count
        let base = pron.base
        var index = 0
        while index < count {
            let b0 = base[index]
            if b0 == 0xE3 && (index + 3) <= count {
                let codePoint = JapaneseMoras.decodeE3Scalar(base, at: index)
                switch codePoint {
                case 0x3083, 0x3085, 0x3087, 0x30FC, 0x3093, 0x3063:
                    return true
                default:
                    break
                }
                index += 3
                continue
            }
            let step = JapaneseMoras.utf8LeadLength(b0)
            let nextIndex = index + step
            index = if nextIndex < count { nextIndex } else { count }
        }
        return false
    }

    @inline(__always)
    private static func subnodeSpellingOrPronSpan(
        subnode: FlatSubnode,
        surfaceNodeMeta: NodeMeta,
        pinnedText: PinnedLatticeText,
        arenaBase: UnsafePointer<UInt8>
    ) -> PitchByteSpan {
        if 0 < subnode.spellingCount {
            return PitchByteSpan(
                base: arenaBase + subnode.spellingOffset,
                count: subnode.spellingCount
            )
        }
        if surfaceNodeMeta.partCount == 1 {
            return PitchByteSpan(
                base: pinnedText.utf8Base + surfaceNodeMeta.surfaceOffset,
                count: surfaceNodeMeta.surfaceCount
            )
        }
        let pronSpan = PitchByteSpan(
            base: arenaBase + subnode.pronOffset,
            count: subnode.pronCount
        )
        if pronSpan.isSpecialPron() != true {
            return pronSpan
        }
        return PitchByteSpan(
            base: arenaBase,
            count: 0
        )
    }

    @inline(__always)
    private static func normalizedContextPronSpan(
        _ pronSpan: PitchByteSpan,
        silSpan: PitchByteSpan
    ) -> PitchByteSpan {
        if pronSpan.hasSilPrefix() {
            return silSpan
        }
        return pronSpan
    }

    @inline(__always)
    private static func copySpan(
        _ span: PitchByteSpan,
        to dst: UnsafeMutablePointer<UInt8>,
        at offset: Int
    ) -> Int {
        if 0 < span.count {
            (dst + offset).update(from: span.base, count: span.count)
        }
        return offset + span.count
    }

    private func scoreBaseFeaturesForSubnode(
        in lattice: Lattice,
        pinnedText: PinnedLatticeText,
        nodeMetas: UnsafePointer<NodeMeta>,
        nodeCount: Int,
        flatSubnodes: UnsafePointer<FlatSubnode>,
        totalSubnodes: Int,
        flatIndex: Int,
        moraRanges: UnsafePointer<MoraUTF8Range>,
        numMoras: Int,
        questionNodeIndex: Int,
        suffixWords: SuffixWordVerbalizer?,
        arenaBase: UnsafePointer<UInt8>,
        featureScratch: UnsafeMutablePointer<UInt8>,
        activeCandidates: UnsafePointer<ActiveCandidate>,
        activeCount: Int,
        emissions: UnsafeMutablePointer<Float>
    ) {
        let baseStart = Self.prefixHeadroom
        let rawScratch = UnsafeMutableRawPointer(featureScratch)

        @inline(__always)
        func emitFeature(endOffset: Int) {
            let featLen = endOffset - baseStart
            for idx in 0..<activeCount {
                let entry = activeCandidates[idx]
                rawScratch.storeBytes(
                    of: entry.packedLE.littleEndian,
                    toByteOffset: 0,
                    as: UInt64.self
                )
                let keyPtr = UnsafeRawPointer(featureScratch + entry.startOffset)
                let fingerprint = FarmHash.hash32(
                    UnsafeRawBufferPointer(
                        start: keyPtr,
                        count: entry.length + featLen
                    )
                )
                if let id = indexer.index(of: fingerprint) {
                    emissions[entry.cand] += indexer.weight(at: id)
                }
            }
        }

        let currentFlat = flatSubnodes[flatIndex]
        let nodeIndex = currentFlat.nodeIndex
        let nodeMeta = nodeMetas[nodeIndex]
        let surfaceSpan = PitchByteSpan(
            base: pinnedText.utf8Base + nodeMeta.surfaceOffset,
            count: nodeMeta.surfaceCount
        )
        let pronBase = arenaBase + currentFlat.pronOffset
        let subnodePronSpan = PitchByteSpan(
            base: pronBase,
            count: currentFlat.pronCount
        )
        let silSpan = PitchByteSpan(base: arenaBase, count: 3)
        let emptySpan = PitchByteSpan(base: arenaBase, count: 0)

        if 0 < questionNodeIndex {
            let concatPronSpan = PitchByteSpan(
                base: arenaBase + nodeMeta.concatPronOffset,
                count: nodeMeta.concatPronCount
            )

            @inline(__always)
            func emitQuestionBody(afterTagOffset: Int, indexValue: Int) {
                var p = PitchASCII.writeInt(indexValue, to: featureScratch, at: afterTagOffset)
                featureScratch[p + 0] = 0x5F
                featureScratch[p + 1] = 0x57
                featureScratch[p + 2] = 0x3A
                p = Self.copySpan(surfaceSpan, to: featureScratch, at: p + 3)
                featureScratch[p + 0] = 0x5F
                featureScratch[p + 1] = 0x50
                featureScratch[p + 2] = 0x3A
                p = Self.copySpan(concatPronSpan, to: featureScratch, at: p + 3)
                emitFeature(endOffset: p)
            }

            func emitPlainQuestionPair(qIndex: Int) {
                if nodeIndex < 6 {
                    featureScratch[baseStart] = 0x51
                    emitQuestionBody(
                        afterTagOffset: baseStart + 1,
                        indexValue: nodeIndex
                    )
                }
                if (qIndex - 6) <= nodeIndex {
                    featureScratch[baseStart] = 0x51
                    emitQuestionBody(
                        afterTagOffset: baseStart + 1,
                        indexValue: nodeIndex - qIndex
                    )
                }
            }

            func emitTaggedQuestionPair(innerSpan: PitchByteSpan, qIndex: Int) {
                if nodeIndex < 6 {
                    featureScratch[baseStart + 0] = 0x51
                    featureScratch[baseStart + 1] = 0x28
                    let p = Self.copySpan(innerSpan, to: featureScratch, at: baseStart + 2)
                    featureScratch[p] = 0x29
                    emitQuestionBody(
                        afterTagOffset: p + 1,
                        indexValue: nodeIndex
                    )
                }
                if (qIndex - 6) <= nodeIndex {
                    featureScratch[baseStart + 0] = 0x51
                    featureScratch[baseStart + 1] = 0x28
                    let p = Self.copySpan(innerSpan, to: featureScratch, at: baseStart + 2)
                    featureScratch[p] = 0x29
                    emitQuestionBody(
                        afterTagOffset: p + 1,
                        indexValue: nodeIndex - qIndex
                    )
                }
            }

            let qMeta = nodeMetas[questionNodeIndex]
            let qSurface = PitchByteSpan(
                base: pinnedText.utf8Base + qMeta.surfaceOffset,
                count: qMeta.surfaceCount
            )
            if Self.isQuestionMarkSpan(qSurface) {
                emitPlainQuestionPair(qIndex: questionNodeIndex)
                if 1 <= questionNodeIndex && (questionNodeIndex - 1) < nodeCount {
                    let prevQMeta = nodeMetas[questionNodeIndex - 1]
                    let prevQSurface = PitchByteSpan(
                        base: pinnedText.utf8Base + prevQMeta.surfaceOffset,
                        count: prevQMeta.surfaceCount
                    )
                    emitTaggedQuestionPair(
                        innerSpan: prevQSurface,
                        qIndex: questionNodeIndex
                    )
                }
            } else {
                emitPlainQuestionPair(qIndex: questionNodeIndex + 1)
                emitTaggedQuestionPair(
                    innerSpan: qSurface,
                    qIndex: questionNodeIndex + 1
                )
            }
        }

        if Self.isAccentNumberScalars(
            pinnedText.scalarsBase,
            begin: nodeMeta.surfaceBegin,
            end: nodeMeta.end
        ) {
            featureScratch[baseStart] = 0x4E
            emitFeature(endOffset: baseStart + 1)
        }

        if let verbalizer = suffixWords, nodeMeta.partCount == 1 {
            let surfSlice = UnsafeBufferPointer(
                start: surfaceSpan.base,
                count: surfaceSpan.count
            )
            let surfStr = String(
                decoding: surfSlice,
                as: UTF8.self
            )
            let readingStr = lattice.nodes[nodeMeta.nodeID].parts[0].pron
            if let counterType = verbalizer.counterSuffixType(
                suffix: surfStr,
                reading: readingStr
            ) {
                featureScratch[baseStart] = 0x43
                emitFeature(endOffset: baseStart + 1)

                featureScratch[baseStart + 0] = 0x43
                featureScratch[baseStart + 1] = 0x3A
                var ctCopy = counterType
                let endPos: Int = ctCopy.withUTF8 { utf8 in
                    let len = utf8.count
                    if 0 < len, let src = utf8.baseAddress {
                        (featureScratch + baseStart + 2).update(from: src, count: len)
                    }
                    return baseStart + 2 + len
                }
                emitFeature(endOffset: endPos)
            }
        }

        if Self.isSpecialSoundUTF8(subnodePronSpan) {
            featureScratch[baseStart + 0] = 0x53
            featureScratch[baseStart + 1] = 0x50
            emitFeature(endOffset: baseStart + 2)
        }

        @inline(__always)
        func copyMora(_ moraIdx: Int, to dst: UnsafeMutablePointer<UInt8>, at offset: Int) -> Int {
            let r = moraRanges[moraIdx]
            let len = r.end - r.start
            (dst + offset).update(from: pronBase + r.start, count: len)
            return offset + len
        }

        let lexMask = currentFlat.lexAccentMask
        var laBits = lexMask
        while laBits != 0 {
            let lexInt = laBits.trailingZeroBitCount
            laBits &= (laBits &- 1)
            switch true {
            case lexInt == 0:
                featureScratch[baseStart + 0] = 0x4C
                featureScratch[baseStart + 1] = 0x41
                featureScratch[baseStart + 2] = 0x3A
                featureScratch[baseStart + 3] = 0x30
                emitFeature(endOffset: baseStart + 4)
            case lexInt == numMoras:
                featureScratch[baseStart + 0] = 0x4C
                featureScratch[baseStart + 1] = 0x41
                featureScratch[baseStart + 2] = 0x3A
                featureScratch[baseStart + 3] = 0x2D
                featureScratch[baseStart + 4] = 0x31
                emitFeature(endOffset: baseStart + 5)
            case lexInt == (numMoras - 1) && 2 <= numMoras:
                featureScratch[baseStart + 0] = 0x4C
                featureScratch[baseStart + 1] = 0x41
                featureScratch[baseStart + 2] = 0x3A
                featureScratch[baseStart + 3] = 0x2D
                featureScratch[baseStart + 4] = 0x32
                featureScratch[baseStart + 5] = 0x5F
                var p = copyMora(numMoras - 2, to: featureScratch, at: baseStart + 6)
                p = copyMora(numMoras - 1, to: featureScratch, at: p)
                emitFeature(endOffset: p)
            case lexInt == (numMoras - 2) && 3 <= numMoras:
                featureScratch[baseStart + 0] = 0x4C
                featureScratch[baseStart + 1] = 0x41
                featureScratch[baseStart + 2] = 0x3A
                featureScratch[baseStart + 3] = 0x2D
                featureScratch[baseStart + 4] = 0x33
                featureScratch[baseStart + 5] = 0x5F
                var p = copyMora(numMoras - 3, to: featureScratch, at: baseStart + 6)
                p = copyMora(numMoras - 2, to: featureScratch, at: p)
                emitFeature(endOffset: p)
            default:
                break
            }
        }

        for i in 0..<numMoras {
            featureScratch[baseStart + 0] = 0x4D
            featureScratch[baseStart + 1] = 0x2D
            var p = PitchASCII.writeUInt(numMoras - i, to: featureScratch, at: baseStart + 2)
            featureScratch[p] = 0x3A
            p += 1
            p = copyMora(i, to: featureScratch, at: p)
            emitFeature(endOffset: p)
        }
        if 2 < numMoras {
            featureScratch[baseStart + 0] = 0x4D
            featureScratch[baseStart + 1] = 0x2D
            featureScratch[baseStart + 2] = 0x32
            featureScratch[baseStart + 3] = 0x2E
            featureScratch[baseStart + 4] = 0x2E
            featureScratch[baseStart + 5] = 0x2D
            featureScratch[baseStart + 6] = 0x31
            featureScratch[baseStart + 7] = 0x3A
            var p = copyMora(numMoras - 2, to: featureScratch, at: baseStart + 8)
            p = copyMora(numMoras - 1, to: featureScratch, at: p)
            emitFeature(endOffset: p)
        }

        // Pre-format `NM:<numMoras>` (`4` or `5` ASCII bytes) once for reuse across mora, lexical, and category features.
        let nmTens = numMoras / 10
        let nmOnes = numMoras - (nmTens * 10)
        let nmPacked: UInt64
        let nmLen: Int
        if 10 <= numMoras {
            nmPacked = UInt64(0x4E)
                | (UInt64(0x4D) << 8)
                | (UInt64(0x3A) << 16)
                | (UInt64(0x30 + nmTens) << 24)
                | (UInt64(0x30 + nmOnes) << 32)
            nmLen = 5
        } else {
            nmPacked = UInt64(0x4E)
                | (UInt64(0x4D) << 8)
                | (UInt64(0x3A) << 16)
                | (UInt64(0x30 + numMoras) << 24)
            nmLen = 4
        }

        @inline(__always)
        func writeNM(at offset: Int) -> Int {
            rawScratch.storeBytes(
                of: nmPacked.littleEndian,
                toByteOffset: offset,
                as: UInt64.self
            )
            return offset + nmLen
        }

        for i in 0..<numMoras {
            var p = writeNM(at: baseStart)
            featureScratch[p + 0] = 0x5F
            featureScratch[p + 1] = 0x4D
            p = PitchASCII.writeUInt(i + 1, to: featureScratch, at: p + 2)
            featureScratch[p] = 0x3A
            p += 1
            p = copyMora(i, to: featureScratch, at: p)
            emitFeature(endOffset: p)
        }

        let boundedLexMaskCap: UInt32 = if numMoras < 31 {
            (UInt32(1) << UInt32(numMoras + 1)) - 1
        } else {
            UInt32.max
        }
        let boundedLexMask = lexMask & boundedLexMaskCap

        var nmLexBits = boundedLexMask
        while nmLexBits != 0 {
            let lexInt = nmLexBits.trailingZeroBitCount
            nmLexBits &= (nmLexBits &- 1)
            var p = writeNM(at: baseStart)
            featureScratch[p + 0] = 0x5F
            featureScratch[p + 1] = 0x4C
            featureScratch[p + 2] = 0x45
            featureScratch[p + 3] = 0x58
            featureScratch[p + 4] = 0x3A
            p = PitchASCII.writeUInt(lexInt, to: featureScratch, at: p + 5)
            emitFeature(endOffset: p)
        }

        let nmOnlyEnd = writeNM(at: baseStart)
        emitFeature(endOffset: nmOnlyEnd)

        let leftSurface: PitchByteSpan = if 0 < nodeIndex {
            PitchByteSpan(
                base: pinnedText.utf8Base + nodeMetas[nodeIndex - 1].surfaceOffset,
                count: nodeMetas[nodeIndex - 1].surfaceCount
            )
        } else {
            emptySpan
        }
        let rightSurface: PitchByteSpan = if (nodeIndex + 1) < nodeCount {
            PitchByteSpan(
                base: pinnedText.utf8Base + nodeMetas[nodeIndex + 1].surfaceOffset,
                count: nodeMetas[nodeIndex + 1].surfaceCount
            )
        } else {
            emptySpan
        }

        // WL1:<leftSurface>
        featureScratch[baseStart + 0] = 0x57
        featureScratch[baseStart + 1] = 0x4C
        featureScratch[baseStart + 2] = 0x31
        featureScratch[baseStart + 3] = 0x3A
        emitFeature(endOffset: Self.copySpan(leftSurface, to: featureScratch, at: baseStart + 4))

        // W:<surface>
        featureScratch[baseStart + 0] = 0x57
        featureScratch[baseStart + 1] = 0x3A
        emitFeature(endOffset: Self.copySpan(surfaceSpan, to: featureScratch, at: baseStart + 2))

        // WR1:<rightSurface>
        featureScratch[baseStart + 0] = 0x57
        featureScratch[baseStart + 1] = 0x52
        featureScratch[baseStart + 2] = 0x31
        featureScratch[baseStart + 3] = 0x3A
        emitFeature(endOffset: Self.copySpan(rightSurface, to: featureScratch, at: baseStart + 4))

        let subnodeSpelling = Self.subnodeSpellingOrPronSpan(
            subnode: currentFlat,
            surfaceNodeMeta: nodeMeta,
            pinnedText: pinnedText,
            arenaBase: arenaBase
        )

        // Reverse subnode iteration evaluates the parent node at the underlying forward iterator position (`targetFlat + 1` for `0 < offset`),
        // which trained pitch-accent weights rely on when resolving single-subnode surface spellings for `SL2`.
        let leftPron0: PitchByteSpan
        let leftSpell0: PitchByteSpan
        if 1 <= flatIndex {
            let t0 = flatSubnodes[flatIndex - 1]
            leftPron0 = Self.normalizedContextPronSpan(
                PitchByteSpan(base: arenaBase + t0.pronOffset, count: t0.pronCount),
                silSpan: silSpan
            )
            leftSpell0 = Self.subnodeSpellingOrPronSpan(
                subnode: t0,
                surfaceNodeMeta: nodeMetas[t0.nodeIndex],
                pinnedText: pinnedText,
                arenaBase: arenaBase
            )
        } else {
            leftPron0 = silSpan
            leftSpell0 = silSpan
        }

        let leftPron1: PitchByteSpan
        let leftSpell1: PitchByteSpan
        if 2 <= flatIndex {
            let t1 = flatSubnodes[flatIndex - 2]
            let forwardSurfaceNodeIndex = flatSubnodes[flatIndex - 1].nodeIndex
            leftPron1 = Self.normalizedContextPronSpan(
                PitchByteSpan(base: arenaBase + t1.pronOffset, count: t1.pronCount),
                silSpan: silSpan
            )
            leftSpell1 = Self.subnodeSpellingOrPronSpan(
                subnode: t1,
                surfaceNodeMeta: nodeMetas[forwardSurfaceNodeIndex],
                pinnedText: pinnedText,
                arenaBase: arenaBase
            )
        } else {
            leftPron1 = silSpan
            leftSpell1 = silSpan
        }

        let rightPron0: PitchByteSpan
        let rightSpell0: PitchByteSpan
        if (flatIndex + 1) < totalSubnodes {
            let r0 = flatSubnodes[flatIndex + 1]
            rightPron0 = Self.normalizedContextPronSpan(
                PitchByteSpan(base: arenaBase + r0.pronOffset, count: r0.pronCount),
                silSpan: silSpan
            )
            rightSpell0 = Self.subnodeSpellingOrPronSpan(
                subnode: r0,
                surfaceNodeMeta: nodeMetas[r0.nodeIndex],
                pinnedText: pinnedText,
                arenaBase: arenaBase
            )
        } else {
            rightPron0 = silSpan
            rightSpell0 = silSpan
        }

        let rightPron1: PitchByteSpan
        let rightSpell1: PitchByteSpan
        if (flatIndex + 2) < totalSubnodes {
            let r1 = flatSubnodes[flatIndex + 2]
            rightPron1 = Self.normalizedContextPronSpan(
                PitchByteSpan(base: arenaBase + r1.pronOffset, count: r1.pronCount),
                silSpan: silSpan
            )
            rightSpell1 = Self.subnodeSpellingOrPronSpan(
                subnode: r1,
                surfaceNodeMeta: nodeMetas[r1.nodeIndex],
                pinnedText: pinnedText,
                arenaBase: arenaBase
            )
        } else {
            rightPron1 = silSpan
            rightSpell1 = silSpan
        }

        @inline(__always)
        func writeTag4(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, span: PitchByteSpan, at offset: Int) -> Int {
            featureScratch[offset + 0] = b0
            featureScratch[offset + 1] = b1
            featureScratch[offset + 2] = b2
            featureScratch[offset + 3] = b3
            return Self.copySpan(span, to: featureScratch, at: offset + 4)
        }

        @inline(__always)
        func writeTag2(_ b0: UInt8, _ b1: UInt8, span: PitchByteSpan, at offset: Int) -> Int {
            featureScratch[offset + 0] = b0
            featureScratch[offset + 1] = b1
            return Self.copySpan(span, to: featureScratch, at: offset + 2)
        }

        var lexPronBits = boundedLexMask
        while lexPronBits != 0 {
            let lexInt = lexPronBits.trailingZeroBitCount
            lexPronBits &= (lexPronBits &- 1)
            let p = writeNM(at: baseStart)
            featureScratch[p + 0] = 0x5F
            featureScratch[p + 1] = 0x4C
            featureScratch[p + 2] = 0x45
            featureScratch[p + 3] = 0x58
            featureScratch[p + 4] = 0x3A
            let afterLex = PitchASCII.writeUInt(lexInt, to: featureScratch, at: p + 5)
            featureScratch[afterLex] = 0x5F
            let endPL1 = writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: afterLex + 1)
            emitFeature(endOffset: endPL1)

            let endPR1 = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: afterLex + 1)
            emitFeature(endOffset: endPR1)
        }

        // W:<surface>_P:<subnodePron>
        do {
            var p = writeTag2(0x57, 0x3A, span: surfaceSpan, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: p + 1)
            emitFeature(endOffset: p)
        }

        // WR1:<rightSurface>_PR1:<rightPron0>
        do {
            var p = writeTag4(0x57, 0x52, 0x31, 0x3A, span: rightSurface, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: p + 1)
            emitFeature(endOffset: p)
        }

        // PL1:<leftPron0.count>
        do {
            featureScratch[baseStart + 0] = 0x50
            featureScratch[baseStart + 1] = 0x4C
            featureScratch[baseStart + 2] = 0x31
            featureScratch[baseStart + 3] = 0x3A
            let p = PitchASCII.writeUInt(leftPron0.count, to: featureScratch, at: baseStart + 4)
            emitFeature(endOffset: p)
        }

        // PR1NM:<rightPron0.count>
        do {
            featureScratch[baseStart + 0] = 0x50
            featureScratch[baseStart + 1] = 0x52
            featureScratch[baseStart + 2] = 0x31
            featureScratch[baseStart + 3] = 0x4E
            featureScratch[baseStart + 4] = 0x4D
            featureScratch[baseStart + 5] = 0x3A
            let p = PitchASCII.writeUInt(rightPron0.count, to: featureScratch, at: baseStart + 6)
            emitFeature(endOffset: p)
        }

        // PL1:<leftPron0>_P:<subnodePron>_PR1:<rightPron0>
        do {
            var p = writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: p + 1)
            featureScratch[p] = 0x5F
            p = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: p + 1)
            emitFeature(endOffset: p)
        }

        // PL2:<leftPron1>_PL1:<leftPron0> (unless both end with "sil")
        if (leftPron0.hasSilSuffix() && leftPron1.hasSilSuffix()) != true {
            var p = writeTag4(0x50, 0x4C, 0x32, 0x3A, span: leftPron1, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: p + 1)
            emitFeature(endOffset: p)
        }

        // PL1:<leftPron0>_P:<subnodePron>
        do {
            var p = writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: p + 1)
            emitFeature(endOffset: p)
        }

        if 1 <= version {
            // 1) SL2_PL2_SL1_PL1_S_P
            var pLeftSP = writeTag4(0x53, 0x4C, 0x32, 0x3A, span: leftSpell1, at: baseStart)
            featureScratch[pLeftSP] = 0x5F
            pLeftSP = writeTag4(0x50, 0x4C, 0x32, 0x3A, span: leftPron1, at: pLeftSP + 1)
            featureScratch[pLeftSP] = 0x5F
            pLeftSP = writeTag4(0x53, 0x4C, 0x31, 0x3A, span: leftSpell0, at: pLeftSP + 1)
            featureScratch[pLeftSP] = 0x5F
            pLeftSP = writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: pLeftSP + 1)
            featureScratch[pLeftSP] = 0x5F
            pLeftSP = writeTag2(0x53, 0x3A, span: subnodeSpelling, at: pLeftSP + 1)
            featureScratch[pLeftSP] = 0x5F
            pLeftSP = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: pLeftSP + 1)
            emitFeature(endOffset: pLeftSP)

            // 2) S_P_SR1_PR1_SR2_PR2
            var pRight = writeTag2(0x53, 0x3A, span: subnodeSpelling, at: baseStart)
            featureScratch[pRight] = 0x5F
            pRight = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: pRight + 1)
            featureScratch[pRight] = 0x5F
            pRight = writeTag4(0x53, 0x52, 0x31, 0x3A, span: rightSpell0, at: pRight + 1)
            featureScratch[pRight] = 0x5F
            pRight = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: pRight + 1)
            featureScratch[pRight] = 0x5F
            pRight = writeTag4(0x53, 0x52, 0x32, 0x3A, span: rightSpell1, at: pRight + 1)
            featureScratch[pRight] = 0x5F
            pRight = writeTag4(0x50, 0x52, 0x32, 0x3A, span: rightPron1, at: pRight + 1)
            emitFeature(endOffset: pRight)

            // 3) SL2_PL2_SL1_PL1_S_P_SR1_PR1 (and 4 appends _SR2_PR2 in place)
            var pFull = writeTag4(0x53, 0x4C, 0x32, 0x3A, span: leftSpell1, at: baseStart)
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x50, 0x4C, 0x32, 0x3A, span: leftPron1, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x53, 0x4C, 0x31, 0x3A, span: leftSpell0, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag2(0x53, 0x3A, span: subnodeSpelling, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x53, 0x52, 0x31, 0x3A, span: rightSpell0, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: pFull + 1)
            emitFeature(endOffset: pFull)

            // 4) SL2_PL2_SL1_PL1_S_P_SR1_PR1_SR2_PR2
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x53, 0x52, 0x32, 0x3A, span: rightSpell1, at: pFull + 1)
            featureScratch[pFull] = 0x5F
            pFull = writeTag4(0x50, 0x52, 0x32, 0x3A, span: rightPron1, at: pFull + 1)
            emitFeature(endOffset: pFull)
        }

        // PL1, PL2, PR1_PR2, P_PR1, PR1, PR2, P
        emitFeature(endOffset: writeTag4(0x50, 0x4C, 0x31, 0x3A, span: leftPron0, at: baseStart))
        emitFeature(endOffset: writeTag4(0x50, 0x4C, 0x32, 0x3A, span: leftPron1, at: baseStart))

        do {
            var p = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag4(0x50, 0x52, 0x32, 0x3A, span: rightPron1, at: p + 1)
            emitFeature(endOffset: p)
        }

        do {
            var p = writeTag2(0x50, 0x3A, span: subnodePronSpan, at: baseStart)
            featureScratch[p] = 0x5F
            p = writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: p + 1)
            emitFeature(endOffset: p)
        }

        emitFeature(endOffset: writeTag4(0x50, 0x52, 0x31, 0x3A, span: rightPron0, at: baseStart))
        emitFeature(endOffset: writeTag4(0x50, 0x52, 0x32, 0x3A, span: rightPron1, at: baseStart))
        emitFeature(endOffset: writeTag2(0x50, 0x3A, span: subnodePronSpan, at: baseStart))

        // Character category and boundary code-point features
        let hasCur = nodeMeta.begin < nodeMeta.end
        var c0Byte: UInt8 = 0
        var cm1Byte: UInt8 = 0
        var ch0Span = emptySpan
        var chm1Span = emptySpan

        if hasCur {
            c0Byte = pinnedText.categoriesBase[nodeMeta.begin]
            cm1Byte = pinnedText.categoriesBase[nodeMeta.end - 1]
            ch0Span = pinnedText.textSpan(from: nodeMeta.begin, to: nodeMeta.begin + 1)
            chm1Span = pinnedText.textSpan(from: nodeMeta.end - 1, to: nodeMeta.end)

            // C0:<c0Byte>
            featureScratch[baseStart + 0] = 0x43
            featureScratch[baseStart + 1] = 0x30
            featureScratch[baseStart + 2] = 0x3A
            featureScratch[baseStart + 3] = c0Byte
            emitFeature(endOffset: baseStart + 4)

            // C0:<c0Byte>_NM:<numMoras>
            featureScratch[baseStart + 4] = 0x5F
            let endC0NM = writeNM(at: baseStart + 5)
            emitFeature(endOffset: endC0NM)

            // C-1:<cm1Byte>_NM:<numMoras>
            featureScratch[baseStart + 0] = 0x43
            featureScratch[baseStart + 1] = 0x2D
            featureScratch[baseStart + 2] = 0x31
            featureScratch[baseStart + 3] = 0x3A
            featureScratch[baseStart + 4] = cm1Byte
            featureScratch[baseStart + 5] = 0x5F
            let endCm1NM = writeNM(at: baseStart + 6)
            emitFeature(endOffset: endCm1NM)
        }

        // WC:<categories[node.begin..<node.end]>
        do {
            featureScratch[baseStart + 0] = 0x57
            featureScratch[baseStart + 1] = 0x43
            featureScratch[baseStart + 2] = 0x3A
            let wcSpan = pinnedText.categorySpan(from: nodeMeta.begin, to: nodeMeta.end)
            emitFeature(endOffset: Self.copySpan(wcSpan, to: featureScratch, at: baseStart + 3))
        }

        var hasPrev = false
        var l1Cm1Byte: UInt8 = 0
        var l1Chm1Span = emptySpan
        if 0 < nodeIndex {
            let prevMeta = nodeMetas[nodeIndex - 1]
            let prevSurfBegin = pinnedText.skipWhitespaces(from: prevMeta.begin)
            if prevSurfBegin < prevMeta.end {
                hasPrev = true
                l1Cm1Byte = pinnedText.categoriesBase[prevMeta.end - 1]
                l1Chm1Span = pinnedText.textSpan(from: prevMeta.end - 1, to: prevMeta.end)
            }
            featureScratch[baseStart + 0] = 0x57
            featureScratch[baseStart + 1] = 0x4C
            featureScratch[baseStart + 2] = 0x31
            featureScratch[baseStart + 3] = 0x43
            featureScratch[baseStart + 4] = 0x3A
            let wl1cSpan = pinnedText.categorySpan(from: prevSurfBegin, to: prevMeta.end)
            emitFeature(endOffset: Self.copySpan(wl1cSpan, to: featureScratch, at: baseStart + 5))
        }

        if hasCur && hasPrev {
            // L1C-1:<l1Cm1Byte>_C0:<c0Byte>
            featureScratch[baseStart + 0] = 0x4C
            featureScratch[baseStart + 1] = 0x31
            featureScratch[baseStart + 2] = 0x43
            featureScratch[baseStart + 3] = 0x2D
            featureScratch[baseStart + 4] = 0x31
            featureScratch[baseStart + 5] = 0x3A
            featureScratch[baseStart + 6] = l1Cm1Byte
            featureScratch[baseStart + 7] = 0x5F
            featureScratch[baseStart + 8] = 0x43
            featureScratch[baseStart + 9] = 0x30
            featureScratch[baseStart + 10] = 0x3A
            featureScratch[baseStart + 11] = c0Byte
            emitFeature(endOffset: baseStart + 12)

            // L1C-1:<l1Cm1Byte>_W:<surface>
            featureScratch[baseStart + 8] = 0x57
            featureScratch[baseStart + 9] = 0x3A
            emitFeature(endOffset: Self.copySpan(surfaceSpan, to: featureScratch, at: baseStart + 10))

            // L1CH-1:<l1Chm1Span>_CH0:<ch0Span> and L1CH-1:<l1Chm1Span>
            featureScratch[baseStart + 0] = 0x4C
            featureScratch[baseStart + 1] = 0x31
            featureScratch[baseStart + 2] = 0x43
            featureScratch[baseStart + 3] = 0x48
            featureScratch[baseStart + 4] = 0x2D
            featureScratch[baseStart + 5] = 0x31
            featureScratch[baseStart + 6] = 0x3A
            let l1ChEnd = Self.copySpan(l1Chm1Span, to: featureScratch, at: baseStart + 7)
            featureScratch[l1ChEnd + 0] = 0x5F
            featureScratch[l1ChEnd + 1] = 0x43
            featureScratch[l1ChEnd + 2] = 0x48
            featureScratch[l1ChEnd + 3] = 0x30
            featureScratch[l1ChEnd + 4] = 0x3A
            let pairEnd = Self.copySpan(ch0Span, to: featureScratch, at: l1ChEnd + 5)
            emitFeature(endOffset: pairEnd)
            emitFeature(endOffset: l1ChEnd)
        }

        var hasNext = false
        var r1C0Byte: UInt8 = 0
        var r1Ch0Span = emptySpan
        if (nodeIndex + 1) < nodeCount {
            let nextMeta = nodeMetas[nodeIndex + 1]
            let nextSurfBegin = pinnedText.skipWhitespaces(from: nextMeta.begin)
            if nextSurfBegin < nextMeta.end {
                hasNext = true
                r1C0Byte = pinnedText.categoriesBase[nextSurfBegin]
                r1Ch0Span = pinnedText.textSpan(from: nextSurfBegin, to: nextSurfBegin + 1)
            }
            featureScratch[baseStart + 0] = 0x57
            featureScratch[baseStart + 1] = 0x52
            featureScratch[baseStart + 2] = 0x31
            featureScratch[baseStart + 3] = 0x43
            featureScratch[baseStart + 4] = 0x3A
            let wr1cSpan = pinnedText.categorySpan(from: nextSurfBegin, to: nextMeta.end)
            emitFeature(endOffset: Self.copySpan(wr1cSpan, to: featureScratch, at: baseStart + 5))
        }

        if hasCur && hasNext {
            // CH-1:<chm1Span>_R1CH0:<r1Ch0Span>
            featureScratch[baseStart + 0] = 0x43
            featureScratch[baseStart + 1] = 0x48
            featureScratch[baseStart + 2] = 0x2D
            featureScratch[baseStart + 3] = 0x31
            featureScratch[baseStart + 4] = 0x3A
            var p = Self.copySpan(chm1Span, to: featureScratch, at: baseStart + 5)
            featureScratch[p + 0] = 0x5F
            featureScratch[p + 1] = 0x52
            featureScratch[p + 2] = 0x31
            featureScratch[p + 3] = 0x43
            featureScratch[p + 4] = 0x48
            featureScratch[p + 5] = 0x30
            featureScratch[p + 6] = 0x3A
            p = Self.copySpan(r1Ch0Span, to: featureScratch, at: p + 7)
            emitFeature(endOffset: p)

            // R1CH0:<r1Ch0Span>
            featureScratch[baseStart + 0] = 0x52
            featureScratch[baseStart + 1] = 0x31
            featureScratch[baseStart + 2] = 0x43
            featureScratch[baseStart + 3] = 0x48
            featureScratch[baseStart + 4] = 0x30
            featureScratch[baseStart + 5] = 0x3A
            emitFeature(endOffset: Self.copySpan(r1Ch0Span, to: featureScratch, at: baseStart + 6))

            // C0:<c0Byte>_R1C0:<r1C0Byte>
            featureScratch[baseStart + 0] = 0x43
            featureScratch[baseStart + 1] = 0x30
            featureScratch[baseStart + 2] = 0x3A
            featureScratch[baseStart + 3] = c0Byte
            featureScratch[baseStart + 4] = 0x5F
            featureScratch[baseStart + 5] = 0x52
            featureScratch[baseStart + 6] = 0x31
            featureScratch[baseStart + 7] = 0x43
            featureScratch[baseStart + 8] = 0x30
            featureScratch[baseStart + 9] = 0x3A
            featureScratch[baseStart + 10] = r1C0Byte
            emitFeature(endOffset: baseStart + 11)

            // W:<surface>_R1C0:<r1C0Byte>
            let pw = writeTag2(0x57, 0x3A, span: surfaceSpan, at: baseStart)
            featureScratch[pw + 0] = 0x5F
            featureScratch[pw + 1] = 0x52
            featureScratch[pw + 2] = 0x31
            featureScratch[pw + 3] = 0x43
            featureScratch[pw + 4] = 0x30
            featureScratch[pw + 5] = 0x3A
            featureScratch[pw + 6] = r1C0Byte
            emitFeature(endOffset: pw + 7)
        }

        var hasNext2 = false
        var r2C0Byte: UInt8 = 0
        if (nodeIndex + 2) < nodeCount {
            let next2Meta = nodeMetas[nodeIndex + 2]
            let next2SurfBegin = pinnedText.skipWhitespaces(from: next2Meta.begin)
            if next2SurfBegin < next2Meta.end {
                hasNext2 = true
                r2C0Byte = pinnedText.categoriesBase[next2SurfBegin]
            }
        }

        if hasCur && hasNext2 {
            // C0:<c0Byte>_R2C0:<r2C0Byte>
            featureScratch[baseStart + 0] = 0x43
            featureScratch[baseStart + 1] = 0x30
            featureScratch[baseStart + 2] = 0x3A
            featureScratch[baseStart + 3] = c0Byte
            featureScratch[baseStart + 4] = 0x5F
            featureScratch[baseStart + 5] = 0x52
            featureScratch[baseStart + 6] = 0x32
            featureScratch[baseStart + 7] = 0x43
            featureScratch[baseStart + 8] = 0x30
            featureScratch[baseStart + 9] = 0x3A
            featureScratch[baseStart + 10] = r2C0Byte
            emitFeature(endOffset: baseStart + 11)
        }

        if hasNext && hasNext2 {
            // R1C0:<r1C0Byte>_R2C0:<r2C0Byte>
            featureScratch[baseStart + 0] = 0x52
            featureScratch[baseStart + 1] = 0x31
            featureScratch[baseStart + 2] = 0x43
            featureScratch[baseStart + 3] = 0x30
            featureScratch[baseStart + 4] = 0x3A
            featureScratch[baseStart + 5] = r1C0Byte
            featureScratch[baseStart + 6] = 0x5F
            featureScratch[baseStart + 7] = 0x52
            featureScratch[baseStart + 8] = 0x32
            featureScratch[baseStart + 9] = 0x43
            featureScratch[baseStart + 10] = 0x30
            featureScratch[baseStart + 11] = 0x3A
            featureScratch[baseStart + 12] = r2C0Byte
            emitFeature(endOffset: baseStart + 13)

            // WR1:<rightSurface>_R2C0:<r2C0Byte>
            let pwr = writeTag4(0x57, 0x52, 0x31, 0x3A, span: rightSurface, at: baseStart)
            featureScratch[pwr + 0] = 0x5F
            featureScratch[pwr + 1] = 0x52
            featureScratch[pwr + 2] = 0x32
            featureScratch[pwr + 3] = 0x43
            featureScratch[pwr + 4] = 0x30
            featureScratch[pwr + 5] = 0x3A
            featureScratch[pwr + 6] = r2C0Byte
            emitFeature(endOffset: pwr + 7)
        }
    }
}
