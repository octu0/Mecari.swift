// Ported from google/mecari (Apache License 2.0).

import Foundation

/// Public standalone foreign-word-to-Hiragana transliteration model (`mecari_foreign_to_kana.bin`, identifier `FTK0`).
public struct ForeignToKanaModel: Sendable {
    private let file: MappedFile
    private let engine: ForeignToKana

    /// Memory-maps a local `FTK0` FlatBuffer binary (`mecari_foreign_to_kana.bin`).
    public init(modelPath: String) throws {
        let mapped = try MappedFile(path: modelPath)
        guard FlatTable.identifier(of: mapped.bytes) == "FTK0" else {
            throw MecariError.invalidModelFormat("expected FTK0 file identifier")
        }
        let root = FlatTable.root(of: mapped.bytes)
        self.file = mapped
        self.engine = try ForeignToKana(table: root)
    }

    /// Transliterates `surface` into Hiragana readings (one element per whitespace-delimited word), or `nil` if unsupported.
    public func transliterate(_ surface: String) -> [String]? {
        engine.transliterate(surface)
    }
}

/// Grapheme-to-romaji structured perceptron (`ForeignToKanaModelData`, `FTK0`) plus `JapaneseTransliterator` romaji and ICU Latin fallback.
struct ForeignToKana: @unchecked Sendable {
    static let maxConstrainedHypotheses = 1_000_000
    static let prefixBufferSize = 7

    struct G2PModel: @unchecked Sendable {
        let indexer: FeatureIndexer
        let vocabulary: MarisaTrie
        let encodedRomaji: UnsafeRawBufferPointer
        let offsets: [UInt64]
        let romajiTable: [[UInt8]]
        let numSpellings: Int
        let edgeWeights: [Float]
    }

    let g2p: G2PModel?
    let latinSet: Set<UInt32>
    let latinTransform: StringTransform

    private init(
        g2p: G2PModel?,
        latinSet: Set<UInt32>,
        latinTransform: StringTransform
    ) {
        self.g2p = g2p
        self.latinSet = latinSet
        self.latinTransform = latinTransform
    }

    /// Creates a Romaji-and-ICU-Latin fallback transliterator when a model omits `ForeignToKanaModelData`.
    static func withoutModelData() -> ForeignToKana {
        var allowedScalars = Set<UInt32>()
        for lowerCode in UInt32(0x61)...UInt32(0x7A) {
            allowedScalars.insert(lowerCode)
            allowedScalars.insert(lowerCode - 0x20)
        }
        allowedScalars.insert(0x27)
        allowedScalars.insert(0x20)
        let macronVowels = "āēīōūĀĒĪŌŪ"
        for scalar in macronVowels.unicodeScalars {
            allowedScalars.insert(scalar.value)
        }
        let pattern = "[a-zA-ZāēīōūĀĒĪŌŪ']"
        return ForeignToKana(
            g2p: nil,
            latinSet: allowedScalars,
            latinTransform: StringTransform(rawValue: "Latin; [^" + pattern + "] Latin-ASCII; Lower")
        )
    }

