import Testing
@testable import Mecari

@Suite
struct LatticeTests {
    // Verifies longest-node caches after insertion and deletion, edge removal / orphan pruning, and Viterbi best-path selection.
    @Test
    func decodesBestPathAndPrunesRemovedGeminateEdges() {
        let text = MecariText("接あ")
        var lattice = Lattice(text)
        #expect(lattice.size() == 2)

        let setsu = lattice.insert(begin: 0, surfaceBegin: 0, end: 1)
        lattice.nodes[setsu].parts = [PronPart.plain("せつ")]
        lattice.nodes[setsu].score = 1.0

        let geminate = lattice.insert(begin: 0, surfaceBegin: 0, end: 1)
        lattice.nodes[geminate].parts = [PronPart.plain("せっ")]
        lattice.nodes[geminate].score = 10.0

        let vowelA = lattice.insert(begin: 1, surfaceBegin: 1, end: 2)
        lattice.nodes[vowelA].parts = [PronPart.plain("あ")]
        lattice.nodes[vowelA].score = 2.0

        // Before removing the invalid geminate->vowel edge, Viterbi picks `せっ` (score 10 + 2 = 12).
        let unprunedPath = lattice.decode()
        #expect(unprunedPath == [geminate, vowelA])

        // Severing `geminate -> vowelA` forces `vowelA` to connect exclusively to `setsu` without deleting `vowelA`.
        lattice.removeEdges(from: [geminate], to: [vowelA])
        #expect(lattice.isFullyConnectedLeft(vowelA) != true)
        #expect(lattice.hasEdge(from: geminate, to: vowelA) != true)
        #expect(lattice.hasEdge(from: setsu, to: vowelA))

        let prunedPath = lattice.decode()
        #expect(prunedPath == [setsu, vowelA])

        // Severing the last remaining incoming edge on `vowelA` deletes `vowelA` automatically.
        lattice.removeEdges(from: [setsu], to: [vowelA])
        #expect(lattice.nodes[vowelA].deleted)
        #expect(lattice.beginNodes[1].isEmpty)
        #expect(lattice.decode().isEmpty)
    }

    // Ensures bulk UTF-8 copy, 16-byte SIMD ASCII fast path, and 2/3/4-byte scalar decoding match reference scalar offsets and properties.
    @Test
    func decodesMixedWidthUTF8AndLongASCIIRunsVerbatim() {
        let empty = MecariText("")
        #expect(empty.count() == 0)
        #expect(empty.offsets == [0])
        #expect(empty.categories == [CharCategory.other])
        #expect(empty.urlTypes.isEmpty)

        let sample = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 café Ω 東京 😀 test"
        let indexed = MecariText(sample)
        let expectedScalars = Array(sample.unicodeScalars)
        #expect(indexed.count() == expectedScalars.count)
        #expect(indexed.utf8 == Array(sample.utf8))
        #expect(indexed.offsets.count == (expectedScalars.count + 1))
        #expect(indexed.categories.count == (expectedScalars.count + 1))

        var expectedOffset = 0
        for index in 0..<expectedScalars.count {
            let scalar = expectedScalars[index]
            let expectedProp = UnicodeTable.propertiesOfScalar(scalar)
            #expect(indexed.scalars[index] == scalar.value)
            #expect(indexed.offsets[index] == expectedOffset)
            #expect(indexed.properties[index] == expectedProp)
            #expect(indexed.categories[index] == expectedProp.featureCategory())
            expectedOffset += scalar.utf8.count
        }
        #expect(indexed.offsets[expectedScalars.count] == indexed.utf8.count)
        #expect(indexed.categories[expectedScalars.count] == CharCategory.other)
    }

