// Ported from google/mecari, gloop, and subako-nlp (Apache License 2.0).

/// Reads a little-endian base-128 varint and advances `position`.
@inline(__always)
func readVarint(_ buffer: UnsafeRawBufferPointer, position: inout Int) throws -> UInt64 {
    let count = buffer.count
    guard let base = buffer.baseAddress else {
        throw MecariError.invalidModelFormat("truncated varint")
    }
    var shift: UInt64 = 0
    var result: UInt64 = 0
    while position < count {
        let byte = base.load(fromByteOffset: position, as: UInt8.self)
        position += 1
        result |= (UInt64(byte & 0x7F) << shift)
        if byte < 0x80 {
            return result
        }
        shift += 7
        if 64 <= shift {
            throw MecariError.invalidModelFormat("varint overflow")
        }
    }
    throw MecariError.invalidModelFormat("truncated varint")
}

/// Advances `position` past one little-endian base-128 varint without materializing its value.
@inline(__always)
func skipVarint(_ buffer: UnsafeRawBufferPointer, position: inout Int) throws {
    let count = buffer.count
    guard let base = buffer.baseAddress else {
        throw MecariError.invalidModelFormat("truncated varint")
    }
    var consumed = 0
    while position < count {
        let byte = base.load(fromByteOffset: position, as: UInt8.self)
        position += 1
        consumed += 1
        if byte < 0x80 {
            return
        }
        if 10 <= consumed {
            throw MecariError.invalidModelFormat("varint overflow")
        }
    }
    throw MecariError.invalidModelFormat("truncated varint")
}

@inline(never)
private func readBitsTail(
    _ base: UnsafeRawPointer,
    byteCount: Int,
    firstByte: Int,
    bitInByte: Int,
    width: Int
) -> UInt64 {
    var window: UInt64 = 0
    let endByte = min(byteCount, firstByte + 8)
    if firstByte < endByte {
        for byteIndex in firstByte..<endByte {
            let rawByte = base.load(fromByteOffset: byteIndex, as: UInt8.self)
            let shift = UInt64((byteIndex - firstByte) << 3)
            window |= (UInt64(rawByte) << shift)
        }
    }
    let shifted = window >> UInt64(bitInByte)
    if width == 64 {
        return shifted
    }
    let mask = (UInt64(1) << UInt64(width)) - 1
    return shifted & mask
}

@inline(__always)
func uncheckedReadBits(
    _ base: UnsafeRawPointer,
    byteCount: Int,
    bitOffset: Int,
    width: Int
) -> UInt64 {
    if width == 0 {
        return 0
    }
    let firstByte = bitOffset >> 3
    let bitInByte = bitOffset & 7
    if (firstByte + 8) <= byteCount {
        var shifted = uncheckedLoadUInt64LE(base, at: firstByte) >> UInt64(bitInByte)
        if 64 < (bitInByte + width) && (firstByte + 8) < byteCount {
            let spillByte = base.load(fromByteOffset: firstByte + 8, as: UInt8.self)
            shifted |= (UInt64(spillByte) << UInt64(64 - bitInByte))
        }
        if width == 64 {
            return shifted
        }
        let mask = (UInt64(1) << UInt64(width)) - 1
        return shifted & mask
    }
    return readBitsTail(
        base,
        byteCount: byteCount,
        firstByte: firstByte,
        bitInByte: bitInByte,
        width: width
    )
}

/// Reads `width` bits (`0 <= width <= 64`) starting at `bitOffset`, least-significant bit first.
@inline(__always)
func readBits(_ buffer: UnsafeRawBufferPointer, bitOffset: Int, width: Int) -> UInt64 {
    if width == 0 {
        return 0
    }
    let count = buffer.count
    guard 0 < count, let base = buffer.baseAddress else {
        return 0
    }
    return uncheckedReadBits(
        base,
        byteCount: count,
        bitOffset: bitOffset,
        width: width
    )
}