    init(table: FlatTable) throws {
        guard let indexerTable = table.nestedRoot(1),
              let vocabTable = table.nestedRoot(2),
              let trieBytes = vocabTable.bytes(0),
              let encodedBytes = vocabTable.bytes(1),
              let offsetBytes = vocabTable.bytes(2) else {
            throw MecariError.invalidModelFormat("foreign_to_kana sections missing")
        }

        let loadedIndexer = try FeatureIndexer(table: indexerTable)
        let loadedVocabulary = try MarisaTrie(bytes: trieBytes)
        let decodedOffsets = try EliasFanoDecoder.decodeAll(offsetBytes)
        let loadedRomajiTable = vocabTable.strings(3).map { Array($0.utf8) }
        let spellingCount = loadedVocabulary.keyCount()
        guard decodedOffsets.count == (spellingCount + 1) else {
            throw MecariError.invalidModelFormat("foreign_to_kana offsets count mismatch")
        }

        let dimension = spellingCount + 1
        var computedEdgeWeights = Array(repeating: Float(0), count: dimension * dimension)
        for leftID in 0..<dimension {
            for rightID in 0..<dimension {
                let combined = (UInt64(leftID + spellingCount) << 32) | UInt64(rightID + spellingCount)
                let fp = withUnsafeBytes(of: combined.littleEndian) { raw in
                    FarmHash.hash32(raw)
                }
                if let featureIndex = loadedIndexer.index(of: fp) {
                    computedEdgeWeights[(leftID * dimension) + rightID] = loadedIndexer.weight(at: featureIndex)
                }
            }
        }

        var supportedPattern = "[a-zA-Z'"
        var allowedScalars = Set<UInt32>()
        for lowerCode in UInt32(0x61)...UInt32(0x7A) {
            allowedScalars.insert(lowerCode)
            allowedScalars.insert(lowerCode - 0x20)
        }
        allowedScalars.insert(0x27)

        let extraGraphemes: [String] = [
            "ā", "ą", "à", "â", "ä", "ē", "ê", "ę", "è", "é", "ë", "ě", "ù", "û", "ü", "î", "ī", "ū", "ů", "ï", "ö", "ô", "ō", "ý",
            "ç", "č", "ć", "ř", "š", "ť", "ñ", "ň", "ń", "ś", "ł", "ź", "ż", "ž",
            "Ā", "Ą", "À", "Â", "Ä", "Ē", "Ê", "Ę", "È", "É", "Ë", "Ě", "Ù", "Û", "Ü", "Î", "Ī", "Ū", "Ů", "Ï", "Ö", "Ô", "Ō", "Ý",
            "Ç", "Č", "Ć", "Ř", "Š", "Ť", "Ñ", "Ň", "Ń", "Ś", "Ł", "Ź", "Ż", "Ž"
        ]
        for grapheme in extraGraphemes {
            guard let id = loadedVocabulary.lookup(grapheme),
                  decodedOffsets[id + 0] < decodedOffsets[id + 1] else {
                continue
            }
            supportedPattern += grapheme
            for scalar in grapheme.unicodeScalars {
                allowedScalars.insert(scalar.value)
            }
        }
        supportedPattern += "]"
        allowedScalars.insert(0x20)

        self.g2p = G2PModel(
            indexer: loadedIndexer,
            vocabulary: loadedVocabulary,
            encodedRomaji: encodedBytes,
            offsets: decodedOffsets,
            romajiTable: loadedRomajiTable,
            numSpellings: spellingCount,
            edgeWeights: computedEdgeWeights
        )
        self.latinSet = allowedScalars
        self.latinTransform = StringTransform(rawValue: "Latin; [^" + supportedPattern + "] Latin-ASCII; Lower")
    }

    // MARK: JapaneseTransliterator

    func transliterate(_ surface: String) -> [String]? {
        var results: [String] = []
        for piece in surface.split(separator: " ", omittingEmptySubsequences: true) {
            if transliterateSingleToken(String(piece), into: &results) != true {
                return nil
            }
        }
        if results.isEmpty {
            return nil
        }
        return results
    }

    private func transliterateSingleToken(_ input: String, into out: inout [String]) -> Bool {
        if let directPron = RomajiToHiraganaPron.convert(input) {
            out.append(directPron)
            return true
        }
        if g2p == nil {
            guard let latinWords = transliterateToLatin(input),
                  latinWords.isEmpty != true else {
                return false
            }
            for latinToken in latinWords where latinToken.isEmpty != true {
                guard let romajiPron = RomajiToHiraganaPron.convert(latinToken) else {
                    return false
                }
                out.append(romajiPron)
            }
            return out.isEmpty != true
        }
        for word in Self.splitWhitespaceTokens(input) {
            if let g2pPron = convertToken(word) {
                out.append(g2pPron)
                continue
            }
            guard let latinWords = transliterateToLatin(word),
                  latinWords.isEmpty != true else {
                return false
            }
            for latinToken in latinWords {
                if let romajiPron = RomajiToHiraganaPron.convert(latinToken) {
                    out.append(romajiPron)
                    continue
                }
                for subWord in Self.splitWhitespaceTokens(latinToken) {
                    guard let g2pPron = convertToken(subWord) else {
                        return false
                    }
                    out.append(g2pPron)
                }
            }
        }
        return out.isEmpty != true
    }

    static func splitWhitespaceTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    func transliterateToLatin(_ input: String) -> [String]? {
        let transformed: String
        if input.unicodeScalars.allSatisfy({ latinSet.contains($0.value) }) {
            transformed = input
        } else {
            guard let applied = (input as NSString).applyingTransform(latinTransform, reverse: false) else {
                return nil
            }
            transformed = applied
        }

        var output: [String] = []
        for word in transformed.split(separator: " ", omittingEmptySubsequences: true) {
            var cleaned = String.UnicodeScalarView()
            for scalar in word.unicodeScalars where latinSet.contains(scalar.value) {
                cleaned.append(scalar)
            }
            if cleaned.isEmpty {
                continue
            }
            output.append(String(cleaned))
        }
        return output
    }

    // MARK: ForeignToKanaConverter

