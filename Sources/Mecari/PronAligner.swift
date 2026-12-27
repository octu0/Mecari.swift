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
    private let surfaceToAlignment: [Int]

    public init(pairs: [PronAlignmentPair], cost: UInt32) {
        self.pairs = pairs
        self.cost = cost
        var mapping: [Int] = []
        for (pairIndex, pair) in pairs.enumerated() {
            let scalarCount = pair.surface.unicodeScalars.count
            for _ in 0..<scalarCount {
                mapping.append(pairIndex)
            }
        }
        mapping.append(pairs.count)
        self.surfaceToAlignment = mapping
    }

    /// Returns the aligned pronunciation substring for Unicode scalar indices `[characterBegin, characterEnd)`, or `""` when unaligned at either boundary.
    public func slicePronunciation(characterBegin: Int, characterEnd: Int) -> String {
        let scalarCount = surfaceToAlignment.count - 1
        if characterEnd == 0
            || characterBegin < 0
            || characterEnd < characterBegin
            || scalarCount < characterEnd {
            return ""
        }
        let b = surfaceToAlignment[characterBegin]
        let e = surfaceToAlignment[characterEnd - 1]
        let validStart = characterBegin == 0 || surfaceToAlignment[characterBegin - 1] != b
        let validEnd = characterEnd == surfaceToAlignment.count || surfaceToAlignment[characterEnd] != e
        if b <= e && validStart && validEnd {
            var joined = ""
            for index in b...e {
                joined += pairs[index].pronunciation
            }
            return joined
        }
        return ""
    }
}

/// Memory-mapped character-to-mora pronunciation aligner (`mecari_pron_aligner.bin`, `PronAlignerDataFbs`).
public struct PronAlignerModel: @unchecked Sendable {
    public static let unalignedCost: UInt32 = UInt32.max
    public static let robustCostBase: UInt32 = 65_535

    private static let maxPronWindowMoras = 8
    private static let robustCostWeights: [UInt32] = [10, 5, 20, 30, 50, 80, 120, 170]

    private struct DPToken {
        var pronBeginMora: Int
        var pronEndMora: Int
        var pronText: String
        var cost: UInt32
        var backtraceCost: UInt32
        var prevIndex: Int
    }

    private let file: MappedFile?
    private let fingerprints: EliasFanoDecoder
    private let costsBuffer: UnsafeRawBufferPointer
    private let costsStartOffset: Int

    /// Memory-maps a local `mecari_pron_aligner.bin` file.
    public init(modelPath: String) throws {
        let mapped = try MappedFile(path: modelPath)
        let parsed = try Self.parseComponents(from: mapped.bytes)
        self.file = mapped
        self.fingerprints = parsed.fingerprints
        self.costsBuffer = mapped.bytes
        self.costsStartOffset = parsed.costsStart
    }

    /// Initializes from an in-memory `PronAlignerDataFbs` buffer for unit testing.
    init(bytes: UnsafeRawBufferPointer) throws {
        let parsed = try Self.parseComponents(from: bytes)
        self.file = nil
        self.fingerprints = parsed.fingerprints
        self.costsBuffer = bytes
        self.costsStartOffset = parsed.costsStart
    }

