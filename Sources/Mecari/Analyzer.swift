// Ported from google/mecari (Apache License 2.0).

/// Single token along the decoded Viterbi best path.
public struct MecariToken: Equatable, Sendable {
    public let surface: String
    public let subwords: [MecariSubword]
    public let subwordPronunciations: [String]
    public let hasPrecedingSpace: Bool

    public init(
        surface: String,
        subwordPronunciations: [String],
        hasPrecedingSpace: Bool
    ) {
        self.surface = surface
        self.subwords = subwordPronunciations.map {
            MecariSubword(pronunciation: $0, pitchAccent: nil)
        }
        self.subwordPronunciations = subwordPronunciations
        self.hasPrecedingSpace = hasPrecedingSpace
    }

    public init(
        surface: String,
        subwords: [MecariSubword],
        hasPrecedingSpace: Bool
    ) {
        self.surface = surface
        self.subwords = subwords
        self.subwordPronunciations = subwords.map(\.pronunciation)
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

/// Ranked Hiragana reading candidate and total linear lattice path score.
public struct MecariCandidate: Equatable, Sendable {
    public let reading: String
    public let score: Float

    public init(
        reading: String,
        score: Float
    ) {
        self.reading = reading
        self.score = score
    }
}

/// Japanese pronunciation, reading, Tenji, and pitch-accent analyzer (`MJL0` and `MJLL`).
public struct MecariAnalyzer: Sendable {
    private let file: MappedFile
    private let modelOutputType: MecariOutputType
    private let lexicon: Lexicon
    private let features: FeatureExtractor
    private let accentScorer: AccentScorer?
    private let suffixWords: SuffixWordVerbalizer?
    private let money: MonetaryData?
    private let timeZoneData: TimeZoneData?
    private let foreignToKana: ForeignToKana

    /// Memory-maps a local `MJL0` (`mecari_prons.bin`, `mecari_readings.bin`, `mecari_tenji.bin`) or `MJLL` (`mecari_prons_pitch.bin`, `mecari_readings_pitch.bin`) model binary.
    public init(modelPath: String) throws {
        let mapped = try MappedFile(path: modelPath)
        let identifier = FlatTable.identifier(of: mapped.bytes)
        guard identifier == "MJL0" || identifier == "MJLL" else {
            throw MecariError.invalidModelFormat("expected MJL0 or MJLL file identifier")
        }
        let root = FlatTable.root(of: mapped.bytes)
        guard let populatorTable = root.nestedRoot(0),
              let dictionaryTable = populatorTable.nestedRoot(5),
              let scorerTable = root.nestedRoot(1) else {
            throw MecariError.invalidModelFormat("missing required populator/dictionary/scorer sections")
        }
        let rawOutputType = populatorTable.uint8(6)
        guard let parsedOutputType = MecariOutputType(rawValue: rawOutputType) else {
            throw MecariError.invalidModelFormat("unsupported output_type \(rawOutputType)")
        }

        let loadedAccentScorer: AccentScorer?
        if identifier == "MJLL" {
            guard let accentTable = root.nestedRoot(2) else {
                throw MecariError.invalidModelFormat("missing MJLL accent_scorer section")
            }
            loadedAccentScorer = try AccentScorer(table: accentTable)
        } else {
            loadedAccentScorer = nil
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
        let loadedTimeZones: TimeZoneData? = if let tzTable = populatorTable.nestedRoot(4) {
            try TimeZoneData(table: tzTable)
        } else {
            nil
        }
        let loadedForeignToKana: ForeignToKana = if let foreignTable = populatorTable.nestedRoot(7) {
            try ForeignToKana(table: foreignTable)
        } else {
            ForeignToKana.withoutModelData()
        }

        self.file = mapped
        self.modelOutputType = parsedOutputType
        self.lexicon = try Lexicon(table: dictionaryTable)
        self.features = try FeatureExtractor(table: scorerTable)
        self.accentScorer = loadedAccentScorer
        self.suffixWords = loadedSuffixWords
        self.money = loadedMoney
        self.timeZoneData = loadedTimeZones
        self.foreignToKana = loadedForeignToKana
    }

    /// Returns the output representation predicted by the loaded model (`.pronunciation`, `.reading`, or `.tenji`).
    public func outputType() -> MecariOutputType {
        modelOutputType
    }

    /// Returns true when the loaded model includes a pitch-accent scorer (`MJLL`).
    public func hasPitchAccent() -> Bool {
        accentScorer != nil
    }

    /// Analyzes a single line of text and returns the Viterbi best-path tokens (with pitch accents populated for `MJLL` models).
    public func analyze(_ line: String) -> [MecariToken] {
        let normalized = InputNormalization.normalize(line)
        if normalized.isEmpty {
            return []
        }
        var lattice = buildScoredLatticeForAnalyze(normalized)
        let bestIDs = lattice.decode()
        if let scorer = accentScorer {
            let predictedAccents = scorer.predictAccents(
                in: lattice,
                bestNodeIDs: bestIDs,
                suffixWords: suffixWords
            )
            var output: [MecariToken] = []
            output.reserveCapacity(bestIDs.count)
            for (nodeIdx, nodeID) in bestIDs.enumerated() {
                let node = lattice.nodes[nodeID]
                let accentsForNode = predictedAccents[nodeIdx]
                var subwords: [MecariSubword] = []
                subwords.reserveCapacity(node.parts.count)
                for (partIdx, part) in node.parts.enumerated() {
                    subwords.append(
                        MecariSubword(
                            pronunciation: part.pron,
                            pitchAccent: accentsForNode[partIdx]
                        )
                    )
                }
                output.append(
                    MecariToken(
                        surface: lattice.surface(of: nodeID),
                        subwords: subwords,
                        hasPrecedingSpace: node.surfaceBegin != node.begin
                    )
                )
            }
            return output
        }

        return bestIDs.map { nodeID in
            let node = lattice.nodes[nodeID]
            return MecariToken(
                surface: lattice.surface(of: nodeID),
                subwordPronunciations: node.parts.map(\.pron),
                hasPrecedingSpace: node.surfaceBegin != node.begin
            )
        }
    }

    /// Enumerates up to `maxCount` distinct Hiragana reading candidates from the scored lattice in descending path-score order.
    public func analyzeCandidates(
        _ line: String,
        maxCount: Int
    ) -> [MecariCandidate] {
        if maxCount <= 0 {
            return []
        }
        let normalized = InputNormalization.normalize(line)
        if normalized.isEmpty {
            return []
        }
        let lattice = buildFullyScoredLattice(normalized)
        return lattice.decodeCandidates(maxCount: maxCount)
    }

    /// Formats every lattice node, score, best-path flag, and matched feature key for C++ reference comparison.
    package func dumpLattice(_ line: String) -> String {
        let normalized = InputNormalization.normalize(line)
        if normalized.isEmpty {
            return "#S\t\n"
        }
        var lattice = buildFullyScoredLattice(normalized)
        let bestSet = Set(lattice.decode())
        let global = features.analyzeGlobal(lattice)
        var output = "#S\t\(normalized)\n"
        for begin in 0..<lattice.size() {
            for nodeID in lattice.beginNodes[begin] {
                let node = lattice.nodes[nodeID]
                var collector = FeatureDebugCollector(indexer: features.indexer)
                features.populateFeatures(
                    in: lattice,
                    nodeID: nodeID,
                    global: global,
                    into: &collector
                )
                let pronText = node.parts.map(\.pron).joined(separator: " ")
                let onBestPath = if bestSet.contains(nodeID) { 1 } else { 0 }
                output += "N\t\(node.begin)\t\(node.end)\t\(lattice.surface(of: nodeID))\t\(pronText)\t\(node.score)\t\(onBestPath)\n"
                for keyLine in collector.matchedKeys {
                    output += "F\t\(keyLine)\n"
                }
            }
        }
        return output
    }

    private func buildPopulatedLattice(_ normalized: String) -> Lattice {
        let initialLattice = Lattice(MecariText(normalized))
        var populator = Populator(
            lattice: initialLattice,
            outputType: modelOutputType,
            lexicon: lexicon,
            suffixWords: suffixWords,
            money: money,
            timeZoneData: timeZoneData,
            foreignToKana: foreignToKana
        )
        populator.populateAll()
        return populator.lattice
    }

    private func buildScoredLatticeForAnalyze(_ normalized: String) -> Lattice {
        var populatedLattice = buildPopulatedLattice(normalized)
        features.scoreAmbiguous(&populatedLattice)
        return populatedLattice
    }

    private func buildFullyScoredLattice(_ normalized: String) -> Lattice {
        var populatedLattice = buildPopulatedLattice(normalized)
        features.scoreAll(&populatedLattice)
        return populatedLattice
    }
}
