// Ported from google/mecari (Apache License 2.0).

import Foundation

/// Public standalone foreign-word-to-Hiragana transliteration model (`mecari_foreign_to_kana.bin`, identifier `FTK0`).
public struct ForeignToKanaModel: Sendable {
    private let file: MappedFile
    private let engine: ForeignToKana

    /// Memory-maps a local `FTK0` FlatBuffer binary (`mecari_foreign_to_kana.bin`).
    public init(modelPath: String) throws {
        let mapped = try MappedFile(path: modelPath)
        guard FlatTable.identifier(of: mapped.bytes) == "FTK0" else {
            throw MecariError.invalidModelFormat("expected FTK0 file identifier")
        }
        let root = FlatTable.root(of: mapped.bytes)
        self.file = mapped
        self.engine = try ForeignToKana(table: root)
    }

    /// Transliterates `surface` into Hiragana readings (one element per whitespace-delimited word), or `nil` if unsupported.
    public func transliterate(_ surface: String) -> [String]? {
        engine.transliterate(surface)
    }
}

/// Compact inline value storing up to 8 ASCII romaji bytes in a single 64-bit register, with flat-buffer overflow for >8 bytes.
struct InlineRomaji8: Hashable, Sendable {
    static let empty = InlineRomaji8(
        packed: 0,
        count: 0
    )

    var packed: UInt64
    var count: UInt8

    static func fromRawSlice(
        _ buffer: UnsafeRawBufferPointer,
        start: Int,
        byteLength: Int,
        overflow: inout [UInt8]
    ) -> InlineRomaji8 {
        if byteLength <= 0 {
            return InlineRomaji8.empty
        }
        if byteLength <= 8 {
            var bits: UInt64 = 0
            for index in 0..<byteLength {
                let rawByte = buffer[start + index]
                bits |= (UInt64(rawByte) << UInt64(index << 3))
            }
            return InlineRomaji8(
                packed: bits,
                count: UInt8(byteLength)
            )
        }
        let clampedLength = min(byteLength, 255)
        let offset = overflow.count
        var hasQuoteBit: UInt64 = 0
        for index in 0..<clampedLength {
            let rawByte = buffer[start + index]
            if rawByte == 0x27 {
                hasQuoteBit = 1
            }
            overflow.append(rawByte)
        }
        let first = UInt64(buffer[start])
        let last = UInt64(buffer[start + clampedLength - 1])
        let meta = UInt64(UInt32(offset)) | (first << 32) | (last << 40) | (hasQuoteBit << 48)
        return InlineRomaji8(
            packed: meta,
            count: UInt8(clampedLength)
        )
    }

    @inline(__always)
    func isEmpty() -> Bool {
        count == 0
    }

    @inline(__always)
    func byteCount() -> Int {
        Int(count)
    }

    @inline(__always)
    func firstByte() -> UInt8 {
        if count <= 8 {
            return UInt8(truncatingIfNeeded: packed)
        }
        return UInt8(truncatingIfNeeded: packed >> 32)
    }

    @inline(__always)
    func lastByte() -> UInt8 {
        if count == 0 {
            return 0
        }
        if count <= 8 {
            let shift = UInt64((Int(count) - 1) << 3)
            return UInt8(truncatingIfNeeded: packed >> shift)
        }
        return UInt8(truncatingIfNeeded: packed >> 40)
    }

    @inline(__always)
    func containsQuote() -> Bool {
        if count == 0 {
            return false
        }
        if count <= 8 {
            let xored = packed ^ 0x2727_2727_2727_2727
            return ((xored &- 0x0101_0101_0101_0101) & (~xored) & 0x8080_8080_8080_8080) != 0
        }
        return ((packed >> 48) & 1) == 1
    }

    /// Writes romaji bytes into `destination` (caller must provide at least `max(8, Int(count))` writable bytes).
    @inline(__always)
    func copyBytes(
        to destination: UnsafeMutablePointer<UInt8>,
        overflow: [UInt8]
    ) -> Int {
        let length = Int(count)
        if count <= 8 {
            destination[0] = UInt8(truncatingIfNeeded: packed)
            destination[1] = UInt8(truncatingIfNeeded: packed >> 8)
            destination[2] = UInt8(truncatingIfNeeded: packed >> 16)
            destination[3] = UInt8(truncatingIfNeeded: packed >> 24)
            destination[4] = UInt8(truncatingIfNeeded: packed >> 32)
            destination[5] = UInt8(truncatingIfNeeded: packed >> 40)
            destination[6] = UInt8(truncatingIfNeeded: packed >> 48)
            destination[7] = UInt8(truncatingIfNeeded: packed >> 56)
            return length
        }
        let offset = Int(UInt32(truncatingIfNeeded: packed))
        overflow.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                destination.update(
                    from: base.advanced(by: offset),
                    count: length
                )
            }
        }
        return length
    }
}

/// Grapheme-to-romaji structured perceptron (`ForeignToKanaModelData`, `FTK0`) plus `JapaneseTransliterator` romaji and ICU Latin fallback.
struct ForeignToKana: @unchecked Sendable {
    static let maxConstrainedHypotheses = 1_000_000
    static let prefixBufferSize = 7

    struct G2PModel: @unchecked Sendable {
        let indexer: FeatureIndexer
        let vocabulary: MarisaTrie
        let encodedRomaji: UnsafeRawBufferPointer
        let offsets: [UInt64]
        let romajiTable: [InlineRomaji8]
        let overflowRomajiBytes: [UInt8]
        let numSpellings: Int
        let edgeWeights: [Float]
    }

    let g2p: G2PModel?
    let latinSet: Set<UInt32>
    let latinTransform: StringTransform

    private init(
        withoutModelLatinSet: Set<UInt32>,
        latinTransform: StringTransform
    ) {
        self.g2p = nil
        self.latinSet = withoutModelLatinSet
        self.latinTransform = latinTransform
    }

    /// Creates a Romaji-and-ICU-Latin fallback transliterator when a model omits `ForeignToKanaModelData`.
    static func withoutModelData() -> ForeignToKana {
        var allowedScalars = Set<UInt32>()
        for lowerCode in UInt32(0x61)...UInt32(0x7A) {
            allowedScalars.insert(lowerCode)
            allowedScalars.insert(lowerCode - 0x20)
        }
        allowedScalars.insert(0x27)
        allowedScalars.insert(0x20)
        let macronVowels = "āēīōūĀĒĪŌŪ"
        for scalar in macronVowels.unicodeScalars {
            allowedScalars.insert(scalar.value)
        }
        let pattern = "[a-zA-ZāēīōūĀĒĪŌŪ']"
        return ForeignToKana(
            withoutModelLatinSet: allowedScalars,
            latinTransform: StringTransform(rawValue: "Latin; [^" + pattern + "] Latin-ASCII; Lower")
        )
    }

    // MARK: Fast Edge-Weight Precomputation

    @inline(__always)
    private static func rotateRight32(_ value: UInt32, by shift: UInt32) -> UInt32 {
        (value >> shift) | (value << (32 - shift))
    }

    @inline(__always)
    private static func mur32(_ value: UInt32, _ hash: UInt32) -> UInt32 {
        var mixed = value &* 0xCC9E_2D51
        mixed = rotateRight32(mixed, by: 17)
        mixed &*= 0x1B87_3593
        let combined = rotateRight32(hash ^ mixed, by: 19)
        return (combined &* 5) &+ 0xE654_6B64
    }

    @inline(__always)
    private static func fmix32(_ initial: UInt32) -> UInt32 {
        var h = initial
        h ^= (h >> 16)
        h &*= 0x85EB_CA6B
        h ^= (h >> 13)
        h &*= 0xC2B2_AE35
        h ^= (h >> 16)
        return h
    }

    /// Register-only 8-byte little-endian `farmhashmk::Hash32` for `(UInt64(high32) << 32) | UInt64(low32)`.
    @inline(__always)
    static func hash32Pair8LE(low32: UInt32, high32: UInt32) -> UInt32 {
        let a: UInt32 = 8 &+ low32
        let b: UInt32 = 40 &+ high32
        let c: UInt32 = 9 &+ high32
        return fmix32(mur32(c, mur32(b, mur32(a, 40))))
    }

