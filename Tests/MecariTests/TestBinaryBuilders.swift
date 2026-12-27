@testable import Mecari

/// In-memory binary encoders for constructing self-contained FlatBuffers, Elias-Fano, ShrunkArray, MARISA v0.2, and Mecari model fixtures in unit tests.
enum TestBinaryBuilders {
    static func appendUInt16LE(_ value: UInt16, to bytes: inout [UInt8]) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    static func appendUInt32LE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    static func appendUInt64LE(_ value: UInt64, to bytes: inout [UInt8]) {
        for shiftIndex in 0..<8 {
            let shift = UInt64(8 * shiftIndex)
            bytes.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    static func appendVarint(_ initial: UInt64, to bytes: inout [UInt8]) {
        var value = initial
        while 0x80 <= value {
            bytes.append(UInt8(truncatingIfNeeded: (value & 0x7F) | 0x80))
            value >>= 7
        }
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    static func setBit(_ bitIndex: Int, in bytes: inout [UInt8]) {
        let byteIndex = bitIndex >> 3
        let bitOffset = UInt8(bitIndex & 7)
        bytes[byteIndex] |= (UInt8(1) << bitOffset)
    }

    static func writeBits(_ value: UInt64, bitOffset: Int, width: Int, into bytes: inout [UInt8]) {
        for index in 0..<width {
            let bit = (value >> UInt64(index)) & 1
            if bit == 1 {
                setBit(bitOffset + index, in: &bytes)
            }
        }
    }

    /// Encodes a sorted `UInt64` sequence in gloop Elias-Fano v2 layout.
    static func encodeEliasFano(_ values: [UInt64], lowBitWidth: Int) -> [UInt8] {
        var out: [UInt8] = []
        appendVarint(2, to: &out)
        appendVarint(0, to: &out)
        let count = values.count
        let maxValue = values.last ?? 0
        appendVarint(UInt64(count), to: &out)
        appendVarint(maxValue, to: &out)
        appendVarint(UInt64(lowBitWidth), to: &out)
        if count == 0 {
            return out
        }

        let zeroBits = if lowBitWidth == 64 { 0 } else { Int(maxValue >> UInt64(lowBitWidth)) }
        let highBitCount = count + zeroBits + 1
        var highBytes = [UInt8](repeating: 0, count: (highBitCount + 7) / 8)
        var lowBytes = [UInt8](repeating: 0, count: ((count * lowBitWidth) + 7) / 8)
        let lowMask: UInt64 = if lowBitWidth == 0 {
            0
        } else {
            if lowBitWidth == 64 { UInt64.max } else { (UInt64(1) << UInt64(lowBitWidth)) - 1 }
        }

        for (index, value) in values.enumerated() {
            let highPart = if lowBitWidth == 64 { 0 } else { Int(value >> UInt64(lowBitWidth)) }
            setBit(highPart + index, in: &highBytes)
            if 0 < lowBitWidth {
                writeBits(
                    value & lowMask,
                    bitOffset: index * lowBitWidth,
                    width: lowBitWidth,
                    into: &lowBytes
                )
            }
        }

        out.append(contentsOf: highBytes)
        out.append(contentsOf: lowBytes)
        return out
    }

    /// Encodes a single-level MARISA v0.2 trie from arbitrary UTF-8 keys.
    static func encodeMarisaTrie(_ keys: [String]) -> [UInt8] {
        encodeMarisaTrieBytes(keys.map { Array($0.utf8) })
    }

    /// Encodes a single-level MARISA v0.2 trie from arbitrary raw byte sequences.
    static func encodeMarisaTrieBytes(_ keys: [[UInt8]]) -> [UInt8] {
        struct TrieNode {
            var byteLabel: UInt8
            var isTerminal: Bool
            var children: [(UInt8, Int)]
        }

        var trieNodes: [TrieNode] = [
            TrieNode(
                byteLabel: 0,
                isTerminal: false,
                children: []
            )
        ]

        for key in keys {
            var current = 0
            for byte in key {
                if let existing = trieNodes[current].children.first(where: { $0.0 == byte }) {
                    current = existing.1
                } else {
                    let nextId = trieNodes.count
                    trieNodes.append(
                        TrieNode(
                            byteLabel: byte,
                            isTerminal: false,
                            children: []
                        )
                    )
                    trieNodes[current].children.append((byte, nextId))
                    trieNodes[current].children.sort { $0.0 < $1.0 }
                    current = nextId
                }
            }
            trieNodes[current].isTerminal = true
        }

        var bfsOrder: [Int] = [0]
        var queueIndex = 0
        while queueIndex < bfsOrder.count {
            let oldId = bfsOrder[queueIndex]
            queueIndex += 1
            for child in trieNodes[oldId].children {
                bfsOrder.append(child.1)
            }
        }

        let nodeCount = bfsOrder.count
        let numL1Nodes = trieNodes[0].children.count

        var loudsBits: [Bool] = [true, false]
        var terminalBits: [Bool] = []
        var bases: [UInt8] = []
        var terminalOnes = 0

        for bfsId in 0..<nodeCount {
            let node = trieNodes[bfsOrder[bfsId]]
            bases.append(node.byteLabel)
            terminalBits.append(node.isTerminal)
            if node.isTerminal {
                terminalOnes += 1
            }
            for _ in 0..<node.children.count {
                loudsBits.append(true)
            }
            loudsBits.append(false)
        }

        func appendMarisaVector(_ payload: [UInt8], to out: inout [UInt8]) {
            appendUInt64LE(UInt64(payload.count), to: &out)
            out.append(contentsOf: payload)
            let padding = (8 - (payload.count % 8)) % 8
            for _ in 0..<padding {
                out.append(0)
            }
        }

        func appendMarisaBitVector(_ bits: [Bool], onesCount: Int, to out: inout [UInt8]) {
            let wordCount = (bits.count + 63) / 64
            var unitBytes = [UInt8](repeating: 0, count: wordCount * 8)
            for (index, bit) in bits.enumerated() where bit {
                setBit(index, in: &unitBytes)
            }
            appendMarisaVector(unitBytes, to: &out)
            appendUInt32LE(UInt32(bits.count), to: &out)
            appendUInt32LE(UInt32(onesCount), to: &out)
            appendMarisaVector([], to: &out)
            appendMarisaVector([], to: &out)
            appendMarisaVector([], to: &out)
        }

        var out = Array("We love Marisa.".utf8) + [0]
        let loudsOnes = loudsBits.filter { $0 }.count
        appendMarisaBitVector(loudsBits, onesCount: loudsOnes, to: &out)
        appendMarisaBitVector(terminalBits, onesCount: terminalOnes, to: &out)
        appendMarisaBitVector([Bool](repeating: false, count: nodeCount), onesCount: 0, to: &out)
        appendMarisaVector(bases, to: &out)
        appendMarisaVector([], to: &out)
        appendUInt32LE(0, to: &out)
        appendUInt32LE(0, to: &out)
        appendUInt64LE(0, to: &out)
        appendMarisaVector([], to: &out)
        appendMarisaBitVector([], onesCount: 0, to: &out)
        appendMarisaVector([], to: &out)
        appendUInt32LE(UInt32(numL1Nodes), to: &out)
        appendUInt32LE(0, to: &out)
        return out
    }

    // MARK: Lexicon & Feature Model Builders

    static func encodePronSymbol(_ text: String) -> [UInt8] {
        switch text {
        case SpecialPron.empty:
            return [4]
        case "sil-s":
            return [5]
        case "sil-m":
            return [6]
        case "sil-l":
            return [7]
        default:
            var out: [UInt8] = []
            for scalar in text.unicodeScalars {
                if scalar.value == 0x30FC {
                    out.append(8)
                } else {
                    let utf8 = Array(String(scalar).utf8)
                    if utf8[1] == 0x81 {
                        out.append(9 + (utf8[2] - 0x81))
                    } else {
                        out.append(72 + (utf8[2] - 0x80))
                    }
                }
            }
            return out
        }
    }

    static func encodePronPart(_ part: PronPart) -> [UInt8] {
        var bytes = encodePronSymbol(part.pron)
        for accent in part.accents {
            bytes.append(Lexicon.maxPronCode + 1 + accent)
        }
        if part.spelling.isEmpty != true {
            bytes.append(Lexicon.spellingSeparator)
            bytes.append(contentsOf: part.spelling.utf8)
        }
        return bytes
    }

    static func encodePronEntryList(_ list: [[PronPart]]) -> [UInt8] {
        var out: [UInt8] = []
        for (entryIndex, parts) in list.enumerated() {
            if 0 < entryIndex {
                out.append(Lexicon.entrySeparator)
            }
            for (partIndex, part) in parts.enumerated() {
                if 0 < partIndex {
                    out.append(Lexicon.partSeparator)
                }
                out.append(contentsOf: encodePronPart(part))
            }
        }
        return out
    }

    /// Builds a self-contained `HamlexJapaneseLexiconDataFb` FlatBuffer for `words`.
    static func encodeLexiconFlatBuffer(_ words: [(String, [[PronPart]])]) throws -> [UInt8] {
        let spellingTrieBytes = encodeMarisaTrie(words.map(\.0))
        let encodedLists = words.map { encodePronEntryList($0.1) }
        var uniqueLists: [[UInt8]] = []
        for encoded in encodedLists where uniqueLists.contains(encoded) != true {
            uniqueLists.append(encoded)
        }
        let pronTrieBytes = encodeMarisaTrieBytes(uniqueLists)

        var mapping = [Int](repeating: 0, count: words.count)
        try spellingTrieBytes.withUnsafeBytes { sRaw in
            try pronTrieBytes.withUnsafeBytes { pRaw in
                let sTrie = try MarisaTrie(bytes: sRaw)
                let pTrie = try MarisaTrie(bytes: pRaw)
                for (word, encoded) in zip(words.map(\.0), encodedLists) {
                    guard let sId = sTrie.lookup(word),
                          let pId = pTrie.lookupBytes(encoded) else {
                        throw MecariError.invalidModelFormat("test lexicon trie lookup failed")
                    }
                    mapping[sId] = pId
                }
            }
        }

        let bitWidth = 8
        var shrunkBytes = [UInt8](repeating: 0, count: max(4, words.count))
        for (idx, val) in mapping.enumerated() {
            writeBits(
                UInt64(val),
                bitOffset: idx * bitWidth,
                width: bitWidth,
                into: &shrunkBytes
            )
        }
        var shrunkKey: [UInt8] = []
        appendUInt64LE(UInt64(bitWidth), to: &shrunkKey)
        appendUInt64LE(0, to: &shrunkKey)

        var builder = TestFlatBufferBuilder()
        let sTrieVec = builder.writeBytesVector(spellingTrieBytes, alignment: 8)
        let entryListTable = builder.writeTable([.offset(sTrieVec)])

        let pTrieVec = builder.writeBytesVector(pronTrieBytes, alignment: 8)
        let shrunkVec = builder.writeBytesVector(shrunkBytes, alignment: 4)
        let shrunkTable = builder.writeTable([
            .inlineStruct(shrunkKey),
            .offset(shrunkVec)
        ])
        let pronDataTable = builder.writeTable([
            .offset(pTrieVec),
            .offset(shrunkTable)
        ])
        let root = builder.writeTable([
            .offset(entryListTable),
            .offset(pronDataTable)
        ])
        return builder.finish(
            rootTableOffset: root,
            identifier: "LEX0"
        )
    }

    /// Writes a `FeatureIndexerData` table into `builder` from raw `(keyBytes, weight)` pairs.
    static func writeFeatureIndexerTable(
        into builder: inout TestFlatBufferBuilder,
        rawFeatures: [([UInt8], Float)]
    ) -> Int {
        var codebook = [Float](repeating: 0, count: 256)
        var palette: [Float] = [0]
        var hashedEntries: [(UInt32, UInt8)] = []

        for (keyBytes, weight) in rawFeatures {
            let fp = FarmHash.hash32Bytes(keyBytes)
            let codeIndex: Int
            if let existing = palette.firstIndex(of: weight) {
                codeIndex = existing
            } else {
                let next = palette.count
                palette.append(weight)
                codebook[next] = weight
                codeIndex = next
            }
            hashedEntries.append((fp, UInt8(codeIndex)))
        }
        hashedEntries.sort { $0.0 < $1.0 }

        var uniqueFingerprints: [UInt64] = []
        var weightIndices: [UInt8] = []
        for (fp, codeIdx) in hashedEntries {
            let fp64 = UInt64(fp)
            if uniqueFingerprints.last == fp64 {
                weightIndices[weightIndices.count - 1] = codeIdx
            } else {
                uniqueFingerprints.append(fp64)
                weightIndices.append(codeIdx)
            }
        }

        let efBytes = encodeEliasFano(uniqueFingerprints, lowBitWidth: 8)
        let keysVec = builder.writeBytesVector(efBytes, alignment: 8)
        let codebookVec = builder.writeFloatsVector(codebook)
        let indicesVec = builder.writeBytesVector(weightIndices, alignment: 4)
        let weightsTable = builder.writeTable([
            .offset(codebookVec),
            .offset(indicesVec)
        ])
        return builder.writeTable([
            .offset(keysVec),
            .uint8(2),
            .offset(weightsTable),
            .uint8(0)
        ])
    }

    /// Builds a standalone `FeatureExtractor` (`JapaneseFeatureExtractorData`) FlatBuffer.
    static func encodeFeatureExtractorFlatBuffer(
        stringFeatures: [(String, Float)],
        leftContextWidth: UInt32,
        version: UInt32,
        salientTokens: [String]
    ) -> [UInt8] {
        var builder = TestFlatBufferBuilder()
        let rawFeatures = stringFeatures.map { (Array($0.0.utf8), $0.1) }
        let indexerTable = writeFeatureIndexerTable(into: &builder, rawFeatures: rawFeatures)

        let salientField: TestFlatBufferBuilder.FieldValue = if salientTokens.isEmpty {
            .none
        } else {
            .offset(builder.writeBytesVector(encodeMarisaTrie(salientTokens), alignment: 8))
        }
        let configTable = builder.writeTable([
            .uint32(leftContextWidth),
            salientField,
            .uint32(version)
        ])
        let root = builder.writeTable([
            .offset(configTable),
            .offset(indexerTable)
        ])
        return builder.finish(
            rootTableOffset: root,
            identifier: "JFE0"
        )
    }

    /// Builds a standalone `FTK0` (`ForeignToKanaModelData`) FlatBuffer.
    static func encodeForeignToKanaFlatBuffer(
        vocabularyEntries: [(String, [String])],
        stringFeatures: [(String, Float)],
        edgeFeatures: [((Int, Int), Float)]
    ) throws -> [UInt8] {
        let trieBytes = encodeMarisaTrie(vocabularyEntries.map(\.0))
        let numSpellings = vocabularyEntries.count

        var orderedRomajiLists = Array(repeating: [String](), count: numSpellings)
        var romajiVocabulary: [String] = []
        try trieBytes.withUnsafeBytes { raw in
            let trie = try MarisaTrie(bytes: raw)
            for (grapheme, romajiCandidates) in vocabularyEntries {
                guard let id = trie.lookup(grapheme) else {
                    throw MecariError.invalidModelFormat("test FTK0 grapheme missing")
                }
                orderedRomajiLists[id] = romajiCandidates
                for candidate in romajiCandidates where romajiVocabulary.contains(candidate) != true {
                    romajiVocabulary.append(candidate)
                }
            }
        }

        var encodedRomaji: [UInt8] = []
        var offsets: [UInt64] = [0]
        for candidateList in orderedRomajiLists {
            for candidate in candidateList {
                let tableIdx = romajiVocabulary.firstIndex(of: candidate) ?? 0
                appendVarint(UInt64(tableIdx), to: &encodedRomaji)
            }
            offsets.append(UInt64(encodedRomaji.count))
        }
        let offsetEFBytes = encodeEliasFano(offsets, lowBitWidth: 4)

        var vocabBuilder = TestFlatBufferBuilder()
        let trieVec = vocabBuilder.writeBytesVector(trieBytes, alignment: 8)
        let encodedVec = vocabBuilder.writeBytesVector(encodedRomaji, alignment: 4)
        let offsetsVec = vocabBuilder.writeBytesVector(offsetEFBytes, alignment: 8)
        let tableVec = vocabBuilder.writeStringsVector(romajiVocabulary)
        let vocabRoot = vocabBuilder.writeTable([
            .offset(trieVec),
            .offset(encodedVec),
            .offset(offsetsVec),
            .offset(tableVec)
        ])
        let vocabFlatBuffer = vocabBuilder.finish(
            rootTableOffset: vocabRoot,
            identifier: "G2PV"
        )

        var allRawFeatures: [([UInt8], Float)] = stringFeatures.map { (Array($0.0.utf8), $0.1) }
        for ((leftGid, rightGid), weight) in edgeFeatures {
            let combined = (UInt64(leftGid + numSpellings) << 32) | UInt64(rightGid + numSpellings)
            var keyBytes: [UInt8] = []
            appendUInt64LE(combined, to: &keyBytes)
            allRawFeatures.append((keyBytes, weight))
        }

        var indexerBuilder = TestFlatBufferBuilder()
        let indexerRoot = writeFeatureIndexerTable(into: &indexerBuilder, rawFeatures: allRawFeatures)
        let indexerFlatBuffer = indexerBuilder.finish(
            rootTableOffset: indexerRoot,
            identifier: "FID0"
        )

        var rootBuilder = TestFlatBufferBuilder()
        let indexerBytesVec = rootBuilder.writeBytesVector(indexerFlatBuffer, alignment: 8)
        let vocabBytesVec = rootBuilder.writeBytesVector(vocabFlatBuffer, alignment: 8)
        let ftkRoot = rootBuilder.writeTable([
            .uint32(1),
            .offset(indexerBytesVec),
            .offset(vocabBytesVec)
        ])
        return rootBuilder.finish(
            rootTableOffset: ftkRoot,
            identifier: "FTK0"
        )
    }

    /// Builds a standalone `MJL0` (`JapaneseModelLinearPronOnlyData`) FlatBuffer.
    static func encodeMJL0ModelFlatBuffer(
        outputType: MecariOutputType,
        words: [(String, [[PronPart]])],
        stringFeatures: [(String, Float)],
        suffixVerbalizerBytes: [UInt8]?,
        monetaryBytes: [UInt8]?,
        foreignToKanaBytes: [UInt8]?
    ) throws -> [UInt8] {
        let lexiconBytes = try encodeLexiconFlatBuffer(words)
        let scorerBytes = encodeFeatureExtractorFlatBuffer(
            stringFeatures: stringFeatures,
            leftContextWidth: 2,
            version: 3,
            salientTokens: []
        )

        var popBuilder = TestFlatBufferBuilder()
        let suffixField: TestFlatBufferBuilder.FieldValue = if let suf = suffixVerbalizerBytes {
            .offset(popBuilder.writeBytesVector(suf, alignment: 8))
        } else {
            .none
        }
        let moneyField: TestFlatBufferBuilder.FieldValue = if let mon = monetaryBytes {
            .offset(popBuilder.writeBytesVector(mon, alignment: 8))
        } else {
            .none
        }
        let dictField: TestFlatBufferBuilder.FieldValue = .offset(
            popBuilder.writeBytesVector(lexiconBytes, alignment: 8)
        )
        let ftkField: TestFlatBufferBuilder.FieldValue = if let ftk = foreignToKanaBytes {
            .offset(popBuilder.writeBytesVector(ftk, alignment: 8))
        } else {
            .none
        }

        let popRoot = popBuilder.writeTable([
            .none,
            suffixField,
            .none,
            moneyField,
            .none,
            dictField,
            .uint8(outputType.rawValue),
            ftkField
        ])
        let populatorBytes = popBuilder.finish(
            rootTableOffset: popRoot,
            identifier: "JLP0"
        )

        var rootBuilder = TestFlatBufferBuilder()
        let popVec = rootBuilder.writeBytesVector(populatorBytes, alignment: 8)
        let scorerVec = rootBuilder.writeBytesVector(scorerBytes, alignment: 8)
        let mjlRoot = rootBuilder.writeTable([
            .offset(popVec),
            .offset(scorerVec)
        ])
        return rootBuilder.finish(
            rootTableOffset: mjlRoot,
            identifier: "MJL0"
        )
    }

    /// Builds a standalone `JapaneseAccentFeatureExtractorData` FlatBuffer.
    static func encodeAccentScorerFlatBuffer(
        stringFeatures: [(String, Float)],
        version: UInt32
    ) -> [UInt8] {
        var builder = TestFlatBufferBuilder()
        let rawFeatures = stringFeatures.map { (Array($0.0.utf8), $0.1) }
        let indexerTable = writeFeatureIndexerTable(into: &builder, rawFeatures: rawFeatures)
        let configTable = builder.writeTable([
            .uint32(version)
        ])
        let root = builder.writeTable([
            .offset(configTable),
            .offset(indexerTable)
        ])
        return builder.finish(
            rootTableOffset: root,
            identifier: "JAF0"
        )
    }

    /// Builds a standalone `MJLL` (`JapaneseAnalyzerWithLinearNodeAndAccentScorerData`) FlatBuffer.
    static func encodeMJLLModelFlatBuffer(
        outputType: MecariOutputType,
        words: [(String, [[PronPart]])],
        nodeFeatures: [(String, Float)],
        accentFeatures: [(String, Float)],
        suffixVerbalizerBytes: [UInt8]?,
        monetaryBytes: [UInt8]?,
        foreignToKanaBytes: [UInt8]?
    ) throws -> [UInt8] {
        let lexiconBytes = try encodeLexiconFlatBuffer(words)
        let scorerBytes = encodeFeatureExtractorFlatBuffer(
            stringFeatures: nodeFeatures,
            leftContextWidth: 2,
            version: 3,
            salientTokens: []
        )
        let accentBytes = encodeAccentScorerFlatBuffer(
            stringFeatures: accentFeatures,
            version: 2
        )

        var popBuilder = TestFlatBufferBuilder()
        let suffixField: TestFlatBufferBuilder.FieldValue = if let suf = suffixVerbalizerBytes {
            .offset(popBuilder.writeBytesVector(suf, alignment: 8))
        } else {
            .none
        }
        let moneyField: TestFlatBufferBuilder.FieldValue = if let mon = monetaryBytes {
            .offset(popBuilder.writeBytesVector(mon, alignment: 8))
        } else {
            .none
        }
        let dictField: TestFlatBufferBuilder.FieldValue = .offset(
            popBuilder.writeBytesVector(lexiconBytes, alignment: 8)
        )
        let ftkField: TestFlatBufferBuilder.FieldValue = if let ftk = foreignToKanaBytes {
            .offset(popBuilder.writeBytesVector(ftk, alignment: 8))
        } else {
            .none
        }

        let popRoot = popBuilder.writeTable([
            .none,
            suffixField,
            .none,
            moneyField,
            .none,
            dictField,
            .uint8(outputType.rawValue),
            ftkField
        ])
        let populatorBytes = popBuilder.finish(
            rootTableOffset: popRoot,
            identifier: "JLP0"
        )

        var rootBuilder = TestFlatBufferBuilder()
        let popVec = rootBuilder.writeBytesVector(populatorBytes, alignment: 8)
        let scorerVec = rootBuilder.writeBytesVector(scorerBytes, alignment: 8)
        let accentVec = rootBuilder.writeBytesVector(accentBytes, alignment: 8)
        let mjllRoot = rootBuilder.writeTable([
            .offset(popVec),
            .offset(scorerVec),
            .offset(accentVec)
        ])
        return rootBuilder.finish(
            rootTableOffset: mjllRoot,
            identifier: "MJLL"
        )
    }

    /// Builds a standalone `PronAlignerDataFbs` FlatBuffer from `(surface, pron, cost)` triples.
    static func encodePronAlignerFlatBuffer(
        entries: [(surface: String, pron: String, cost: UInt16)]
    ) -> [UInt8] {
        var hashed = entries.map { item in
            (PronAlignerModel.fingerprint(surface: item.surface, pronunciation: item.pron), item.cost)
        }
        hashed.sort { $0.0 < $1.0 }

        var uniqueFingerprints: [UInt64] = []
        var sortedCosts: [UInt16] = []
        for (fp, cost) in hashed {
            if uniqueFingerprints.last == fp {
                sortedCosts[sortedCosts.count - 1] = cost
            } else {
                uniqueFingerprints.append(fp)
                sortedCosts.append(cost)
            }
        }

        let efBytes = encodeEliasFano(uniqueFingerprints, lowBitWidth: 60)
        var costRawBytes: [UInt8] = []
        for cost in sortedCosts {
            appendUInt16LE(cost, to: &costRawBytes)
        }

        var builder = TestFlatBufferBuilder()
        let fpVec = builder.writeBytesVector(efBytes, alignment: 8)
        let costsVec = builder.writeStructsVector(
            elementCount: sortedCosts.count,
            rawBytes: costRawBytes,
            alignment: 4
        )
        let root = builder.writeTable([
            .offset(fpVec),
            .offset(costsVec)
        ])
        return builder.finish(
            rootTableOffset: root,
            identifier: ""
        )
    }
}

/// Minimal FlatBuffers builder growing from back to front so every `uoffset_t` is positive and aligned identically to the C++ reference builder.
struct TestFlatBufferBuilder {
    enum FieldValue {
        case none
        case uint8(UInt8)
        case uint16(UInt16)
        case uint32(UInt32)
        case inlineStruct([UInt8])
        case offset(Int)
    }

    private var reversedBytes: [UInt8]
    private var maxAlignment: Int

    init() {
        self.reversedBytes = []
        self.maxAlignment = 4
    }

    private mutating func prepareAlignment(_ alignment: Int, additionalBytes: Int) {
        if maxAlignment < alignment {
            maxAlignment = alignment
        }
        while ((reversedBytes.count + additionalBytes) % alignment) != 0 {
            reversedBytes.append(0)
        }
    }

    private mutating func prependBytes(_ data: [UInt8]) {
        var index = data.count
        while 0 < index {
            index -= 1
            reversedBytes.append(data[index])
        }
    }

    private mutating func prependUInt32LE(_ value: UInt32) {
        var raw: [UInt8] = []
        TestBinaryBuilders.appendUInt32LE(value, to: &raw)
        prependBytes(raw)
    }

    mutating func writeBytesVector(_ data: [UInt8], alignment: Int) -> Int {
        let effectiveAlign = max(4, alignment)
        prepareAlignment(effectiveAlign, additionalBytes: data.count)
        prependBytes(data)
        prependUInt32LE(UInt32(data.count))
        return reversedBytes.count
    }

    mutating func writeStructsVector(elementCount: Int, rawBytes: [UInt8], alignment: Int) -> Int {
        let effectiveAlign = max(4, alignment)
        prepareAlignment(effectiveAlign, additionalBytes: rawBytes.count)
        prependBytes(rawBytes)
        prependUInt32LE(UInt32(elementCount))
        return reversedBytes.count
    }

    mutating func writeString(_ string: String) -> Int {
        let utf8 = Array(string.utf8)
        prepareAlignment(4, additionalBytes: utf8.count + 1)
        reversedBytes.append(0)
        prependBytes(utf8)
        prependUInt32LE(UInt32(utf8.count))
        return reversedBytes.count
    }

    mutating func writeFloatsVector(_ values: [Float]) -> Int {
        var raw: [UInt8] = []
        raw.reserveCapacity(values.count * 4)
        for value in values {
            TestBinaryBuilders.appendUInt32LE(value.bitPattern, to: &raw)
        }
        prepareAlignment(4, additionalBytes: raw.count)
        prependBytes(raw)
        prependUInt32LE(UInt32(values.count))
        return reversedBytes.count
    }

    mutating func writeOffsetsVector(_ targets: [Int]) -> Int {
        prepareAlignment(4, additionalBytes: targets.count * 4)
        var index = targets.count
        while 0 < index {
            index -= 1
            let targetLoc = targets[index]
            let slotLoc = reversedBytes.count + 4
            let relative = UInt32(slotLoc - targetLoc)
            prependUInt32LE(relative)
        }
        prependUInt32LE(UInt32(targets.count))
        return reversedBytes.count
    }

    mutating func writeStringsVector(_ strings: [String]) -> Int {
        var locs: [Int] = []
        for item in strings {
            locs.append(writeString(item))
        }
        return writeOffsetsVector(locs)
    }

    mutating func writeTable(_ fields: [FieldValue]) -> Int {
        var tableBody: [UInt8] = [0, 0, 0, 0]
        var fieldOffsets = [UInt16](repeating: 0, count: fields.count)
        var offsetFixups: [(bodyPosition: Int, targetLoc: Int)] = []

        for (index, field) in fields.enumerated() {
            switch field {
            case .none:
                break
            case .uint8(let value):
                fieldOffsets[index] = UInt16(tableBody.count)
                tableBody.append(value)
            case .uint16(let value):
                if (tableBody.count % 2) != 0 {
                    tableBody.append(0)
                }
                fieldOffsets[index] = UInt16(tableBody.count)
                TestBinaryBuilders.appendUInt16LE(value, to: &tableBody)
            case .uint32(let value):
                while (tableBody.count % 4) != 0 {
                    tableBody.append(0)
                }
                fieldOffsets[index] = UInt16(tableBody.count)
                TestBinaryBuilders.appendUInt32LE(value, to: &tableBody)
            case .inlineStruct(let rawStruct):
                while (tableBody.count % 8) != 0 {
                    tableBody.append(0)
                }
                fieldOffsets[index] = UInt16(tableBody.count)
                tableBody.append(contentsOf: rawStruct)
            case .offset(let targetLoc):
                while (tableBody.count % 4) != 0 {
                    tableBody.append(0)
                }
                let bodyPos = tableBody.count
                fieldOffsets[index] = UInt16(bodyPos)
                TestBinaryBuilders.appendUInt32LE(0, to: &tableBody)
                offsetFixups.append((bodyPosition: bodyPos, targetLoc: targetLoc))
            }
        }

        prepareAlignment(8, additionalBytes: tableBody.count)
        let tableLoc = reversedBytes.count + tableBody.count

        for fixup in offsetFixups {
            let slotLoc = tableLoc - fixup.bodyPosition
            let relative = UInt32(slotLoc - fixup.targetLoc)
            tableBody[fixup.bodyPosition + 0] = UInt8(truncatingIfNeeded: relative)
            tableBody[fixup.bodyPosition + 1] = UInt8(truncatingIfNeeded: relative >> 8)
            tableBody[fixup.bodyPosition + 2] = UInt8(truncatingIfNeeded: relative >> 16)
            tableBody[fixup.bodyPosition + 3] = UInt8(truncatingIfNeeded: relative >> 24)
        }

        prependBytes(tableBody)

        var vtable: [UInt8] = []
        let vtableByteSize = UInt16(4 + (2 * fields.count))
        let objectByteSize = UInt16(tableBody.count)
        TestBinaryBuilders.appendUInt16LE(vtableByteSize, to: &vtable)
        TestBinaryBuilders.appendUInt16LE(objectByteSize, to: &vtable)
        for slot in fieldOffsets {
            TestBinaryBuilders.appendUInt16LE(slot, to: &vtable)
        }

        prepareAlignment(2, additionalBytes: vtable.count)
        prependBytes(vtable)
        let vtableLoc = reversedBytes.count

        let signedDelta = Int32(vtableLoc - tableLoc)
        let deltaBits = UInt32(bitPattern: signedDelta)
        reversedBytes[tableLoc - 1] = UInt8(truncatingIfNeeded: deltaBits)
        reversedBytes[tableLoc - 2] = UInt8(truncatingIfNeeded: deltaBits >> 8)
        reversedBytes[tableLoc - 3] = UInt8(truncatingIfNeeded: deltaBits >> 16)
        reversedBytes[tableLoc - 4] = UInt8(truncatingIfNeeded: deltaBits >> 24)

        return tableLoc
    }

    mutating func finish(rootTableOffset: Int, identifier: String) -> [UInt8] {
        prepareAlignment(maxAlignment, additionalBytes: 8)
        var idBytes = [UInt8](repeating: 0, count: 4)
        let utf8 = Array(identifier.utf8)
        for index in 0..<min(4, utf8.count) {
            idBytes[index] = utf8[index]
        }
        prependBytes(idBytes)
        let rootRelative = UInt32((reversedBytes.count + 4) - rootTableOffset)
        prependUInt32LE(rootRelative)
        return Array(reversedBytes.reversed())
    }
}