    private struct G2PNode {
        var begin: Int
        var end: Int
        var romaji: [UInt8]
        var gid: Int
        var score: Float
        var prev: Int?
        var backtrace: Float

        init(begin: Int, end: Int, romaji: [UInt8], gid: Int) {
            self.begin = begin
            self.end = end
            self.romaji = romaji
            self.gid = gid
            self.score = 0
            self.prev = nil
            self.backtrace = 0
        }
    }

    private struct G2PLattice {
        static let bos = 0
        static let eos = 1

        var nodes: [G2PNode]
        var beginNodes: [[Int]]
        var endNodes: [[Int]]
        let size: Int

        init(size: Int, eosGID: Int) {
            self.size = size
            var initialBegin = Array(repeating: [Int](), count: size + 1)
            var initialEnd = Array(repeating: [Int](), count: size + 1)
            let bosNode = G2PNode(begin: 0, end: 0, romaji: [], gid: eosGID)
            let eosNode = G2PNode(begin: size, end: size, romaji: [], gid: eosGID)
            initialEnd[0].append(0)
            initialBegin[size].append(1)
            self.nodes = [bosNode, eosNode]
            self.beginNodes = initialBegin
            self.endNodes = initialEnd
        }

        mutating func insert(begin: Int, end: Int, romaji: [UInt8], gid: Int) {
            let id = nodes.count
            nodes.append(
                G2PNode(
                    begin: begin,
                    end: end,
                    romaji: romaji,
                    gid: gid
                )
            )
            beginNodes[begin].append(id)
            endNodes[end].append(id)
        }

        @inline(__always)
        func hasEdge(from leftID: Int, to rightID: Int) -> Bool {
            ForeignToKana.isValidEdge(left: nodes[leftID].romaji, right: nodes[rightID].romaji)
        }

        @inline(__always)
        func isReachableFromBOS(_ id: Int) -> Bool {
            id == Self.bos || nodes[id].prev != nil
        }
    }

    @inline(__always)
    static func isValidEdge(left: [UInt8], right: [UInt8]) -> Bool {
        let a = left.last ?? 0
        let b = right.first ?? 0
        if b == UInt8(ascii: "-") {
            return RomajiToKana.isVowel(a)
        }
        if 0x61 <= a && a <= 0x7A && 0x61 <= b && b <= 0x7A {
            if ForeignToKanaTables.isInvalidBigram(leftIndex: Int(a - 0x61), rightIndex: Int(b - 0x61)) {
                return false
            }
        }
        return true
    }

    private static func romajiEntries(in g2pModel: G2PModel, for graphemeID: Int) -> [[UInt8]] {
        var cursor = Int(g2pModel.offsets[graphemeID + 0])
        let end = Int(g2pModel.offsets[graphemeID + 1])
        var entries: [[UInt8]] = []
        while cursor < end {
            var value: UInt32 = 0
            var shift: UInt32 = 0
            while true {
                let byte = g2pModel.encodedRomaji[cursor]
                cursor += 1
                value |= (UInt32(byte & 0x7F) << shift)
                if byte < 0x80 {
                    break
                }
                shift += 7
            }
            entries.append(g2pModel.romajiTable[Int(value)])
        }
        return entries
    }

    static func normalizeToken(_ token: String) -> String {
        token.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }

    func convertToken(_ token: String) -> String? {
        guard let g2pModel = g2p else {
            return nil
        }
        let normalized = Self.normalizeToken(token)
        let clusters = normalized.map { Array(String($0).utf8) }
        if clusters.isEmpty {
            return nil
        }
        let scalarCounts = normalized.map { $0.unicodeScalars.count }
        let totalScalars = scalarCounts.reduce(0, +)
        var graphemeToCodePoint = [0]
        for count in scalarCounts {
            graphemeToCodePoint.append(graphemeToCodePoint[graphemeToCodePoint.count - 1] + count)
        }

        var lattice = G2PLattice(size: totalScalars, eosGID: g2pModel.numSpellings)
        let utf8Bytes = Array(normalized.utf8)
        var graphemeToByte = [0]
        for cluster in clusters {
            graphemeToByte.append(graphemeToByte[graphemeToByte.count - 1] + cluster.count)
        }

        populateG2PLattice(
            &lattice,
            g2pModel: g2pModel,
            textBytes: utf8Bytes,
            graphemeToByte: graphemeToByte,
            graphemeToCodePoint: graphemeToCodePoint
        )
        scoreG2PNodes(
            &lattice,
            g2pModel: g2pModel,
            textBytes: utf8Bytes,
            clusters: clusters,
            graphemeToByte: graphemeToByte,
            graphemeToCodePoint: graphemeToCodePoint
        )

        guard let viterbiPath = decodeViterbi(&lattice, g2pModel: g2pModel) else {
            return nil
        }
        let joinedRomaji = viterbiPath.flatMap { lattice.nodes[$0].romaji }
        if let kana = RomajiToKana.convert(ArraySlice(joinedRomaji)) {
            return kana
        }
        guard let constrainedPath = constrainedDecode(lattice, g2pModel: g2pModel) else {
            return nil
        }
        let constrainedRomaji = constrainedPath.flatMap { lattice.nodes[$0].romaji }
        return RomajiToKana.convert(ArraySlice(constrainedRomaji))
    }

