// Ported from google/mecari and subako-nlp (Apache License 2.0).

import Foundation

/// Feature accumulation sink so scoring hot paths never allocate diagnostic key strings.
protocol FeatureAccumulating {
    mutating func addWeight(_ value: Float, key: [UInt8])
    mutating func addNamed(_ value: Float, name: String, args: [ArraySlice<UInt8>])
    mutating func addRaw(_ value: Float, parts: [ArraySlice<UInt8>])
}

extension FeatureAccumulating {
    @inline(__always)
    mutating func addNamed(_ value: Float, name: String, args: [ArraySlice<UInt8>]) {
        var key = Array(name.utf8)
        key.append(UInt8(ascii: ":"))
        for (index, slice) in args.enumerated() {
            if 0 < index {
                key.append(UInt8(ascii: "/"))
            }
            key.append(contentsOf: slice)
        }
        addWeight(value, key: key)
    }

    @inline(__always)
    mutating func addRaw(_ value: Float, parts: [ArraySlice<UInt8>]) {
        var key: [UInt8] = []
        for slice in parts {
            key.append(contentsOf: slice)
        }
        addWeight(value, key: key)
    }
}

/// Fast feature dot-product accumulator (`subako_nlp::FeatureIndexer::Dot`).
struct FeatureScoreAccumulator: FeatureAccumulating {
    let indexer: FeatureIndexer
    var score: Float

    init(indexer: FeatureIndexer) {
        self.indexer = indexer
        self.score = 0
    }

    @inline(__always)
    mutating func addWeight(_ value: Float, key: [UInt8]) {
        guard let index = indexer.index(of: FarmHash.hash32Bytes(key)) else {
            return
        }
        score += (indexer.weight(at: index) * value)
    }
}

/// Diagnostic collector recording matched feature keys alongside their dot-product score for `dumpLattice`.
struct FeatureDebugCollector: FeatureAccumulating {
    let indexer: FeatureIndexer
    var score: Float
    var matchedKeys: [String]

    init(indexer: FeatureIndexer) {
        self.indexer = indexer
        self.score = 0
        self.matchedKeys = []
    }

    mutating func addWeight(_ value: Float, key: [UInt8]) {
        guard let index = indexer.index(of: FarmHash.hash32Bytes(key)) else {
            return
        }
        score += (indexer.weight(at: index) * value)
        matchedKeys.append(String(decoding: key, as: UTF8.self) + "\t" + String(value))
    }
}

/// Precomputed distances to the nearest matching code point on either side (`CodePointDistances`).
struct CodePointDistances: Sendable {
    var left: [Int?]
    var right: [Int?]

    init(count: Int, predicate: (Int) -> Bool) {
        if count == 0 {
            self.left = []
            self.right = []
            return
        }
        var builtLeft = [Int?](repeating: nil, count: count + 1)
        var builtRight = [Int?](repeating: nil, count: count + 1)
        guard var matchPos = (0..<count).first(where: predicate) else {
            self.left = builtLeft
            self.right = builtRight
            return
        }

        for index in 0..<matchPos {
            builtRight[index] = matchPos - index
        }
        builtLeft[matchPos] = 0
        builtRight[matchPos] = 0

        if (matchPos + 1) < count {
            for index in (matchPos + 1)..<count {
                if predicate(index) {
                    matchPos = index
                }
                builtLeft[index] = index - matchPos
            }
        }
        builtLeft[count] = count - matchPos

        for index in matchPos...count {
            builtRight[index] = nil
        }
        builtRight[matchPos] = 0
        var cursor = matchPos
        while 0 < cursor {
            cursor -= 1
            if predicate(cursor) {
                matchPos = cursor
            }
            builtRight[cursor] = matchPos - cursor
        }

        self.left = builtLeft
        self.right = builtRight
    }
}

/// Salient dash token occurrences in first-appearance order (`SubstringDistances`).
struct SubstringDistances: Sendable {
    struct SubstringOccurrence: Sendable {
        var bytes: [UInt8]
        var indices: [Int]

