import Testing
@testable import Mecari

@Suite
struct SuccinctTests {
    @Test(arguments: [0, 1, 4, 11])
    func eliasFanoDecoderMatchesMaterializedSequence(lowWidth: Int) throws {
        let values: [UInt64] = [0, 3, 4, 4, 19, 64, 65, 511, 1024, 99_999]
        let encoded = TestBinaryBuilders.encodeEliasFano(
            values,
            lowBitWidth: lowWidth
        )

        try encoded.withUnsafeBytes { raw in
            let allDecoded = try EliasFanoDecoder.decodeAll(raw)
            #expect(allDecoded == values)

            let decoder = try EliasFanoDecoder(bytes: raw)
            #expect(decoder.count == values.count)
            for (index, expected) in values.enumerated() {
                #expect(decoder.value(at: index) == expected)
            }

            // Unique sorted set check for findUInt32.
            let uniqueKeys: [UInt64] = [0, 1, 7, 8, 63, 64, 65, 700, 4096, 123_456]
            let uniqueEncoded = TestBinaryBuilders.encodeEliasFano(
                uniqueKeys,
                lowBitWidth: lowWidth
            )
            try uniqueEncoded.withUnsafeBytes { uniqueRaw in
                let keyDecoder = try EliasFanoDecoder(bytes: uniqueRaw)
                for (expectedIndex, key) in uniqueKeys.enumerated() {
                    #expect(keyDecoder.findUInt32(UInt32(key)) == expectedIndex)
                }
                for missing: UInt32 in [2, 6, 9, 62, 66, 4095, 123_455, 123_457, 999_999] {
                    #expect(keyDecoder.findUInt32(missing) == nil)
                }
            }
        }
    }

    @Test
    func shrunkArrayExtractsPackedBitFieldsWithBaseOffset() throws {
        let bitWidth = 5
        let baseBitOffset = 3
        let values = [0, 7, 19, 31, 12, 4, 28]
        var packed = [UInt8](repeating: 0, count: 16)
        for (index, value) in values.enumerated() {
            TestBinaryBuilders.writeBits(
                UInt64(value),
                bitOffset: baseBitOffset + (index * bitWidth),
                width: bitWidth,
                into: &packed
            )
        }

        let keyLow = UInt64(bitWidth) | (UInt64(baseBitOffset) << 13)
        var keyStruct: [UInt8] = []
        TestBinaryBuilders.appendUInt64LE(keyLow, to: &keyStruct)
        TestBinaryBuilders.appendUInt64LE(0, to: &keyStruct)

        var builder = TestFlatBufferBuilder()
        let dataVec = builder.writeBytesVector(packed, alignment: 4)
        let rootOffset = builder.writeTable([
            .inlineStruct(keyStruct),
            .offset(dataVec)
        ])
        let fbBytes = builder.finish(
            rootTableOffset: rootOffset,
            identifier: "SHRK"
        )

        try fbBytes.withUnsafeBytes { raw in
            let array = try ShrunkArray(table: FlatTable.root(of: raw))
            for (index, expected) in values.enumerated() {
                #expect(array.value(at: index) == expected)
            }
        }
    }