/// Compact rank/select index over an immutable bit stream using 512-bit cumulative block ranks and 256-step word samples.
struct EliasFanoHighBits: @unchecked Sendable {
    private let unitsBase: UnsafeRawPointer?
    private let unitsByteCount: Int
    let size: Int
    private let wordCount: Int
    private let blockCount: Int
    private let blockRanks: [UInt32]
    private let select1Words: [UInt32]
    private let select0Words: [UInt32]

    init(units: UnsafeRawBufferPointer, size: Int, onesCount: Int) {
        self.unitsBase = units.baseAddress
        self.unitsByteCount = units.count
        self.size = size
        if size <= 0 {
            self.wordCount = 0
            self.blockCount = 0
            self.blockRanks = []
            self.select1Words = []
            self.select0Words = []
            return
        }

        let words = (size + 63) >> 6
        let blocks = (words + 7) >> 3
        self.wordCount = words
        self.blockCount = blocks

        var builtBlockRanks = [UInt32](repeating: 0, count: blocks + 1)
        var builtSelect1Words: [UInt32] = []
        builtSelect1Words.reserveCapacity((max(0, onesCount) >> 8) + 2)
        var builtSelect0Words: [UInt32] = []
        builtSelect0Words.reserveCapacity((max(0, size - onesCount) >> 8) + 2)

        if let base = units.baseAddress {
            let byteCount = units.count
            var runningOnes = 0
            var runningZeros = 0
            var nextOneTarget = 0
            var nextZeroTarget = 0

            for wordIndex in 0..<words {
                if (wordIndex & 7) == 0 {
                    builtBlockRanks[wordIndex >> 3] = UInt32(runningOnes)
                }
                var wordValue = Self.loadWord(base, byteCount: byteCount, at: wordIndex)
                let remainingBits = size - (wordIndex << 6)
                let validBits = if remainingBits < 64 { remainingBits } else { 64 }
                if validBits < 64 {
                    let mask = (UInt64(1) << UInt64(validBits)) - 1
                    wordValue &= mask
                }
                let wordOnes = wordValue.nonzeroBitCount
                if nextOneTarget < (runningOnes + wordOnes) {
                    builtSelect1Words.append(UInt32(wordIndex))
                    nextOneTarget += 256
                }
                let wordZeros = validBits - wordOnes
                if nextZeroTarget < (runningZeros + wordZeros) {
                    builtSelect0Words.append(UInt32(wordIndex))
                    nextZeroTarget += 256
                }
                runningOnes += wordOnes
                runningZeros += wordZeros
            }
            builtBlockRanks[blocks] = UInt32(runningOnes)
        }

        let sentinelWord = UInt32(words - 1)
        builtSelect1Words.append(sentinelWord)
        builtSelect0Words.append(sentinelWord)

        self.blockRanks = builtBlockRanks
        self.select1Words = builtSelect1Words
        self.select0Words = builtSelect0Words
    }

    @inline(never)
    private static func loadWordTail(
        _ base: UnsafeRawPointer,
        byteCount: Int,
        byteOffset: Int
    ) -> UInt64 {
        var wordValue: UInt64 = 0
        let endOffset = min(byteCount, byteOffset + 8)
        if byteOffset < endOffset {
            for index in byteOffset..<endOffset {
                let rawByte = base.load(fromByteOffset: index, as: UInt8.self)
                let shift = UInt64((index - byteOffset) << 3)
                wordValue |= (UInt64(rawByte) << shift)
            }
        }
        return wordValue
    }

    @inline(__always)
    static func loadWord(_ base: UnsafeRawPointer, byteCount: Int, at wordIndex: Int) -> UInt64 {
        let byteOffset = wordIndex << 3
        if (byteOffset + 8) <= byteCount {
            return uncheckedLoadUInt64LE(base, at: byteOffset)
        }
        return loadWordTail(
            base,
            byteCount: byteCount,
            byteOffset: byteOffset
        )
    }

