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

        // Verify 64-bit `findUInt64` across wide 60-bit low widths where bit fields straddle 64-bit word boundaries.
        let wide64Keys: [UInt64] = [
            0x0123_4567_89AB_CDEF,
            0x3456_789A_BCDE_F012,
            0x7FFF_0000_1111_2222,
            0xEEDC_BA98_7654_3210
        ]
        let wide64Encoded = TestBinaryBuilders.encodeEliasFano(wide64Keys, lowBitWidth: 60)
        try wide64Encoded.withUnsafeBytes { raw64 in
            let decoder64 = try EliasFanoDecoder(bytes: raw64)
            for (idx, expectedKey) in wide64Keys.enumerated() {
                #expect(decoder64.value(at: idx) == expectedKey)
                #expect(decoder64.findUInt64(expectedKey) == idx)
            }
            #expect(decoder64.findUInt64(0x3456_789A_BCDE_F013) == nil)
            #expect(decoder64.findUInt64(0xFFFF_FFFF_FFFF_FFFF) == nil)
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
        let missingCachedFP: UInt32 = 77_777
        let bucketMissing = Int(UInt64(missingCachedFP &* multiplier) >> UInt64(shift))
        if bucketMissing == bucket1024 {
            writeCacheSlot(bucket: bucketMissing, slot: 1, fp: missingCachedFP, id: UInt32.max)
        } else {
            writeCacheSlot(bucket: bucketMissing, slot: 0, fp: 0xDEAD_0001, id: UInt32.max)
            writeCacheSlot(bucket: bucketMissing, slot: 1, fp: missingCachedFP, id: UInt32.max)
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

                let probes: [UInt32] = keys + [1, 18, 1025, missingCachedFP, 0xFFFF_FFFE]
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

    // Protects 512-bit block rank boundaries, 256-step select0/select1 sampling, and SIMD16<UInt8> dense 8-bit bucket lookup across multi-window runs.
    @Test
    func eliasFanoMultiBlockAndDenseBucketLookup() throws {
        var keys: [UInt64] = []
        // Sparse prefix crossing multiple 256-step select0/select1 samples and 512-bit blocks.
        for step in 0..<300 {
            keys.append(UInt64(step * 277))
        }
        // Dense bucket of 72 elements sharing the same upper bits `(high == 400)` so the run crosses a 64-bit high-bit window and multiple 16-byte SIMD chunks.
        let denseBucketBase: UInt64 = 400 << 8
        for idx in 0..<72 {
            keys.append(denseBucketBase + UInt64(idx * 3))
        }
        // Trailing sparse keys after the dense bucket.
        for step in 0..<60 {
            keys.append((500 << 8) + UInt64(step * 513))
        }

        let encoded = TestBinaryBuilders.encodeEliasFano(
            keys,
            lowBitWidth: 8
        )
        try encoded.withUnsafeBytes { raw in
            let decoder = try EliasFanoDecoder(bytes: raw)
            #expect(decoder.count == keys.count)
            for (expectedIndex, key) in keys.enumerated() {
                #expect(decoder.value(at: expectedIndex) == key)
                #expect(decoder.findUInt64(key) == expectedIndex)
            }
            // Probe misses before, inside, between SIMD16 chunks, and after the dense bucket.
            let missingProbes: [UInt64] = [
                denseBucketBase + 1,
                denseBucketBase + 2,
                denseBucketBase + 46,
                denseBucketBase + 47,
                denseBucketBase + 95,
                denseBucketBase + 214,
                denseBucketBase + 250,
                (399 << 8) + 12
            ]
            for missing in missingProbes {
                #expect(decoder.findUInt64(missing) == nil)
            }
        }
    }
}
