// Ported from google/mecari (Apache License 2.0).

/// Aligned `(surface, pronunciation)` segment produced by `PronAlignerModel`.
public struct PronAlignmentPair: Equatable, Sendable {
    public var surface: String
    public var pronunciation: String

    public init(surface: String, pronunciation: String) {
        self.surface = surface
        self.pronunciation = pronunciation
    }
}

/// Complete character-to-mora alignment result with sub-span slicing support.
public struct PronAlignmentResult: Equatable, Sendable {
    public let pairs: [PronAlignmentPair]
    public let cost: UInt32

    public init(pairs: [PronAlignmentPair], cost: UInt32) {
        self.pairs = pairs
        self.cost = cost
    }

    /// Returns the aligned pronunciation substring for Unicode scalar indices `[characterBegin, characterEnd)`, or `""` when unaligned at either boundary.
    public func slicePronunciation(characterBegin: Int, characterEnd: Int) -> String {
        if characterBegin < 0 || characterEnd <= characterBegin {
            return ""
        }
        var cursor = 0
        var beginPair = -1
        var endPair = -1
        for pairIndex in 0..<pairs.count {
            let scalarCount = Self.countUTF8Scalars(pairs[pairIndex].surface)
            if scalarCount == 0 {
                continue
            }
            let nextCursor = cursor + scalarCount
            if cursor <= characterBegin && characterBegin < nextCursor {
                if cursor != characterBegin {
                    return ""
                }
                beginPair = pairIndex
            }
            if cursor < characterEnd && characterEnd <= nextCursor {
                if nextCursor != characterEnd {
                    return ""
                }
                endPair = pairIndex
                break
            }
            cursor = nextCursor
        }
        if beginPair < 0 || endPair < 0 {
            return ""
        }
        if beginPair == endPair {
            return pairs[beginPair].pronunciation
        }
        var totalBytes = 0
        for index in beginPair...endPair {
            totalBytes += pairs[index].pronunciation.utf8.count
        }
        var joined = ""
        joined.reserveCapacity(totalBytes)
        for index in beginPair...endPair {
            joined += pairs[index].pronunciation
        }
        return joined
    }

    @inline(__always)
    private static func countUTF8Scalars(_ text: String) -> Int {
        var copy = text
        return copy.withUTF8 { utf8 in
            let count = utf8.count
            guard 0 < count, let base = utf8.baseAddress else {
                return 0
            }
            var scalars = 0
            for idx in 0..<count {
                if (base[idx] & 0xC0) != 0x80 {
                    scalars += 1
                }
            }
            return scalars
        }
    }
}

/// Half-open UTF-8 byte span pair for zero-allocation internal alignment consumers.
struct AlignedUTF8Span {
    var surfStart: Int32
    var surfEnd: Int32
    var pronStart: Int32
    var pronEnd: Int32
}

/// Exact versus non-adjacent OOV alignment policy.
enum PronAlignmentMode {
    case exact
    case robust
}

/// Memory-mapped character-to-mora pronunciation aligner (`mecari_pron_aligner.bin`, `PronAlignerDataFbs`).
public struct PronAlignerModel: @unchecked Sendable {
    public static let unalignedCost: UInt32 = UInt32.max
    public static let robustCostBase: UInt32 = 65_535

    private static let maxPronWindowMoras = 8
    private static let maxBacktraceCost: UInt32 = 0x7FFF_FFFF
    private static let robustCostWeights: [UInt32] = [10, 5, 20, 30, 50, 80, 120, 170]

    private struct FlatDPToken {
        var pronBeginMora: Int32
        var pronEndMora: Int32
        var cost: UInt32
        var backtraceCost: UInt32
        var prevIndex: Int32
    }

    private struct BestMoraState {
        var cost: UInt32
        var tokenIndex: Int32
    }

    private let file: MappedFile?
    private let fingerprints: EliasFanoDecoder
    private let costsBase: UnsafeRawPointer

    /// Memory-maps a local `mecari_pron_aligner.bin` file.
    public init(modelPath: String) throws {
        let mapped = try MappedFile(path: modelPath)
        let parsed = try Self.parseComponents(from: mapped.bytes)
        self.file = mapped
        self.fingerprints = parsed.fingerprints
        self.costsBase = parsed.costsBase
    }

    /// Initializes from an in-memory `PronAlignerDataFbs` buffer for unit testing.
    init(bytes: UnsafeRawBufferPointer) throws {
        let parsed = try Self.parseComponents(from: bytes)
        self.file = nil
        self.fingerprints = parsed.fingerprints
        self.costsBase = parsed.costsBase
    }

