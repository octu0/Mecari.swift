import Testing
@testable import Mecari

@Suite
struct PitchAccentTests {
    // Verifies `JapaneseAccentState` encoding, single-down-pitch-per-phrase transition constraints, and `AccentPhraseBeginRuleIterator` rules.
    @Test
    func enforcesAccentStateTransitionsAndPhraseBeginRules() {
        let startFlat = JapaneseAccentState(phraseStart: true, downPitchMora: 0, isAfterDownPitch: false)
        let startDrop1 = JapaneseAccentState(phraseStart: true, downPitchMora: 1, isAfterDownPitch: false)
        let contFlatBefore = JapaneseAccentState(phraseStart: false, downPitchMora: 0, isAfterDownPitch: false)
        let contDrop2 = JapaneseAccentState(phraseStart: false, downPitchMora: 2, isAfterDownPitch: false)
        let contAfter = JapaneseAccentState(phraseStart: false, downPitchMora: 0, isAfterDownPitch: true)

        #expect(contAfter == JapaneseAccentState.afterDownPitch)
        #expect(startFlat.canTransition(to: contFlatBefore))
        #expect(startFlat.canTransition(to: contDrop2))
        #expect(startFlat.canTransition(to: contAfter) != true)

        // Once a pitch drop occurs in the phrase, continuations in the same phrase must be `afterDownPitch`, whereas a new phrase start is always valid.
        #expect(startDrop1.canTransition(to: contAfter))
        #expect(startDrop1.canTransition(to: contFlatBefore) != true)
        #expect(startDrop1.canTransition(to: contDrop2) != true)
        #expect(startDrop1.canTransition(to: startFlat))
        #expect(contAfter.canTransition(to: contAfter))
        #expect(contAfter.canTransition(to: contDrop2) != true)

        var beginIter = AccentPhraseBeginRuleIterator()
        #expect(beginIter.next(for: SpecialPron.empty) == .forbidden)
        #expect(beginIter.next(for: "とー") == .required)
        #expect(beginIter.next(for: "ー") == .forbidden)
        #expect(beginIter.next(for: "ほん") == .any)
        #expect(beginIter.next(for: "ゃ") == .any)
        #expect(beginIter.next(for: "sil-s") == .any)
        #expect(beginIter.next(for: "きょー") == .required)
    }