    private static func parseComponents(
        from bytes: UnsafeRawBufferPointer
    ) throws -> (fingerprints: EliasFanoDecoder, costsStart: Int) {
        guard 8 <= bytes.count else {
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
        return (decoded, costsVec.start)
    }

    /// Computes the 64-bit FarmHash fingerprint of `"<surface>\t<pronunciation>"`.
    public static func fingerprint(surface: String, pronunciation: String) -> UInt64 {
        FarmHash.hash64String("\(surface)\t\(pronunciation)")
    }

    /// Looks up the raw alignment cost of `(surface, pronunciation)`, or returns `nil` when absent.
    public func pairCost(surface: String, pronunciation: String) -> UInt16? {
        let fp = Self.fingerprint(surface: surface, pronunciation: pronunciation)
        guard let index = fingerprints.findUInt64(fp) else {
            return nil
        }
        return readUInt16LE(costsBuffer, at: costsStartOffset + (index * 2))
    }

    /// Computes exact DP character-to-mora alignment (`GetPronAlignment`).
    public func align(surface: String, pronunciation: String) -> PronAlignmentResult {
        runAlignment(
            surface: surface,
            pronunciation: pronunciation,
            allowRobust: false
        )
    }

    /// Computes DP alignment allowing non-adjacent unknown kanji spans (`GetRobustPronAlignment`).
    public func alignRobust(surface: String, pronunciation: String) -> PronAlignmentResult {
        runAlignment(
            surface: surface,
            pronunciation: pronunciation,
            allowRobust: true
        )
    }

    private func runAlignment(
        surface: String,
        pronunciation: String,
        allowRobust: Bool
    ) -> PronAlignmentResult {
        let surfaces = JapaneseMoras.split(surface, nonMora: .individualCodePoints)
        let prons = JapaneseMoras.split(pronunciation, nonMora: .individualCodePoints)

        if prons.count < surfaces.count {
            return Self.makeUnaligned(surface: surface, pronunciation: pronunciation)
        }

        var columns: [[DPToken]] = Array(repeating: [], count: surfaces.count + 2)
        columns[0].append(
            DPToken(
                pronBeginMora: 0,
                pronEndMora: 0,
                pronText: "",
                cost: 0,
                backtraceCost: 0,
                prevIndex: 0
            )
        )
        columns[surfaces.count + 1].append(
            DPToken(
                pronBeginMora: prons.count,
                pronEndMora: prons.count,
                pronText: "",
                cost: 0,
                backtraceCost: 0,
                prevIndex: -1
            )
        )

        for i in 0..<surfaces.count {
            let rangeBegin = i
            let rangeEnd = prons.count - surfaces.count + i
            if rangeEnd < rangeBegin {
                return Self.makeUnaligned(surface: surface, pronunciation: pronunciation)
            }
            let maxWindow = min(Self.maxPronWindowMoras, rangeEnd - rangeBegin + 1)
            for j in rangeBegin...rangeEnd {
                for k in 0..<maxWindow {
                    if rangeEnd < (j + k)
                        || (i == 0 && 1 <= j)
                        || (i == (surfaces.count - 1) && (j + k) < rangeEnd) {
                        continue
                    }
                    let endMora = j + k + 1
                    let subPron = prons[j..<endMora].joined()
                    let tokenCost: UInt32
                    if let knownCost = pairCost(surface: surfaces[i], pronunciation: subPron) {
                        tokenCost = UInt32(knownCost)
                    } else {
                        if allowRobust {
                            tokenCost = Self.robustCostWeights[k] * Self.robustCostBase
                        } else {
                            continue
                        }
                    }
                    columns[i + 1].append(
                        DPToken(
                            pronBeginMora: j,
                            pronEndMora: endMora,
                            pronText: subPron,
                            cost: tokenCost,
                            backtraceCost: 0,
                            prevIndex: -1
                        )
                    )
                }
            }
        }

        for colIdx in 1..<columns.count {
            let prevCol = columns[colIdx - 1]
            for rIdx in 0..<columns[colIdx].count {
                let rPos = columns[colIdx][rIdx].pronBeginMora
                var bestCost: UInt32 = 0x7FFF_FFFF
                var bestPrev = -1
                for (lIdx, lToken) in prevCol.enumerated() {
                    if rPos != lToken.pronEndMora || (1 < colIdx && lToken.prevIndex < 0) {
                        continue
                    }
                    let candidateCost = lToken.backtraceCost &+ columns[colIdx][rIdx].cost
                    if candidateCost < bestCost {
                        bestCost = candidateCost
                        bestPrev = lIdx
                    }
                }
                columns[colIdx][rIdx].prevIndex = bestPrev
                columns[colIdx][rIdx].backtraceCost = bestCost
            }
        }

        let eosToken = columns[surfaces.count + 1][0]
        if eosToken.prevIndex < 0 {
            return Self.makeUnaligned(surface: surface, pronunciation: pronunciation)
        }

        if surfaces.isEmpty {
            return PronAlignmentResult(pairs: [], cost: 0)
        }

        var alignedPairs = Array(
            repeating: PronAlignmentPair(surface: "", pronunciation: ""),
            count: surfaces.count
        )
        var cursorCol = surfaces.count
        var cursorIdx = eosToken.prevIndex
        var totalCost: UInt32 = 0
        var prevCost: UInt32 = 0
        var outIndex = surfaces.count - 1

        while 0 <= outIndex && 1 <= cursorCol && 0 <= cursorIdx {
            let token = columns[cursorCol][cursorIdx]
            if token.prevIndex < 0 {
                break
            }
            if Self.robustCostBase < prevCost && Self.robustCostBase < token.cost {
                break
            }
            alignedPairs[outIndex] = PronAlignmentPair(
                surface: surfaces[outIndex],
                pronunciation: token.pronText
            )
            prevCost = token.cost
            totalCost &+= token.cost
            outIndex -= 1
            cursorCol -= 1
            cursorIdx = token.prevIndex
        }

        if outIndex != -1 {
            return Self.makeUnaligned(surface: surface, pronunciation: pronunciation)
        }
        return PronAlignmentResult(pairs: alignedPairs, cost: totalCost)
    }

    private static func makeUnaligned(surface: String, pronunciation: String) -> PronAlignmentResult {
        PronAlignmentResult(
            pairs: [PronAlignmentPair(surface: surface, pronunciation: pronunciation)],
            cost: unalignedCost
        )
    }
}