    private static func parseComponents(
        from bytes: UnsafeRawBufferPointer
    ) throws -> (fingerprints: EliasFanoDecoder, costsBase: UnsafeRawPointer) {
        guard 8 <= bytes.count, let bufferBase = bytes.baseAddress else {
            throw MecariError.invalidModelFormat("pron aligner buffer too small")
        }
        let root = FlatTable.root(of: bytes)
        guard let fpBytes = root.bytes(0),
              let costsVec = root.vector(1) else {
            throw MecariError.invalidModelFormat("pron aligner missing fingerprints or costs")
        }
        let decoded = try EliasFanoDecoder(bytes: fpBytes)
        let requiredCostBytes = costsVec.count * 2
        guard decoded.count == costsVec.count,
              (costsVec.start + requiredCostBytes) <= bytes.count else {
            throw MecariError.invalidModelFormat("pron aligner fingerprints and costs size mismatch")
        }
        return (decoded, bufferBase.advanced(by: costsVec.start))
    }

    /// Computes the 64-bit FarmHash fingerprint of `"<surface>\t<pronunciation>"`.
    public static func fingerprint(surface: String, pronunciation: String) -> UInt64 {
        var surfCopy = surface
        var pronCopy = pronunciation
        return surfCopy.withUTF8 { surfUTF8 in
            pronCopy.withUTF8 { pronUTF8 in
                let sCount = surfUTF8.count
                let pCount = pronUTF8.count
                let totalCount = sCount + 1 + pCount
                return withUnsafeTemporaryAllocation(
                    of: UInt8.self,
                    capacity: totalCount
                ) { scratch in
                    guard let ptr = scratch.baseAddress else {
                        return 0
                    }
                    if 0 < sCount, let sBase = surfUTF8.baseAddress {
                        ptr.update(from: sBase, count: sCount)
                    }
                    ptr[sCount] = 0x09
                    if 0 < pCount, let pBase = pronUTF8.baseAddress {
                        ptr.advanced(by: sCount + 1).update(from: pBase, count: pCount)
                    }
                    return FarmHash.hash64Ptr(UnsafeRawPointer(ptr), count: totalCount)
                }
            }
        }
    }

    /// Looks up the raw alignment cost of pre-assembled UTF-8 bytes `"<surface>\t<pronunciation>"`.
    @inline(__always)
    func pairCostUTF8(_ keyBase: UnsafeRawPointer, count: Int) -> UInt16? {
        let fp = FarmHash.hash64Ptr(keyBase, count: count)
        guard let index = fingerprints.findUInt64(fp) else {
            return nil
        }
        return uncheckedLoadUInt16LE(costsBase, at: index << 1)
    }

    /// Looks up the raw alignment cost of `(surface, pronunciation)`, or returns `nil` when absent.
    public func pairCost(surface: String, pronunciation: String) -> UInt16? {
        let fp = Self.fingerprint(surface: surface, pronunciation: pronunciation)
        guard let index = fingerprints.findUInt64(fp) else {
            return nil
        }
        return uncheckedLoadUInt16LE(costsBase, at: index << 1)
    }

    /// Computes exact DP character-to-mora alignment (`GetPronAlignment`).
    public func align(surface: String, pronunciation: String) -> PronAlignmentResult {
        runAlignment(
            surface: surface,
            pronunciation: pronunciation,
            mode: .exact
        )
    }

    /// Computes DP alignment allowing non-adjacent unknown kanji spans (`GetRobustPronAlignment`).
    public func alignRobust(surface: String, pronunciation: String) -> PronAlignmentResult {
        runAlignment(
            surface: surface,
            pronunciation: pronunciation,
            mode: .robust
        )
    }

