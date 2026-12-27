// Ported from google/mecari (Apache License 2.0).

/// Single token along the decoded Viterbi best path.
public struct MecariToken: Equatable, Sendable {
    public let surface: String
    public let subwordPronunciations: [String]
    public let hasPrecedingSpace: Bool

    public init(
        surface: String,
        subwordPronunciations: [String],
        hasPrecedingSpace: Bool
    ) {
        self.surface = surface
        self.subwordPronunciations = subwordPronunciations
        self.hasPrecedingSpace = hasPrecedingSpace
    }

    /// Returns the concatenated Hiragana reading omitting silence (`sil-*`), unknown (`*`), and empty (`∅`) markers.
    public func reading() -> String {
        var joined = ""
        for pron in subwordPronunciations
        where pron.isEmpty != true && SpecialPron.isSpecial(pron) != true {
            for scalar in pron.unicodeScalars where scalar.value != 0x20 {
                joined.unicodeScalars.append(scalar)
            }
        }
        return joined
    }
}

/// Japanese pronunciation, reading, and Tenji analyzer (`JapaneseModelLinearPronOnlyData`, `MJL0`).
public struct MecariAnalyzer: Sendable {
    private let file: MappedFile
    private let modelOutputType: MecariOutputType
    private let lexicon: Lexicon
    private let features: FeatureExtractor
    private let suffixWords: SuffixWordVerbalizer?
    private let money: MonetaryData?
    private let foreignToKana: ForeignToKana?

    /// Memory-maps a local `MJL0` model binary (`mecari_prons.bin`, `mecari_readings.bin`, or `mecari_tenji.bin`).
    public init(modelPath: String) throws {
        let mapped = try MappedFile(path: modelPath)
        guard FlatTable.identifier(of: mapped.bytes) == "MJL0" else {
            throw MecariError.invalidModelFormat("expected MJL0 file identifier")
        }
        let root = FlatTable.root(of: mapped.bytes)
        guard let populatorTable = root.nestedRoot(0),
              let dictionaryTable = populatorTable.nestedRoot(5),
              let scorerTable = root.nestedRoot(1) else {
            throw MecariError.invalidModelFormat("missing required MJL0 populator/dictionary/scorer sections")
        }
        let rawOutputType = populatorTable.uint8(6)
        guard let parsedOutputType = MecariOutputType(rawValue: rawOutputType) else {
            throw MecariError.invalidModelFormat("unsupported output_type \(rawOutputType)")
        }

        let loadedSuffixWords: SuffixWordVerbalizer? = if let suffixTable = populatorTable.nestedRoot(1) {
            try SuffixWordVerbalizer(table: suffixTable)
        } else {
            nil
        }
        let loadedMoney: MonetaryData? = if let moneyTable = populatorTable.nestedRoot(3) {
            try MonetaryData(table: moneyTable)
        } else {
            nil
        }
        let loadedForeignToKana: ForeignToKana? = if let foreignTable = populatorTable.nestedRoot(7) {
            try ForeignToKana(table: foreignTable)
        } else {
            nil
        }

        self.file = mapped
        self.modelOutputType = parsedOutputType
        self.lexicon = try Lexicon(table: dictionaryTable)
        self.features = try FeatureExtractor(table: scorerTable)
        self.suffixWords = loadedSuffixWords
        self.money = loadedMoney
        self.foreignToKana = loadedForeignToKana
    }

    /// Returns the output representation predicted by the loaded model (`.pronunciation`, `.reading`, or `.tenji`).
    public func outputType() -> MecariOutputType {
        modelOutputType
    }

    /// Analyzes a single line of text and returns the Viterbi best-path tokens.
    public func analyze(_ line: String) -> [MecariToken] {
        let normalized = InputNormalization.normalize(line)
        if normalized.isEmpty {
            return []
        }
        var lattice = buildScoredLattice(normalized)
        let bestIds = lattice.decode()
        return bestIds.map { nodeId in
            let node = lattice.nodes[nodeId]
            return MecariToken(
                surface: lattice.surface(of: nodeId),
                subwordPronunciations: node.parts.map(\.pron),
                hasPrecedingSpace: node.surfaceBegin != node.begin
            )
        }
    }

    /// Formats every lattice node, score, best-path flag, and matched feature key for C++ reference comparison.
    package func dumpLattice(_ line: String) -> String {
        let normalized = InputNormalization.normalize(line)
        if normalized.isEmpty {
            return "#S\t\n"
        }
        var lattice = buildScoredLattice(normalized)
        let bestSet = Set(lattice.decode())
        let global = features.analyzeGlobal(lattice)
        var output = "#S\t\(normalized)\n"
        for begin in 0..<lattice.size() {
            for nodeId in lattice.beginNodes[begin] {
                let node = lattice.nodes[nodeId]
                var collector = FeatureDebugCollector(indexer: features.indexer)
                features.populateFeatures(
                    in: lattice,
                    nodeId: nodeId,
                    global: global,
                    into: &collector
                )
                let pronText = node.parts.map(\.pron).joined(separator: " ")
                let onBestPath = if bestSet.contains(nodeId) { 1 } else { 0 }
                output += "N\t\(node.begin)\t\(node.end)\t\(lattice.surface(of: nodeId))\t\(pronText)\t\(node.score)\t\(onBestPath)\n"
                for keyLine in collector.matchedKeys {
                    output += "F\t\(keyLine)\n"
                }
            }
        }
        return output
    }

    private func buildScoredLattice(_ normalized: String) -> Lattice {
        let initialLattice = Lattice(MecariText(normalized))
        var populator = Populator(
            lattice: initialLattice,
            outputType: modelOutputType,
            lexicon: lexicon,
            suffixWords: suffixWords,
            money: money,
            foreignToKana: foreignToKana
        )
        populator.populateAll()
        var populatedLattice = populator.lattice
        features.scoreAll(&populatedLattice)
        return populatedLattice
    }
}
