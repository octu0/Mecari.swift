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
}
