import Testing
@testable import Mecari

@Suite
struct MarisaTests {
    // Verifies rank1/select1/select0 invariants across 64-bit word boundaries and partial trailing bytes.
    @Test
    func bitVectorRankAndSelectAcrossWordBoundaries() {
        let totalBits = 140
        let onePositions: Set<Int> = [0, 3, 63, 64, 65, 127, 128, 139]
        var bytes = [UInt8](repeating: 0, count: (totalBits + 7) / 8)
        for pos in onePositions {
            TestBinaryBuilders.setBit(pos, in: &bytes)
        }
        // Pollute padding bits above totalBits (140..<144) to ensure trailing-bit masking works.
        TestBinaryBuilders.setBit(141, in: &bytes)
        TestBinaryBuilders.setBit(143, in: &bytes)

        bytes.withUnsafeBytes { raw in
            let bitVector = MarisaBitVector(
                units: raw,
                size: totalBits,
                onesCount: onePositions.count
            )
            var seenOnes = 0
            var seenZeros = 0
            for bitIndex in 0..<totalBits {
                #expect(bitVector.rank1(bitIndex) == seenOnes)
                let isOne = onePositions.contains(bitIndex)
                #expect(bitVector.bit(at: bitIndex) == isOne)
                if isOne {
                    #expect(bitVector.select1(seenOnes) == bitIndex)
                    seenOnes += 1
                } else {
                    #expect(bitVector.select0(seenZeros) == bitIndex)
                    seenZeros += 1
                }
            }
            #expect(bitVector.rank1(totalBits) == onePositions.count)
        }
    }

    @Test
    func trieLookupReverseLookupAndCommonPrefixSearch() throws {
        let vocabulary = ["は", "東", "東京", "東京都", "東京都庁", "大阪", "AI"]
        let encoded = TestBinaryBuilders.encodeMarisaTrie(vocabulary)

        try encoded.withUnsafeBytes { raw in
            let trie = try MarisaTrie(bytes: raw)
            #expect(trie.keyCount() == vocabulary.count)

            for expectedKey in vocabulary {
                let id = try #require(trie.lookup(expectedKey))
                let restored = String(
                    decoding: trie.reverseLookup(id),
                    as: UTF8.self
                )
                #expect(restored == expectedKey)
            }

            #expect(trie.lookup("東京駅") == nil)
            #expect(trie.lookup("京都") == nil)

            let queryBytes = Array("東京都庁前".utf8)
            let prefixes = trie.commonPrefixSearchBytes(queryBytes)
            let matchedStrings = prefixes.map { match in
                String(
                    decoding: queryBytes[0..<match.length],
                    as: UTF8.self
                )
            }
            #expect(matchedStrings == ["東", "東京", "東京都", "東京都庁"])
        }
    }

    @Test
    func rejectsInvalidHeader() {
        let invalid = [UInt8](repeating: 0x42, count: 20)
        var didThrowExpected = false
        invalid.withUnsafeBytes { raw in
            do {
                let trie = try MarisaTrie(bytes: raw)
                #expect(trie.keyCount() < 0)
            } catch let error as MecariError {
                didThrowExpected = (error == .invalidModelFormat("marisa magic header"))
            } catch {
                didThrowExpected = false
            }
        }
        #expect(didThrowExpected)
    }