    /// Loop-free 64-bit popcount bisection returning the 0-indexed bit offset of the `rank`-th 1-bit in `wordValue`.
    @inline(__always)
    static func selectBitInWord(_ wordValue: UInt64, rank: Int) -> Int {
        var shifted = wordValue
        var remaining = rank
        var bitIndex = 0

        let low32Count = UInt32(truncatingIfNeeded: shifted).nonzeroBitCount
        if low32Count <= remaining {
            remaining -= low32Count
            shifted >>= 32
            bitIndex += 32
        }

        let low16Count = UInt16(truncatingIfNeeded: shifted).nonzeroBitCount
        if low16Count <= remaining {
            remaining -= low16Count
            shifted >>= 16
            bitIndex += 16
        }

        let low8Count = UInt8(truncatingIfNeeded: shifted).nonzeroBitCount
        if low8Count <= remaining {
            remaining -= low8Count
            shifted >>= 8
            bitIndex += 8
        }

        let low4Count = (shifted & 0x0F).nonzeroBitCount
        if low4Count <= remaining {
            remaining -= low4Count
            shifted >>= 4
            bitIndex += 4
        }

        let low2Count = (shifted & 0x03).nonzeroBitCount
        if low2Count <= remaining {
            remaining -= low2Count
            shifted >>= 2
            bitIndex += 2
        }

        let low1Count = Int(shifted & 0x01)
        if low1Count <= remaining {
            bitIndex += 1
        }

        return bitIndex
    }

    @inline(__always)
    func bit(at index: Int) -> Bool {
        guard let base = unitsBase else {
            return false
        }
        let byteValue = base.load(fromByteOffset: index >> 3, as: UInt8.self)
        return ((byteValue >> UInt8(index & 7)) & 1) == 1
    }

    @inline(__always)
    func rank1(_ index: Int) -> Int {
        if index <= 0 || size == 0 {
            return 0
        }
        if size <= index {
            return Int(blockRanks[blockCount])
        }
        guard let base = unitsBase else {
            return 0
        }
        let targetWord = index >> 6
        let blockIndex = targetWord >> 3
        var total = Int(blockRanks[blockIndex])
        let blockStartWord = blockIndex << 3
        if blockStartWord < targetWord {
            for wordIndex in blockStartWord..<targetWord {
                total += Self.loadWord(base, byteCount: unitsByteCount, at: wordIndex).nonzeroBitCount
            }
        }
        let bitInWord = index & 63
        if 0 < bitInWord {
            let mask = (UInt64(1) << UInt64(bitInWord)) - 1
            let maskedWord = Self.loadWord(base, byteCount: unitsByteCount, at: targetWord) & mask
            total += maskedWord.nonzeroBitCount
        }
        return total
    }

    @inline(__always)
    func select1(_ rank: Int) -> Int {
        guard let base = unitsBase else {
            return 0
        }
        let sampleIndex = rank >> 8
        var lowBlock = Int(select1Words[sampleIndex]) >> 3
        let maxBlock = Int(select1Words[sampleIndex + 1]) >> 3
        if lowBlock < maxBlock {
            var highBlock = maxBlock + 1
            while (lowBlock + 1) < highBlock {
                let mid = (lowBlock + highBlock) >> 1
                if Int(blockRanks[mid]) <= rank {
                    lowBlock = mid
                } else {
                    highBlock = mid
                }
            }
        }

        var wordIndex = lowBlock << 3
        var runningOnes = Int(blockRanks[lowBlock])
        while true {
            let wordValue = Self.loadWord(base, byteCount: unitsByteCount, at: wordIndex)
            let wordOnes = wordValue.nonzeroBitCount
            if rank < (runningOnes + wordOnes) {
                return (wordIndex << 6) + Self.selectBitInWord(wordValue, rank: rank - runningOnes)
            }
            runningOnes += wordOnes
            wordIndex += 1
        }
    }