    // Verifies lockstep equivalence between uncached Elias-Fano lookup and 2-way FeatureLookupCache (slot 0 hit, slot 1 hit, negative cache hit, fp==0 bypass, and cache miss fallback).
    @Test
    func featureIndexerCachedAndUncachedMatchInLockstep() throws {
        let keys: [UInt32] = [0, 17, 1024, 50_001, 900_123, 0x8000_0010]
        let weightIndices: [UInt8] = [1, 2, 3, 4, 5, 6]
        let codebook: [Float] = (0..<256).map { Float($0) * 0.25 }
        let efBytes = TestBinaryBuilders.encodeEliasFano(
            keys.map { UInt64($0) },
            lowBitWidth: 8
        )

        // Build 4 buckets (8 entries) for FeatureLookupCache.
        let bucketCount = 4
        let multiplier = FeatureLookupCacheView.defaultHashMultiplier
        let shift: UInt32 = 30
        var cacheBytes = [UInt8](repeating: 0, count: bucketCount * 2 * 8)

        func writeCacheSlot(bucket: Int, slot: Int, fp: UInt32, id: UInt32) {
            let offset = (bucket * 16) + (slot * 8)
            var raw: [UInt8] = []
            TestBinaryBuilders.appendUInt32LE(fp, to: &raw)
            TestBinaryBuilders.appendUInt32LE(id, to: &raw)
            for idx in 0..<8 {
                cacheBytes[offset + idx] = raw[idx]
            }
        }

        // Cache key 1024 (index 2) in slot 0 of its bucket.
        let bucket1024 = Int(UInt64(1024 &* multiplier) >> UInt64(shift))
        writeCacheSlot(bucket: bucket1024, slot: 0, fp: 1024, id: 2)

        // Put a dummy fingerprint in slot 0 and key 50_001 (index 3) or negative-cache key 77_777 in slot 1.
        let missingCachedFp: UInt32 = 77_777
        let bucketMissing = Int(UInt64(missingCachedFp &* multiplier) >> UInt64(shift))
        if bucketMissing == bucket1024 {
            writeCacheSlot(bucket: bucketMissing, slot: 1, fp: missingCachedFp, id: UInt32.max)
        } else {
            writeCacheSlot(bucket: bucketMissing, slot: 0, fp: 0xDEAD_0001, id: UInt32.max)
            writeCacheSlot(bucket: bucketMissing, slot: 1, fp: missingCachedFp, id: UInt32.max)
        }

        func makeUncachedIndexerBuffer() -> [UInt8] {
            var builder = TestFlatBufferBuilder()
            let efVec = builder.writeBytesVector(efBytes, alignment: 8)
            let codebookVec = builder.writeFloatsVector(codebook)
            let indicesVec = builder.writeBytesVector(weightIndices, alignment: 4)
            let weightsTable = builder.writeTable([
                .offset(codebookVec),
                .offset(indicesVec)
            ])
            let root = builder.writeTable([
                .offset(efVec),
                .uint8(2),
                .offset(weightsTable),
                .uint8(0),
                .none
            ])
            return builder.finish(
                rootTableOffset: root,
                identifier: "FIDX"
            )
        }

        func makeCachedIndexerBuffer() -> [UInt8] {
            var builder = TestFlatBufferBuilder()
            let efVec = builder.writeBytesVector(efBytes, alignment: 8)
            let codebookVec = builder.writeFloatsVector(codebook)
            let indicesVec = builder.writeBytesVector(weightIndices, alignment: 4)
            let weightsTable = builder.writeTable([
                .offset(codebookVec),
                .offset(indicesVec)
            ])
            let entriesVec = builder.writeStructsVector(
                elementCount: bucketCount * 2,
                rawBytes: cacheBytes,
                alignment: 16
            )
            let cacheTable = builder.writeTable([
                .offset(entriesVec)
            ])
            let root = builder.writeTable([
                .offset(efVec),
                .uint8(2),
                .offset(weightsTable),
                .uint8(0),
                .offset(cacheTable)
            ])
            return builder.finish(
                rootTableOffset: root,
                identifier: "FIDX"
            )
        }

        let uncachedBuffer = makeUncachedIndexerBuffer()
        let cachedBuffer = makeCachedIndexerBuffer()

        try uncachedBuffer.withUnsafeBytes { uncachedRaw in
            try cachedBuffer.withUnsafeBytes { cachedRaw in
                let uncached = try FeatureIndexer(table: FlatTable.root(of: uncachedRaw))
                let cached = try FeatureIndexer(table: FlatTable.root(of: cachedRaw))
                #expect(cached.lookupCache != nil)
                #expect(uncached.lookupCache == nil)

                let probes: [UInt32] = keys + [1, 18, 1025, missingCachedFp, 0xFFFF_FFFE]
                for probe in probes {
                    let expectedIndex = uncached.index(of: probe)
                    let actualIndex = cached.index(of: probe)
                    #expect(actualIndex == expectedIndex)
                    if let idx = actualIndex {
                        #expect(cached.weight(at: idx) == Float(idx + 1) * 0.25)
                    }
                }
            }
        }
    }
}
