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
}