    @inline(__always)
    func select0(_ rank: Int) -> Int {
        guard let base = unitsBase else {
            return 0
        }
        let sampleIndex = rank >> 8
        var lowBlock = Int(select0Words[sampleIndex]) >> 3
        let maxBlock = Int(select0Words[sampleIndex + 1]) >> 3
        if lowBlock < maxBlock {
            var highBlock = maxBlock + 1
            while (lowBlock + 1) < highBlock {
                let mid = (lowBlock + highBlock) >> 1
                let zerosBeforeMid = (mid << 9) - Int(blockRanks[mid])
                if zerosBeforeMid <= rank {
                    lowBlock = mid
                } else {
                    highBlock = mid
                }
            }
        }

        var wordIndex = lowBlock << 3
        var runningZeros = (lowBlock << 9) - Int(blockRanks[lowBlock])
        while true {
            let invertedWord = ~Self.loadWord(base, byteCount: unitsByteCount, at: wordIndex)
            let wordZeros = invertedWord.nonzeroBitCount
            if rank < (runningZeros + wordZeros) {
                return (wordIndex << 6) + Self.selectBitInWord(invertedWord, rank: rank - runningZeros)
            }
            runningZeros += wordZeros
            wordIndex += 1
        }
    }
}

/// Zero-copy Elias-Fano monotone integer sequence decoder (gloop layout v2+).
/// Keeps high and low bit streams in place inside the mapped model buffer and uses `select0` for O(1) bucketed lookup.
struct EliasFanoDecoder: @unchecked Sendable {
    let count: Int
    let maxValue: UInt64
    let lowBitWidth: Int
    private let lowMask: UInt64
    private let highBitSize: Int
    private let highBits: EliasFanoHighBits
    private let highBase: UnsafeRawPointer?
    private let highByteCount: Int
    private let lowBytes: UnsafeRawBufferPointer
    private let lowBase: UnsafeRawPointer?
    private let lowByteCount: Int

    init(bytes: UnsafeRawBufferPointer) throws {
        var position = 0
        try skipVarint(bytes, position: &position)
        try skipVarint(bytes, position: &position)
        let elementCount = Int(try readVarint(bytes, position: &position))
        let maximum = try readVarint(bytes, position: &position)
        let width = Int(try readVarint(bytes, position: &position))
        guard 0 <= elementCount && 0 <= width && width <= 64 else {
            throw MecariError.invalidModelFormat("elias-fano header")
        }

        let zeroBits = if elementCount == 0 || width == 64 { 0 } else { Int(maximum >> UInt64(width)) }
        let totalHighBits = if elementCount == 0 { 0 } else { elementCount + zeroBits + 1 }
        let computedHighBytes = (totalHighBits + 7) / 8
        guard (position + computedHighBytes) <= bytes.count else {
            throw MecariError.invalidModelFormat("elias-fano high bits")
        }
        let highSlice = UnsafeRawBufferPointer(rebasing: bytes[position..<(position + computedHighBytes)])
        let lowStart = position + computedHighBytes
        let requiredLowBytes = ((elementCount * width) + 7) / 8
        guard (lowStart + requiredLowBytes) <= bytes.count else {
            throw MecariError.invalidModelFormat("elias-fano low bits")
        }
        let lowSlice = UnsafeRawBufferPointer(rebasing: bytes[lowStart..<(lowStart + requiredLowBytes)])

        self.count = elementCount
        self.maxValue = maximum
        self.lowBitWidth = width
        self.lowMask = if width == 0 {
            0
        } else {
            if width == 64 { UInt64.max } else { (UInt64(1) << UInt64(width)) - 1 }
        }
        self.highBitSize = totalHighBits
        self.highBits = EliasFanoHighBits(
            units: highSlice,
            size: totalHighBits,
            onesCount: elementCount
        )
        self.highBase = highSlice.baseAddress
        self.highByteCount = computedHighBytes
        self.lowBytes = lowSlice
        self.lowBase = lowSlice.baseAddress
        self.lowByteCount = requiredLowBytes
    }

    @inline(__always)
    func value(at index: Int) -> UInt64 {
        let oneBitPosition = highBits.select1(index)
        let highPart: UInt64 = if lowBitWidth == 64 {
            0
        } else {
            UInt64(oneBitPosition - index) << UInt64(lowBitWidth)
        }
        let lowPart: UInt64 = if lowBitWidth == 0 {
            0
        } else {
            if let lBase = lowBase {
                uncheckedReadBits(
                    lBase,
                    byteCount: lowByteCount,
                    bitOffset: index * lowBitWidth,
                    width: lowBitWidth
                )
            } else {
                0
            }
        }
        return highPart | lowPart
    }