    private func runAlignment(
        surface: String,
        pronunciation: String,
        mode: PronAlignmentMode
    ) -> PronAlignmentResult {
        var surfCopy = surface
        var pronCopy = pronunciation
        return surfCopy.withUTF8 { surfUTF8 in
            pronCopy.withUTF8 { pronUTF8 in
                let sCount = surfUTF8.count
                let pCount = pronUTF8.count
                if sCount == 0 && pCount == 0 {
                    return PronAlignmentResult(pairs: [], cost: 0)
                }
                guard 0 < sCount,
                      0 < pCount,
                      let sBase = surfUTF8.baseAddress,
                      let pBase = pronUTF8.baseAddress else {
                    let sText = String(decoding: surfUTF8, as: UTF8.self)
                    let pText = String(decoding: pronUTF8, as: UTF8.self)
                    return Self.makeUnaligned(surface: sText, pronunciation: pText)
                }
                return withAlignedUTF8Spans(
                    surfaceBase: sBase,
                    surfaceCount: sCount,
                    pronBase: pBase,
                    pronCount: pCount,
                    mode: mode
                ) { spansPtr, spanCount, totalCost in
                    if spanCount == 0 {
                        return PronAlignmentResult(pairs: [], cost: 0)
                    }
                    if totalCost == Self.unalignedCost {
                        let sSlice = UnsafeBufferPointer(start: sBase, count: sCount)
                        let pSlice = UnsafeBufferPointer(start: pBase, count: pCount)
                        return Self.makeUnaligned(
                            surface: String(decoding: sSlice, as: UTF8.self),
                            pronunciation: String(decoding: pSlice, as: UTF8.self)
                        )
                    }
                    let pairs = Array<PronAlignmentPair>(
                        unsafeUninitializedCapacity: spanCount
                    ) { dstBuf, initializedCount in
                        if let dstBase = dstBuf.baseAddress {
                            for idx in 0..<spanCount {
                                let span = spansPtr[idx]
                                let sStart = Int(span.surfStart)
                                let sLen = Int(span.surfEnd) - sStart
                                let pStart = Int(span.pronStart)
                                let pLen = Int(span.pronEnd) - pStart
                                let sText = String(
                                    decoding: UnsafeBufferPointer(start: sBase.advanced(by: sStart), count: sLen),
                                    as: UTF8.self
                                )
                                let pText = String(
                                    decoding: UnsafeBufferPointer(start: pBase.advanced(by: pStart), count: pLen),
                                    as: UTF8.self
                                )
                                dstBase.advanced(by: idx).initialize(
                                    to: PronAlignmentPair(surface: sText, pronunciation: pText)
                                )
                            }
                        }
                        initializedCount = spanCount
                    }
                    return PronAlignmentResult(pairs: pairs, cost: totalCost)
                }
            }
        }
    }

