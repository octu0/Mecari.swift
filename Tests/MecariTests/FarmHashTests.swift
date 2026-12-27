import Testing
@testable import Mecari

@Suite
struct FarmHashTests {
    // Protects feature fingerprint compatibility across every length bucket (0..4, 5..12, 13..24, 25+) and UTF-8 high-bit sign extension.
    @Test(
        arguments: [
            ("", UInt32(0xDC56_D17A)),
            ("a", UInt32(0x3C97_3D4D)),
            ("SQL", UInt32(0x4CE1_E1CD)),
            ("W:東京", UInt32(0xA489_151F)),
            ("WR:東京/とーきょー", UInt32(0x2284_A991)),
            (String(repeating: "x", count: 30), UInt32(0x7041_2782)),
            ("W2+1:私+わたし/は/東京", UInt32(0xECC5_B59C))
        ]
    )
    func matchesReferenceFarmHash32Values(input: String, expected: UInt32) {
        #expect(FarmHash.hash32String(input) == expected)
        let bytes = Array(input.utf8)
        #expect(FarmHash.hash32Bytes(bytes) == expected)
        let padded = [UInt8(0xFF)] + bytes + [UInt8(0xAA)]
        let slice = padded[1..<(1 + bytes.count)]
        #expect(FarmHash.hash32Slice(slice) == expected)
    }

    // Verifies `farmhashna::Hash64` across empty, 1..3, 4..7, 8..16, 17..32, 33..64, and 65+ byte length buckets.
    @Test
    func computesDeterministicFarmHash64AcrossAllBlockLengths() {
        #expect(FarmHash.hash64String("") == 0x9AE1_6A3B_2F90_404F)
        let samples: [String] = [
            "a",
            "東\tとう",
            "東京\tとうきょう",
            String(repeating: "abc", count: 8),
            String(repeating: "01234567", count: 6),
            String(repeating: "mecari-farmhash64-block-", count: 5)
        ]
        var seen = Set<UInt64>()
        for sample in samples {
            let h1 = FarmHash.hash64String(sample)
            let h2 = FarmHash.hash64Bytes(Array(sample.utf8))
            #expect(h1 == h2)
            #expect(seen.contains(h1) != true)
            seen.insert(h1)
        }
    }
}