    @inline(never)
    private static func loadHighTail(
        _ base: UnsafeRawPointer,
        byteCount: Int,
        byteOffset: Int
    ) -> UInt64 {
        var rawWindow: UInt64 = 0
        for index in byteOffset..<byteCount {
            let rawByte = base.load(fromByteOffset: index, as: UInt8.self)
            let shift = UInt64((index - byteOffset) << 3)
            rawWindow |= (UInt64(rawByte) << shift)
        }
        return rawWindow
    }

    /// Finds `target` in the sorted 64-bit key sequence using `select0` to jump directly to its high-bit bucket.
    @inline(__always)
    func findUInt64(_ target: UInt64) -> Int? {
        if count == 0 || maxValue < target {
            return nil
        }
        guard let hBase = highBase else {
            return nil
        }
        let targetHigh = if lowBitWidth == 64 { 0 } else { Int(target >> UInt64(lowBitWidth)) }
        let targetLow = target & lowMask

        var bitPosition = 0
        var elementIndex = 0
        if 0 < targetHigh {
            let previousZeroPosition = highBits.select0(targetHigh - 1)
            bitPosition = previousZeroPosition + 1
            elementIndex = previousZeroPosition - (targetHigh - 1)
        }

        while elementIndex < count && bitPosition < highBitSize {
            let byteOffset = bitPosition >> 3
            let bitInByte = bitPosition & 7
            let (rawWindow, maxBitsInWindow): (UInt64, Int) = if (byteOffset + 8) <= highByteCount {
                (uncheckedLoadUInt64LE(hBase, at: byteOffset), 64 - bitInByte)
            } else {
                (
                    Self.loadHighTail(hBase, byteCount: highByteCount, byteOffset: byteOffset),
                    ((highByteCount - byteOffset) << 3) - bitInByte
                )
            }

            let shiftedWindow = rawWindow >> UInt64(bitInByte)
            let onesRun = (~shiftedWindow).trailingZeroBitCount
            let available = min(count - elementIndex, highBitSize - bitPosition)
            let chunkCount = min(onesRun, available)
            if chunkCount <= 0 {
                return nil
            }

            if lowBitWidth == 8 {
                guard let lBase = lowBase else {
                    return nil
                }
                let targetByte = UInt8(truncatingIfNeeded: targetLow)
                var currentIndex = elementIndex
                var remainingInBucket = chunkCount
                while 16 <= remainingInBucket {
                    let vec = lBase.loadUnaligned(
                        fromByteOffset: currentIndex,
                        as: SIMD16<UInt8>.self
                    )
                    if vec[15] < targetByte {
                        currentIndex += 16
                        remainingInBucket -= 16
                        continue
                    }
                    let diff = vec ^ SIMD16<UInt8>(repeating: targetByte)
                    if diff.min() != 0 {
                        return nil
                    }
                    for lane in 0..<16 {
                        if diff[lane] == 0 {
                            return currentIndex + lane
                        }
                    }
                    return nil
                }
                let chunkEnd = currentIndex + remainingInBucket
                while currentIndex < chunkEnd {
                    let candidateByte = lBase.load(fromByteOffset: currentIndex, as: UInt8.self)
                    if candidateByte == targetByte {
                        return currentIndex
                    }
                    if targetByte < candidateByte {
                        return nil
                    }
                    currentIndex += 1
                }
            } else {
                if lowBitWidth == 0 {
                    return elementIndex
                }
                guard let lBase = lowBase else {
                    return nil
                }
                let chunkEnd = elementIndex + chunkCount
                var currentIndex = elementIndex
                if lowBitWidth <= 57 {
                    while currentIndex < chunkEnd {
                        let lowBitOffset = currentIndex * lowBitWidth
                        let firstByte = lowBitOffset >> 3
                        let lowBitInByte = lowBitOffset & 7
                        let candidateLow = if (firstByte + 8) <= lowByteCount {
                            (uncheckedLoadUInt64LE(lBase, at: firstByte) >> UInt64(lowBitInByte)) & lowMask
                        } else {
                            uncheckedReadBits(
                                lBase,
                                byteCount: lowByteCount,
                                bitOffset: lowBitOffset,
                                width: lowBitWidth
                            )
                        }
                        if candidateLow == targetLow {
                            return currentIndex
                        }
                        if targetLow < candidateLow {
                            return nil
                        }
                        currentIndex += 1
                    }
                } else {
                    while currentIndex < chunkEnd {
                        let candidateLow = uncheckedReadBits(
                            lBase,
                            byteCount: lowByteCount,
                            bitOffset: currentIndex * lowBitWidth,
                            width: lowBitWidth
                        )
                        if candidateLow == targetLow {
                            return currentIndex
                        }
                        if targetLow < candidateLow {
                            return nil
                        }
                        currentIndex += 1
                    }
                }
            }

            if onesRun < maxBitsInWindow {
                return nil
            }
            elementIndex += chunkCount
            bitPosition += chunkCount
        }
        return nil
    }