    private func populateG2PLattice(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        textBytes: [UInt8],
        graphemeToByte: [Int],
        graphemeToCodePoint: [Int]
    ) {
        var byteToGrapheme: [Int: Int] = [:]
        for (graphemeIndex, byteOffset) in graphemeToByte.enumerated() {
            byteToGrapheme[byteOffset] = graphemeIndex
        }
        let totalSize = lattice.size
        for graphemeIndex in 0..<(graphemeToByte.count - 1) {
            let beginByte = graphemeToByte[graphemeIndex]
            let beginCP = graphemeToCodePoint[graphemeIndex]
            let matches = textBytes[beginByte...].withUnsafeBytes { g2pModel.vocabulary.commonPrefixSearch($0) }
            for (byteLength, graphemeID) in matches where 0 < byteLength {
                guard let endGrapheme = byteToGrapheme[beginByte + byteLength] else {
                    continue
                }
                let endCP = graphemeToCodePoint[endGrapheme]
                for romaji in Self.romajiEntries(in: g2pModel, for: graphemeID) {
                    if beginCP == 0 && romaji.first == UInt8(ascii: "-") {
                        continue
                    }
                    let containsQuote = romaji.contains(UInt8(ascii: "'"))
                    if containsQuote {
                        if endCP != totalSize || romaji.last != UInt8(ascii: "'") {
                            continue
                        }
                    }
                    if containsQuote != true && endCP == totalSize && Self.isValidFinalRomaji(romaji.last ?? 0) != true {
                        continue
                    }
                    lattice.insert(
                        begin: beginCP,
                        end: endCP,
                        romaji: romaji,
                        gid: graphemeID
                    )
                }
            }
        }
    }

