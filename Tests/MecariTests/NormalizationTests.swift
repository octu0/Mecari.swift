import Testing
@testable import Mecari

@Suite
struct NormalizationTests {
    // Protects input normalization rules (NFKC on fullwidth/enclosed, NFC preservation elsewhere, unit expansion, whitespace collapsing, and contextual dash/katakana rewrites).
    @Test(
        arguments: [
            ("　ＡＢＣ　１２３　", "ABC 123"),
            ("100㎡と50㎤", "100m²と50cm³"),
            ("03ー1234ー5678", "03-1234-5678"),
            ("レオナルド=ダ=ヴィンチ", "レオナルド・ダ・ヴィンチ"),
            ("スキー=ジャンプ", "スキー・ジャンプ"),
            ("A=B", "A=B"),
            ("東京\u{200E}都\u{00AD}庁", "東京都庁"),
            ("  行1  \n  行2 \n\n\n  行3  ", "行1\n行2\n\n行3"),
            ("Obama\u{2019}s — Speech", "Obama's - Speech")
        ]
    )
    func normalizesProseConsistently(input: String, expected: String) {
        #expect(InputNormalization.normalize(input) == expected)
    }
}