    // Verifies `AccentScorer` node/edge/question feature scoring, disallowed down-pitch on `ー`/`っ`/`ん`, and null-subnode (`sil-s`) bridge edges.
    @Test
    func decodesPitchAccentViterbiPathWithEdgesAndNullBridges() throws {
        // State IDs:
        // `^0` = id 1, `>1` = id 2 (`(1 << 1) | 0`), `after` = id 64, `null` = id 255.
        let accentBytes = TestBinaryBuilders.encodeAccentScorerFlatBuffer(
            stringFeatures: [
                ("AL:^0:W:東京", 5.0),
                ("AL:^0:Q0_W:東京_P:とーきょー", 2.0),
                ("1:2", 3.0),
                ("2/1:2/2", 1.5),
                ("2/0/1:2/1/2", 2.5),
                ("2:255", 1.0),
                ("255:3", 4.0)
            ],
            version: 2
        )

        try accentBytes.withUnsafeBytes { raw in
            let scorer = try AccentScorer(table: FlatTable.root(of: raw))

            var lattice = Lattice(MecariText("東京、行く?"))
            let tokyo = lattice.insert(begin: 0, surfaceBegin: 0, end: 2)
            lattice.nodes[tokyo].parts = [
                PronPart(pron: "とー", accents: [0], spelling: "東"),
                PronPart(pron: "きょー", accents: [1], spelling: "京")
            ]
            let comma = lattice.insert(begin: 2, surfaceBegin: 2, end: 3)
            lattice.nodes[comma].parts = [PronPart.plain("sil-s")]
            let iku = lattice.insert(begin: 3, surfaceBegin: 3, end: 5)
            lattice.nodes[iku].parts = [PronPart(pron: "いく", accents: [0], spelling: "行く")]
            let qmark = lattice.insert(begin: 5, surfaceBegin: 5, end: 6)
            lattice.nodes[qmark].parts = [PronPart.plain("sil-m")]

            let path = [tokyo, comma, iku, qmark]
            let predicted = scorer.predictAccents(
                in: lattice,
                bestNodeIDs: path,
                suffixWords: nil
            )

            // `とー` (`[と, ー]`): mora 2 is `ー` so downPitch 2 is forbidden; `^0` wins.
            // `きょー` (`[きょ, ー]`): transitions from `^0` (id 1) to `>1` (id 2) via edge features `1:2`, `2/1:2/2`, `2/0/1:2/1/2`.
            // `sil-s` is null (`nil`), forcing `いく` to begin a new phrase (`^`) and rewarding `255:3` (`^1`, id 3).
            #expect(predicted[0][0] == MecariPitchAccent(phraseStart: true, downPitchMora: 0))
            #expect(predicted[0][1] == MecariPitchAccent(phraseStart: false, downPitchMora: 1))
            #expect(predicted[1][0] == nil)
            #expect(predicted[2][0] == MecariPitchAccent(phraseStart: true, downPitchMora: 1))
            #expect(predicted[3][0] == nil)
        }

        // Reverse-iterator `SL2` spelling uses the `targetFlat + 1` node surface when `SL2` lacks an explicit subnode spelling.
        let sl2Bytes = TestBinaryBuilders.encodeAccentScorerFlatBuffer(
            stringFeatures: [
                ("AL:^-1:SL2:ます_PL2:いき_SL1:ます_PL1:ます_S:か_P:か", 8.0)
            ],
            version: 2
        )
        try sl2Bytes.withUnsafeBytes { raw in
            let scorer = try AccentScorer(table: FlatTable.root(of: raw))
            var lattice = Lattice(MecariText("行きますか"))
            let iki = lattice.insert(begin: 0, surfaceBegin: 0, end: 2)
            lattice.nodes[iki].parts = [PronPart(pron: "いき", accents: [0], spelling: "")]
            let masu = lattice.insert(begin: 2, surfaceBegin: 2, end: 4)
            lattice.nodes[masu].parts = [PronPart(pron: "ます", accents: [1], spelling: "")]
            let ka = lattice.insert(begin: 4, surfaceBegin: 4, end: 5)
            lattice.nodes[ka].parts = [PronPart(pron: "か", accents: [1], spelling: "")]

            let predicted = scorer.predictAccents(
                in: lattice,
                bestNodeIDs: [iki, masu, ka],
                suffixWords: nil
            )
            #expect(predicted[2][0] == MecariPitchAccent(phraseStart: true, downPitchMora: 1))
        }
    }

    // Verifies left-to-right Viterbi tie-breaking across `SIMD4` predecessor batches, lexical-accent bitmask deduplication, and uncached 8-mora edge scoring.
    @Test
    func preservesTieBreakingAcrossVectorizedBatchesAndUncachedLongMoraEdges() throws {
        let accentBytes = TestBinaryBuilders.encodeAccentScorerFlatBuffer(
            stringFeatures: [
                ("AL:^-4:W:あいうえお", 4.0),
                ("AL:^-2:W:あいうえお", 4.0),
                ("5:3", 2.0),
                ("9:3", 2.0),
                ("3:15", 1.0),
                ("2/3:8/15", 0.5),
                ("2/1/3:8/0/15", 2.0),
                ("2/1/3:8/3/15", 2.5),
                ("3:17", 1.0),
                ("2/3:8/17", 0.5),
                ("2/1/3:8/0/17", 3.0)
            ],
            version: 2
        )

        try accentBytes.withUnsafeBytes { raw in
            let scorer = try AccentScorer(table: FlatTable.root(of: raw))
            var lattice = Lattice(MecariText("あいうえおかきさしすせそたちつ"))
            let n0 = lattice.insert(begin: 0, surfaceBegin: 0, end: 5)
            lattice.nodes[n0].parts = [PronPart(pron: "あいうえお", accents: [2], spelling: "")]
            let n1 = lattice.insert(begin: 5, surfaceBegin: 5, end: 7)
            lattice.nodes[n1].parts = [PronPart(pron: "かき", accents: [1], spelling: "")]
            let n2 = lattice.insert(begin: 7, surfaceBegin: 7, end: 15)
            lattice.nodes[n2].parts = [PronPart(pron: "さしすせそたちつ", accents: [0, 3, 0], spelling: "")]

            let predicted = scorer.predictAccents(
                in: lattice,
                bestNodeIDs: [n0, n1, n2],
                suffixWords: nil
            )
            #expect(predicted[0][0] == MecariPitchAccent(phraseStart: true, downPitchMora: 2))
            #expect(predicted[1][0] == MecariPitchAccent(phraseStart: true, downPitchMora: 1))
            #expect(predicted[2][0] == MecariPitchAccent(phraseStart: true, downPitchMora: 7))
        }
    }
}