    /// Runs character-to-mora DP over UTF-8 byte pointers and delivers aligned byte spans without intermediate `String` allocations.
    func withAlignedUTF8Spans<Result>(
        surfaceBase: UnsafePointer<UInt8>,
        surfaceCount: Int,
        pronBase: UnsafePointer<UInt8>,
        pronCount: Int,
        mode: PronAlignmentMode,
        _ body: (UnsafePointer<AlignedUTF8Span>, Int, UInt32) -> Result
    ) -> Result {
        if surfaceCount == 0 && pronCount == 0 {
            let emptySpan = AlignedUTF8Span(surfStart: 0, surfEnd: 0, pronStart: 0, pronEnd: 0)
            return withUnsafePointer(to: emptySpan) { ptr in
                body(ptr, 0, 0)
            }
        }
        if surfaceCount == 0 || pronCount == 0 {
            return Self.invokeUnaligned(
                surfaceCount: surfaceCount,
                pronCount: pronCount,
                body
            )
        }

        let offsetsCapacity = (surfaceCount + 1) + (pronCount + 1)
        return withUnsafeTemporaryAllocation(
            of: Int32.self,
            capacity: offsetsCapacity
        ) { offsetsBuf in
            guard let offsetsBase = offsetsBuf.baseAddress else {
                return Self.invokeUnaligned(
                    surfaceCount: surfaceCount,
                    pronCount: pronCount,
                    body
                )
            }
            let surfOffsets = offsetsBase
            let pronOffsets = offsetsBase.advanced(by: surfaceCount + 1)
            let surfUnits = Self.splitIndividualMoraUTF8Offsets(
                surfaceBase,
                count: surfaceCount,
                into: surfOffsets
            )
            let pronUnits = Self.splitIndividualMoraUTF8Offsets(
                pronBase,
                count: pronCount,
                into: pronOffsets
            )
            if pronUnits < surfUnits {
                return Self.invokeUnaligned(
                    surfaceCount: surfaceCount,
                    pronCount: pronCount,
                    body
                )
            }
            if surfUnits == 0 {
                if pronUnits == 0 {
                    let emptySpan = AlignedUTF8Span(surfStart: 0, surfEnd: 0, pronStart: 0, pronEnd: 0)
                    return withUnsafePointer(to: emptySpan) { ptr in
                        body(ptr, 0, 0)
                    }
                }
                return Self.invokeUnaligned(
                    surfaceCount: surfaceCount,
                    pronCount: pronCount,
                    body
                )
            }

            let slack = pronUnits - surfUnits
            let maxWindow = min(Self.maxPronWindowMoras, slack + 1)
            let maxTokens = 1 + (surfUnits * (slack + 1) * maxWindow)
            let moraTableLen = pronUnits + 1
            let keyCapacity = max(128, surfaceCount + 1 + pronCount)

            return withUnsafeTemporaryAllocation(
                of: FlatDPToken.self,
                capacity: maxTokens
            ) { tokensBuf in
                guard let tokens = tokensBuf.baseAddress else {
                    return Self.invokeUnaligned(
                        surfaceCount: surfaceCount,
                        pronCount: pronCount,
                        body
                    )
                }
                return withUnsafeTemporaryAllocation(
                    of: BestMoraState.self,
                    capacity: moraTableLen
                ) { stateBuf in
                    guard let bestState = stateBuf.baseAddress else {
                        return Self.invokeUnaligned(
                            surfaceCount: surfaceCount,
                            pronCount: pronCount,
                            body
                        )
                    }

                    return withUnsafeTemporaryAllocation(
                        of: UInt8.self,
                        capacity: keyCapacity
                    ) { keyBuf in
                        guard let keyPtr = keyBuf.baseAddress else {
                            return Self.invokeUnaligned(
                                surfaceCount: surfaceCount,
                                pronCount: pronCount,
                                body
                            )
                        }

                        tokens[0] = FlatDPToken(
                            pronBeginMora: 0,
                            pronEndMora: 0,
                            cost: 0,
                            backtraceCost: 0,
                            prevIndex: 0
                        )
                        var tokenCount = 1

                        let initialUnreachable = BestMoraState(
                            cost: Self.maxBacktraceCost,
                            tokenIndex: -1
                        )
                        bestState.initialize(repeating: initialUnreachable, count: moraTableLen)
                        bestState[0] = BestMoraState(cost: 0, tokenIndex: 0)

                        for i in 0..<surfUnits {
                            let rangeBegin = i
                            let rangeEnd = slack + i
                            let sByteStart = Int(surfOffsets[i])
                            let sByteLen = Int(surfOffsets[i + 1]) - sByteStart
                            keyPtr.update(
                                from: surfaceBase.advanced(by: sByteStart),
                                count: sByteLen
                            )
                            keyPtr[sByteLen] = 0x09
                            let keyPrefixLen = sByteLen + 1
                            let pronKeyDst = keyPtr.advanced(by: keyPrefixLen)

                            let colStart = tokenCount
                            for j in rangeBegin...rangeEnd {
                                if i == 0 && 1 <= j {
                                    break
                                }
                                let prevState = bestState[j]
                                let prevFlatIdx = prevState.tokenIndex
                                if prevFlatIdx < 0 {
                                    continue
                                }
                                let prevBacktraceCost = prevState.cost
                                let pByteStart = Int(pronOffsets[j])
                                let maxEndMora = min(rangeEnd + 1, j + maxWindow)
                                let maxCopyBytes = Int(pronOffsets[maxEndMora]) - pByteStart
                                pronKeyDst.update(
                                    from: pronBase.advanced(by: pByteStart),
                                    count: maxCopyBytes
                                )

                                for k in 0..<maxWindow {
                                    if rangeEnd < (j + k) {
                                        break
                                    }
                                    if i == (surfUnits - 1) && (j + k) < rangeEnd {
                                        continue
                                    }
                                    let endMora = j + k + 1
                                    let pByteLen = Int(pronOffsets[endMora]) - pByteStart
                                    let maybeCost = pairCostUTF8(
                                        UnsafeRawPointer(keyPtr),
                                        count: keyPrefixLen + pByteLen
                                    )
                                    if maybeCost == nil && mode == .exact {
                                        continue
                                    }
                                    let tokenCost: UInt32 = if let knownCost = maybeCost {
                                        UInt32(knownCost)
                                    } else {
                                        Self.robustCostWeights[k] * Self.robustCostBase
                                    }

                                    let candidateBacktrace = prevBacktraceCost &+ tokenCost
                                    if candidateBacktrace < Self.maxBacktraceCost {
                                        tokens[tokenCount] = FlatDPToken(
                                            pronBeginMora: Int32(j),
                                            pronEndMora: Int32(endMora),
                                            cost: tokenCost,
                                            backtraceCost: candidateBacktrace,
                                            prevIndex: prevFlatIdx
                                        )
                                        tokenCount += 1
                                    }
                                }
                            }

                            let colEnd = tokenCount
                            if colStart == colEnd {
                                return Self.invokeUnaligned(
                                    surfaceCount: surfaceCount,
                                    pronCount: pronCount,
                                    body
                                )
                            }

                            bestState.initialize(repeating: initialUnreachable, count: moraTableLen)
                            for flatIdx in colStart..<colEnd {
                                let tok = tokens[flatIdx]
                                let endMoraIdx = Int(tok.pronEndMora)
                                if tok.backtraceCost < bestState[endMoraIdx].cost {
                                    bestState[endMoraIdx] = BestMoraState(
                                        cost: tok.backtraceCost,
                                        tokenIndex: Int32(flatIdx)
                                    )
                                }
                            }
                        }

                        let eosPrevIdx = bestState[pronUnits].tokenIndex
                        if eosPrevIdx < 0 {
                            return Self.invokeUnaligned(
                                surfaceCount: surfaceCount,
                                pronCount: pronCount,
                                body
                            )
                        }

                        return withUnsafeTemporaryAllocation(
                            of: AlignedUTF8Span.self,
                            capacity: surfUnits
                        ) { spansBuf in
                            guard let spansOut = spansBuf.baseAddress else {
                                return Self.invokeUnaligned(
                                    surfaceCount: surfaceCount,
                                    pronCount: pronCount,
                                    body
                                )
                            }
                            var cursorIdx = Int(eosPrevIdx)
                            var totalCost: UInt32 = 0
                            var prevCost: UInt32 = 0
                            var outIndex = surfUnits - 1

                            while 0 <= outIndex && 0 < cursorIdx {
                                let tok = tokens[cursorIdx]
                                if tok.prevIndex < 0 {
                                    break
                                }
                                if Self.robustCostBase < prevCost && Self.robustCostBase < tok.cost {
                                    break
                                }
                                spansOut[outIndex] = AlignedUTF8Span(
                                    surfStart: surfOffsets[outIndex],
                                    surfEnd: surfOffsets[outIndex + 1],
                                    pronStart: pronOffsets[Int(tok.pronBeginMora)],
                                    pronEnd: pronOffsets[Int(tok.pronEndMora)]
                                )
                                prevCost = tok.cost
                                totalCost &+= tok.cost
                                outIndex -= 1
                                cursorIdx = Int(tok.prevIndex)
                            }

                            if outIndex != -1 {
                                return Self.invokeUnaligned(
                                    surfaceCount: surfaceCount,
                                    pronCount: pronCount,
                                    body
                                )
                            }
                            return body(UnsafePointer(spansOut), surfUnits, totalCost)
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func splitIndividualMoraUTF8Offsets(
        _ base: UnsafePointer<UInt8>,
        count: Int,
        into offsetsOut: UnsafeMutablePointer<Int32>
    ) -> Int {
        offsetsOut[0] = 0
        var unitCount = 0
        var index = 0
        while index < count {
            let b0 = base[index]
            if b0 == 0xE3 && (index + 3) <= count {
                let codePoint = JapaneseMoras.decodeE3Scalar(base, at: index)
                if JapaneseMoras.isKana(codePoint) {
                    let endOffset: Int = if JapaneseMoras.isNoYoonAfter(codePoint) != true
                        && (index + 6) <= count
                        && base[index + 3] == 0xE3
                        && JapaneseMoras.isYoon(JapaneseMoras.decodeE3Scalar(base, at: index + 3)) {
                        index + 6
                    } else {
                        index + 3
                    }
                    unitCount += 1
                    offsetsOut[unitCount] = Int32(endOffset)
                    index = endOffset
                    continue
                }
            }
            let step = JapaneseMoras.utf8LeadLength(b0)
            let nextIndex = if (index + step) < count { index + step } else { count }
            unitCount += 1
            offsetsOut[unitCount] = Int32(nextIndex)
            index = nextIndex
        }
        return unitCount
    }

    @inline(__always)
    private static func invokeUnaligned<Result>(
        surfaceCount: Int,
        pronCount: Int,
        _ body: (UnsafePointer<AlignedUTF8Span>, Int, UInt32) -> Result
    ) -> Result {
        let single = AlignedUTF8Span(
            surfStart: 0,
            surfEnd: Int32(surfaceCount),
            pronStart: 0,
            pronEnd: Int32(pronCount)
        )
        return withUnsafePointer(to: single) { ptr in
            body(ptr, 1, unalignedCost)
        }
    }

    private static func makeUnaligned(surface: String, pronunciation: String) -> PronAlignmentResult {
        PronAlignmentResult(
            pairs: [PronAlignmentPair(surface: surface, pronunciation: pronunciation)],
            cost: unalignedCost
        )
    }
}