    /// Finds `target` in the sorted 32-bit key sequence using `select0` to jump directly to its high-bit bucket.
    @inline(__always)
    func findUInt32(_ target: UInt32) -> Int? {
        findUInt64(UInt64(target))
    }

    /// Materializes a small Elias-Fano sequence (such as vocabulary romaji offsets) into an array.
    static func decodeAll(_ bytes: UnsafeRawBufferPointer) throws -> [UInt64] {
        var position = 0
        try skipVarint(bytes, position: &position)
        try skipVarint(bytes, position: &position)
        let elementCount = Int(try readVarint(bytes, position: &position))
        let maximum = try readVarint(bytes, position: &position)
        let width = Int(try readVarint(bytes, position: &position))
        guard 0 <= elementCount && 0 <= width && width <= 64 else {
            throw MecariError.invalidModelFormat("elias-fano header")
        }
        if elementCount == 0 {
            return []
        }
        let zeroBits = if width == 64 { 0 } else { Int(maximum >> UInt64(width)) }
        let highByteCount = (elementCount + zeroBits + 1 + 7) / 8
        let lowStart = position + highByteCount
        let requiredLowBytes = ((elementCount * width) + 7) / 8
        guard (lowStart + requiredLowBytes) <= bytes.count else {
            throw MecariError.invalidModelFormat("elias-fano truncated")
        }
        let highSlice = UnsafeRawBufferPointer(rebasing: bytes[position..<(position + highByteCount)])
        let lowSlice = UnsafeRawBufferPointer(rebasing: bytes[lowStart..<(lowStart + requiredLowBytes)])

        var output: [UInt64] = []
        output.reserveCapacity(elementCount)
        var elementIndex = 0
        for byteIndex in 0..<highSlice.count {
            var currentByte = highSlice[byteIndex]
            while currentByte != 0 && elementIndex < elementCount {
                let lowestBit = currentByte.trailingZeroBitCount
                currentByte &= (currentByte &- 1)
                let highPart = UInt64((byteIndex * 8) + lowestBit - elementIndex)
                let lowPart = readBits(
                    lowSlice,
                    bitOffset: elementIndex * width,
                    width: width
                )
                output.append((highPart << UInt64(width)) | lowPart)
                elementIndex += 1
            }
            if elementCount <= elementIndex {
                break
            }
        }
        return output
    }
}

/// gloop `ShrunkArray` of complexity 1 (fixed-width bit-packed integer array).
struct ShrunkArray: @unchecked Sendable {
    let data: UnsafeRawBufferPointer
    let bitWidth: Int
    let baseBitOffset: Int
    private let dataBase: UnsafeRawPointer?
    private let dataByteCount: Int
    private let valueMask: UInt64