    // Protects zero-copy MARISA 12-byte RankIndex, select0s, and select1s decoding against unindexed fallback across multiple 512-bit blocks and 512-step select samples.
    @Test
    func mappedRankIndexAndSelectTablesMatchFallbackInLockstep() {
        let totalBits = 1300
        let wordCount = (totalBits + 63) / 64
        var unitBytes = [UInt8](repeating: 0, count: wordCount * 8)
        var onePositions: [Int] = []
        var zeroPositions: [Int] = []

        for bitIndex in 0..<totalBits {
            let isOne = ((bitIndex * 73) + 19) % 11 < 5
            if isOne {
                TestBinaryBuilders.setBit(bitIndex, in: &unitBytes)
                onePositions.append(bitIndex)
            } else {
                zeroPositions.append(bitIndex)
            }
        }

        // Compute exact word cumulative ranks and serialize MARISA 12-byte RankIndex blocks + sentinel.
        var wordRanks = [Int](repeating: 0, count: wordCount + 1)
        var runningOnes = 0
        unitBytes.withUnsafeBytes { rawUnits in
            for w in 0..<wordCount {
                wordRanks[w] = runningOnes
                let wordVal = readUInt64LE(rawUnits, at: w * 8)
                runningOnes += wordVal.nonzeroBitCount
            }
        }
        wordRanks[wordCount] = runningOnes

        let blockCount = (totalBits / 512) + 2
        var rankBytes: [UInt8] = []
        for blk in 0..<blockCount {
            let baseWord = blk * 8
            let absVal = wordRanks[min(baseWord, wordCount)]
            let rel1 = UInt32(wordRanks[min(baseWord + 1, wordCount)] - absVal)
            let rel2 = UInt32(wordRanks[min(baseWord + 2, wordCount)] - absVal)
            let rel3 = UInt32(wordRanks[min(baseWord + 3, wordCount)] - absVal)
            let rel4 = UInt32(wordRanks[min(baseWord + 4, wordCount)] - absVal)
            let rel5 = UInt32(wordRanks[min(baseWord + 5, wordCount)] - absVal)
            let rel6 = UInt32(wordRanks[min(baseWord + 6, wordCount)] - absVal)
            let rel7 = UInt32(wordRanks[min(baseWord + 7, wordCount)] - absVal)
            let relLo = rel1 | (rel2 << 7) | (rel3 << 15) | (rel4 << 23)
            let relHi = rel5 | (rel6 << 9) | (rel7 << 18)
            TestBinaryBuilders.appendUInt32LE(UInt32(absVal), to: &rankBytes)
            TestBinaryBuilders.appendUInt32LE(relLo, to: &rankBytes)
            TestBinaryBuilders.appendUInt32LE(relHi, to: &rankBytes)
        }

        var select1Bytes: [UInt8] = []
        var s1Idx = 0
        while s1Idx < onePositions.count {
            TestBinaryBuilders.appendUInt32LE(UInt32(onePositions[s1Idx]), to: &select1Bytes)
            s1Idx += 512
        }
        TestBinaryBuilders.appendUInt32LE(UInt32(totalBits), to: &select1Bytes)

        var select0Bytes: [UInt8] = []
        var s0Idx = 0
        while s0Idx < zeroPositions.count {
            TestBinaryBuilders.appendUInt32LE(UInt32(zeroPositions[s0Idx]), to: &select0Bytes)
            s0Idx += 512
        }
        TestBinaryBuilders.appendUInt32LE(UInt32(totalBits), to: &select0Bytes)

        unitBytes.withUnsafeBytes { rawUnits in
            rankBytes.withUnsafeBytes { rawRanks in
                select1Bytes.withUnsafeBytes { rawSel1 in
                    select0Bytes.withUnsafeBytes { rawSel0 in
                        let unindexed = MarisaBitVector(
                            units: rawUnits,
                            size: totalBits,
                            onesCount: onePositions.count
                        )
                        let mappedFull = MarisaBitVector(
                            units: rawUnits,
                            size: totalBits,
                            onesCount: onePositions.count,
                            mappedRanks: rawRanks,
                            mappedSelect1s: rawSel1,
                            mappedSelect0s: rawSel0
                        )
                        let emptySlice = UnsafeRawBufferPointer(start: nil, count: 0)
                        let mappedRanksOnly = MarisaBitVector(
                            units: rawUnits,
                            size: totalBits,
                            onesCount: onePositions.count,
                            mappedRanks: rawRanks,
                            mappedSelect1s: emptySlice,
                            mappedSelect0s: emptySlice
                        )

                        for idx in 0...totalBits {
                            let expectedRank = unindexed.rank1(idx)
                            #expect(mappedFull.rank1(idx) == expectedRank)
                            #expect(mappedRanksOnly.rank1(idx) == expectedRank)
                            if idx < totalBits {
                                #expect(mappedFull.bit(at: idx) == unindexed.bit(at: idx))
                            }
                        }
                        for (oneRank, expectedBit) in onePositions.enumerated() {
                            #expect(unindexed.select1(oneRank) == expectedBit)
                            #expect(mappedFull.select1(oneRank) == expectedBit)
                            #expect(mappedRanksOnly.select1(oneRank) == expectedBit)
                        }
                        for (zeroRank, expectedBit) in zeroPositions.enumerated() {
                            #expect(unindexed.select0(zeroRank) == expectedBit)
                            #expect(mappedFull.select0(zeroRank) == expectedBit)
                            #expect(mappedRanksOnly.select0(zeroRank) == expectedBit)
                        }
                    }
                }
            }
        }
    }
}