    @inline(__always)
    static func isValidFinalRomaji(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".") || RomajiToKana.isVowel(byte)
    }

    // MARK: G2PFeatureExtractor

    @inline(__always)
    private static func asciiLowerBit(_ byte: UInt8) -> UInt8 {
        byte | 0x20
    }

    @inline(__always)
    private static func isLatinVowel(_ cluster: ArraySlice<UInt8>) -> Bool {
        guard let head = cluster.first else {
            return false
        }
        return RomajiToKana.isVowel(asciiLowerBit(head))
    }

    @inline(__always)
    private static func isLatinConsonant(_ cluster: ArraySlice<UInt8>) -> Bool {
        guard let head = cluster.first else {
            return false
        }
        let lowered = asciiLowerBit(head)
        if lowered < 0x61 || 0x7A < lowered {
            return false
        }
        return RomajiToKana.isVowel(lowered) != true
    }

    @inline(__always)
    private static func phonologicalClass(_ cluster: ArraySlice<UInt8>) -> UInt8 {
        if isLatinVowel(cluster) {
            return UInt8(ascii: "V")
        }
        if isLatinConsonant(cluster) {
            return UInt8(ascii: "C")
        }
        return UInt8(ascii: "X")
    }

    static func estimateSyllableCount(_ textBytes: [UInt8]) -> Int {
        var count = 0
        var inVowelRun = false
        for rawByte in textBytes {
            let lowered = asciiLowerBit(rawByte)
            if RomajiToKana.isVowel(lowered) || lowered == UInt8(ascii: "y") {
                if inVowelRun != true {
                    count += 1
                    inVowelRun = true
                }
                continue
            }
            inVowelRun = false
        }
        if textBytes.last == UInt8(ascii: "e") {
            count -= 1
        }
        let byteCount = textBytes.count
        if 3 <= byteCount
            && textBytes[byteCount - 2] == UInt8(ascii: "l")
            && textBytes[byteCount - 1] == UInt8(ascii: "e")
            && RomajiToKana.isVowel(textBytes[byteCount - 3]) != true
            && textBytes[byteCount - 3] != UInt8(ascii: "y") {
            count += 1
        }
        return max(count, 0)
    }

    private static func formatSliceFeatureName(_ prefix: String, from: Int, to: Int) -> String {
        let fromText = if from < 0 { "-" + String(-1 * from) } else { String(from) }
        let toText = if to < 0 { "-" + String(-1 * to) } else { String(to) }
        return prefix + "(" + fromText + "," + toText + ")"
    }

    private func scoreG2PNodes(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        textBytes: [UInt8],
        clusters: [[UInt8]],
        graphemeToByte: [Int],
        graphemeToCodePoint: [Int]
    ) {
        let numGraphemes = clusters.count
        var codePointToGrapheme = Array(repeating: 0, count: lattice.size + 1)
        for gIndex in 0..<numGraphemes {
            for cp in graphemeToCodePoint[gIndex + 0]..<graphemeToCodePoint[gIndex + 1] {
                codePointToGrapheme[cp] = gIndex
            }
        }
        codePointToGrapheme[lattice.size] = numGraphemes

        let phonClasses = clusters.map { Self.phonologicalClass(ArraySlice($0)) }
        let syllables = Self.estimateSyllableCount(textBytes)
        let syllableFeatureName = if syllables < 6 {
            "GR+SYL_LEN[" + String(syllables) + "]"
        } else {
            "GR+SYL_LEN[6+]"
        }

        let leftContext = 4
        let rightContext = 5
        let maxWindow = 6

        for nodeID in 2..<lattice.nodes.count {
            let node = lattice.nodes[nodeID]
            let beginG = codePointToGrapheme[node.begin]
            let endG = codePointToGrapheme[node.end]
            var accumulator = FeatureScoreAccumulator(indexer: g2pModel.indexer)

            func addG2PFeature(_ name: String, parts: [ArraySlice<UInt8>]) {
                var key = Array(name.utf8)
                key.append(UInt8(ascii: "="))
                for (partIndex, slice) in parts.enumerated() {
                    if 0 < partIndex {
                        key.append(UInt8(ascii: "/"))
                    }
                    key.append(contentsOf: slice)
                }
                accumulator.addWeight(1.0, key: key)
            }

            let graphemeBytes = textBytes[graphemeToByte[beginG]..<graphemeToByte[endG]]
            var grPair = Array(graphemeBytes)
            grPair.append(UInt8(ascii: "|"))
            grPair.append(contentsOf: node.romaji)
            addG2PFeature(syllableFeatureName, parts: [grPair[...]])

            let leftSize = min(leftContext, beginG)
            let rightSize = min(rightContext, numGraphemes - endG)

            for leftLen in 0...leftSize {
                for rightLen in 0...rightSize {
                    if maxWindow < (leftLen + rightLen) {
                        break
                    }
                    let isBegin = leftLen == leftSize
                    let isEnd = rightLen == rightSize
                    if (isBegin || isEnd) && 4 < (leftLen + rightLen) {
                        break
                    }
                    if leftLen == 2 && rightLen == 2 {
                        continue
                    }
                    let name = Self.formatSliceFeatureName("G", from: -1 * leftLen, to: rightLen)
                    var value = Array(textBytes[graphemeToByte[beginG - leftLen]..<graphemeToByte[beginG]])
                    value.append(UInt8(ascii: "["))
                    value.append(contentsOf: grPair)
                    value.append(UInt8(ascii: "]"))
                    value.append(contentsOf: textBytes[graphemeToByte[endG]..<graphemeToByte[endG + rightLen]])
                    addG2PFeature(name, parts: [value[...]])
                    if isBegin {
                        addG2PFeature("^" + name, parts: [value[...]])
                    }
                    if isEnd {
                        addG2PFeature(name + "$", parts: [value[...]])
                    }
                }
            }

            if (endG + 2) <= numGraphemes {
                var value = clusters[endG + 1]
                value.append(UInt8(ascii: "/"))
                value.append(contentsOf: grPair)
                addG2PFeature("G(2)", parts: [value[...]])
            }

            let phonBefore = phonClasses[0..<beginG]
            let phonAfter = phonClasses[endG...]
            for leftLen in 0...min(leftSize, 2) {
                for rightLen in 0...min(rightSize, 4) {
                    if 5 < (leftLen + rightLen) {
                        break
                    }
                    let isBegin = leftLen == leftSize
                    let isEnd = rightLen == rightSize
                    if (isBegin || isEnd) && 4 < (leftLen + rightLen) {
                        break
                    }
                    if leftLen == 0 && rightLen == 0 {
                        continue
                    }
                    let name = Self.formatSliceFeatureName("C", from: -1 * leftLen, to: rightLen)
                    var value = Array(phonBefore.suffix(leftLen))
                    value.append(UInt8(ascii: "["))
                    value.append(contentsOf: grPair)
                    value.append(UInt8(ascii: "]"))
                    value.append(contentsOf: phonAfter.prefix(rightLen))
                    addG2PFeature(name, parts: [value[...]])
                    if isBegin {
                        addG2PFeature("^" + name, parts: [value[...]])
                    }
                    if isEnd {
                        addG2PFeature(name + "$", parts: [value[...]])
                    }
                }
            }

            if 0 <= (beginG - 2) {
                var value = [phonClasses[beginG - 2]]
                value.append(UInt8(ascii: "/"))
                value.append(contentsOf: grPair)
                addG2PFeature("C(-2)", parts: [value[...]])
            }

            if (endG + 1) < numGraphemes {
                let nextCluster = clusters[endG + 0]
                if Self.isLatinVowel(graphemeBytes)
                    && nextCluster.isEmpty != true
                    && nextCluster == clusters[endG + 1]
                    && Self.isLatinConsonant(nextCluster[...]) {
                    addG2PFeature("GR+V_DBL_C", parts: [grPair[...]])
                }
            }

            var currentVowelCluster: [UInt8]? = nil
            for gIdx in beginG..<endG where Self.isLatinVowel(clusters[gIdx][...]) {
                currentVowelCluster = clusters[gIdx]
                break
            }
            if let currentVowel = currentVowelCluster {
                var prevVowel: [UInt8] = []
                var backIdx = beginG - 1
                while max(0, beginG - 5) <= backIdx {
                    if Self.isLatinVowel(clusters[backIdx][...]) {
                        prevVowel = clusters[backIdx]
                        break
                    }
                    backIdx -= 1
                }
                addG2PFeature("V_L", parts: [prevVowel[...], currentVowel[...]])

                var nextVowel: [UInt8] = []
                for fwdIdx in endG..<min(endG + 5, numGraphemes) where Self.isLatinVowel(clusters[fwdIdx][...]) {
                    nextVowel = clusters[fwdIdx]
                    break
                }
                addG2PFeature("V_R", parts: [currentVowel[...], nextVowel[...]])
                addG2PFeature("V_LR", parts: [prevVowel[...], currentVowel[...], nextVowel[...]])
            }

            let romajiShape: [UInt8] = node.romaji.map { byte in
                if byte == UInt8(ascii: "-") || byte == UInt8(ascii: "'") || byte == UInt8(ascii: ".") {
                    return byte
                }
                if RomajiToKana.isVowel(byte) {
                    return UInt8(ascii: "V")
                }
                return UInt8(ascii: "C")
            }
            addG2PFeature("R_SHAPE", parts: [romajiShape[...]])

            var environment = Array(phonBefore.suffix(1))
            environment.append(UInt8(ascii: "["))
            if graphemeBytes.isEmpty != true {
                environment.append(Self.phonologicalClass(graphemeBytes))
            }
            environment.append(UInt8(ascii: "]"))
            environment.append(contentsOf: phonAfter.prefix(2))
            addG2PFeature("R_SHAPE+ENV", parts: [romajiShape[...], environment[...]])

            lattice.nodes[nodeID].score = accumulator.score
        }
    }

    // MARK: Viterbi and A* Constrained Search

    @inline(__always)
    private static func edgeScore(
        _ lattice: G2PLattice,
        g2pModel: G2PModel,
        from leftID: Int,
        to rightID: Int
    ) -> Float {
        let edgeOffset = (lattice.nodes[leftID].gid * (g2pModel.numSpellings + 1)) + lattice.nodes[rightID].gid
        return lattice.nodes[rightID].score + g2pModel.edgeWeights[edgeOffset]
    }

    private func selectBestPredecessor(
        _ lattice: inout G2PLattice,
        g2pModel: G2PModel,
        for rightID: Int
    ) {
        lattice.nodes[rightID].prev = nil
        var bestPredecessor: Int? = nil
        var bestScore: Float = 0
        for leftID in lattice.endNodes[lattice.nodes[rightID].begin] {
            if lattice.hasEdge(from: leftID, to: rightID) != true || lattice.isReachableFromBOS(leftID) != true {
                continue
            }
            let candidate = lattice.nodes[leftID].backtrace + Self.edgeScore(
                lattice,
                g2pModel: g2pModel,
                from: leftID,
                to: rightID
            )
            if bestPredecessor == nil || bestScore < candidate {
                bestPredecessor = leftID
                bestScore = candidate
            }
        }
        if let chosen = bestPredecessor {
            lattice.nodes[rightID].prev = chosen
            lattice.nodes[rightID].backtrace = bestScore
        }
    }

    private func decodeViterbi(_ lattice: inout G2PLattice, g2pModel: G2PModel) -> [Int]? {
        for endPos in 0...lattice.size {
            for rightID in lattice.endNodes[endPos] where rightID != G2PLattice.bos {
                selectBestPredecessor(&lattice, g2pModel: g2pModel, for: rightID)
            }
        }
        selectBestPredecessor(&lattice, g2pModel: g2pModel, for: G2PLattice.eos)

        var reversedPath: [Int] = []
        var cursor = lattice.nodes[G2PLattice.eos].prev
        while let nodeID = cursor, lattice.nodes[nodeID].prev != nil {
            reversedPath.append(nodeID)
            cursor = lattice.nodes[nodeID].prev
        }
        if reversedPath.isEmpty || lattice.nodes[reversedPath[reversedPath.count - 1]].prev != G2PLattice.bos {
            return nil
        }
        return reversedPath.reversed()
    }

    private func computeUnreachableNodes(_ lattice: G2PLattice) -> Set<Int> {
        var unreachable = Set<Int>()
        for endPos in 0...lattice.size {
            for rightID in lattice.endNodes[endPos] where rightID != G2PLattice.bos {
                let hasValidLeft = lattice.endNodes[lattice.nodes[rightID].begin].contains { leftID in
                    lattice.hasEdge(from: leftID, to: rightID) && unreachable.contains(leftID) != true
                }
                if hasValidLeft != true {
                    unreachable.insert(rightID)
                }
            }
        }
        let eosReachable = lattice.endNodes[lattice.size].contains { leftID in
            lattice.hasEdge(from: leftID, to: G2PLattice.eos) && unreachable.contains(leftID) != true
        }
        if eosReachable != true {
            unreachable.insert(G2PLattice.eos)
        }

        var endPos = lattice.size
        while 0 <= endPos {
            for leftID in lattice.endNodes[endPos].reversed() {
                let hasValidRight = lattice.beginNodes[lattice.nodes[leftID].end].contains { rightID in
                    unreachable.contains(rightID) != true && lattice.hasEdge(from: leftID, to: rightID)
                }
                if hasValidRight != true {
                    unreachable.insert(leftID)
                }
            }
            endPos -= 1
        }
        return unreachable
    }

    private struct SearchState: Hashable {
        var node: Int
        var prefix: [UInt8]
    }

    private struct HypothesisRecord {
        let node: Int
        let nextIndex: Int
        let prefix: [UInt8]
        let fx: Float
        let gx: Float
    }

    private struct HeapEntry {
        let arenaIndex: Int
        let fx: Float
    }

    private struct HypothesisMaxHeap {
        private var entries: [HeapEntry]

        init() {
            self.entries = []
        }

        @inline(__always)
        func count() -> Int {
            entries.count
        }

        mutating func push(_ entry: HeapEntry) {
            entries.append(entry)
            var hole = entries.count - 1
            var parent = (hole - 1) / 2
            while 0 < hole && entries[parent].fx < entry.fx {
                entries[hole] = entries[parent]
                hole = parent
                parent = (hole - 1) / 2
            }
            entries[hole] = entry
        }

        mutating func pop() -> HeapEntry? {
            if entries.isEmpty {
                return nil
            }
            let top = entries[0]
            let last = entries.removeLast()
            if entries.isEmpty {
                return top
            }
            let length = entries.count
            var hole = 0
            var child = hole
            while child < ((length - 1) / 2) {
                child = 2 * (child + 1)
                if entries[child].fx < entries[child - 1].fx {
                    child -= 1
                }
                entries[hole] = entries[child]
                hole = child
            }
            if (length % 2) == 0 && child == ((length - 2) / 2) {
                child = 2 * (child + 1)
                entries[hole] = entries[child - 1]
                hole = child - 1
            }
            var parent = (hole - 1) / 2
            while 0 < hole && entries[parent].fx < last.fx {
                entries[hole] = entries[parent]
                hole = parent
                parent = (hole - 1) / 2
            }
            entries[hole] = last
            return top
        }

        mutating func shrink(to maxCount: Int) {
            var kept: [HeapEntry] = []
            while kept.count < maxCount, let top = pop() {
                kept.append(top)
            }
            entries.removeAll(keepingCapacity: true)
            for item in kept {
                push(item)
            }
        }
    }

    private func constrainedDecode(_ lattice: G2PLattice, g2pModel: G2PModel) -> [Int]? {
        let unreachable = computeUnreachableNodes(lattice)
        if unreachable.contains(G2PLattice.eos) || lattice.nodes[G2PLattice.eos].prev == nil {
            return nil
        }

        var arena: [HypothesisRecord] = []
        var agenda = HypothesisMaxHeap()
        var closed = Set<SearchState>()

        let eosScore = lattice.nodes[G2PLattice.eos].backtrace
        arena.append(
            HypothesisRecord(
                node: G2PLattice.eos,
                nextIndex: -1,
                prefix: [],
                fx: eosScore,
                gx: eosScore
            )
        )
        agenda.push(HeapEntry(arenaIndex: 0, fx: eosScore))

        while let topEntry = agenda.pop() {
            let top = arena[topEntry.arenaIndex]
            if closed.insert(SearchState(node: top.node, prefix: top.prefix)).inserted != true {
                continue
            }
            if top.node == G2PLattice.bos {
                var path: [Int] = []
                var linkIndex = top.nextIndex
                while 0 <= linkIndex && 0 <= arena[linkIndex].nextIndex {
                    path.append(arena[linkIndex].node)
                    linkIndex = arena[linkIndex].nextIndex
                }
                return path
            }

            for leftID in lattice.endNodes[lattice.nodes[top.node].begin] {
                if lattice.hasEdge(from: leftID, to: top.node) != true
                    || unreachable.contains(leftID)
                    || lattice.isReachableFromBOS(leftID) != true {
                    continue
                }
                if Self.maxConstrainedHypotheses <= arena.count {
                    return nil
                }
                guard let nextPrefix = Self.transitionPrefix(
                    romaji: lattice.nodes[leftID].romaji,
                    isStartOfText: lattice.nodes[leftID].begin == 0,
                    existingPrefix: top.prefix
                ) else {
                    continue
                }
                if closed.contains(SearchState(node: leftID, prefix: nextPrefix)) {
                    continue
                }
                let gx = Self.edgeScore(
                    lattice,
                    g2pModel: g2pModel,
                    from: leftID,
                    to: top.node
                ) + top.gx
                let fx = lattice.nodes[leftID].backtrace + gx
                let newIndex = arena.count
                arena.append(
                    HypothesisRecord(
                        node: leftID,
                        nextIndex: topEntry.arenaIndex,
                        prefix: nextPrefix,
                        fx: fx,
                        gx: gx
                    )
                )
                agenda.push(HeapEntry(arenaIndex: newIndex, fx: fx))
            }

            if 100_000 <= agenda.count() {
                agenda.shrink(to: 512)
            }
        }
        return nil
    }

    private static func truncatedPrepend(into prefix: inout [UInt8], from slice: inout ArraySlice<UInt8>) {
        let count = min(slice.count, prefixBufferSize - prefix.count)
        prefix = Array(slice.suffix(count)) + prefix
        slice = slice.dropLast(count)
    }

    static func transitionPrefix(
        romaji: [UInt8],
        isStartOfText: Bool,
        existingPrefix: [UInt8]
    ) -> [UInt8]? {
        var prefix = existingPrefix
        var toPrepend = romaji[...]
        truncatedPrepend(into: &prefix, from: &toPrepend)

        var threshold = RomajiToKana.maxKeyLength + 1
        if let first = prefix.first, RomajiToKana.isGeminatable(first) {
            threshold += 1
        }
        while threshold <= prefix.count {
            let unambiguousLength = longestUnambiguousSuffix(prefix)
            if unambiguousLength == 0 {
                if isStartOfText && toPrepend.isEmpty {
                    break
                }
                return nil
            }
            if RomajiToKana.canConvert(prefix.suffix(unambiguousLength)) != true {
                return nil
            }
            prefix.removeLast(unambiguousLength)
            if toPrepend.isEmpty != true {
                truncatedPrepend(into: &prefix, from: &toPrepend)
            }
        }
        if toPrepend.isEmpty != true {
            return nil
        }
        if isStartOfText {
            if RomajiToKana.canConvert(prefix[...]) != true {
                return nil
            }
            return []
        }
        return prefix
    }

    static func longestUnambiguousSuffix(_ bytes: [UInt8]) -> Int {
        var suffixLength = 1
        while suffixLength < bytes.count {
            let cut = bytes.count - suffixLength
            var ambiguous = false
            if bytes[cut - 1] == bytes[cut] && RomajiToKana.isGeminatable(bytes[cut]) {
                ambiguous = true
            }
            if ambiguous != true {
                let maxCheck = min(cut, RomajiToKana.maxKeyLength - 1)
                var spanLen = 1
                while spanLen <= maxCheck {
                    if RomajiToKana.isKeyPrefix(bytes[(cut - spanLen)..<(cut + 1)]) {
                        ambiguous = true
                        break
                    }
                    spanLen += 1
                }
            }
            if ambiguous != true {
                return suffixLength
            }
            suffixLength += 1
        }
        return 0
    }
}