    init(table: FlatTable) throws {
        guard let keyPosition = table.structPosition(0),
              (keyPosition + 16) <= table.buffer.count,
              let payload = table.bytes(1) else {
            throw MecariError.invalidModelFormat("shrunk array fields")
        }
        let keyLow = readUInt64LE(table.buffer, at: keyPosition + 0)
        let keyHigh = readUInt64LE(table.buffer, at: keyPosition + 8)
        guard keyHigh == 0 else {
            throw MecariError.invalidModelFormat("shrunk array complexity above 1")
        }
        let width = Int(keyLow & 0x7F)
        self.data = payload
        self.bitWidth = width
        self.baseBitOffset = Int(keyLow >> 13)
        self.dataBase = payload.baseAddress
        self.dataByteCount = payload.count
        self.valueMask = if width == 0 {
            0
        } else {
            if 64 <= width { UInt64.max } else { (UInt64(1) << UInt64(width)) - 1 }
        }
    }

    @inline(__always)
    func value(at index: Int) -> Int {
        if bitWidth == 0 {
            return 0
        }
        guard let base = dataBase else {
            return 0
        }
        let bitOffset = baseBitOffset + (index * bitWidth)
        let firstByte = bitOffset >> 3
        let bitInByte = bitOffset & 7
        if (firstByte + 8) <= dataByteCount && (bitInByte + bitWidth) <= 64 {
            let window = uncheckedLoadUInt64LE(base, at: firstByte)
            return Int((window >> UInt64(bitInByte)) & valueMask)
        }
        return Int(
            uncheckedReadBits(
                base,
                byteCount: dataByteCount,
                bitOffset: bitOffset,
                width: bitWidth
            )
        )
    }
}

/// Zero-copy view over `subako_nlp::FeatureLookupCache` (2-way set-associative Fibonacci-hashed lookup table).
struct FeatureLookupCacheView: @unchecked Sendable {
    static let maxBuckets = 1 << 26
    static let defaultHashMultiplier: UInt32 = 2_654_435_761
    static let invalidFeatureID: UInt32 = UInt32.max

    enum LookupResult: Equatable {
        case hitFound(Int)
        case hitMissing
        case miss
    }

    let entriesBytes: UnsafeRawBufferPointer
    private let entriesBase: UnsafeRawPointer
    let entryCount: Int
    let hashMultiplier: UInt32
    let hashShift: UInt32

    init(table: FlatTable) throws {
        guard let vectorInfo = table.vector(0) else {
            throw MecariError.invalidModelFormat("feature lookup cache entries missing")
        }
        let totalEntries = vectorInfo.count
        guard 2 <= totalEntries && (totalEntries & 1) == 0 else {
            throw MecariError.invalidModelFormat("feature lookup cache entry count must be even and non-empty")
        }
        let bucketCount = totalEntries / 2
        guard (bucketCount & (bucketCount - 1)) == 0 && bucketCount <= Self.maxBuckets else {
            throw MecariError.invalidModelFormat("feature lookup cache bucket count must be power of two")
        }
        let byteLength = totalEntries * 8
        guard (vectorInfo.start + byteLength) <= table.buffer.count else {
            throw MecariError.invalidModelFormat("feature lookup cache entries out of bounds")
        }
        let multiplier = table.uint32OrDefault(
            1,
            defaultValue: Self.defaultHashMultiplier
        )
        guard multiplier != 0 else {
            throw MecariError.invalidModelFormat("feature lookup cache hash multiplier must be non-zero")
        }

        let slice = UnsafeRawBufferPointer(
            rebasing: table.buffer[vectorInfo.start..<(vectorInfo.start + byteLength)]
        )
        guard let base = slice.baseAddress else {
            throw MecariError.invalidModelFormat("feature lookup cache entries base missing")
        }

        self.entriesBytes = slice
        self.entriesBase = base
        self.entryCount = totalEntries
        self.hashMultiplier = multiplier
        self.hashShift = UInt32(32 - bucketCount.trailingZeroBitCount)
    }