    static func computeEdgeWeightsDirect(
        dimension: Int,
        spellingCount: Int,
        indexer: FeatureIndexer
    ) -> [Float] {
        let totalSlots = dimension * dimension
        if totalSlots <= 0 {
            return []
        }
        return Array<Float>(unsafeUninitializedCapacity: totalSlots) { outBuffer, initializedCount in
            guard let outBase = outBuffer.baseAddress else {
                initializedCount = 0
                return
            }
            outBase.initialize(
                repeating: 0,
                count: totalSlots
            )
            initializedCount = totalSlots

            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: max(16, dimension)) { lowMurBuffer in
                guard let lowMurBase = lowMurBuffer.baseAddress else {
                    return
                }
                for rightID in 0..<dimension {
                    let low32 = UInt32(truncatingIfNeeded: rightID + spellingCount)
                    lowMurBase[rightID] = mur32(8 &+ low32, 40)
                }
                for leftID in 0..<dimension {
                    let high32 = UInt32(truncatingIfNeeded: leftID + spellingCount)
                    let mixedB = rotateRight32((40 &+ high32) &* 0xCC9E_2D51, by: 17) &* 0x1B87_3593
                    let mixedC = rotateRight32((9 &+ high32) &* 0xCC9E_2D51, by: 17) &* 0x1B87_3593
                    let rowStart = leftID * dimension
                    for rightID in 0..<dimension {
                        let h1 = lowMurBase[rightID]
                        let h2 = (rotateRight32(h1 ^ mixedB, by: 19) &* 5) &+ 0xE654_6B64
                        let h3 = (rotateRight32(h2 ^ mixedC, by: 19) &* 5) &+ 0xE654_6B64
                        let fingerprint = fmix32(h3)
                        if let featureIndex = indexer.index(of: fingerprint) {
                            outBase[rowStart + rightID] = indexer.weight(at: featureIndex)
                        }
                    }
                }
            }
        }
    }

    static func computeEdgeWeightsRadixSweep(
        dimension: Int,
        spellingCount: Int,
        indexer: FeatureIndexer,
        keyBytes: UnsafeRawBufferPointer
    ) throws -> [Float] {
        let totalSlots = dimension * dimension
        if totalSlots <= 0 {
            return []
        }
        var headerPos = 0
        try skipVarint(keyBytes, position: &headerPos)
        try skipVarint(keyBytes, position: &headerPos)
        let elementCount = Int(try readVarint(keyBytes, position: &headerPos))
        let maximum = try readVarint(keyBytes, position: &headerPos)
        let width = Int(try readVarint(keyBytes, position: &headerPos))
        if elementCount <= 0 {
            return Array(
                repeating: Float(0),
                count: totalSlots
            )
        }
        if width <= 0 || 32 <= width {
            return computeEdgeWeightsDirect(
                dimension: dimension,
                spellingCount: spellingCount,
                indexer: indexer
            )
        }
        let zeroBits = Int(maximum >> UInt64(width))
        let totalHighBits = elementCount + zeroBits + 1
        let highByteCount = (totalHighBits + 7) / 8
        let highWordCount = (totalHighBits + 63) >> 6
        if (totalSlots * 8) < highWordCount || 0x03FF_FFFF < highWordCount {
            return computeEdgeWeightsDirect(
                dimension: dimension,
                spellingCount: spellingCount,
                indexer: indexer
            )
        }
        guard let rawKeyBase = keyBytes.baseAddress else {
            return Array(
                repeating: Float(0),
                count: totalSlots
            )
        }
        let hBase = rawKeyBase.advanced(by: headerPos)
        let lBase = rawKeyBase.advanced(by: headerPos + highByteCount)
        let lowByteCount = ((elementCount * width) + 7) / 8
        let lowMask = (UInt64(1) << UInt64(width)) - 1

        return Array<Float>(unsafeUninitializedCapacity: totalSlots) { outBuffer, initializedCount in
            guard let outBase = outBuffer.baseAddress else {
                initializedCount = 0
                return
            }
            outBase.initialize(
                repeating: 0,
                count: totalSlots
            )
            initializedCount = totalSlots

            executeRadixSweep(
                dimension: dimension,
                spellingCount: spellingCount,
                maximum: maximum,
                width: width,
                zeroBits: zeroBits,
                highByteCount: highByteCount,
                highWordCount: highWordCount,
                lowByteCount: lowByteCount,
                lowMask: lowMask,
                hBase: hBase,
                lBase: lBase,
                indexer: indexer,
                outBase: outBase
            )
        }
    }

    private struct EliasFanoZeroCursor {
        let highBase: UnsafeRawPointer
        let highByteCount: Int
        let checkpoints: UnsafePointer<UInt32>
        var wordIdx: Int
        var invWord: UInt64
        var nextZeroRank: Int

        @inline(__always)
        init(
            highBase: UnsafeRawPointer,
            highByteCount: Int,
            checkpoints: UnsafePointer<UInt32>
        ) {
            self.highBase = highBase
            self.highByteCount = highByteCount
            self.checkpoints = checkpoints
            self.wordIdx = 0
            self.invWord = ~EliasFanoHighBits.loadWord(
                highBase,
                byteCount: highByteCount,
                at: 0
            )
            self.nextZeroRank = 0
        }

        @inline(__always)
        mutating func advanceToZero(rank targetRank: Int) -> Int {
            let cpSlot = targetRank >> 9
            let packedCP = checkpoints[cpSlot]
            let cpWord = Int(packedCP >> 6)
            if wordIdx < cpWord {
                wordIdx = cpWord
                invWord = ~EliasFanoHighBits.loadWord(
                    highBase,
                    byteCount: highByteCount,
                    at: cpWord
                )
                nextZeroRank = (cpSlot << 9) - Int(packedCP & 0x3F)
            }
            while (nextZeroRank + invWord.nonzeroBitCount) <= targetRank {
                nextZeroRank += invWord.nonzeroBitCount
                wordIdx += 1
                invWord = ~EliasFanoHighBits.loadWord(
                    highBase,
                    byteCount: highByteCount,
                    at: wordIdx
                )
            }
            while nextZeroRank < targetRank {
                invWord &= (invWord &- 1)
                nextZeroRank += 1
            }
            let zeroPosition = (wordIdx << 6) + invWord.trailingZeroBitCount
            invWord &= (invWord &- 1)
            nextZeroRank += 1
            return zeroPosition
        }

        @inline(__always)
        mutating func nextZeroPosition() -> Int {
            while invWord == 0 {
                wordIdx += 1
                invWord = ~EliasFanoHighBits.loadWord(
                    highBase,
                    byteCount: highByteCount,
                    at: wordIdx
                )
            }
            let zeroPosition = (wordIdx << 6) + invWord.trailingZeroBitCount
            invWord &= (invWord &- 1)
            nextZeroRank += 1
            return zeroPosition
        }
    }

    private static func sortAndResolveRadixBatch(
        batchCount: Int,
        maximum: UInt64,
        width: Int,
        highByteCount: Int,
        lowByteCount: Int,
        lowMask: UInt64,
        hBase: UnsafeRawPointer,
        lBase: UnsafeRawPointer,
        checkpoints: UnsafePointer<UInt32>,
        indexer: FeatureIndexer,
        pairs0: UnsafeMutablePointer<UInt64>,
        pairs1: UnsafeMutablePointer<UInt64>,
        histBase: UnsafeMutablePointer<Int16>,
        outBase: UnsafeMutablePointer<Float>
    ) {
        let hist0 = histBase
        let hist1 = histBase.advanced(by: 256)
        let hist2 = histBase.advanced(by: 512)
        let hist3 = histBase.advanced(by: 768)

        var sum0: Int16 = 0
        var sum1: Int16 = 0
        var sum2: Int16 = 0
        var sum3: Int16 = 0
        for bucket in 0..<256 {
            let c0 = hist0[bucket]
            hist0[bucket] = sum0
            sum0 += c0

            let c1 = hist1[bucket]
            hist1[bucket] = sum1
            sum1 += c1

            let c2 = hist2[bucket]
            hist2[bucket] = sum2
            sum2 += c2

            let c3 = hist3[bucket]
            hist3[bucket] = sum3
            sum3 += c3
        }

        for idx in 0..<batchCount {
            let pair = pairs0[idx]
            let bucket = Int((pair >> 32) & 0xFF)
            let dest = Int(hist0[bucket])
            hist0[bucket] = Int16(dest + 1)
            pairs1[dest] = pair
        }
        for idx in 0..<batchCount {
            let pair = pairs1[idx]
            let bucket = Int((pair >> 40) & 0xFF)
            let dest = Int(hist1[bucket])
            hist1[bucket] = Int16(dest + 1)
            pairs0[dest] = pair
        }
        for idx in 0..<batchCount {
            let pair = pairs0[idx]
            let bucket = Int((pair >> 48) & 0xFF)
            let dest = Int(hist2[bucket])
            hist2[bucket] = Int16(dest + 1)
            pairs1[dest] = pair
        }
        for idx in 0..<batchCount {
            let pair = pairs1[idx]
            let bucket = Int(pair >> 56)
            let dest = Int(hist3[bucket])
            hist3[bucket] = Int16(dest + 1)
            pairs0[dest] = pair
        }

        var zeroCursor = EliasFanoZeroCursor(
            highBase: hBase,
            highByteCount: highByteCount,
            checkpoints: checkpoints
        )
        var cachedHigh = -1
        var bucketEnd = 0
        var lowCursor = 0
        let widthU32 = UInt32(width)

        for idx in 0..<batchCount {
            let pair = pairs0[idx]
            let fingerprint = UInt32(truncatingIfNeeded: pair >> 32)
            if maximum < UInt64(fingerprint) {
                break
            }
            let targetHigh = Int(fingerprint >> widthU32)
            let targetLow = UInt64(fingerprint) & lowMask

            if targetHigh != cachedHigh {
                let bucketStart: Int = if (cachedHigh + 1) < targetHigh {
                    zeroCursor.advanceToZero(rank: targetHigh - 1) - (targetHigh - 1)
                } else {
                    bucketEnd
                }
                let zCurr = zeroCursor.nextZeroPosition()
                bucketEnd = zCurr - targetHigh
                cachedHigh = targetHigh
                lowCursor = bucketStart
            }

            while lowCursor < bucketEnd {
                let lowBitOffset = lowCursor * width
                let firstByte = lowBitOffset >> 3
                let lowBitInByte = lowBitOffset & 7
                let candidateLow: UInt64 = if (firstByte + 8) <= lowByteCount {
                    (uncheckedLoadUInt64LE(lBase, at: firstByte) >> UInt64(lowBitInByte)) & lowMask
                } else {
                    uncheckedReadBits(
                        lBase,
                        byteCount: lowByteCount,
                        bitOffset: lowBitOffset,
                        width: width
                    )
                }
                if candidateLow == targetLow {
                    let slot = Int(UInt32(truncatingIfNeeded: pair))
                    outBase[slot] = indexer.weight(at: lowCursor)
                    break
                }
                if targetLow < candidateLow {
                    break
                }
                lowCursor += 1
            }
        }
    }

    private static func executeRadixSweep(
        dimension: Int,
        spellingCount: Int,
        maximum: UInt64,
        width: Int,
        zeroBits: Int,
        highByteCount: Int,
        highWordCount: Int,
        lowByteCount: Int,
        lowMask: UInt64,
        hBase: UnsafeRawPointer,
        lBase: UnsafeRawPointer,
        indexer: FeatureIndexer,
        outBase: UnsafeMutablePointer<Float>
    ) {
        let batchCapacity = 1_024
        let pairsBase = UnsafeMutablePointer<UInt64>.allocate(capacity: batchCapacity * 2)
        defer {
            pairsBase.deallocate()
        }
        let pairs0 = pairsBase
        let pairs1 = pairsBase.advanced(by: batchCapacity)

        let histBase = UnsafeMutablePointer<Int16>.allocate(capacity: 256 * 4)
        defer {
            histBase.deallocate()
        }
        let hist0 = histBase
        let hist1 = histBase.advanced(by: 256)
        let hist2 = histBase.advanced(by: 512)
        let hist3 = histBase.advanced(by: 768)

        let lowMurBase = UnsafeMutablePointer<UInt32>.allocate(capacity: max(16, dimension))
        defer {
            lowMurBase.deallocate()
        }
        for rightID in 0..<dimension {
            let low32 = UInt32(truncatingIfNeeded: rightID + spellingCount)
            lowMurBase[rightID] = mur32(8 &+ low32, 40)
        }

        let checkpointCount = (zeroBits >> 9) + 2
        let checkpoints = UnsafeMutablePointer<UInt32>.allocate(capacity: checkpointCount)
        defer {
            checkpoints.deallocate()
        }
        checkpoints.initialize(
            repeating: 0,
            count: checkpointCount
        )

        var runningZeros = 0
        var nextTargetZero = 0
        var cpSlot = 0
        for wIdx in 0..<highWordCount {
            let inv = ~EliasFanoHighBits.loadWord(
                hBase,
                byteCount: highByteCount,
                at: wIdx
            )
            let wordZeros = inv.nonzeroBitCount
            while nextTargetZero < (runningZeros + wordZeros) && cpSlot < checkpointCount {
                let backDelta = nextTargetZero - runningZeros
                let packedCP = (UInt32(truncatingIfNeeded: wIdx) << 6) | UInt32(truncatingIfNeeded: backDelta)
                checkpoints[cpSlot] = packedCP
                cpSlot += 1
                nextTargetZero += 512
            }
            runningZeros += wordZeros
        }
        let constCheckpoints = UnsafePointer(checkpoints)

        histBase.initialize(
            repeating: 0,
            count: 256 * 4
        )
        var batchCount = 0

        for leftID in 0..<dimension {
            let high32 = UInt32(truncatingIfNeeded: leftID + spellingCount)
            let mixedB = rotateRight32((40 &+ high32) &* 0xCC9E_2D51, by: 17) &* 0x1B87_3593
            let mixedC = rotateRight32((9 &+ high32) &* 0xCC9E_2D51, by: 17) &* 0x1B87_3593
            let rowStart = leftID * dimension
            for rightID in 0..<dimension {
                let h1 = lowMurBase[rightID]
                let h2 = (rotateRight32(h1 ^ mixedB, by: 19) &* 5) &+ 0xE654_6B64
                let h3 = (rotateRight32(h2 ^ mixedC, by: 19) &* 5) &+ 0xE654_6B64
                let fingerprint = fmix32(h3)
                let slot = rowStart + rightID
                pairs0[batchCount] = (UInt64(fingerprint) << 32) | UInt64(UInt32(truncatingIfNeeded: slot))
                hist0[Int(fingerprint & 0xFF)] += 1
                hist1[Int((fingerprint >> 8) & 0xFF)] += 1
                hist2[Int((fingerprint >> 16) & 0xFF)] += 1
                hist3[Int(fingerprint >> 24)] += 1
                batchCount += 1

                if batchCount == batchCapacity {
                    sortAndResolveRadixBatch(
                        batchCount: batchCapacity,
                        maximum: maximum,
                        width: width,
                        highByteCount: highByteCount,
                        lowByteCount: lowByteCount,
                        lowMask: lowMask,
                        hBase: hBase,
                        lBase: lBase,
                        checkpoints: constCheckpoints,
                        indexer: indexer,
                        pairs0: pairs0,
                        pairs1: pairs1,
                        histBase: histBase,
                        outBase: outBase
                    )
                    histBase.initialize(
                        repeating: 0,
                        count: 256 * 4
                    )
                    batchCount = 0
                }
            }
        }

        if 0 < batchCount {
            sortAndResolveRadixBatch(
                batchCount: batchCount,
                maximum: maximum,
                width: width,
                highByteCount: highByteCount,
                lowByteCount: lowByteCount,
                lowMask: lowMask,
                hBase: hBase,
                lBase: lBase,
                checkpoints: constCheckpoints,
                indexer: indexer,
                pairs0: pairs0,
                pairs1: pairs1,
                histBase: histBase,
                outBase: outBase
            )
        }
    }

    private static func loadInlineRomajiTable(_ vocabTable: FlatTable) -> (entries: [InlineRomaji8], overflow: [UInt8]) {
        guard let vec = vocabTable.vector(3) else {
            return ([], [])
        }
        var entries: [InlineRomaji8] = []
        entries.reserveCapacity(vec.count)
        var overflow: [UInt8] = []
        for index in 0..<vec.count {
            let slot = vec.start + (4 * index)
            let stringHeader = slot + Int(readUInt32LE(vocabTable.buffer, at: slot))
            let byteLength = Int(readUInt32LE(vocabTable.buffer, at: stringHeader))
            let start = stringHeader + 4
            entries.append(
                InlineRomaji8.fromRawSlice(
                    vocabTable.buffer,
                    start: start,
                    byteLength: byteLength,
                    overflow: &overflow
                )
            )
        }
        return (entries, overflow)
    }

    init(table: FlatTable) throws {
        guard let indexerTable = table.nestedRoot(1),
              let vocabTable = table.nestedRoot(2),
              let trieBytes = vocabTable.bytes(0),
              let encodedBytes = vocabTable.bytes(1),
              let offsetBytes = vocabTable.bytes(2) else {
            throw MecariError.invalidModelFormat("foreign_to_kana sections missing")
        }

        let loadedIndexer = try FeatureIndexer(table: indexerTable)
        let loadedVocabulary = try MarisaTrie(bytes: trieBytes)
        let decodedOffsets = try EliasFanoDecoder.decodeAll(offsetBytes)
        let loadedRomaji = Self.loadInlineRomajiTable(vocabTable)
        let spellingCount = loadedVocabulary.keyCount()
        guard decodedOffsets.count == (spellingCount + 1) else {
            throw MecariError.invalidModelFormat("foreign_to_kana offsets count mismatch")
        }

        let dimension = spellingCount + 1
        let computedEdgeWeights: [Float] = if loadedIndexer.lookupCache == nil,
                                              256 <= (dimension * dimension),
                                              let keyBytes = indexerTable.bytes(0) {
            try Self.computeEdgeWeightsRadixSweep(
                dimension: dimension,
                spellingCount: spellingCount,
                indexer: loadedIndexer,
                keyBytes: keyBytes
            )
        } else {
            Self.computeEdgeWeightsDirect(
                dimension: dimension,
                spellingCount: spellingCount,
                indexer: loadedIndexer
            )
        }

        var supportedPattern = "[a-zA-Z'"
        var allowedScalars = Set<UInt32>()
        for lowerCode in UInt32(0x61)...UInt32(0x7A) {
            allowedScalars.insert(lowerCode)
            allowedScalars.insert(lowerCode - 0x20)
        }
        allowedScalars.insert(0x27)

        let extraGraphemes: [String] = [
            "ā", "ą", "à", "â", "ä", "ē", "ê", "ę", "è", "é", "ë", "ě", "ù", "û", "ü", "î", "ī", "ū", "ů", "ï", "ö", "ô", "ō", "ý",
            "ç", "č", "ć", "ř", "š", "ť", "ñ", "ň", "ń", "ś", "ł", "ź", "ż", "ž",
            "Ā", "Ą", "À", "Â", "Ä", "Ē", "Ê", "Ę", "È", "É", "Ë", "Ě", "Ù", "Û", "Ü", "Î", "Ī", "Ū", "Ů", "Ï", "Ö", "Ô", "Ō", "Ý",
            "Ç", "Č", "Ć", "Ř", "Š", "Ť", "Ñ", "Ň", "Ń", "Ś", "Ł", "Ź", "Ż", "Ž"
        ]
        for grapheme in extraGraphemes {
            guard let id = loadedVocabulary.lookup(grapheme),
                  decodedOffsets[id + 0] < decodedOffsets[id + 1] else {
                continue
            }
            supportedPattern += grapheme
            for scalar in grapheme.unicodeScalars {
                allowedScalars.insert(scalar.value)
            }
        }
        supportedPattern += "]"
        allowedScalars.insert(0x20)

        self.g2p = G2PModel(
            indexer: loadedIndexer,
            vocabulary: loadedVocabulary,
            encodedRomaji: encodedBytes,
            offsets: decodedOffsets,
            romajiTable: loadedRomaji.entries,
            overflowRomajiBytes: loadedRomaji.overflow,
            numSpellings: spellingCount,
            edgeWeights: computedEdgeWeights
        )
        self.latinSet = allowedScalars
        self.latinTransform = StringTransform(rawValue: "Latin; [^" + supportedPattern + "] Latin-ASCII; Lower")
    }

    // MARK: JapaneseTransliterator

    @inline(__always)
    private static func isPureNonSpacePrintableASCII(_ text: String) -> Bool {
        if text.isEmpty {
            return false
        }
        var copy = text
        return copy.withUTF8 { utf8Buffer in
            guard let base = utf8Buffer.baseAddress else {
                return false
            }
            let count = utf8Buffer.count
            var offset = 0
            let simdEnd = count & (-1 * 16)
            let floorVec = SIMD16<UInt8>(repeating: 0x21)
            while offset < simdEnd {
                let chunk = UnsafeRawPointer(base).loadUnaligned(
                    fromByteOffset: offset,
                    as: SIMD16<UInt8>.self
                )
                if 0x5D < (chunk &- floorVec).max() {
                    return false
                }
                offset += 16
            }
            while offset < count {
                if 0x5D < (base[offset] &- 0x21) {
                    return false
                }
                offset += 1
            }
            return true
        }
    }

    func transliterate(_ surface: String) -> [String]? {
        if surface.isEmpty {
            return nil
        }
        if Self.isPureNonSpacePrintableASCII(surface) {
            if let directPron = RomajiToHiraganaPron.convert(surface) {
                return [directPron]
            }
            if g2p != nil {
                if let g2pPron = convertToken(surface) {
                    return [g2pPron]
                }
            }
            var fallbackResults: [String] = []
            if transliterateSingleTokenFallback(surface, into: &fallbackResults) != true {
                return nil
            }
            if fallbackResults.isEmpty {
                return nil
            }
            return fallbackResults
        }
        var results: [String] = []
        for piece in surface.split(separator: " ", omittingEmptySubsequences: true) {
            if transliterateSingleToken(String(piece), into: &results) != true {
                return nil
            }
        }
        if results.isEmpty {
            return nil
        }
        return results
    }

    private func transliterateSingleTokenFallback(_ input: String, into out: inout [String]) -> Bool {
        if g2p == nil {
            guard let latinWords = transliterateToLatin(input),
                  latinWords.isEmpty != true else {
                return false
            }
            for latinToken in latinWords where latinToken.isEmpty != true {
                guard let romajiPron = RomajiToHiraganaPron.convert(latinToken) else {
                    return false
                }
                out.append(romajiPron)
            }
            return out.isEmpty != true
        }
        guard let latinWords = transliterateToLatin(input),
              latinWords.isEmpty != true else {
            return false
        }
        for latinToken in latinWords {
            if let romajiPron = RomajiToHiraganaPron.convert(latinToken) {
                out.append(romajiPron)
                continue
            }
            for subWord in Self.splitWhitespaceTokens(latinToken) {
                guard let g2pPron = convertToken(subWord) else {
                    return false
                }
                out.append(g2pPron)
            }
        }
        return out.isEmpty != true
    }

    private func transliterateSingleToken(_ input: String, into out: inout [String]) -> Bool {
        if let directPron = RomajiToHiraganaPron.convert(input) {
            out.append(directPron)
            return true
        }
        if g2p == nil {
            guard let latinWords = transliterateToLatin(input),
                  latinWords.isEmpty != true else {
                return false
            }
            for latinToken in latinWords where latinToken.isEmpty != true {
                guard let romajiPron = RomajiToHiraganaPron.convert(latinToken) else {
                    return false
                }
                out.append(romajiPron)
            }
            return out.isEmpty != true
        }
        if Self.isPureNonSpacePrintableASCII(input) {
            if let g2pPron = convertToken(input) {
                out.append(g2pPron)
                return true
            }
            return transliterateSingleTokenFallback(input, into: &out)
        }
        for word in Self.splitWhitespaceTokens(input) {
            if let g2pPron = convertToken(word) {
                out.append(g2pPron)
                continue
            }
            guard let latinWords = transliterateToLatin(word),
                  latinWords.isEmpty != true else {
                return false
            }
            for latinToken in latinWords {
                if let romajiPron = RomajiToHiraganaPron.convert(latinToken) {
                    out.append(romajiPron)
                    continue
                }
                for subWord in Self.splitWhitespaceTokens(latinToken) {
                    guard let g2pPron = convertToken(subWord) else {
                        return false
                    }
                    out.append(g2pPron)
                }
            }
        }
        return out.isEmpty != true
    }

    static func splitWhitespaceTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    func transliterateToLatin(_ input: String) -> [String]? {
        let maybeTransformed: String? = if input.unicodeScalars.allSatisfy({ latinSet.contains($0.value) }) {
            input
        } else {
            (input as NSString).applyingTransform(latinTransform, reverse: false)
        }
        guard let transformed = maybeTransformed else {
            return nil
        }

        var output: [String] = []
        for word in transformed.split(separator: " ", omittingEmptySubsequences: true) {
            var cleaned = String.UnicodeScalarView()
            for scalar in word.unicodeScalars where latinSet.contains(scalar.value) {
                cleaned.append(scalar)
            }
            if cleaned.isEmpty {
                continue
            }
            output.append(String(cleaned))
        }
        return output
    }

    // MARK: ForeignToKanaConverter

    private struct G2PNode {
        var begin: Int32
        var end: Int32
        var gid: Int32
        var prev: Int32
        var score: Float
        var backtrace: Float
        var romaji: InlineRomaji8

        @inline(__always)
        init(begin: Int, end: Int, romaji: InlineRomaji8, gid: Int) {
            self.begin = Int32(begin)
            self.end = Int32(end)
            self.gid = Int32(gid)
            self.prev = -1
            self.score = 0
            self.backtrace = 0
            self.romaji = romaji
        }
    }

    private struct G2PLattice {
        static let bos = 0
        static let eos = 1

        var nodes: [G2PNode]
        let size: Int

        init(size: Int, eosGID: Int) {
            self.size = size
            var storage: [G2PNode] = []
            storage.reserveCapacity((size * 5) + 8)
            storage.append(
                G2PNode(
                    begin: 0,
                    end: 0,
                    romaji: InlineRomaji8.empty,
                    gid: eosGID
                )
            )
            storage.append(
                G2PNode(
                    begin: size,
                    end: size,
                    romaji: InlineRomaji8.empty,
                    gid: eosGID
                )
            )
            self.nodes = storage
        }

        @inline(__always)
        mutating func insert(
            begin: Int,
            end: Int,
            romaji: InlineRomaji8,
            gid: Int
        ) {
            nodes.append(
                G2PNode(
                    begin: begin,
                    end: end,
                    romaji: romaji,
                    gid: gid
                )
            )
        }

        @inline(__always)
        func hasEdge(from leftID: Int, to rightID: Int) -> Bool {
            ForeignToKana.isValidEdge(
                left: nodes[leftID].romaji,
                right: nodes[rightID].romaji
            )
        }

        @inline(__always)
        func isReachableFromBOS(_ id: Int) -> Bool {
            id == Self.bos || 0 <= nodes[id].prev
        }
    }

    @inline(__always)
    static func isValidEdge(left: InlineRomaji8, right: InlineRomaji8) -> Bool {
        let a = left.lastByte()
        let b = right.firstByte()
        if b == UInt8(ascii: "-") {
            return RomajiToKana.isVowel(a)
        }
        if 0x61 <= a && a <= 0x7A && 0x61 <= b && b <= 0x7A {
            if ForeignToKanaTables.isInvalidBigram(leftIndex: Int(a - 0x61), rightIndex: Int(b - 0x61)) {
                return false
            }
        }
        return true
    }

    static func normalizeToken(_ token: String) -> String {
        token.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }

    private enum ASCIITokenConversion {
        case converted(String?)
        case requiresUnicodePath
    }

    func convertToken(_ token: String) -> String? {
        guard let g2pModel = g2p else {
            return nil
        }
        if token.isEmpty {
            return nil
        }
        var tokenCopy = token
        let asciiAttempt: ASCIITokenConversion = tokenCopy.withUTF8 { utf8Buffer in
            let byteCount = utf8Buffer.count
            guard 0 < byteCount, let srcBase = utf8Buffer.baseAddress else {
                return .converted(nil)
            }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(64, byteCount + 16)) { asciiBuf in
                guard let asciiBase = asciiBuf.baseAddress else {
                    return .requiresUnicodePath
                }
                var offset = 0
                let simdEnd = byteCount & (-1 * 16)
                let floor20 = SIMD16<UInt8>(repeating: 0x20)
                let add3F = SIMD16<UInt8>(repeating: 0x3F)
                let add25 = SIMD16<UInt8>(repeating: 0x25)
                let highBit80 = SIMD16<UInt8>(repeating: 0x80)

                while offset < simdEnd {
                    let chunk = UnsafeRawPointer(srcBase).loadUnaligned(
                        fromByteOffset: offset,
                        as: SIMD16<UInt8>.self
                    )
                    if 0x5E < (chunk &- floor20).max() {
                        return .requiresUnicodePath
                    }
                    // For ASCII bytes (bit 7 == 0), (b + 0x3F) sets bit 7 iff 0x41 <= b, and ~(b + 0x25) sets bit 7 iff b <= 0x5A.
                    let upperMask = (chunk &+ add3F) & (~(chunk &+ add25)) & highBit80
                    let lowered = chunk | (upperMask &>> 2)
                    asciiBase[offset + 0] = lowered[0]
                    asciiBase[offset + 1] = lowered[1]
                    asciiBase[offset + 2] = lowered[2]
                    asciiBase[offset + 3] = lowered[3]
                    asciiBase[offset + 4] = lowered[4]
                    asciiBase[offset + 5] = lowered[5]
                    asciiBase[offset + 6] = lowered[6]
                    asciiBase[offset + 7] = lowered[7]
                    asciiBase[offset + 8] = lowered[8]
                    asciiBase[offset + 9] = lowered[9]
                    asciiBase[offset + 10] = lowered[10]
                    asciiBase[offset + 11] = lowered[11]
                    asciiBase[offset + 12] = lowered[12]
                    asciiBase[offset + 13] = lowered[13]
                    asciiBase[offset + 14] = lowered[14]
                    asciiBase[offset + 15] = lowered[15]
                    offset += 16
                }

                while offset < byteCount {
                    let rawByte = srcBase[offset]
                    if 0x5E < (rawByte &- 0x20) {
                        return .requiresUnicodePath
                    }
                    asciiBase[offset] = if 0x41 <= rawByte && rawByte <= 0x5A {
                        rawByte + 0x20
                    } else {
                        rawByte
                    }
                    offset += 1
                }

                let converted = convertPureASCIIToken(
                    UnsafePointer(asciiBase),
                    byteCount: byteCount,
                    g2pModel: g2pModel
                )
                return .converted(converted)
            }
        }

        switch asciiAttempt {
        case .converted(let result):
            return result
        case .requiresUnicodePath:
            return convertUnicodeToken(
                token,
                g2pModel: g2pModel
            )
        }
    }

    private func convertPureASCIIToken(
        _ textBase: UnsafePointer<UInt8>,
        byteCount: Int,
        g2pModel: G2PModel
    ) -> String? {
        var lattice = G2PLattice(
            size: byteCount,
            eosGID: g2pModel.numSpellings
        )
        populateG2PLatticeASCII(
            &lattice,
            g2pModel: g2pModel,
            textBase: textBase,
            byteCount: byteCount
        )

        let indexCap = (byteCount + 1) * 2
        withUnsafeTemporaryAllocation(of: Int.self, capacity: indexCap) { indexBuf in
            guard let indexBase = indexBuf.baseAddress else {
                return
            }
            for pos in 0...byteCount {
                indexBase[pos] = pos
                indexBase[byteCount + 1 + pos] = pos
            }
            let g2bPtr = UnsafePointer(indexBase)
            let cp2gPtr = UnsafePointer(indexBase.advanced(by: byteCount + 1))
            scoreG2PNodesBuffer(
                &lattice,
                g2pModel: g2pModel,
                textBase: textBase,
                textByteCount: byteCount,
                numGraphemes: byteCount,
                g2bBase: g2bPtr,
                cp2gBase: cp2gPtr
            )
        }

        return decodeLatticeToKana(
            &lattice,
            g2pModel: g2pModel
        )
    }

    private func convertUnicodeToken(_ token: String, g2pModel: G2PModel) -> String? {
        var normalized = Self.normalizeToken(token)
        if normalized.isEmpty {
            return nil
        }
        var graphemeToByte: [Int] = [0]
        var graphemeToCodePoint: [Int] = [0]
        graphemeToByte.reserveCapacity(normalized.utf8.count + 1)
        graphemeToCodePoint.reserveCapacity(normalized.utf8.count + 1)

        var runningBytes = 0
        var runningScalars = 0
        for character in normalized {
            runningBytes += character.utf8.count
            runningScalars += character.unicodeScalars.count
            graphemeToByte.append(runningBytes)
            graphemeToCodePoint.append(runningScalars)
        }
        let numGraphemes = graphemeToByte.count - 1
        if numGraphemes <= 0 {
            return nil
        }
        let totalScalars = runningScalars

        var lattice = G2PLattice(
            size: totalScalars,
            eosGID: g2pModel.numSpellings
        )

        normalized.withUTF8 { utf8Buffer in
            guard let textBase = utf8Buffer.baseAddress else {
                return
            }
            populateAndScoreUnicodeUTF8(
                &lattice,
                g2pModel: g2pModel,
                textBase: textBase,
                textByteCount: utf8Buffer.count,
                numGraphemes: numGraphemes,
                totalScalars: totalScalars,
                graphemeToByte: graphemeToByte,
                graphemeToCodePoint: graphemeToCodePoint
            )
        }

        return decodeLatticeToKana(
            &lattice,
            g2pModel: g2pModel
        )
    }

    private func populateAndScoreUnicodeUTF8(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        textBase: UnsafePointer<UInt8>,
        textByteCount: Int,
        numGraphemes: Int,
        totalScalars: Int,
        graphemeToByte: [Int],
        graphemeToCodePoint: [Int]
    ) {
        let scratchInts = ((numGraphemes + 1) * 2) + (totalScalars + 1)
        withUnsafeTemporaryAllocation(of: Int.self, capacity: scratchInts) { intBuf in
            guard let intBase = intBuf.baseAddress else {
                return
            }
            let g2bMut = intBase
            let g2cpMut = intBase.advanced(by: numGraphemes + 1)
            let cp2gMut = g2cpMut.advanced(by: numGraphemes + 1)

            for index in 0...numGraphemes {
                g2bMut[index] = graphemeToByte[index]
                g2cpMut[index] = graphemeToCodePoint[index]
            }
            for gIndex in 0..<numGraphemes {
                let startCP = g2cpMut[gIndex]
                let endCP = g2cpMut[gIndex + 1]
                for cp in startCP..<endCP {
                    cp2gMut[cp] = gIndex
                }
            }
            cp2gMut[totalScalars] = numGraphemes

            let g2bBase = UnsafePointer(g2bMut)
            let g2cpBase = UnsafePointer(g2cpMut)
            populateG2PLatticeUnicode(
                &lattice,
                g2pModel: g2pModel,
                textBase: textBase,
                textByteCount: textByteCount,
                numGraphemes: numGraphemes,
                g2bBase: g2bBase,
                g2cpBase: g2cpBase
            )
            scoreG2PNodesBuffer(
                &lattice,
                g2pModel: g2pModel,
                textBase: textBase,
                textByteCount: textByteCount,
                numGraphemes: numGraphemes,
                g2bBase: g2bBase,
                cp2gBase: UnsafePointer(cp2gMut)
            )
        }
    }

    @inline(__always)
    private static func appendVocabularyCandidates(
        into lattice: inout G2PLattice,
        g2pModel: G2PModel,
        graphemeID: Int,
        beginCP: Int,
        endCP: Int,
        totalSize: Int
    ) {
        var cursor = Int(g2pModel.offsets[graphemeID + 0])
        let end = Int(g2pModel.offsets[graphemeID + 1])
        guard cursor < end, let encodedBase = g2pModel.encodedRomaji.baseAddress else {
            return
        }
        while cursor < end {
            var value: UInt32 = 0
            var shift: UInt32 = 0
            while true {
                let rawByte = encodedBase.load(
                    fromByteOffset: cursor,
                    as: UInt8.self
                )
                cursor += 1
                value |= (UInt32(rawByte & 0x7F) << shift)
                if rawByte < 0x80 {
                    break
                }
                shift += 7
            }
            let romaji = g2pModel.romajiTable[Int(value)]
            if beginCP == 0 && romaji.firstByte() == 0x2D {
                continue
            }
            let hasQuote = romaji.containsQuote()
            if hasQuote {
                if endCP != totalSize || romaji.lastByte() != 0x27 {
                    continue
                }
            }
            if hasQuote != true && endCP == totalSize && isValidFinalRomaji(romaji.lastByte()) != true {
                continue
            }
            lattice.insert(
                begin: beginCP,
                end: endCP,
                romaji: romaji,
                gid: graphemeID
            )
        }
    }

    private func populateG2PLatticeASCII(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        textBase: UnsafePointer<UInt8>,
        byteCount: Int
    ) {
        for pos in 0..<byteCount {
            let suffix = UnsafeRawBufferPointer(
                start: UnsafeRawPointer(textBase.advanced(by: pos)),
                count: byteCount - pos
            )
            let matches = g2pModel.vocabulary.commonPrefixSearch(suffix)
            for (byteLength, graphemeID) in matches where 0 < byteLength {
                let endPos = pos + byteLength
                if byteCount < endPos {
                    continue
                }
                Self.appendVocabularyCandidates(
                    into: &lattice,
                    g2pModel: g2pModel,
                    graphemeID: graphemeID,
                    beginCP: pos,
                    endCP: endPos,
                    totalSize: byteCount
                )
            }
        }
    }

    private func populateG2PLatticeUnicode(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        textBase: UnsafePointer<UInt8>,
        textByteCount: Int,
        numGraphemes: Int,
        g2bBase: UnsafePointer<Int>,
        g2cpBase: UnsafePointer<Int>
    ) {
        let totalSize = lattice.size
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: textByteCount + 1) { b2gBuf in
            guard let b2gBase = b2gBuf.baseAddress else {
                return
            }
            b2gBase.initialize(
                repeating: -1,
                count: textByteCount + 1
            )
            for gIndex in 0...numGraphemes {
                b2gBase[g2bBase[gIndex]] = Int32(gIndex)
            }

            for graphemeIndex in 0..<numGraphemes {
                let beginByte = g2bBase[graphemeIndex]
                let beginCP = g2cpBase[graphemeIndex]
                let suffix = UnsafeRawBufferPointer(
                    start: UnsafeRawPointer(textBase.advanced(by: beginByte)),
                    count: textByteCount - beginByte
                )
                let matches = g2pModel.vocabulary.commonPrefixSearch(suffix)
                for (byteLength, graphemeID) in matches where 0 < byteLength {
                    let endByte = beginByte + byteLength
                    if textByteCount < endByte {
                        continue
                    }
                    let endGrapheme = Int(b2gBase[endByte])
                    if endGrapheme < 0 {
                        continue
                    }
                    let endCP = g2cpBase[endGrapheme]
                    Self.appendVocabularyCandidates(
                        into: &lattice,
                        g2pModel: g2pModel,
                        graphemeID: graphemeID,
                        beginCP: beginCP,
                        endCP: endCP,
                        totalSize: totalSize
                    )
                }
            }
        }
    }

    @inline(__always)
    static func isValidFinalRomaji(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".") || RomajiToKana.isVowel(byte)
    }

    // MARK: G2PFeatureExtractor

    private static let syllableFeaturePrefixes: [FeatureByteSpan] = [
        FeatureByteSpan.fromStatic("GR+SYL_LEN[0]="),
        FeatureByteSpan.fromStatic("GR+SYL_LEN[1]="),
        FeatureByteSpan.fromStatic("GR+SYL_LEN[2]="),
        FeatureByteSpan.fromStatic("GR+SYL_LEN[3]="),
        FeatureByteSpan.fromStatic("GR+SYL_LEN[4]="),
        FeatureByteSpan.fromStatic("GR+SYL_LEN[5]="),
        FeatureByteSpan.fromStatic("GR+SYL_LEN[6+]=")
    ]

    private static let prefixG2 = FeatureByteSpan.fromStatic("G(2)=")
    private static let prefixCNeg2 = FeatureByteSpan.fromStatic("C(-2)=")
    private static let prefixVDblC = FeatureByteSpan.fromStatic("GR+V_DBL_C=")
    private static let prefixVL = FeatureByteSpan.fromStatic("V_L=")
    private static let prefixVR = FeatureByteSpan.fromStatic("V_R=")
    private static let prefixVLR = FeatureByteSpan.fromStatic("V_LR=")
    private static let prefixRShape = FeatureByteSpan.fromStatic("R_SHAPE=")
    private static let prefixRShapeEnv = FeatureByteSpan.fromStatic("R_SHAPE+ENV=")

    @inline(__always)
    private static func asciiLowerBit(_ byte: UInt8) -> UInt8 {
        byte | 0x20
    }

    @inline(__always)
    private static func isLatinVowelByte(_ head: UInt8) -> Bool {
        RomajiToKana.isVowel(asciiLowerBit(head))
    }

    @inline(__always)
    private static func phonologicalClassByte(_ head: UInt8) -> UInt8 {
        let lowered = asciiLowerBit(head)
        if RomajiToKana.isVowel(lowered) {
            return 0x56
        }
        if 0x61 <= lowered && lowered <= 0x7A {
            return 0x43
        }
        return 0x58
    }

    static func estimateSyllableCountUTF8(_ base: UnsafePointer<UInt8>, count byteCount: Int) -> Int {
        var count = 0
        var inVowelRun = false
        for index in 0..<byteCount {
            let lowered = asciiLowerBit(base[index])
            if RomajiToKana.isVowel(lowered) || lowered == UInt8(ascii: "y") {
                if inVowelRun != true {
                    count += 1
                    inVowelRun = true
                }
                continue
            }
            inVowelRun = false
        }
        if 0 < byteCount && base[byteCount - 1] == UInt8(ascii: "e") {
            count -= 1
        }
        if 3 <= byteCount
            && base[byteCount - 2] == UInt8(ascii: "l")
            && base[byteCount - 1] == UInt8(ascii: "e")
            && RomajiToKana.isVowel(base[byteCount - 3]) != true
            && base[byteCount - 3] != UInt8(ascii: "y") {
            count += 1
        }
        return max(count, 0)
    }

    static func estimateSyllableCount(_ textBytes: [UInt8]) -> Int {
        if textBytes.isEmpty {
            return 0
        }
        return textBytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return 0
            }
            return estimateSyllableCountUTF8(
                base,
                count: buffer.count
            )
        }
    }

    @inline(__always)
    private static func writePlainWindowPrefix(
        _ featBase: UnsafeMutablePointer<UInt8>,
        letter: UInt8,
        leftLen: Int,
        rightLen: Int
    ) {
        if leftLen == 0 {
            featBase[1] = letter
            featBase[2] = 0x28
            featBase[3] = 0x30
            featBase[4] = 0x2C
            featBase[5] = UInt8(0x30 + rightLen)
            featBase[6] = 0x29
            featBase[7] = 0x3D
            return
        }
        featBase[1] = letter
        featBase[2] = 0x28
        featBase[3] = 0x2D
        featBase[4] = UInt8(0x30 + leftLen)
        featBase[5] = 0x2C
        featBase[6] = UInt8(0x30 + rightLen)
        featBase[7] = 0x29
        featBase[8] = 0x3D
    }

    @inline(__always)
    private static func writeEndWindowPrefix(
        _ featBase: UnsafeMutablePointer<UInt8>,
        letter: UInt8,
        leftLen: Int,
        rightLen: Int
    ) {
        if leftLen == 0 {
            featBase[0] = letter
            featBase[1] = 0x28
            featBase[2] = 0x30
            featBase[3] = 0x2C
            featBase[4] = UInt8(0x30 + rightLen)
            featBase[5] = 0x29
            featBase[6] = 0x24
            featBase[7] = 0x3D
            return
        }
        featBase[0] = letter
        featBase[1] = 0x28
        featBase[2] = 0x2D
        featBase[3] = UInt8(0x30 + leftLen)
        featBase[4] = 0x2C
        featBase[5] = UInt8(0x30 + rightLen)
        featBase[6] = 0x29
        featBase[7] = 0x24
        featBase[8] = 0x3D
    }

    private func scoreG2PNodesBuffer(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        textBase: UnsafePointer<UInt8>,
        textByteCount: Int,
        numGraphemes: Int,
        g2bBase: UnsafePointer<Int>,
        cp2gBase: UnsafePointer<Int>
    ) {
        let nodeCount = lattice.nodes.count
        if nodeCount <= 2 {
            return
        }

        let syllables = Self.estimateSyllableCountUTF8(
            textBase,
            count: textByteCount
        )
        let sylPrefix = Self.syllableFeaturePrefixes[min(syllables, 6)]

        let grReserve = textByteCount + 272
        let featReserve = max(512, (textByteCount * 2) + 320)
        let totalScratch = numGraphemes + grReserve + featReserve

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: totalScratch) { scratchBuf in
            guard let scratchBase = scratchBuf.baseAddress else {
                return
            }
            let phonBase = scratchBase
            let grBase = scratchBase.advanced(by: numGraphemes)
            let featBase = grBase.advanced(by: grReserve)

            for gIndex in 0..<numGraphemes {
                let startByte = g2bBase[gIndex]
                let endByte = g2bBase[gIndex + 1]
                phonBase[gIndex] = if startByte < endByte {
                    Self.phonologicalClassByte(textBase[startByte])
                } else {
                    0x58
                }
            }

            let leftContext = 4
            let rightContext = 5
            let maxWindow = 6

            for nodeID in 2..<nodeCount {
                let node = lattice.nodes[nodeID]
                let beginG = cp2gBase[Int(node.begin)]
                let endG = cp2gBase[Int(node.end)]
                var accumulator = FeatureScoreAccumulator(indexer: g2pModel.indexer)

                let gSpanStart = g2bBase[beginG]
                let gSpanEnd = g2bBase[endG]
                let gSpanLen = gSpanEnd - gSpanStart
                if 0 < gSpanLen {
                    grBase.update(
                        from: textBase.advanced(by: gSpanStart),
                        count: gSpanLen
                    )
                }
                grBase[gSpanLen] = 0x7C
                let romajiStartInGR = gSpanLen + 1
                let romajiLen = node.romaji.copyBytes(
                    to: grBase.advanced(by: romajiStartInGR),
                    overflow: g2pModel.overflowRomajiBytes
                )
                let grLen = romajiStartInGR + romajiLen

                // 1. GR+SYL_LEN[k]=<grPair>
                featBase.update(
                    from: sylPrefix.base,
                    count: sylPrefix.count
                )
                featBase.advanced(by: sylPrefix.count).update(
                    from: UnsafePointer(grBase),
                    count: grLen
                )
                accumulator.addFeatureBytes(
                    1.0,
                    keyBase: UnsafePointer(featBase),
                    keyCount: sylPrefix.count + grLen
                )

                // 2. G(-leftLen,rightLen)=, ^G(...)=, G(...)$=
                let leftSize = min(leftContext, beginG)
                let rightSize = min(rightContext, numGraphemes - endG)

                for leftLen in 0...leftSize {
                    let pLen = if leftLen == 0 { 7 } else { 8 }
                    let valStart = 1 + pLen
                    let leftByteStart = g2bBase[beginG - leftLen]
                    let leftByteLen = gSpanStart - leftByteStart
                    var cursor = valStart
                    if 0 < leftByteLen {
                        featBase.advanced(by: cursor).update(
                            from: textBase.advanced(by: leftByteStart),
                            count: leftByteLen
                        )
                        cursor += leftByteLen
                    }
                    featBase[cursor] = 0x5B
                    cursor += 1
                    featBase.advanced(by: cursor).update(
                        from: UnsafePointer(grBase),
                        count: grLen
                    )
                    cursor += grLen
                    featBase[cursor] = 0x5D
                    let afterCloseBracket = cursor + 1
                    let isBegin = leftLen == leftSize

                    for rightLen in 0...rightSize {
                        if maxWindow < (leftLen + rightLen) {
                            break
                        }
                        let isEnd = rightLen == rightSize
                        if (isBegin || isEnd) && 4 < (leftLen + rightLen) {
                            break
                        }
                        if leftLen == 2 && rightLen == 2 {
                            continue
                        }
                        let rightByteLen = g2bBase[endG + rightLen] - gSpanEnd
                        if 0 < rightByteLen {
                            featBase.advanced(by: afterCloseBracket).update(
                                from: textBase.advanced(by: gSpanEnd),
                                count: rightByteLen
                            )
                        }
                        let valEnd = afterCloseBracket + rightByteLen

                        Self.writePlainWindowPrefix(
                            featBase,
                            letter: 0x47,
                            leftLen: leftLen,
                            rightLen: rightLen
                        )
                        accumulator.addFeatureBytes(
                            1.0,
                            keyBase: UnsafePointer(featBase.advanced(by: 1)),
                            keyCount: valEnd - 1
                        )
                        if isBegin {
                            featBase[0] = 0x5E
                            accumulator.addFeatureBytes(
                                1.0,
                                keyBase: UnsafePointer(featBase),
                                keyCount: valEnd
                            )
                        }
                        if isEnd {
                            Self.writeEndWindowPrefix(
                                featBase,
                                letter: 0x47,
                                leftLen: leftLen,
                                rightLen: rightLen
                            )
                            accumulator.addFeatureBytes(
                                1.0,
                                keyBase: UnsafePointer(featBase),
                                keyCount: valEnd
                            )
                        }
                    }
                }

                // 3. G(2)=<clusters[endG + 1]>/<grPair>
                if (endG + 2) <= numGraphemes {
                    let cStart = g2bBase[endG + 1]
                    let cLen = g2bBase[endG + 2] - cStart
                    var cursor = Self.prefixG2.count
                    featBase.update(
                        from: Self.prefixG2.base,
                        count: cursor
                    )
                    if 0 < cLen {
                        featBase.advanced(by: cursor).update(
                            from: textBase.advanced(by: cStart),
                            count: cLen
                        )
                        cursor += cLen
                    }
                    featBase[cursor] = 0x2F
                    cursor += 1
                    featBase.advanced(by: cursor).update(
                        from: UnsafePointer(grBase),
                        count: grLen
                    )
                    cursor += grLen
                    accumulator.addFeatureBytes(
                        1.0,
                        keyBase: UnsafePointer(featBase),
                        keyCount: cursor
                    )
                }

                // 4. C(-leftLen,rightLen)=, ^C(...)=, C(...)$=
                let maxCLeft = min(leftSize, 2)
                let maxCRight = min(rightSize, 4)
                for leftLen in 0...maxCLeft {
                    let pLen = if leftLen == 0 { 7 } else { 8 }
                    let valStart = 1 + pLen
                    var cursor = valStart
                    if 0 < leftLen {
                        featBase.advanced(by: cursor).update(
                            from: UnsafePointer(phonBase.advanced(by: beginG - leftLen)),
                            count: leftLen
                        )
                        cursor += leftLen
                    }
                    featBase[cursor] = 0x5B
                    cursor += 1
                    featBase.advanced(by: cursor).update(
                        from: UnsafePointer(grBase),
                        count: grLen
                    )
                    cursor += grLen
                    featBase[cursor] = 0x5D
                    let afterCloseBracket = cursor + 1
                    let isBegin = leftLen == leftSize

                    for rightLen in 0...maxCRight {
                        if 5 < (leftLen + rightLen) {
                            break
                        }
                        let isEnd = rightLen == rightSize
                        if (isBegin || isEnd) && 4 < (leftLen + rightLen) {
                            break
                        }
                        if leftLen == 0 && rightLen == 0 {
                            continue
                        }
                        if 0 < rightLen {
                            featBase.advanced(by: afterCloseBracket).update(
                                from: UnsafePointer(phonBase.advanced(by: endG)),
                                count: rightLen
                            )
                        }
                        let valEnd = afterCloseBracket + rightLen

                        Self.writePlainWindowPrefix(
                            featBase,
                            letter: 0x43,
                            leftLen: leftLen,
                            rightLen: rightLen
                        )
                        accumulator.addFeatureBytes(
                            1.0,
                            keyBase: UnsafePointer(featBase.advanced(by: 1)),
                            keyCount: valEnd - 1
                        )
                        if isBegin {
                            featBase[0] = 0x5E
                            accumulator.addFeatureBytes(
                                1.0,
                                keyBase: UnsafePointer(featBase),
                                keyCount: valEnd
                            )
                        }
                        if isEnd {
                            Self.writeEndWindowPrefix(
                                featBase,
                                letter: 0x43,
                                leftLen: leftLen,
                                rightLen: rightLen
                            )
                            accumulator.addFeatureBytes(
                                1.0,
                                keyBase: UnsafePointer(featBase),
                                keyCount: valEnd
                            )
                        }
                    }
                }

                // 5. C(-2)=<phonClasses[beginG - 2]>/<grPair>
                if 2 <= beginG {
                    let pCount = Self.prefixCNeg2.count
                    featBase.update(
                        from: Self.prefixCNeg2.base,
                        count: pCount
                    )
                    featBase[pCount] = phonBase[beginG - 2]
                    featBase[pCount + 1] = 0x2F
                    featBase.advanced(by: pCount + 2).update(
                        from: UnsafePointer(grBase),
                        count: grLen
                    )
                    accumulator.addFeatureBytes(
                        1.0,
                        keyBase: UnsafePointer(featBase),
                        keyCount: pCount + 2 + grLen
                    )
                }

                // 6. GR+V_DBL_C=<grPair>
                if (endG + 1) < numGraphemes && 0 < gSpanLen && Self.isLatinVowelByte(textBase[gSpanStart]) {
                    let c0Start = g2bBase[endG]
                    let c0Len = g2bBase[endG + 1] - c0Start
                    let c1Start = g2bBase[endG + 1]
                    let c1Len = g2bBase[endG + 2] - c1Start
                    if 0 < c0Len && c0Len == c1Len && phonBase[endG] == 0x43 {
                        var matchesDouble = true
                        for bIdx in 0..<c0Len {
                            if textBase[c0Start + bIdx] != textBase[c1Start + bIdx] {
                                matchesDouble = false
                                break
                            }
                        }
                        if matchesDouble {
                            let pCount = Self.prefixVDblC.count
                            featBase.update(
                                from: Self.prefixVDblC.base,
                                count: pCount
                            )
                            featBase.advanced(by: pCount).update(
                                from: UnsafePointer(grBase),
                                count: grLen
                            )
                            accumulator.addFeatureBytes(
                                1.0,
                                keyBase: UnsafePointer(featBase),
                                keyCount: pCount + grLen
                            )
                        }
                    }
                }

                // 7, 8, 9. V_L, V_R, V_LR
                var foundVowelG = -1
                for gIdx in beginG..<endG {
                    if phonBase[gIdx] == 0x56 {
                        foundVowelG = gIdx
                        break
                    }
                }
                if 0 <= foundVowelG {
                    let curVStart = g2bBase[foundVowelG]
                    let curVLen = g2bBase[foundVowelG + 1] - curVStart

                    var prevVStart = 0
                    var prevVLen = 0
                    var backIdx = beginG - 1
                    let minBack = max(0, beginG - 5)
                    while minBack <= backIdx {
                        if phonBase[backIdx] == 0x56 {
                            prevVStart = g2bBase[backIdx]
                            prevVLen = g2bBase[backIdx + 1] - prevVStart
                            break
                        }
                        backIdx -= 1
                    }

                    var nextVStart = 0
                    var nextVLen = 0
                    let maxFwd = min(endG + 5, numGraphemes)
                    for fwdIdx in endG..<maxFwd {
                        if phonBase[fwdIdx] == 0x56 {
                            nextVStart = g2bBase[fwdIdx]
                            nextVLen = g2bBase[fwdIdx + 1] - nextVStart
                            break
                        }
                        }

                    var vlLen = Self.prefixVL.count
                    featBase.update(
                        from: Self.prefixVL.base,
                        count: vlLen
                    )
                    if 0 < prevVLen {
                        featBase.advanced(by: vlLen).update(
                            from: textBase.advanced(by: prevVStart),
                            count: prevVLen
                        )
                        vlLen += prevVLen
                    }
                    featBase[vlLen] = 0x2F
                    vlLen += 1
                    if 0 < curVLen {
                        featBase.advanced(by: vlLen).update(
                            from: textBase.advanced(by: curVStart),
                            count: curVLen
                        )
                        vlLen += curVLen
                    }
                    accumulator.addFeatureBytes(
                        1.0,
                        keyBase: UnsafePointer(featBase),
                        keyCount: vlLen
                    )

                    var vrLen = Self.prefixVR.count
                    featBase.update(
                        from: Self.prefixVR.base,
                        count: vrLen
                    )
                    if 0 < curVLen {
                        featBase.advanced(by: vrLen).update(
                            from: textBase.advanced(by: curVStart),
                            count: curVLen
                        )
                        vrLen += curVLen
                    }
                    featBase[vrLen] = 0x2F
                    vrLen += 1
                    if 0 < nextVLen {
                        featBase.advanced(by: vrLen).update(
                            from: textBase.advanced(by: nextVStart),
                            count: nextVLen
                        )
                        vrLen += nextVLen
                    }
                    accumulator.addFeatureBytes(
                        1.0,
                        keyBase: UnsafePointer(featBase),
                        keyCount: vrLen
                    )

                    var vlrLen = Self.prefixVLR.count
                    featBase.update(
                        from: Self.prefixVLR.base,
                        count: vlrLen
                    )
                    if 0 < prevVLen {
                        featBase.advanced(by: vlrLen).update(
                            from: textBase.advanced(by: prevVStart),
                            count: prevVLen
                        )
                        vlrLen += prevVLen
                    }
                    featBase[vlrLen] = 0x2F
                    vlrLen += 1
                    if 0 < curVLen {
                        featBase.advanced(by: vlrLen).update(
                            from: textBase.advanced(by: curVStart),
                            count: curVLen
                        )
                        vlrLen += curVLen
                    }
                    featBase[vlrLen] = 0x2F
                    vlrLen += 1
                    if 0 < nextVLen {
                        featBase.advanced(by: vlrLen).update(
                            from: textBase.advanced(by: nextVStart),
                            count: nextVLen
                        )
                        vlrLen += nextVLen
                    }
                    accumulator.addFeatureBytes(
                        1.0,
                        keyBase: UnsafePointer(featBase),
                        keyCount: vlrLen
                    )
                }

                // 10 & 11. R_SHAPE=<romajiShape> and R_SHAPE+ENV=<romajiShape>/<environment>
                // R_SHAPE= is 8 bytes (placed at 4..<12), R_SHAPE+ENV= is 12 bytes (placed at 0..<12).
                let shapeStart = 12
                for rIdx in 0..<romajiLen {
                    let rByte = grBase[romajiStartInGR + rIdx]
                    let mapped: UInt8 = if rByte == 0x2D || rByte == 0x27 || rByte == 0x2E {
                        rByte
                    } else {
                        if RomajiToKana.isVowel(rByte) { 0x56 } else { 0x43 }
                    }
                    featBase[shapeStart + rIdx] = mapped
                }
                featBase.advanced(by: 4).update(
                    from: Self.prefixRShape.base,
                    count: 8
                )
                accumulator.addFeatureBytes(
                    1.0,
                    keyBase: UnsafePointer(featBase.advanced(by: 4)),
                    keyCount: 8 + romajiLen
                )

                featBase.update(
                    from: Self.prefixRShapeEnv.base,
                    count: 12
                )
                var envCursor = shapeStart + romajiLen
                featBase[envCursor] = 0x2F
                envCursor += 1
                if 0 < beginG {
                    featBase[envCursor] = phonBase[beginG - 1]
                    envCursor += 1
                }
                featBase[envCursor] = 0x5B
                envCursor += 1
                if 0 < gSpanLen {
                    featBase[envCursor] = Self.phonologicalClassByte(textBase[gSpanStart])
                    envCursor += 1
                }
                featBase[envCursor] = 0x5D
                envCursor += 1
                let afterCount = min(2, numGraphemes - endG)
                if 0 < afterCount {
                    featBase.advanced(by: envCursor).update(
                        from: UnsafePointer(phonBase.advanced(by: endG)),
                        count: afterCount
                    )
                    envCursor += afterCount
                }
                accumulator.addFeatureBytes(
                    1.0,
                    keyBase: UnsafePointer(featBase),
                    keyCount: envCursor
                )

                lattice.nodes[nodeID].score = accumulator.score
            }
        }
    }

    // MARK: Viterbi and A* Constrained Search

    @inline(__always)
    private static func edgeScore(
        _ lattice: G2PLattice,
        g2pModel: G2PModel,
        from leftID: Int,
        to rightID: Int
    ) -> Float {
        let leftGID = Int(lattice.nodes[leftID].gid)
        let rightGID = Int(lattice.nodes[rightID].gid)
        let edgeOffset = (leftGID * (g2pModel.numSpellings + 1)) + rightGID
        return lattice.nodes[rightID].score + g2pModel.edgeWeights[edgeOffset]
    }

    private func selectBestPredecessorCSR(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        endOffsets: UnsafePointer<Int32>,
        endNodeIDs: UnsafePointer<Int32>,
        for rightID: Int
    ) {
        lattice.nodes[rightID].prev = -1
        var bestPredecessor: Int32 = -1
        var bestScore: Float = 0
        let pos = Int(lattice.nodes[rightID].begin)
        let rangeStart = Int(endOffsets[pos])
        let rangeEnd = Int(endOffsets[pos + 1])
        for slot in rangeStart..<rangeEnd {
            let leftID = Int(endNodeIDs[slot])
            if lattice.hasEdge(from: leftID, to: rightID) != true || lattice.isReachableFromBOS(leftID) != true {
                continue
            }
            let candidate = lattice.nodes[leftID].backtrace + Self.edgeScore(
                lattice,
                g2pModel: g2pModel,
                from: leftID,
                to: rightID
            )
            if bestPredecessor < 0 || bestScore < candidate {
                bestPredecessor = Int32(leftID)
                bestScore = candidate
            }
        }
        if 0 <= bestPredecessor {
            lattice.nodes[rightID].prev = bestPredecessor
            lattice.nodes[rightID].backtrace = bestScore
        }
    }

    private func convertNodePathToKana(
        _ lattice: G2PLattice,
        g2pModel: G2PModel,
        pathIDs: UnsafePointer<Int32>,
        pathCount: Int
    ) -> String? {
        var totalBytes = 0
        for index in 0..<pathCount {
            let nodeID = Int(pathIDs[index])
            totalBytes += lattice.nodes[nodeID].romaji.byteCount()
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(64, totalBytes + 16)) { romajiBuf in
            guard let romajiBase = romajiBuf.baseAddress else {
                return nil
            }
            var writeOffset = 0
            for index in 0..<pathCount {
                let nodeID = Int(pathIDs[index])
                writeOffset += lattice.nodes[nodeID].romaji.copyBytes(
                    to: romajiBase.advanced(by: writeOffset),
                    overflow: g2pModel.overflowRomajiBytes
                )
            }
            return RomajiToKana.convertUTF8(
                UnsafePointer(romajiBase),
                count: writeOffset
            )
        }
    }

    private func decodeLatticeToKana(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel
    ) -> String? {
        let size = lattice.size
        let nodeCount = lattice.nodes.count
        // endOffsets: size + 2, writeCursors: size + 1, endNodeIDs: nodeCount, reversedPath: nodeCount
        let csrCap = ((size + 2) * 2) + (nodeCount * 2)
        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: csrCap) { csrBuf in
            guard let csrBase = csrBuf.baseAddress else {
                return nil
            }
            let endOffsets = csrBase
            let endWrite = csrBase.advanced(by: size + 2)
            let endNodeIDs = endWrite.advanced(by: size + 2)
            let pathScratch = endNodeIDs.advanced(by: nodeCount)

            endOffsets.initialize(
                repeating: 0,
                count: size + 2
            )
            endWrite.initialize(
                repeating: 0,
                count: size + 2
            )
            // BOS (ID 0) belongs to endNodes[0]; EOS (ID 1) is only in beginNodes[size].
            endWrite[0] = 1
            for nodeID in 2..<nodeCount {
                let endPos = Int(lattice.nodes[nodeID].end)
                endWrite[endPos] += 1
            }
            var prefixSum: Int32 = 0
            for pos in 0...size {
                let countAtPos = endWrite[pos]
                endOffsets[pos] = prefixSum
                endWrite[pos] = prefixSum
                prefixSum += countAtPos
            }
            endOffsets[size + 1] = prefixSum

            endNodeIDs[Int(endWrite[0])] = Int32(G2PLattice.bos)
            endWrite[0] += 1
            for nodeID in 2..<nodeCount {
                let endPos = Int(lattice.nodes[nodeID].end)
                let slot = Int(endWrite[endPos])
                endNodeIDs[slot] = Int32(nodeID)
                endWrite[endPos] = Int32(slot + 1)
            }

            let constEndOffsets = UnsafePointer(endOffsets)
            let constEndNodeIDs = UnsafePointer(endNodeIDs)

            for endPos in 0...size {
                let rStart = Int(constEndOffsets[endPos])
                let rEnd = Int(constEndOffsets[endPos + 1])
                for slot in rStart..<rEnd {
                    let rightID = Int(constEndNodeIDs[slot])
                    if rightID != G2PLattice.bos {
                        selectBestPredecessorCSR(
                            &lattice,
                            g2pModel: g2pModel,
                            endOffsets: constEndOffsets,
                            endNodeIDs: constEndNodeIDs,
                            for: rightID
                        )
                    }
                }
            }
            selectBestPredecessorCSR(
                &lattice,
                g2pModel: g2pModel,
                endOffsets: constEndOffsets,
                endNodeIDs: constEndNodeIDs,
                for: G2PLattice.eos
            )

            var revCount = 0
            var cursor = lattice.nodes[G2PLattice.eos].prev
            while 0 <= cursor && 0 <= lattice.nodes[Int(cursor)].prev {
                pathScratch[revCount] = cursor
                revCount += 1
                cursor = lattice.nodes[Int(cursor)].prev
            }
            if revCount == 0 || lattice.nodes[Int(pathScratch[revCount - 1])].prev != Int32(G2PLattice.bos) {
                return nil
            }

            var leftIdx = 0
            var rightIdx = revCount - 1
            while leftIdx < rightIdx {
                let tmp = pathScratch[leftIdx]
                pathScratch[leftIdx] = pathScratch[rightIdx]
                pathScratch[rightIdx] = tmp
                leftIdx += 1
                rightIdx -= 1
            }

            if let kana = convertNodePathToKana(
                lattice,
                g2pModel: g2pModel,
                pathIDs: UnsafePointer(pathScratch),
                pathCount: revCount
            ) {
                return kana
            }

            guard let constrainedPath = constrainedDecodeCSR(
                lattice,
                g2pModel: g2pModel,
                endOffsets: constEndOffsets,
                endNodeIDs: constEndNodeIDs
            ) else {
                return nil
            }
            return constrainedPath.withUnsafeBufferPointer { pathBuf in
                guard let pBase = pathBuf.baseAddress else {
                    return ""
                }
                return convertNodePathToKana(
                    lattice,
                    g2pModel: g2pModel,
                    pathIDs: pBase,
                    pathCount: pathBuf.count
                )
            }
        }
    }

    private func computeUnreachableNodesCSR(
        _ lattice: G2PLattice,
        endOffsets: UnsafePointer<Int32>,
        endNodeIDs: UnsafePointer<Int32>,
        beginOffsets: UnsafePointer<Int32>,
        beginNodeIDs: UnsafePointer<Int32>
    ) -> [UInt8] {
        var unreachable = Array(
            repeating: UInt8(0),
            count: lattice.nodes.count
        )
        for endPos in 0...lattice.size {
            let rStart = Int(endOffsets[endPos])
            let rEnd = Int(endOffsets[endPos + 1])
            for rSlot in rStart..<rEnd {
                let rightID = Int(endNodeIDs[rSlot])
                if rightID == G2PLattice.bos {
                    continue
                }
                let beginPos = Int(lattice.nodes[rightID].begin)
                let lStart = Int(endOffsets[beginPos])
                let lEnd = Int(endOffsets[beginPos + 1])
                var hasValidLeft = false
                for lSlot in lStart..<lEnd {
                    let leftID = Int(endNodeIDs[lSlot])
                    if unreachable[leftID] == 0 && lattice.hasEdge(from: leftID, to: rightID) {
                        hasValidLeft = true
                        break
                    }
                }
                if hasValidLeft != true {
                    unreachable[rightID] = 1
                }
            }
        }

        let eosLStart = Int(endOffsets[lattice.size])
        let eosLEnd = Int(endOffsets[lattice.size + 1])
        var eosReachable = false
        for lSlot in eosLStart..<eosLEnd {
            let leftID = Int(endNodeIDs[lSlot])
            if unreachable[leftID] == 0 && lattice.hasEdge(from: leftID, to: G2PLattice.eos) {
                eosReachable = true
                break
            }
        }
        if eosReachable != true {
            unreachable[G2PLattice.eos] = 1
        }

        var endPos = lattice.size
        while 0 <= endPos {
            let lStart = Int(endOffsets[endPos])
            var lSlot = Int(endOffsets[endPos + 1]) - 1
            while lStart <= lSlot {
                let leftID = Int(endNodeIDs[lSlot])
                let rightBeginPos = Int(lattice.nodes[leftID].end)
                let rStart = Int(beginOffsets[rightBeginPos])
                let rEnd = Int(beginOffsets[rightBeginPos + 1])
                var hasValidRight = false
                for rSlot in rStart..<rEnd {
                    let rightID = Int(beginNodeIDs[rSlot])
                    if unreachable[rightID] == 0 && lattice.hasEdge(from: leftID, to: rightID) {
                        hasValidRight = true
                        break
                    }
                }
                if hasValidRight != true {
                    unreachable[leftID] = 1
                }
                lSlot -= 1
            }
            endPos -= 1
        }
        return unreachable
    }

    private struct SearchState: Hashable {
        var node: Int32
        var prefix: InlineRomaji8
    }

    private struct HypothesisRecord {
        let node: Int32
        let nextIndex: Int32
        let prefix: InlineRomaji8
        let fx: Float
        let gx: Float
    }

    private struct HeapEntry {
        let arenaIndex: Int32
        let fx: Float
    }

    private struct HypothesisMaxHeap {
        private var entries: [HeapEntry]

        init() {
            self.entries = []
        }

        @inline(__always)
        func count() -> Int {
            entries.count
        }

        mutating func push(_ entry: HeapEntry) {
            entries.append(entry)
            var hole = entries.count - 1
            var parent = (hole - 1) / 2
            while 0 < hole && entries[parent].fx < entry.fx {
                entries[hole] = entries[parent]
                hole = parent
                parent = (hole - 1) / 2
            }
            entries[hole] = entry
        }

        mutating func pop() -> HeapEntry? {
            if entries.isEmpty {
                return nil
            }
            let top = entries[0]
            let last = entries.removeLast()
            if entries.isEmpty {
                return top
            }
            let length = entries.count
            var hole = 0
            var child = hole
            while child < ((length - 1) / 2) {
                child = 2 * (child + 1)
                if entries[child].fx < entries[child - 1].fx {
                    child -= 1
                }
                entries[hole] = entries[child]
                hole = child
            }
            if (length % 2) == 0 && child == ((length - 2) / 2) {
                child = 2 * (child + 1)
                entries[hole] = entries[child - 1]
                hole = child - 1
            }
            var parent = (hole - 1) / 2
            while 0 < hole && entries[parent].fx < last.fx {
                entries[hole] = entries[parent]
                hole = parent
                parent = (hole - 1) / 2
            }
            entries[hole] = last
            return top
        }

        mutating func shrink(to maxCount: Int) {
            var kept: [HeapEntry] = []
            kept.reserveCapacity(maxCount)
            while kept.count < maxCount, let top = pop() {
                kept.append(top)
            }
            entries.removeAll(keepingCapacity: true)
            for item in kept {
                push(item)
            }
        }
    }

    private func constrainedDecodeCSR(
        _ lattice: G2PLattice,
        g2pModel: G2PModel,
        endOffsets: UnsafePointer<Int32>,
        endNodeIDs: UnsafePointer<Int32>
    ) -> [Int32]? {
        if lattice.nodes[G2PLattice.eos].prev < 0 {
            return nil
        }
        let size = lattice.size
        let nodeCount = lattice.nodes.count
        let beginCap = ((size + 2) * 2) + nodeCount

        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: beginCap) { beginBuf in
            guard let beginBase = beginBuf.baseAddress else {
                return nil
            }
            let beginOffsets = beginBase
            let beginWrite = beginBase.advanced(by: size + 2)
            let beginNodeIDs = beginWrite.advanced(by: size + 2)

            beginOffsets.initialize(
                repeating: 0,
                count: size + 2
            )
            beginWrite.initialize(
                repeating: 0,
                count: size + 2
            )
            // EOS (ID 1) belongs to beginNodes[size]; BOS (ID 0) is only in endNodes[0].
            beginWrite[size] = 1
            for nodeID in 2..<nodeCount {
                let beginPos = Int(lattice.nodes[nodeID].begin)
                beginWrite[beginPos] += 1
            }
            var prefixSum: Int32 = 0
            for pos in 0...size {
                let countAtPos = beginWrite[pos]
                beginOffsets[pos] = prefixSum
                beginWrite[pos] = prefixSum
                prefixSum += countAtPos
            }
            beginOffsets[size + 1] = prefixSum

            beginNodeIDs[Int(beginWrite[size])] = Int32(G2PLattice.eos)
            beginWrite[size] += 1
            for nodeID in 2..<nodeCount {
                let beginPos = Int(lattice.nodes[nodeID].begin)
                let slot = Int(beginWrite[beginPos])
                beginNodeIDs[slot] = Int32(nodeID)
                beginWrite[beginPos] = Int32(slot + 1)
            }

            let unreachable = computeUnreachableNodesCSR(
                lattice,
                endOffsets: endOffsets,
                endNodeIDs: endNodeIDs,
                beginOffsets: UnsafePointer(beginOffsets),
                beginNodeIDs: UnsafePointer(beginNodeIDs)
            )
            if unreachable[G2PLattice.eos] != 0 {
                return nil
            }

            var arena: [HypothesisRecord] = []
            arena.reserveCapacity(64)
            var agenda = HypothesisMaxHeap()
            var closed = Set<SearchState>()

            let eosScore = lattice.nodes[G2PLattice.eos].backtrace
            arena.append(
                HypothesisRecord(
                    node: Int32(G2PLattice.eos),
                    nextIndex: -1,
                    prefix: InlineRomaji8.empty,
                    fx: eosScore,
                    gx: eosScore
                )
            )
            agenda.push(
                HeapEntry(
                    arenaIndex: 0,
                    fx: eosScore
                )
            )

            while let topEntry = agenda.pop() {
                let top = arena[Int(topEntry.arenaIndex)]
                let topState = SearchState(
                    node: top.node,
                    prefix: top.prefix
                )
                if closed.insert(topState).inserted != true {
                    continue
                }
                let topNodeID = Int(top.node)
                if topNodeID == G2PLattice.bos {
                    var path: [Int32] = []
                    var linkIndex = Int(top.nextIndex)
                    while 0 <= linkIndex && 0 <= arena[linkIndex].nextIndex {
                        path.append(arena[linkIndex].node)
                        linkIndex = Int(arena[linkIndex].nextIndex)
                    }
                    return path
                }

                let beginPos = Int(lattice.nodes[topNodeID].begin)
                let lStart = Int(endOffsets[beginPos])
                let lEnd = Int(endOffsets[beginPos + 1])
                for slot in lStart..<lEnd {
                    let leftID = Int(endNodeIDs[slot])
                    if unreachable[leftID] != 0
                        || lattice.isReachableFromBOS(leftID) != true
                        || lattice.hasEdge(from: leftID, to: topNodeID) != true {
                        continue
                    }
                    if Self.maxConstrainedHypotheses <= arena.count {
                        return nil
                    }
                    let candidateRomaji = lattice.nodes[leftID].romaji
                    let nextPrefixOpt: InlineRomaji8? = if lattice.nodes[leftID].begin == 0 {
                        Self.transitionPrefixAtStart(
                            romaji: candidateRomaji,
                            existingPrefix: top.prefix,
                            overflow: g2pModel.overflowRomajiBytes
                        )
                    } else {
                        Self.transitionPrefixInterior(
                            romaji: candidateRomaji,
                            existingPrefix: top.prefix,
                            overflow: g2pModel.overflowRomajiBytes
                        )
                    }
                    guard let nextPrefix = nextPrefixOpt else {
                        continue
                    }
                    let nextState = SearchState(
                        node: Int32(leftID),
                        prefix: nextPrefix
                    )
                    if closed.contains(nextState) {
                        continue
                    }
                    let gx = Self.edgeScore(
                        lattice,
                        g2pModel: g2pModel,
                        from: leftID,
                        to: topNodeID
                    ) + top.gx
                    let fx = lattice.nodes[leftID].backtrace + gx
                    let newIndex = Int32(arena.count)
                    arena.append(
                        HypothesisRecord(
                            node: Int32(leftID),
                            nextIndex: topEntry.arenaIndex,
                            prefix: nextPrefix,
                            fx: fx,
                            gx: gx
                        )
                    )
                    agenda.push(
                        HeapEntry(
                            arenaIndex: newIndex,
                            fx: fx
                        )
                    )
                }

                if 100_000 <= agenda.count() {
                    agenda.shrink(to: 512)
                }
            }
            return nil
        }
    }

    @inline(__always)
    private static func truncatedPrependPtr(
        into prefix: inout InlineRomaji8,
        from romajiBase: UnsafePointer<UInt8>,
        remainingCount: inout Int
    ) {
        let pCount = Int(prefix.count)
        let take = min(remainingCount, prefixBufferSize - pCount)
        if take <= 0 {
            return
        }
        let startIdx = remainingCount - take
        var chunk: UInt64 = 0
        for idx in 0..<take {
            chunk |= (UInt64(romajiBase[startIdx + idx]) << UInt64(idx << 3))
        }
        prefix.packed = (prefix.packed << UInt64(take << 3)) | chunk
        prefix.count = UInt8(pCount + take)
        remainingCount -= take
    }

    @inline(__always)
    private static func canConvertInlineSuffix(_ prefix: InlineRomaji8, suffixLength: Int) -> Bool {
        if suffixLength <= 0 {
            return true
        }
        let shift = UInt64((Int(prefix.count) - suffixLength) << 3)
        let shifted = prefix.packed >> shift
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16) { tempBuf in
            guard let tempBase = tempBuf.baseAddress else {
                return true
            }
            tempBase[0] = UInt8(truncatingIfNeeded: shifted)
            tempBase[1] = UInt8(truncatingIfNeeded: shifted >> 8)
            tempBase[2] = UInt8(truncatingIfNeeded: shifted >> 16)
            tempBase[3] = UInt8(truncatingIfNeeded: shifted >> 24)
            tempBase[4] = UInt8(truncatingIfNeeded: shifted >> 32)
            tempBase[5] = UInt8(truncatingIfNeeded: shifted >> 40)
            tempBase[6] = UInt8(truncatingIfNeeded: shifted >> 48)
            tempBase[7] = UInt8(truncatingIfNeeded: shifted >> 56)
            return RomajiToKana.canConvertUTF8(
                UnsafePointer(tempBase),
                count: suffixLength
            )
        }
    }

    @inline(__always)
    private static func removeLastInline(_ prefix: inout InlineRomaji8, length: Int) {
        let keep = Int(prefix.count) - length
        if keep <= 0 {
            prefix = InlineRomaji8.empty
            return
        }
        let keepMask = (UInt64(1) << UInt64(keep << 3)) - 1
        prefix.packed &= keepMask
        prefix.count = UInt8(keep)
    }

    static func transitionPrefixInterior(
        romaji: InlineRomaji8,
        existingPrefix: InlineRomaji8,
        overflow: [UInt8]
    ) -> InlineRomaji8? {
        let capacity = max(16, Int(romaji.count) + 8)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { tempBuf in
            guard let tempBase = tempBuf.baseAddress else {
                return nil
            }
            let copied = romaji.copyBytes(
                to: tempBase,
                overflow: overflow
            )
            return transitionPrefixInteriorBuffer(
                romajiBase: UnsafePointer(tempBase),
                romajiCount: copied,
                existingPrefix: existingPrefix
            )
        }
    }

    private static func transitionPrefixInteriorBuffer(
        romajiBase: UnsafePointer<UInt8>,
        romajiCount: Int,
        existingPrefix: InlineRomaji8
    ) -> InlineRomaji8? {
        var prefix = existingPrefix
        var remaining = romajiCount
        truncatedPrependPtr(
            into: &prefix,
            from: romajiBase,
            remainingCount: &remaining
        )

        let threshold: Int = if 0 < prefix.count && RomajiToKana.isGeminatable(prefix.firstByte()) {
            RomajiToKana.maxKeyLength + 2
        } else {
            RomajiToKana.maxKeyLength + 1
        }
        while threshold <= Int(prefix.count) {
            let unambiguousLength = longestUnambiguousSuffix(prefix)
            if unambiguousLength == 0 {
                return nil
            }
            if canConvertInlineSuffix(prefix, suffixLength: unambiguousLength) != true {
                return nil
            }
            removeLastInline(&prefix, length: unambiguousLength)
            if 0 < remaining {
                truncatedPrependPtr(
                    into: &prefix,
                    from: romajiBase,
                    remainingCount: &remaining
                )
            }
        }
        if 0 < remaining {
            return nil
        }
        return prefix
    }

    static func transitionPrefixAtStart(
        romaji: InlineRomaji8,
        existingPrefix: InlineRomaji8,
        overflow: [UInt8]
    ) -> InlineRomaji8? {
        let capacity = max(16, Int(romaji.count) + 8)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { tempBuf in
            guard let tempBase = tempBuf.baseAddress else {
                return nil
            }
            let copied = romaji.copyBytes(
                to: tempBase,
                overflow: overflow
            )
            return transitionPrefixAtStartBuffer(
                romajiBase: UnsafePointer(tempBase),
                romajiCount: copied,
                existingPrefix: existingPrefix
            )
        }
    }

    private static func transitionPrefixAtStartBuffer(
        romajiBase: UnsafePointer<UInt8>,
        romajiCount: Int,
        existingPrefix: InlineRomaji8
    ) -> InlineRomaji8? {
        var prefix = existingPrefix
        var remaining = romajiCount
        truncatedPrependPtr(
            into: &prefix,
            from: romajiBase,
            remainingCount: &remaining
        )

        let threshold: Int = if 0 < prefix.count && RomajiToKana.isGeminatable(prefix.firstByte()) {
            RomajiToKana.maxKeyLength + 2
        } else {
            RomajiToKana.maxKeyLength + 1
        }
        while threshold <= Int(prefix.count) {
            let unambiguousLength = longestUnambiguousSuffix(prefix)
            if unambiguousLength == 0 {
                if remaining == 0 {
                    break
                }
                return nil
            }
            if canConvertInlineSuffix(prefix, suffixLength: unambiguousLength) != true {
                return nil
            }
            removeLastInline(&prefix, length: unambiguousLength)
            if 0 < remaining {
                truncatedPrependPtr(
                    into: &prefix,
                    from: romajiBase,
                    remainingCount: &remaining
                )
            }
        }
        if 0 < remaining {
            return nil
        }
        if canConvertInlineSuffix(prefix, suffixLength: Int(prefix.count)) != true {
            return nil
        }
        return InlineRomaji8.empty
    }

    static func longestUnambiguousSuffix(_ prefix: InlineRomaji8) -> Int {
        let total = Int(prefix.count)
        let packed = prefix.packed
        var suffixLength = 1
        while suffixLength < total {
            let cut = total - suffixLength
            let byteAtCut = UInt8(truncatingIfNeeded: packed >> UInt64(cut << 3))
            let byteBeforeCut = UInt8(truncatingIfNeeded: packed >> UInt64((cut - 1) << 3))
            if byteBeforeCut == byteAtCut && RomajiToKana.isGeminatable(byteAtCut) {
                suffixLength += 1
                continue
            }
            let maxCheck = min(cut, RomajiToKana.maxKeyLength - 1)
            var spanLen = 1
            var hasPrefixSpan = false
            while spanLen <= maxCheck {
                let startByte = cut - spanLen
                let spanBitLen = (spanLen + 1) << 3
                let spanMask = (UInt32(1) << UInt32(spanBitLen)) - 1
                let spanPacked = UInt32(truncatingIfNeeded: packed >> UInt64(startByte << 3)) & spanMask
                if RomajiToKana.isKeyPrefixPacked(spanPacked) {
                    hasPrefixSpan = true
                    break
                }
                spanLen += 1
            }
            if hasPrefixSpan != true {
                return suffixLength
            }
            suffixLength += 1
        }
        return 0
    }
}