        func precedingDistance(from index: Int) -> Int? {
            guard let last = indices.last(where: { $0 <= index }) else {
                return nil
            }
            return index - last
        }

        func followingDistance(from index: Int) -> Int? {
            guard let first = indices.first(where: { index <= $0 }) else {
                return nil
            }
            return first - index
        }
    }

    var substrings: [SubstringOccurrence]

    init(trie: MarisaTrie?, text: MecariText) {
        guard let salientTrie = trie else {
            self.substrings = []
            return
        }
        var found: [SubstringOccurrence] = []
        var tokenIndexMap: [[UInt8]: Int] = [:]
        let total = text.count()
        text.utf8.withUnsafeBytes { rawBuffer in
            for pos in 0..<total {
                let startByte = text.offsets[pos]
                let matches = salientTrie.commonPrefixSearch(UnsafeRawBufferPointer(rebasing: rawBuffer[startByte...]))
                for (byteLength, _) in matches {
                    let tokenBytes = Array(text.utf8[startByte..<(startByte + byteLength)])
                    if let existingIndex = tokenIndexMap[tokenBytes] {
                        found[existingIndex].indices.append(pos)
                    } else {
                        tokenIndexMap[tokenBytes] = found.count
                        found.append(SubstringOccurrence(bytes: tokenBytes, indices: [pos]))
                    }
                }
            }
        }
        self.substrings = found
    }
}

/// Japanese linear model feature extractor (`JapaneseFeatureExtractor`, version 3).
struct FeatureExtractor: Sendable {
    private static let keySQL = Array("SQL".utf8)
    private static let keyLL = Array("LL".utf8)
    private static let keySQRL = Array("SQRL".utf8)
    private static let keyLRL = Array("LRL".utf8)
    private static let keyCntSNum = Array("CNT_S_NUM".utf8)
    private static let keyCntSSuf = Array("CNT_S_SUF".utf8)

    let indexer: FeatureIndexer
    let leftContextWidth: Int
    let version: Int
    let salientDashTokens: MarisaTrie?

    init(table: FlatTable) throws {
        guard let configTable = table.table(0),
              let indexerTable = table.table(1) else {
            throw MecariError.invalidModelFormat("feature extractor sections missing")
        }
        self.indexer = try FeatureIndexer(table: indexerTable)
        self.leftContextWidth = Int(configTable.uint32(0))
        self.version = Int(configTable.uint32(2))
        if let trieBytes = configTable.bytes(1), trieBytes.isEmpty != true {
            self.salientDashTokens = try MarisaTrie(bytes: trieBytes)
        } else {
            self.salientDashTokens = nil
        }
    }

    struct GlobalContext: Sendable {
        let letters: CodePointDistances
        let salient: SubstringDistances
    }

    @inline(__always)
    private static func utf8Slice(_ text: String) -> ArraySlice<UInt8> {
        ArraySlice(text.utf8)
    }

    func analyzeGlobal(_ lattice: Lattice) -> GlobalContext {
        let text = lattice.text
        return GlobalContext(
            letters: CodePointDistances(count: text.count()) { CharCategory.isLetter(text.categories[$0]) },
            salient: SubstringDistances(trie: salientDashTokens, text: text)
        )
    }

    func scoreAll(_ lattice: inout Lattice) {
        let global = analyzeGlobal(lattice)
        for nodeID in 2..<lattice.nodes.count where lattice.nodes[nodeID].deleted != true {
            var accumulator = FeatureScoreAccumulator(indexer: indexer)
            populateFeatures(
                in: lattice,
                nodeID: nodeID,
                global: global,
                into: &accumulator
            )
            lattice.nodes[nodeID].score = accumulator.score
        }
    }

    @inline(__always)
    func longestPrev(_ lattice: Lattice, of nodeID: Int) -> Int? {
        let candidate = lattice.longestEnd[lattice.nodes[nodeID].begin]
        if candidate < 0 || candidate == lattice.bos {
            return nil
        }
        return candidate
    }

