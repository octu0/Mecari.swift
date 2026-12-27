// Ported from google/mecari, gloop, and subako-nlp (Apache License 2.0).

/// Reads a little-endian base-128 varint and advances `position`.
@inline(__always)
func readVarint(_ buffer: UnsafeRawBufferPointer, position: inout Int) throws -> UInt64 {
    var shift: UInt64 = 0
    var result: UInt64 = 0
    while position < buffer.count {
        let byte = buffer[position]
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
    var consumed = 0
    while position < buffer.count {
        let byte = buffer[position]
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

/// Reads `width` bits (`0 <= width <= 64`) starting at `bitOffset`, least-significant bit first.
@inline(__always)
func readBits(_ buffer: UnsafeRawBufferPointer, bitOffset: Int, width: Int) -> UInt64 {
    if width == 0 {
        return 0
    }
    var window: UInt64 = 0
    let firstByte = bitOffset >> 3
    let endByte = min(buffer.count, firstByte + 8)
    for byteIndex in firstByte..<endByte {
        let shift = UInt64(8 * (byteIndex - firstByte))
        window |= (UInt64(buffer[byteIndex]) << shift)
    }
    let bitInByteInt = bitOffset & 7
    var shifted = window >> UInt64(bitInByteInt)
    if 64 < (bitInByteInt + width) && (firstByte + 8) < buffer.count {
        let spillShift = UInt64(64 - bitInByteInt)
        shifted |= (UInt64(buffer[firstByte + 8]) << spillShift)
    }
    if width == 64 {
        return shifted
    }
    let mask = (UInt64(1) << UInt64(width)) - 1
    return shifted & mask
}

/// Zero-copy Elias-Fano monotone integer sequence decoder (gloop layout v2+).
/// Keeps high and low bit streams in place inside the mapped model buffer and uses `select0` for O(1) bucketed lookup.
struct EliasFanoDecoder: @unchecked Sendable {
    let count: Int
    let maxValue: UInt64
    let lowBitWidth: Int
    private let lowMask: UInt64
    private let highBitSize: Int
    private let highBits: MarisaBitVector
    private let lowBytes: UnsafeRawBufferPointer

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
        let highByteCount = (totalHighBits + 7) / 8
        guard (position + highByteCount) <= bytes.count else {
            throw MecariError.invalidModelFormat("elias-fano high bits")
        }
        let highSlice = UnsafeRawBufferPointer(rebasing: bytes[position..<(position + highByteCount)])
        let lowStart = position + highByteCount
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
        self.highBits = MarisaBitVector(
            units: highSlice,
            size: totalHighBits,
            onesCount: elementCount
        )
        self.lowBytes = lowSlice
    }

    @inline(__always)
    func value(at index: Int) -> UInt64 {
        let oneBitPosition = highBits.select1(index)
        let highPart: UInt64 = if lowBitWidth == 64 {
            0
        } else {
            UInt64(oneBitPosition - index) << UInt64(lowBitWidth)
        }
        let lowPart = readBits(
            lowBytes,
            bitOffset: index * lowBitWidth,
            width: lowBitWidth
        )
        return highPart | lowPart
    }

    /// Finds `target` in the sorted 64-bit key sequence using `select0` to jump directly to its high-bit bucket.
    @inline(__always)
    func findUInt64(_ target: UInt64) -> Int? {
        if count == 0 || maxValue < target {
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

        while elementIndex < count && bitPosition < highBitSize && highBits.bit(at: bitPosition) {
            let candidateLow = readBits(
                lowBytes,
                bitOffset: elementIndex * lowBitWidth,
                width: lowBitWidth
            )
            if candidateLow == targetLow {
                return elementIndex
            }
            if targetLow < candidateLow {
                return nil
            }
            elementIndex += 1
            bitPosition += 1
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
        self.data = payload
        self.bitWidth = Int(keyLow & 0x7F)
        self.baseBitOffset = Int(keyLow >> 13)
    }

    @inline(__always)
    func value(at index: Int) -> Int {
        Int(
            readBits(
                data,
                bitOffset: baseBitOffset + (index * bitWidth),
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

        self.entriesBytes = UnsafeRawBufferPointer(
            rebasing: table.buffer[vectorInfo.start..<(vectorInfo.start + byteLength)]
        )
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
        let bucketByteOffset = bucketIndex * 16

        let fp0 = readUInt32LE(entriesBytes, at: bucketByteOffset + 0)
        if fp0 == fingerprint {
            let id0 = readUInt32LE(entriesBytes, at: bucketByteOffset + 4)
            if id0 == Self.invalidFeatureID {
                return .hitMissing
            }
            return .hitFound(Int(id0))
        }

        let fp1 = readUInt32LE(entriesBytes, at: bucketByteOffset + 8)
        if fp1 == fingerprint {
            let id1 = readUInt32LE(entriesBytes, at: bucketByteOffset + 12)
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
    let codebook: [Float]
    let weightIndices: UnsafeRawBufferPointer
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
              let indicesBytes = weightsTable.bytes(1) else {
            throw MecariError.invalidModelFormat("feature indexer quantized weights missing")
        }
        let decodedKeys = try EliasFanoDecoder(bytes: keyBytes)
        let loadedCodebook = weightsTable.floats(0)
        guard decodedKeys.count == indicesBytes.count && loadedCodebook.count == 256 else {
            throw MecariError.invalidModelFormat("feature indexer size mismatch")
        }

        let loadedCache: FeatureLookupCacheView? = if let cacheTable = table.table(4) {
            try FeatureLookupCacheView(table: cacheTable)
        } else {
            nil
        }

        self.keys = decodedKeys
        self.codebook = loadedCodebook
        self.weightIndices = indicesBytes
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
        codebook[Int(weightIndices[index])]
    }
}