    // Verifies ranked distinct reading enumeration, duplicate-segmentation merging, predecessor constraints, and whitespace/silence handling.
    @Test
    func enumeratesDistinctReadingCandidatesInDescendingScoreOrder() {
        var lattice = Lattice(MecariText("抱いて"))

        let kakae = lattice.insert(begin: 0, surfaceBegin: 0, end: 1)
        lattice.nodes[kakae].parts = [PronPart.plain("かかえ")]
        lattice.nodes[kakae].score = -4.5

        let dai = lattice.insert(begin: 0, surfaceBegin: 0, end: 2)
        lattice.nodes[dai].parts = [PronPart.plain("だい")]
        lattice.nodes[dai].score = -7.0

        let idai = lattice.insert(begin: 0, surfaceBegin: 0, end: 2)
        lattice.nodes[idai].parts = [PronPart.plain("いだい")]
        lattice.nodes[idai].score = -7.25

        let moraI = lattice.insert(begin: 1, surfaceBegin: 1, end: 2)
        lattice.nodes[moraI].parts = [PronPart.plain("い")]
        lattice.nodes[moraI].score = -5.0

        let ite = lattice.insert(begin: 1, surfaceBegin: 1, end: 3)
        lattice.nodes[ite].parts = [PronPart.plain("いて")]
        lattice.nodes[ite].score = -8.0

        let te = lattice.insert(begin: 2, surfaceBegin: 2, end: 3)
        lattice.nodes[te].parts = [PronPart.plain("て")]
        lattice.nodes[te].score = -3.5

        #expect(lattice.decodeCandidates(maxCount: 0).isEmpty)

        // Two paths (`抱 + いて` = -12.5 and `抱 + い + て` = -13.0) share reading `かかえいて`; only -12.5 must remain.
        let topFive = lattice.decodeCandidates(maxCount: 5)
        #expect(
            topFive == [
                MecariCandidate(reading: "だいて", score: -10.5),
                MecariCandidate(reading: "いだいて", score: -10.75),
                MecariCandidate(reading: "かかえいて", score: -12.5)
            ]
        )

        let topTwo = lattice.decodeCandidates(maxCount: 2)
        #expect(
            topTwo == [
                MecariCandidate(reading: "だいて", score: -10.5),
                MecariCandidate(reading: "いだいて", score: -10.75)
            ]
        )

        let bestPathIDs = lattice.decode()
        let bestReading = bestPathIDs.map { lattice.nodes[$0].cleanReadingPiece() }.joined()
        #expect(topFive[0].reading == bestReading)

        // Severing `dai -> te` forces candidate search to skip `だいて` while keeping `いだいて` and `かかえいて`.
        lattice.removeEdges(from: [dai], to: [te])
        let constrained = lattice.decodeCandidates(maxCount: 5)
        #expect(
            constrained == [
                MecariCandidate(reading: "いだいて", score: -10.75),
                MecariCandidate(reading: "かかえいて", score: -12.5)
            ]
        )

        // Verifies silence markers (`sil-s`, `*`, `∅`) and preceding spaces match left-to-right token reading formatting.
        var spacedLattice = Lattice(MecariText(" 、 東京 大学"))
        let leadingComma = spacedLattice.insert(begin: 0, surfaceBegin: 1, end: 2)
        spacedLattice.nodes[leadingComma].parts = [PronPart.plain("sil-s")]
        spacedLattice.nodes[leadingComma].score = -1.0

        let tokyo = spacedLattice.insert(begin: 2, surfaceBegin: 3, end: 5)
        spacedLattice.nodes[tokyo].parts = [PronPart.plain("とう きょう"), PronPart.plain(SpecialPron.empty)]
        spacedLattice.nodes[tokyo].score = -2.0

        let daigaku = spacedLattice.insert(begin: 5, surfaceBegin: 6, end: 8)
        spacedLattice.nodes[daigaku].parts = [PronPart.plain("だいがく")]
        spacedLattice.nodes[daigaku].score = -3.0

        let spacedCandidates = spacedLattice.decodeCandidates(maxCount: 3)
        #expect(
            spacedCandidates == [
                MecariCandidate(reading: "とうきょう だいがく", score: -6.0)
            ]
        )

        // Multi-segmentation identical-kana lattice collapses equivalent suffixes to a single distinct candidate.
        var kanaLattice = Lattice(MecariText("ああああああ"))
        for begin in 0..<6 {
            let single = kanaLattice.insert(begin: begin, surfaceBegin: begin, end: begin + 1)
            kanaLattice.nodes[single].parts = [PronPart.plain("あ")]
            kanaLattice.nodes[single].score = -2.0
            if (begin + 2) <= 6 {
                let pair = kanaLattice.insert(begin: begin, surfaceBegin: begin, end: begin + 2)
                kanaLattice.nodes[pair].parts = [PronPart.plain("ああ")]
                kanaLattice.nodes[pair].score = -1.5
            }
        }
        let kanaCandidates = kanaLattice.decodeCandidates(maxCount: 5)
        #expect(
            kanaCandidates == [
                MecariCandidate(reading: "ああああああ", score: -4.5)
            ]
        )
    }
}