    @inline(__always)
    func longestNext(_ lattice: Lattice, of nodeID: Int) -> Int? {
        let candidate = lattice.longestBegin[lattice.nodes[nodeID].end]
        if candidate < 0 || candidate == lattice.eos {
            return nil
        }
        return candidate
    }

    func semioticTypeString(_ lattice: Lattice, nodeID: Int) -> String {
        let node = lattice.nodes[nodeID]
        let type = SemioticType(rawValue: node.semioticType) ?? .none
        if 1 <= version
            && type == .integer
            && (node.end - node.surfaceBegin) == 1
            && NumberVerbalization.isDigitArabicOrKanji(lattice.text.scalars[node.surfaceBegin]) {
            return "INTEGER_OR_DIGIT"
        }
        if 2 <= version {
            return type.featureName()
        }
        switch type {
        case .digitsS:
            return "DIGITS"
        case .digitsZeroMaruS:
            return "DIGITS_ZERO_MARU"
        case .digitsZeroReiS:
            return "DIGITS_ZERO_REI"
        case .decimalS:
            return "DECIMAL"
        default:
            return type.featureName()
        }
    }

    func nodeIDentity(_ lattice: Lattice, nodeID: Int) -> ArraySlice<UInt8> {
        if lattice.nodes[nodeID].hasSemioticType() {
            return Self.utf8Slice(semioticTypeString(lattice, nodeID: nodeID))
        }
        return lattice.surfaceBytes(of: nodeID)
            + Self.utf8Slice("/")
            + Self.utf8Slice(lattice.nodes[nodeID].concatenatedPron())
    }

