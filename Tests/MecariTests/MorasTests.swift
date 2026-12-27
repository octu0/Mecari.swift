import Testing
@testable import Mecari

@Suite
struct MorasTests {
    // Verifies yoon coalescence (`きょ`, `とぅ`), non-coalescing precursors (`っ`, `ん`, `ー`, consecutive yoon), mora counting, and all three `NonMoraHandling` modes.
    @Test
    func splitsMorasAndHandlesNonKanaSpans() {
        #expect(JapaneseMoras.split("とうきょう", nonMora: .omitNonMora) == ["と", "う", "きょ", "う"])
        #expect(JapaneseMoras.split("とーきょー", nonMora: .omitNonMora) == ["と", "ー", "きょ", "ー"])
        #expect(JapaneseMoras.split("がっこう", nonMora: .omitNonMora) == ["が", "っ", "こ", "う"])
        #expect(JapaneseMoras.split("しんゃーぁ", nonMora: .omitNonMora) == ["し", "ん", "ゃ", "ー", "ぁ"])
        #expect(JapaneseMoras.split("トゥール", nonMora: .omitNonMora) == ["トゥ", "ー", "ル"])
        #expect(JapaneseMoras.countMoras("とーきょー sil-s") == 4)
        #expect(JapaneseMoras.countMoras("sil-s") == 0)

        #expect(
            JapaneseMoras.split("東京タワー12", nonMora: .omitNonMora) == [
                "タ", "ワ", "ー"
            ]
        )
        #expect(
            JapaneseMoras.split("東京タワー12", nonMora: .individualCodePoints) == [
                "東", "京", "タ", "ワ", "ー", "1", "2"
            ]
        )
        #expect(
            JapaneseMoras.split("東京タワー12", nonMora: .contiguousSpans) == [
                "東京", "タ", "ワ", "ー", "12"
            ]
        )
    }

    // Ensures UTF-8 byte-range mora extraction clears reused buffers, skips 1/2/3/4-byte non-kana scalars, and classifies down-pitch eligibility accurately.
    @Test
    func extractsUTF8MoraOffsetsAndDownPitchEligibility() {
        var ranges: [(start: Int, end: Int)] = [(start: 99, end: 100)]
        var sample = "Aé東😀きょっんーか"
        let checkResult: ([String], [Bool], Int) = sample.withUTF8 { utf8 in
            JapaneseMoras.splitOmitNonMoraUTF8Offsets(utf8, into: &ranges)
            guard let base = utf8.baseAddress else {
                return ([], [], 0)
            }
            var slices: [String] = []
            var eligibility: [Bool] = []
            for entry in ranges {
                let slice = UnsafeBufferPointer(
                    start: base + entry.start,
                    count: entry.end - entry.start
                )
                slices.append(
                    String(
                        decoding: slice,
                        as: UTF8.self
                    )
                )
                eligibility.append(
                    JapaneseMoras.isPossibleDownPitchMoraUTF8(
                        base,
                        start: entry.start,
                        end: entry.end
                    )
                )
            }
            let counted = JapaneseMoras.countMorasPointer(base, count: utf8.count)
            return (slices, eligibility, counted)
        }
        #expect(checkResult.0 == ["きょ", "っ", "ん", "ー", "か"])
        #expect(checkResult.1 == [true, false, false, false, true])
        #expect(checkResult.2 == 5)
        #expect(JapaneseMoras.countMoras(sample) == 5)
    }
}
