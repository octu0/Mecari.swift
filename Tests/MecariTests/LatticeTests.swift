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
}