    @inline(__always)
    func populateFeatures<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        global: GlobalContext,
        into sink: inout Accumulator
    ) {
        let text = lattice.text
        let node = lattice.nodes[nodeID]
        let surface = lattice.surfaceBytes(of: nodeID)
        let categories = text.categories

        sink.addNamed(1.0, name: "W", args: [surface])
        sink.addNamed(1.0, name: "C", args: [categories[node.begin..<node.end]])
        let codePoints = node.end - node.begin
        sink.addNamed(1.0, name: "WL", args: [Self.utf8Slice(String(codePoints))])
        sink.addWeight(Float(Double(codePoints).squareRoot()), key: Self.keySQL)
        sink.addWeight(Float(0.5 * Double(codePoints)), key: Self.keyLL)

        let pronConcat: String = if node.parts.count == 1 {
            node.parts[0].pron
        } else {
            node.parts.map(\.pron).joined(separator: " ")
        }
        let pronBytes = Self.utf8Slice(pronConcat)
        if node.parts.count == 1 || node.hasSemioticType() != true {
            sink.addNamed(1.0, name: "R", args: [pronBytes])
            sink.addNamed(1.0, name: "WR", args: [surface, pronBytes])
            sink.addWeight(Float((Double(pronBytes.count) / 3.0).squareRoot()), key: Self.keySQRL)
            sink.addWeight(Float((0.5 * Double(pronBytes.count)) / 3.0), key: Self.keyLRL)
        }

        let latticeSize = lattice.size()
        if leftContextWidth <= node.begin {
            for begin in (node.begin - leftContextWidth)...node.begin {
                for end in (begin + 1)...(begin + 3) {
                    if begin < 0 || latticeSize <= end {
                        continue
                    }
                    let prefix = Self.utf8Slice(String(begin - node.begin) + "_" + String(end - begin) + ":")
                    sink.addRaw(0.1, parts: [Self.utf8Slice("BSS"), prefix, text.bytes(from: begin, to: end)])
                    sink.addRaw(0.1, parts: [Self.utf8Slice("BCS"), prefix, categories[begin..<end]])
                }
            }
        }
        if 2 <= node.end {
            for begin in (node.end - 2)...node.end {
                for end in (begin + 1)...(begin + 3) {
                    if begin < 0 || latticeSize <= end {
                        continue
                    }
                    let prefix = Self.utf8Slice(String(begin - node.end) + "_" + String(end - begin) + ":")
                    sink.addRaw(0.1, parts: [Self.utf8Slice("ESS"), prefix, text.bytes(from: begin, to: end)])
                    sink.addRaw(0.1, parts: [Self.utf8Slice("ECS"), prefix, categories[begin..<end]])
                }
            }
        }

        func contextIdentity(of targetID: Int) -> ArraySlice<UInt8> {
            if 3 <= version && lattice.nodes[targetID].hasSemioticType() && lattice.nodes[targetID].parts.count != 1 {
                return Self.utf8Slice(semioticTypeString(lattice, nodeID: targetID))
            }
            return lattice.surfaceBytes(of: targetID)
        }

        var leftIDentities: [ArraySlice<UInt8>] = [[], []]
        var leftCategories: [ArraySlice<UInt8>] = [[], []]
        var prevCursor = nodeID
        var leftSlot = 2
        while 0 < leftSlot {
            leftSlot -= 1
            guard let prevID = longestPrev(lattice, of: prevCursor) else {
                break
            }
            prevCursor = prevID
            leftIDentities[leftSlot] = contextIdentity(of: prevID)
            leftCategories[leftSlot] = categories[lattice.nodes[prevID].begin..<lattice.nodes[prevID].end]
        }

        var rightIDentities: [ArraySlice<UInt8>] = [[], [], []]
        var rightCategories: [ArraySlice<UInt8>] = [[], [], []]
        var nextCursor = nodeID
        for rightSlot in 0..<3 {
            guard let nextID = longestNext(lattice, of: nextCursor) else {
                break
            }
            nextCursor = nextID
            rightIDentities[rightSlot] = contextIdentity(of: nextID)
            rightCategories[rightSlot] = categories[lattice.nodes[nextID].begin..<lattice.nodes[nextID].end]
        }

        func emitContextWindow(focus: ArraySlice<UInt8>, into sink: inout Accumulator) {
            if leftIDentities[1].isEmpty != true {
                sink.addNamed(0.5, name: "W-1", args: [focus, leftIDentities[1]])
                sink.addNamed(0.5, name: "C-1", args: [focus, leftCategories[1]])
            }
            if rightIDentities[0].isEmpty != true {
                sink.addNamed(0.5, name: "W+1", args: [focus, rightIDentities[0]])
                sink.addNamed(0.5, name: "C+1", args: [focus, rightCategories[0]])
            }
            if leftIDentities[0].isEmpty != true {
                sink.addNamed(0.5, name: "W2-1", args: [focus, leftIDentities[0], leftIDentities[1]])
            }
            if rightIDentities[0 + 1].isEmpty != true {
                sink.addNamed(0.5, name: "W2+1", args: [focus, rightIDentities[0 + 0], rightIDentities[0 + 1]])
            }
            if rightIDentities[0 + 2].isEmpty != true {
                sink.addNamed(0.5, name: "W3+1", args: [focus, rightIDentities[0 + 0], rightIDentities[0 + 1], rightIDentities[0 + 2]])
            }
            if leftIDentities[1].isEmpty != true && rightIDentities[0].isEmpty != true {
                sink.addNamed(0.5, name: "W2+0", args: [focus, leftIDentities[1], rightIDentities[0]])
            }
        }

        let plusBytes = Self.utf8Slice("+")
        let sandhiTag = Self.utf8Slice("+S")
        if node.hasSemioticType() {
            let semioticStr = semioticTypeString(lattice, nodeID: nodeID)
            let semioticBytes = Self.utf8Slice(semioticStr)
            emitContextWindow(focus: semioticBytes, into: &sink)
            emitContextWindow(focus: surface + plusBytes + semioticBytes, into: &sink)
            if node.attributes.contains(.counterSandhiNumber) {
                emitContextWindow(focus: semioticBytes + sandhiTag, into: &sink)
                emitContextWindow(focus: surface + plusBytes + semioticBytes + sandhiTag, into: &sink)
            }
            if 3 <= version && text.urlTypes.isEmpty != true {
                let urlType = text.urlTypes[text.skipWhitespaces(from: node.begin)]
                if urlType != .none {
                    let urlBytes = Self.utf8Slice(urlType.featureName())
                    emitContextWindow(focus: semioticBytes + plusBytes + urlBytes, into: &sink)
                    emitContextWindow(focus: surface + plusBytes + semioticBytes + plusBytes + urlBytes, into: &sink)
                }
            }
            if pronBytes.isEmpty != true {
                populateElectronicFeatures(
                    identity: lattice.surface(of: nodeID) + "/" + pronConcat,
                    in: lattice,
                    nodeID: nodeID,
                    into: &sink
                )
            }
            sink.addNamed(1.0, name: "S", args: [semioticBytes])
            populateElectronicFeatures(
                identity: semioticStr,
                in: lattice,
                nodeID: nodeID,
                into: &sink
            )
            if 1 <= version {
                populateSalientContext(
                    in: lattice,
                    nodeID: nodeID,
                    global: global,
                    identity: semioticBytes,
                    into: &sink
                )
            }
        } else {
            let focus = if pronBytes.isEmpty != true { surface + plusBytes + pronBytes } else { surface }
            emitContextWindow(focus: focus, into: &sink)
            if pronBytes.isEmpty != true {
                populateElectronicFeatures(
                    identity: lattice.surface(of: nodeID) + "/" + pronConcat,
                    in: lattice,
                    nodeID: nodeID,
                    into: &sink
                )
            }
        }

        populateCounterSandhi(in: lattice, nodeID: nodeID, into: &sink)
        populateContextSemiotic(in: lattice, nodeID: nodeID, into: &sink)
        populateLSEQASWD(in: lattice, nodeID: nodeID, into: &sink)
        populateContextLetters(in: lattice, nodeID: nodeID, letters: global.letters, into: &sink)
        populateDash(in: lattice, nodeID: nodeID, global: global, into: &sink)
    }

    private func populateSalientContext<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        global: GlobalContext,
        identity: ArraySlice<UInt8>,
        into sink: inout Accumulator
    ) {
        let index = lattice.text.skipWhitespaces(from: lattice.nodes[nodeID].begin)
        let colon = Self.utf8Slice(":")
        for token in global.salient.substrings {
            if let dist = token.precedingDistance(from: index), dist <= 32 {
                sink.addRaw(1.0, parts: [Self.utf8Slice("SALIENT:>=-32:"), token.bytes[...], colon, identity])
            }
            if let dist = token.followingDistance(from: index), dist <= 16 {
                sink.addRaw(1.0, parts: [Self.utf8Slice("SALIENT:<=16:"), token.bytes[...], colon, identity])
            }
        }
    }

    private func populateDash<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        global: GlobalContext,
        into sink: inout Accumulator
    ) {
        let node = lattice.nodes[nodeID]
        let surface = lattice.surface(of: nodeID)
        if (surface != "-" && surface != "・") || node.begin == 0 || node.end == lattice.size() {
            return
        }
        let categories = lattice.text.categories
        if categories[node.begin - 1] == CharCategory.decimalDigit
            && categories[lattice.text.skipWhitespaces(from: node.end)] == CharCategory.decimalDigit {
            let dashIdentity = Self.utf8Slice(surface + "/" + node.concatenatedPron())
            populateSalientContext(
                in: lattice,
                nodeID: nodeID,
                global: global,
                identity: dashIdentity,
                into: &sink
            )
        }
    }

    @inline(__always)
    private func codePointsBefore(_ lattice: Lattice, begin: Int) -> ArraySlice<UInt8> {
        lattice.text.bytes(from: max(begin - 1, 0), to: begin)
    }

    @inline(__always)
    private func codePointsAfter(_ lattice: Lattice, end: Int) -> ArraySlice<UInt8> {
        lattice.text.bytes(from: end, to: min(end + 1, lattice.size()))
    }

    private func populateContextSemiotic<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        into sink: inout Accumulator
    ) {
        let node = lattice.nodes[nodeID]
        var leftShortest = -1
        var leftLongest = -1
        for leftID in lattice.prevNodes(of: nodeID) where lattice.nodes[leftID].hasSemioticType() {
            if leftShortest < 0 {
                leftShortest = leftID
                leftLongest = leftID
                continue
            }
            if lattice.nodes[leftShortest].begin < lattice.nodes[leftID].begin {
                leftShortest = leftID
                continue
            }
            if lattice.nodes[leftID].begin < lattice.nodes[leftLongest].begin {
                leftLongest = leftID
            }
        }

        var rightShortest = -1
        var rightLongest = -1
        for rightID in lattice.beginNodes[node.end]
        where lattice.hasEdge(from: nodeID, to: rightID) && lattice.nodes[rightID].hasSemioticType() {
            if rightShortest < 0 {
                rightShortest = rightID
                rightLongest = rightID
                continue
            }
            if lattice.nodes[rightID].end < lattice.nodes[rightShortest].end {
                rightShortest = rightID
                continue
            }
            if lattice.nodes[rightLongest].end < lattice.nodes[rightID].end {
                rightLongest = rightID
            }
        }

        if leftShortest < 0 && rightShortest < 0 {
            return
        }
        let identity = nodeIDentity(lattice, nodeID: nodeID)
        if 0 <= leftShortest {
            sink.addRaw(1.0, parts: [identity, Self.utf8Slice(":LS_MIN:"), Self.utf8Slice(semioticTypeString(lattice, nodeID: leftShortest))])
            sink.addRaw(0.5, parts: [identity, Self.utf8Slice(":LS_MAX:"), Self.utf8Slice(semioticTypeString(lattice, nodeID: leftLongest))])
            sink.addRaw(1.0, parts: [identity, Self.utf8Slice(":LS_MIN-1:"), codePointsBefore(lattice, begin: lattice.nodes[leftShortest].begin)])
            sink.addRaw(0.5, parts: [identity, Self.utf8Slice(":LS_MAX-1:"), codePointsBefore(lattice, begin: lattice.nodes[leftLongest].begin)])
        }
        if 0 <= rightShortest {
            sink.addRaw(1.0, parts: [identity, Self.utf8Slice(":RS_MIN:"), Self.utf8Slice(semioticTypeString(lattice, nodeID: rightShortest))])
            sink.addRaw(0.5, parts: [identity, Self.utf8Slice(":RS_MAX:"), Self.utf8Slice(semioticTypeString(lattice, nodeID: rightLongest))])
            sink.addRaw(1.0, parts: [identity, Self.utf8Slice(":RS_MIN+1:"), codePointsAfter(lattice, end: lattice.nodes[rightShortest].end)])
            sink.addRaw(0.5, parts: [identity, Self.utf8Slice(":RS_MAX+1:"), codePointsAfter(lattice, end: lattice.nodes[rightLongest].end)])
        }
    }

    private func populateCounterSandhi<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        into sink: inout Accumulator
    ) {
        let node = lattice.nodes[nodeID]
        let surface = lattice.surfaceBytes(of: nodeID)
        let before = codePointsBefore(lattice, begin: node.begin)
        let after = codePointsAfter(lattice, end: node.end)
        let plus = Self.utf8Slice("+")
        let slash = Self.utf8Slice("/")

        if node.attributes.contains(.counterSandhiNumber) {
            let lastPron = Self.utf8Slice(node.parts.last?.pron ?? "")
            sink.addWeight(1.0, key: Self.keyCntSNum)
            sink.addNamed(1.0, name: "CNT_S_NUM_S", args: [surface])
            sink.addNamed(1.0, name: "CNT_S_NUM_PN", args: [lastPron])
            sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_NUM_L1+PN:"), before, plus, lastPron])
            sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_NUM_PN+R1:"), lastPron, plus, after])
            sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_NUM_L1+SPN+R1:"), before, plus, surface, slash, lastPron, plus, after])
            return
        }
        if node.attributes.contains(.counterSandhiSuffix) != true {
            return
        }

        sink.addWeight(1.0, key: Self.keyCntSSuf)
        let pron = Self.utf8Slice(node.concatenatedPron())
        sink.addNamed(1.0, name: "CNT_S_SUF_SP", args: [surface, pron])
        if after.isEmpty != true {
            sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_SUF_SP+R1:"), surface, slash, pron, plus, after])
        }

        var earliestNum = -1
        for leftID in lattice.prevNodes(of: nodeID)
        where lattice.nodes[leftID].semioticType == SemioticType.integer.rawValue {
            if earliestNum < 0 || lattice.nodes[leftID].begin < lattice.nodes[earliestNum].begin {
                earliestNum = leftID
            }
        }
        if earliestNum < 0 {
            return
        }

        sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_SUF_L1+SP:"), lattice.surfaceBytes(of: earliestNum), plus, surface, slash, pron])
        let beforeNum = codePointsBefore(lattice, begin: lattice.nodes[earliestNum].begin)
        if beforeNum.isEmpty != true {
            sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_SUF_L2+SP:"), beforeNum, plus, surface, slash, pron])
            if after.isEmpty != true {
                sink.addRaw(1.0, parts: [Self.utf8Slice("CNT_S_SUF_L2+SP+R1:"), beforeNum, plus, surface, slash, pron, plus, after])
            }
        }
    }

    private func populateElectronicFeatures<Accumulator: FeatureAccumulating>(
        identity: String,
        in lattice: Lattice,
        nodeID: Int,
        into sink: inout Accumulator
    ) {
        let urlTypes = lattice.text.urlTypes
        if urlTypes.isEmpty {
            return
        }
        let pos = lattice.text.skipWhitespaces(from: lattice.nodes[nodeID].begin)
        let type = urlTypes[pos]
        if type != .none {
            sink.addNamed(0.5, name: identity, args: [Self.utf8Slice(type.featureName())])
        }
    }

    private func populateLSEQASWD<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        into sink: inout Accumulator
    ) {
        let node = lattice.nodes[nodeID]
        if node.attributes.isDisjoint(with: [.aswd, .lseq]) {
            return
        }
        let tagString = if node.attributes.contains(.aswd) { "ASWD" } else { "LSEQ" }
        let tagBytes = Self.utf8Slice(tagString)
        sink.addWeight(1.0, key: Array(tagString.utf8))
        populateElectronicFeatures(
            identity: tagString,
            in: lattice,
            nodeID: nodeID,
            into: &sink
        )

        let surface = Array(lattice.surfaceBytes(of: nodeID))
        var vowels = 0
        var consonants = 0
        var maxConsonants = 0
        var maxVowels = 0
        var runConsonants = 0
        var runVowels = 0

        for byte in surface {
            if 0x80 <= byte {
                maxConsonants = max(runConsonants, maxConsonants)
                runConsonants = 0
                maxVowels = max(runVowels, maxVowels)
                runVowels = 0
                continue
            }
            if Populator.isASCIIVowel(byte) {
                vowels += 1
                runVowels += 1
                maxConsonants = max(runConsonants, maxConsonants)
                runConsonants = 0
                continue
            }
            consonants += 1
            runConsonants += 1
            maxVowels = max(runVowels, maxVowels)
            runVowels = 0
        }
        maxConsonants = max(runConsonants, maxConsonants)
        maxVowels = max(runVowels, maxVowels)

        if 0 < maxConsonants {
            let bucket = if 4 <= maxConsonants { ">=4" } else { String(maxConsonants) }
            sink.addRaw(1.0, parts: [tagBytes, Self.utf8Slice(":MAX_CONSECUTIVE_CONSONANTS:"), Self.utf8Slice(bucket)])
        }
        if 0 < maxVowels {
            let bucket = if 3 <= maxVowels { ">=3" } else { String(maxVowels) }
            sink.addRaw(1.0, parts: [tagBytes, Self.utf8Slice(":MAX_CONSECUTIVE_VOWELS:"), Self.utf8Slice(bucket)])
        }
        if vowels != 0 || consonants != 0 {
            let ratio = Self.ratioBucket(vowels: vowels, consonants: consonants)
            sink.addRaw(1.0, parts: [tagBytes, Self.utf8Slice(":VOWEL_TO_CONSONANT_RATIO:"), Self.utf8Slice(ratio)])
        }
        let lengthBucket = if 6 <= surface.count { "6+" } else { String(surface.count) }
        sink.addRaw(1.0, parts: [tagBytes, Self.utf8Slice(":LEN"), Self.utf8Slice(lengthBucket)])
    }

    static func ratioBucket(vowels: Int, consonants: Int) -> String {
        if vowels == 0 {
            return "0"
        }
        if consonants == 0 {
            return "inf"
        }
        if vowels == consonants {
            return "1"
        }
        var numerator = vowels
        var denominator = consonants
        var prefix = ""
        if denominator < numerator {
            swap(&numerator, &denominator)
            prefix = "1 + "
        }
        let thresholds: [(Int, Int, String)] = [
            (6, 1, "(0, 1/6]"),
            (5, 1, "(1/6, 1/5]"),
            (4, 1, "(1/5, 1/4]"),
            (3, 1, "(1/4, 1/3]"),
            (2, 1, "(1/3, 1/2]"),
            (3, 2, "(1/2, 2/3]"),
            (4, 3, "(2/3, 3/4]"),
            (5, 4, "(3/4, 4/5]"),
            (6, 5, "(4/5, 5/6]")
        ]
        for (a, b, label) in thresholds where (numerator * a) <= (b * denominator) {
            return prefix + label
        }
        return prefix + "(5/6, 1]"
    }

    private func populateContextLetters<Accumulator: FeatureAccumulating>(
        in lattice: Lattice,
        nodeID: Int,
        letters: CodePointDistances,
        into sink: inout Accumulator
    ) {
        if letters.left.isEmpty {
            return
        }
        let window = 20
        let node = lattice.nodes[nodeID]
        let precedingDist: Int? = if 0 < node.begin, let dist = letters.left[node.begin - 1], (dist + 1) <= window {
            dist + 1
        } else {
            nil
        }
        let followingDist: Int? = if let dist = letters.right[node.end], (dist + 1) <= window {
            dist + 1
        } else {
            nil
        }
        if precedingDist == nil && followingDist == nil {
            return
        }

        let text = lattice.text
        let identity = nodeIDentity(lattice, nodeID: nodeID)
        let firstCat = text.categories[node.surfaceBegin]
        let includeAdjacentLetter = node.hasSemioticType()
            || CharCategory.isPunctuation(firstCat)
            || CharCategory.isSymbol(firstCat)

        if let dist = precedingDist {
            let pos = node.begin - dist
            if includeAdjacentLetter || dist != 1 {
                sink.addNamed(1.0, name: "LEFT_LETTER", args: [text.bytes(from: pos, to: pos + 1), identity])
            }
            sink.addNamed(1.0, name: "LEFT_LETTER_CATEGORY", args: [text.categories[pos..<(pos + 1)], identity])
        }
        if let dist = followingDist {
            let pos = (node.end + dist) - 1
            if includeAdjacentLetter || dist != 1 {
                sink.addNamed(1.0, name: "RIGHT_LETTER", args: [text.bytes(from: pos, to: pos + 1), identity])
            }
            sink.addNamed(1.0, name: "RIGHT_LETTER_CATEGORY", args: [text.categories[pos..<(pos + 1)], identity])
        }
    }
}