    @inline(__always)
    func lookup(_ fingerprint: UInt32) -> LookupResult {
        // Empty slots use fingerprint == 0 as sentinel, so fingerprint 0 must always bypass the cache.
        if fingerprint == 0 {
            return .miss
        }
        let hashed = fingerprint &* hashMultiplier
        let bucketIndex = Int(UInt64(hashed) >> UInt64(hashShift))
        let bucketByteOffset = bucketIndex << 4
        let bucket = entriesBase.loadUnaligned(
            fromByteOffset: bucketByteOffset,
            as: SIMD4<UInt32>.self
        )

        let fp0 = UInt32(littleEndian: bucket[0])
        if fp0 == fingerprint {
            let id0 = UInt32(littleEndian: bucket[1])
            if id0 == Self.invalidFeatureID {
                return .hitMissing
            }
            return .hitFound(Int(id0))
        }

        let fp1 = UInt32(littleEndian: bucket[2])
        if fp1 == fingerprint {
            let id1 = UInt32(littleEndian: bucket[3])
            if id1 == Self.invalidFeatureID {
                return .hitMissing
            }
            return .hitFound(Int(id1))
        }

        return .miss
    }
}

/// `subako_nlp::FeatureIndexer` backed by 8-bit codebook weights, an optional 2-way lookup cache, and Elias-Fano keys.
struct FeatureIndexer: @unchecked Sendable {
    let keys: EliasFanoDecoder
    private let codebookBase: UnsafeRawPointer
    private let indicesBase: UnsafePointer<UInt8>
    let lookupCache: FeatureLookupCacheView?

    init(table: FlatTable) throws {
        guard let keyBytes = table.bytes(0) else {
            throw MecariError.invalidModelFormat("feature indexer keys missing")
        }
        let weightsUnionType = table.uint8(1)
        let hashFunctionType = table.uint8(3)
        guard weightsUnionType == 2 && hashFunctionType == 0 else {
            throw MecariError.invalidModelFormat("feature indexer requires Fixed8 weights with FarmHash32")
        }
        guard let weightsTable = table.table(2),
              let codebookVec = weightsTable.vector(0),
              let indicesVec = weightsTable.vector(1),
              let rawBufferBase = weightsTable.buffer.baseAddress else {
            throw MecariError.invalidModelFormat("feature indexer quantized weights missing")
        }
        let codebookByteLength = codebookVec.count * 4
        guard 0 <= codebookVec.start &&
              (codebookVec.start + codebookByteLength) <= weightsTable.buffer.count &&
              0 <= indicesVec.start &&
              0 <= indicesVec.count &&
              (indicesVec.start + indicesVec.count) <= weightsTable.buffer.count else {
            throw MecariError.invalidModelFormat("feature indexer quantized weights out of bounds")
        }

        let decodedKeys = try EliasFanoDecoder(bytes: keyBytes)
        guard decodedKeys.count == indicesVec.count && codebookVec.count == 256 else {
            throw MecariError.invalidModelFormat("feature indexer size mismatch")
        }

        let loadedCache: FeatureLookupCacheView? = if let cacheTable = table.table(4) {
            try FeatureLookupCacheView(table: cacheTable)
        } else {
            nil
        }

        self.keys = decodedKeys
        self.codebookBase = rawBufferBase.advanced(by: codebookVec.start)
        self.indicesBase = rawBufferBase.advanced(by: indicesVec.start).assumingMemoryBound(to: UInt8.self)
        self.lookupCache = loadedCache
    }

    @inline(__always)
    func keyCount() -> Int {
        keys.count
    }

    @inline(__always)
    func index(of fingerprint: UInt32) -> Int? {
        if let cache = lookupCache {
            switch cache.lookup(fingerprint) {
            case .hitFound(let cachedIndex):
                return cachedIndex
            case .hitMissing:
                return nil
            case .miss:
                return keys.findUInt32(fingerprint)
            }
        }
        return keys.findUInt32(fingerprint)
    }

    @inline(__always)
    func weight(at index: Int) -> Float {
        Float(
            bitPattern: uncheckedLoadUInt32LE(
                codebookBase,
                at: Int(indicesBase[index]) << 2
            )
        )
    }
}
