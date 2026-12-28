// Ported from google/mecari and subako-nlp (Apache License 2.0).

/// Feature-letter character categories (`'A' + CharacterCategory`).
enum CharCategory {
    static let whiteSpace = UInt8(ascii: "c")
    static let other = UInt8(ascii: "d")
    static let decimalDigit = UInt8(ascii: "S")

    @inline(__always)
    static func isLetter(_ category: UInt8) -> Bool {
        category == UInt8(ascii: "A")
            || category == UInt8(ascii: "C")
            || category == UInt8(ascii: "E")
            || category == UInt8(ascii: "F")
            || category == UInt8(ascii: "G")
            || category == UInt8(ascii: "H")
            || category == UInt8(ascii: "I")
            || category == UInt8(ascii: "M")
    }

    @inline(__always)
    static func isPunctuation(_ category: UInt8) -> Bool {
        UInt8(ascii: "V") <= category && category <= UInt8(ascii: "\\")
    }

    @inline(__always)
    static func isSymbol(_ category: UInt8) -> Bool {
        UInt8(ascii: "]") <= category && category <= UInt8(ascii: "`")
    }
}

/// Pre-indexed input text storing Unicode scalars, UTF-8 byte offsets, per-code-point ICU properties, and URL span classifications.
struct MecariText: Sendable {
    let scalars: [UInt32]
    let utf8: [UInt8]
    let offsets: [Int]
    let categories: [UInt8]
    let properties: [CodePointProperties]
    let urlTypes: [URLSpanType]

    init(_ text: String) {
        var mutableText = text
        let builtUTF8: [UInt8] = mutableText.withUTF8 { srcBuffer in
            let byteCount = srcBuffer.count
            if byteCount == 0 {
                return []
            }
            guard let srcBase = srcBuffer.baseAddress else {
                return []
            }
            return Array<UInt8>(unsafeUninitializedCapacity: byteCount) { dstBuffer, initializedCount in
                if let dstBase = dstBuffer.baseAddress {
                    dstBase.update(from: srcBase, count: byteCount)
                }
                initializedCount = byteCount
            }
        }

        let byteCount = builtUTF8.count
        if byteCount == 0 {
            self.scalars = []
            self.utf8 = []
            self.offsets = [0]
            self.categories = [CharCategory.other]
            self.properties = []
            self.urlTypes = []
            return
        }

        let capacity = byteCount + 1
        var builtOffsets: [Int] = []
        var builtCategories: [UInt8] = []
        var builtProperties: [CodePointProperties] = []
        let builtScalars = Array<UInt32>(unsafeUninitializedCapacity: capacity) { scalarsBuf, scalarsCount in
            var decodedCount = 0
            builtOffsets = Array<Int>(unsafeUninitializedCapacity: capacity) { offsetsBuf, offsetsCount in
                builtCategories = Array<UInt8>(unsafeUninitializedCapacity: capacity) { categoriesBuf, categoriesCount in
                    builtProperties = Array<CodePointProperties>(unsafeUninitializedCapacity: capacity) { propertiesBuf, propertiesCount in
                        decodedCount = Self.decodeAllUTF8(
                            utf8: builtUTF8,
                            scalarsBuf: scalarsBuf,
                            offsetsBuf: offsetsBuf,
                            categoriesBuf: categoriesBuf,
                            propertiesBuf: propertiesBuf
                        )
                        propertiesCount = decodedCount
                    }
                    categoriesCount = decodedCount + 1
                }
                offsetsCount = decodedCount + 1
            }
            scalarsCount = decodedCount
        }

        self.scalars = builtScalars
        self.utf8 = builtUTF8
        self.offsets = builtOffsets
        self.categories = builtCategories
        self.properties = builtProperties
        self.urlTypes = if URLMatcher.hasPotentialURLTrigger(builtUTF8) {
            URLMatcher.buildCodePointURLTypes(
                scalars: builtScalars,
                properties: builtProperties
            )
        } else {
            []
        }
    }

    @inline(__always)
    private static func writeASCIIScalar(
        byte: UInt8,
        byteOffset: Int,
        outIndex: Int,
        bmpPtr: UnsafePointer<UInt64>,
        scalarsOut: UnsafeMutablePointer<UInt32>,
        offsetsOut: UnsafeMutablePointer<Int>,
        categoriesOut: UnsafeMutablePointer<UInt8>,
        propertiesOut: UnsafeMutablePointer<CodePointProperties>
    ) {
        let cp = Int(byte)
        let packed = bmpPtr[cp]
        scalarsOut[outIndex] = UInt32(cp)
        offsetsOut[outIndex] = byteOffset
        propertiesOut[outIndex] = CodePointProperties(packed: packed)
        categoriesOut[outIndex] = UInt8((packed >> 35) & 0x3F) + 65
    }

    private static func decodeAllUTF8(
        utf8: [UInt8],
        scalarsBuf: UnsafeMutableBufferPointer<UInt32>,
        offsetsBuf: UnsafeMutableBufferPointer<Int>,
        categoriesBuf: UnsafeMutableBufferPointer<UInt8>,
        propertiesBuf: UnsafeMutableBufferPointer<CodePointProperties>
    ) -> Int {
        guard let scalarsOut = scalarsBuf.baseAddress,
              let offsetsOut = offsetsBuf.baseAddress,
              let categoriesOut = categoriesBuf.baseAddress,
              let propertiesOut = propertiesBuf.baseAddress else {
            return 0
        }
        return utf8.withUnsafeBufferPointer { utf8Buf in
            guard let utf8Ptr = utf8Buf.baseAddress else {
                offsetsOut[0] = 0
                categoriesOut[0] = CharCategory.other
                return 0
            }
            return UnicodeTable.withBMPTablePointer { bmpPtr in
                decodeUTF8Stream(
                    utf8Ptr: utf8Ptr,
                    byteCount: utf8Buf.count,
                    bmpPtr: bmpPtr,
                    scalarsOut: scalarsOut,
                    offsetsOut: offsetsOut,
                    categoriesOut: categoriesOut,
                    propertiesOut: propertiesOut
                )
            }
        }
    }

    private static func decodeUTF8Stream(
        utf8Ptr: UnsafePointer<UInt8>,
        byteCount: Int,
        bmpPtr: UnsafePointer<UInt64>,
        scalarsOut: UnsafeMutablePointer<UInt32>,
        offsetsOut: UnsafeMutablePointer<Int>,
        categoriesOut: UnsafeMutablePointer<UInt8>,
        propertiesOut: UnsafeMutablePointer<CodePointProperties>
    ) -> Int {
        let rawUTF8 = UnsafeRawPointer(utf8Ptr)
        let highBitMask = SIMD16<UInt8>(repeating: 0x80)
        var byteIndex = 0
        var outIndex = 0

        while byteIndex < byteCount {
            let b0 = utf8Ptr[byteIndex]
            if b0 < 0x80 {
                while (byteIndex + 16) <= byteCount {
                    let chunk = rawUTF8.loadUnaligned(
                        fromByteOffset: byteIndex,
                        as: SIMD16<UInt8>.self
                    )
                    if (chunk & highBitMask) != .zero {
                        break
                    }
                    writeASCIIScalar(byte: chunk[0], byteOffset: byteIndex + 0, outIndex: outIndex + 0, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[1], byteOffset: byteIndex + 1, outIndex: outIndex + 1, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[2], byteOffset: byteIndex + 2, outIndex: outIndex + 2, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[3], byteOffset: byteIndex + 3, outIndex: outIndex + 3, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[4], byteOffset: byteIndex + 4, outIndex: outIndex + 4, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[5], byteOffset: byteIndex + 5, outIndex: outIndex + 5, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[6], byteOffset: byteIndex + 6, outIndex: outIndex + 6, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[7], byteOffset: byteIndex + 7, outIndex: outIndex + 7, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[8], byteOffset: byteIndex + 8, outIndex: outIndex + 8, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[9], byteOffset: byteIndex + 9, outIndex: outIndex + 9, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[10], byteOffset: byteIndex + 10, outIndex: outIndex + 10, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[11], byteOffset: byteIndex + 11, outIndex: outIndex + 11, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[12], byteOffset: byteIndex + 12, outIndex: outIndex + 12, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[13], byteOffset: byteIndex + 13, outIndex: outIndex + 13, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[14], byteOffset: byteIndex + 14, outIndex: outIndex + 14, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    writeASCIIScalar(byte: chunk[15], byteOffset: byteIndex + 15, outIndex: outIndex + 15, bmpPtr: bmpPtr, scalarsOut: scalarsOut, offsetsOut: offsetsOut, categoriesOut: categoriesOut, propertiesOut: propertiesOut)
                    byteIndex += 16
                    outIndex += 16
                }
                while byteIndex < byteCount && utf8Ptr[byteIndex] < 0x80 {
                    writeASCIIScalar(
                        byte: utf8Ptr[byteIndex],
                        byteOffset: byteIndex,
                        outIndex: outIndex,
                        bmpPtr: bmpPtr,
                        scalarsOut: scalarsOut,
                        offsetsOut: offsetsOut,
                        categoriesOut: categoriesOut,
                        propertiesOut: propertiesOut
                    )
                    byteIndex += 1
                    outIndex += 1
                }
                continue
            }

            if b0 < 0xF0 {
                let cp: Int = if 0xE0 <= b0 {
                    ((Int(b0) & 0x0F) << 12)
                        | ((Int(utf8Ptr[byteIndex + 1]) & 0x3F) << 6)
                        | (Int(utf8Ptr[byteIndex + 2]) & 0x3F)
                } else {
                    ((Int(b0) & 0x1F) << 6)
                        | (Int(utf8Ptr[byteIndex + 1]) & 0x3F)
                }
                let step: Int = if 0xE0 <= b0 { 3 } else { 2 }
                let packed = bmpPtr[cp]
                scalarsOut[outIndex] = UInt32(cp)
                offsetsOut[outIndex] = byteIndex
                propertiesOut[outIndex] = CodePointProperties(packed: packed)
                categoriesOut[outIndex] = UInt8((packed >> 35) & 0x3F) + 65
                byteIndex += step
                outIndex += 1
                continue
            }

            let cp = ((UInt32(b0) & 0x07) << 18)
                | ((UInt32(utf8Ptr[byteIndex + 1]) & 0x3F) << 12)
                | ((UInt32(utf8Ptr[byteIndex + 2]) & 0x3F) << 6)
                | (UInt32(utf8Ptr[byteIndex + 3]) & 0x3F)
            let prop = UnicodeTable.properties(of: cp)
            scalarsOut[outIndex] = cp
            offsetsOut[outIndex] = byteIndex
            propertiesOut[outIndex] = prop
            categoriesOut[outIndex] = prop.featureCategory()
            byteIndex += 4
            outIndex += 1
        }

        offsetsOut[outIndex] = byteCount
        categoriesOut[outIndex] = CharCategory.other
        return outIndex
    }

    @inline(__always)
    func count() -> Int {
        scalars.count
    }

    @inline(__always)
    func bytes(from begin: Int, to end: Int) -> ArraySlice<UInt8> {
        utf8[offsets[begin]..<offsets[end]]
    }

    @inline(__always)
    func string(from begin: Int, to end: Int) -> String {
        String(
            decoding: bytes(from: begin, to: end),
            as: UTF8.self
        )
    }

    @inline(__always)
    func isWhitespace(at index: Int) -> Bool {
        categories[index] == CharCategory.whiteSpace
    }

    @inline(__always)
    func skipWhitespaces(from startPosition: Int) -> Int {
        var current = startPosition
        let total = scalars.count
        while current < total {
            if isWhitespace(at: current) != true {
                return current
            }
            current += 1
        }
        return total
    }

    @inline(__always)
    func findLastPrecedingSpace(before position: Int) -> Int {
        var current = position - 1
        while 0 <= current {
            if isWhitespace(at: current) != true {
                return current + 1
            }
            current -= 1
        }
        return 0
    }

    @inline(__always)
    func codePointIndex(forUTF8Offset utf8Offset: Int) -> Int {
        var low = 0
        var high = scalars.count
        while low < high {
            let mid = (low + high) >> 1
            if offsets[mid] < utf8Offset {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

/// Code-point span where `beginWS` includes preceding whitespace and `begin` starts at the surface.
struct Span: Equatable, Sendable {
    var beginWS: Int
    var begin: Int
    var end: Int

    init(beginWS: Int, begin: Int, end: Int) {
        self.beginWS = beginWS
        self.begin = begin
        self.end = end
    }

    @inline(__always)
    static func notFound() -> Span {
        Span(
            beginWS: 0,
            begin: 0,
            end: 0
        )
    }

    @inline(__always)
    func size() -> Int {
        end - begin
    }

    @inline(__always)
    func isFound() -> Bool {
        end != 0
    }
}

struct NodeAttributes: OptionSet, Sendable {
    let rawValue: UInt32

    static let unknown = NodeAttributes(rawValue: 1 << 0)
    static let lseq = NodeAttributes(rawValue: 1 << 1)
    static let aswd = NodeAttributes(rawValue: 1 << 2)
    static let counterSandhiNumber = NodeAttributes(rawValue: 1 << 3)
    static let counterSandhiSuffix = NodeAttributes(rawValue: 1 << 4)
    static let annotationInserted = NodeAttributes(rawValue: 1 << 5)
    static let annotationMatch = NodeAttributes(rawValue: 1 << 6)
    static let passthrough = NodeAttributes(rawValue: 1 << 7)
    static let invalid = NodeAttributes(rawValue: 1 << 8)
}

struct LatticeNode: Sendable {
    var begin: Int
    var surfaceBegin: Int
    var end: Int
    var parts: [PronPart]
    var attributes: NodeAttributes
    var semioticType: Int
    var score: Float
    var prevConstraints: [Int]
    var backtraceScore: Float
    var prev: Int
    var deleted: Bool

    init(begin: Int, surfaceBegin: Int, end: Int) {
        self.begin = begin
        self.surfaceBegin = surfaceBegin
        self.end = end
        self.parts = []
        self.attributes = []
        self.semioticType = 0
        self.score = 0
        self.prevConstraints = []
        self.backtraceScore = 0
        self.prev = -1
        self.deleted = false
    }

    @inline(__always)
    func hasSemioticType() -> Bool {
        semioticType != 0
    }

    func concatenatedPron() -> String {
        if parts.count == 1 {
            return parts[0].pron
        }
        var output = ""
        for part in parts {
            output += part.pron
        }
        return output
    }

    func cleanReadingPiece() -> String {
        var joined = ""
        for part in parts {
            let pron = part.pron
            if pron.isEmpty != true && SpecialPron.isSpecial(pron) != true {
                for scalar in pron.unicodeScalars where scalar.value != 0x20 {
                    joined.unicodeScalars.append(scalar)
                }
            }
        }
        return joined
    }
}

/// Value-type Japanese lattice supporting predecessor edge constraints, geminate edge removal, and Viterbi decoding.
struct Lattice: Sendable {
    let text: MecariText
    var nodes: [LatticeNode]
    var beginNodes: [[Int]]
    var endNodes: [[Int]]
    var longestBegin: [Int]
    var longestEnd: [Int]
    let bos: Int
    let eos: Int

    init(_ text: MecariText) {
        self.text = text
        let length = text.count()
        var initialBeginNodes = Array(repeating: [Int](), count: length + 1)
        var initialEndNodes = Array(repeating: [Int](), count: length + 1)
        var initialLongestBegin = Array(repeating: -1, count: length + 1)
        var initialLongestEnd = Array(repeating: -1, count: length + 1)

        let bosNode = LatticeNode(
            begin: 0,
            surfaceBegin: 0,
            end: 0
        )
        let eosNode = LatticeNode(
            begin: length,
            surfaceBegin: length,
            end: length
        )
        self.bos = 0
        self.eos = 1
        self.nodes = [bosNode, eosNode]

        initialEndNodes[0].append(0)
        initialBeginNodes[length].append(1)
        initialLongestEnd[0] = 0
        initialLongestBegin[length] = 1

        self.beginNodes = initialBeginNodes
        self.endNodes = initialEndNodes
        self.longestBegin = initialLongestBegin
        self.longestEnd = initialLongestEnd
    }

    @inline(__always)
    func size() -> Int {
        text.count()
    }

    mutating func insert(begin: Int, surfaceBegin: Int, end: Int) -> Int {
        let id = nodes.count
        nodes.append(
            LatticeNode(
                begin: begin,
                surfaceBegin: surfaceBegin,
                end: end
            )
        )
        beginNodes[begin].append(id)
        endNodes[end].append(id)
        if longestBegin[begin] < 0 || nodes[longestBegin[begin]].end < end {
            longestBegin[begin] = id
        }
        if longestEnd[end] < 0 || begin < nodes[longestEnd[end]].begin {
            longestEnd[end] = id
        }
        return id
    }

    mutating func insertSpan(_ span: Span) -> Int {
        insert(
            begin: span.beginWS,
            surfaceBegin: span.begin,
            end: span.end
        )
    }

    mutating func cloneNode(_ sourceID: Int) -> Int {
        let source = nodes[sourceID]
        let clonedID = insert(
            begin: source.begin,
            surfaceBegin: source.surfaceBegin,
            end: source.end
        )
        nodes[clonedID].attributes = source.attributes
        nodes[clonedID].semioticType = source.semioticType
        nodes[clonedID].parts = source.parts
        return clonedID
    }

    @inline(__always)
    func hasNode(begin: Int, end: Int) -> Bool {
        if begin < 0 || beginNodes.count <= begin {
            return false
        }
        return beginNodes[begin].contains { nodes[$0].end == end }
    }

    @inline(__always)
    func surface(of id: Int) -> String {
        let node = nodes[id]
        return text.string(
            from: node.surfaceBegin,
            to: node.end
        )
    }

    @inline(__always)
    func surfaceBytes(of id: Int) -> ArraySlice<UInt8> {
        let node = nodes[id]
        return text.bytes(
            from: node.surfaceBegin,
            to: node.end
        )
    }

    mutating func addConstraint(from leftID: Int, to rightID: Int) {
        if nodes[rightID].prevConstraints.contains(leftID) != true {
            nodes[rightID].prevConstraints.append(leftID)
        }
    }

    mutating func optimizePrevConstraints(of rightID: Int) {
        let boundary = nodes[rightID].begin
        if nodes[rightID].prevConstraints.count == endNodes[boundary].count {
            nodes[rightID].prevConstraints.removeAll(keepingCapacity: false)
        }
    }

    /// Removes edges between `leftIDs` and `rightIDs` (`TextLatticeWithPrevConstraints::RemoveEdges`), deleting any right node that loses every incoming edge.
    mutating func removeEdges(from leftIDs: Set<Int>, to rightIDs: [Int]) {
        if leftIDs.isEmpty || rightIDs.isEmpty {
            return
        }
        let boundary = nodes[rightIDs[0]].begin
        let allLeftNodes = endNodes[boundary]
        var orphans: [Int] = []

        for rightID in rightIDs {
            if nodes[rightID].prevConstraints.isEmpty {
                var allowedPredecessors: [Int] = []
                for leftID in allLeftNodes where leftIDs.contains(leftID) != true {
                    allowedPredecessors.append(leftID)
                }
                if allowedPredecessors.isEmpty {
                    orphans.append(rightID)
                } else {
                    nodes[rightID].prevConstraints = allowedPredecessors
                }
            } else {
                nodes[rightID].prevConstraints.removeAll { leftIDs.contains($0) }
                if nodes[rightID].prevConstraints.isEmpty {
                    orphans.append(rightID)
                }
            }
        }

        deleteNodes(orphans)
    }

    @inline(__always)
    func isFullyConnectedLeft(_ id: Int) -> Bool {
        let constraints = nodes[id].prevConstraints
        return constraints.isEmpty || constraints.count == endNodes[nodes[id].begin].count
    }

    @inline(__always)
    func prevNodes(of id: Int) -> [Int] {
        if isFullyConnectedLeft(id) {
            return endNodes[nodes[id].begin]
        }
        return nodes[id].prevConstraints
    }

    @inline(__always)
    func hasEdge(from leftID: Int, to rightID: Int) -> Bool {
        isFullyConnectedLeft(rightID) || nodes[rightID].prevConstraints.contains(leftID)
    }

    mutating func deleteNodes(_ ids: [Int]) {
        if ids.isEmpty {
            return
        }
        let deletedSet = Set(ids)
        var affectedBegins = Set<Int>()
        var affectedEnds = Set<Int>()
        for id in ids {
            nodes[id].deleted = true
            affectedBegins.insert(nodes[id].begin)
            affectedEnds.insert(nodes[id].end)
        }
        for begin in affectedBegins {
            beginNodes[begin].removeAll { deletedSet.contains($0) }
            var longest = -1
            for id in beginNodes[begin] {
                if longest < 0 || nodes[longest].end < nodes[id].end {
                    longest = id
                }
            }
            longestBegin[begin] = longest
        }
        for end in affectedEnds {
            endNodes[end].removeAll { deletedSet.contains($0) }
            var longest = -1
            for id in endNodes[end] {
                if longest < 0 || nodes[longest].begin < nodes[id].begin {
                    longest = id
                }
            }
            longestEnd[end] = longest
        }
    }

    @inline(__always)
    func hasPrevNode(_ id: Int) -> Bool {
        nodes[id].prevConstraints.isEmpty != true || endNodes[nodes[id].begin].isEmpty != true
    }

    @inline(__always)
    func hasNextNode(_ id: Int) -> Bool {
        let endPos = nodes[id].end
        return beginNodes[endPos].contains { hasEdge(from: id, to: $0) }
    }

    mutating func decode() -> [Int] {
        func isReachable(_ id: Int) -> Bool {
            id == bos || 0 <= nodes[id].prev
        }

        func selectBestPredecessor(for rightID: Int) {
            nodes[rightID].prev = -1
            var bestScore: Float = 0
            var bestPredecessor = -1
            let nodeScore = nodes[rightID].score
            for leftID in prevNodes(of: rightID) where isReachable(leftID) {
                let candidateScore = nodes[leftID].backtraceScore + nodeScore
                if bestPredecessor < 0 || bestScore < candidateScore {
                    bestScore = candidateScore
                    bestPredecessor = leftID
                }
            }
            if 0 <= bestPredecessor {
                nodes[rightID].prev = bestPredecessor
                nodes[rightID].backtraceScore = bestScore
            }
        }

        let length = text.count()
        if 0 < length {
            for end in 1...length {
                for rightID in endNodes[end] {
                    selectBestPredecessor(for: rightID)
                }
            }
        }
        selectBestPredecessor(for: eos)

        var reversedPath: [Int] = []
        var cursor = nodes[eos].prev
        while 0 <= cursor && 0 <= nodes[cursor].prev {
            reversedPath.append(cursor)
            cursor = nodes[cursor].prev
        }
        if reversedPath.isEmpty || nodes[reversedPath[reversedPath.count - 1]].prev != bos {
            return []
        }
        return reversedPath.reversed()
    }
}

/// Associative right-to-left reading accumulator preserving inter-word spaces while suppressing leading or silence-adjacent spaces.
private struct ReadingSuffixState {
    let reading: String
    let firstNonEmptyHasSpace: Bool

    static func prepend(
        piece: String,
        hasSpace: Bool,
        onto suffix: ReadingSuffixState
    ) -> ReadingSuffixState {
        if piece.isEmpty {
            return suffix
        }
        if suffix.reading.isEmpty {
            return ReadingSuffixState(
                reading: piece,
                firstNonEmptyHasSpace: hasSpace
            )
        }
        let combined: String = if suffix.firstNonEmptyHasSpace {
            piece + " " + suffix.reading
        } else {
            piece + suffix.reading
        }
        return ReadingSuffixState(
            reading: combined,
            firstNonEmptyHasSpace: hasSpace
        )
    }
}

/// Dominance key collapsing backward suffixes that share identical legal predecessor sets and suffix readings.
private struct CandidateSuffixKey: Hashable {
    let connectionKey: Int
    let firstNonEmptyHasSpace: Bool
    let suffixReading: String
}

/// Backward A* search entry ordered by exact upper-bound path score (`estimatedTotalScore`).
private struct CandidateSearchState {
    let currentNodeID: Int
    let suffixScore: Float
    let estimatedTotalScore: Float
    let suffixReading: String
    let firstNonEmptyHasSpace: Bool
    let isPrimaryBestPath: Bool
    let insertionOrder: Int
}

/// Binary max-heap ordering `CandidateSearchState` by upper-bound path score, 1-best lineage, and insertion order.
private struct CandidateStateMaxHeap {
    var elements: [CandidateSearchState]

    init() {
        self.elements = []
    }

    @inline(__always)
    private static func isHigherPriority(
        _ lhs: CandidateSearchState,
        than rhs: CandidateSearchState
    ) -> Bool {
        if lhs.estimatedTotalScore != rhs.estimatedTotalScore {
            return rhs.estimatedTotalScore < lhs.estimatedTotalScore
        }
        if lhs.isPrimaryBestPath != rhs.isPrimaryBestPath {
            return lhs.isPrimaryBestPath
        }
        return lhs.insertionOrder < rhs.insertionOrder
    }

    mutating func push(_ state: CandidateSearchState) {
        let childIndex = elements.count
        elements.append(state)
        siftUp(from: childIndex)
    }

    mutating func popMax() -> CandidateSearchState? {
        let count = elements.count
        if count == 0 {
            return nil
        }
        if count == 1 {
            return elements.removeLast()
        }
        let top = elements[0]
        elements[0] = elements.removeLast()
        siftDown(from: 0)
        return top
    }

    private mutating func siftUp(from startIndex: Int) {
        var child = startIndex
        while 0 < child {
            let parent = (child - 1) >> 1
            if Self.isHigherPriority(elements[child], than: elements[parent]) != true {
                break
            }
            elements.swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from rootIndex: Int) {
        var parent = rootIndex
        let count = elements.count
        while true {
            let left = (parent << 1) + 1
            if count <= left {
                break
            }
            let right = left + 1
            let bestChild: Int = if right < count && Self.isHigherPriority(elements[right], than: elements[left]) {
                right
            } else {
                left
            }
            if Self.isHigherPriority(elements[bestChild], than: elements[parent]) != true {
                break
            }
            elements.swapAt(parent, bestChild)
            parent = bestChild
        }
    }
}

extension Lattice {
    /// Enumerates up to `maxCount` distinct Hiragana reading candidates across valid `BOS -> EOS` paths in descending score order.
    func decodeCandidates(maxCount: Int) -> [MecariCandidate] {
        let length = text.count()
        let nodeCount = nodes.count
        if maxCount <= 0 || length == 0 || nodes[bos].deleted {
            return []
        }

        var forwardReachable = [Bool](repeating: false, count: nodeCount)
        var forwardScore = [Float](repeating: 0, count: nodeCount)
        var bestPrev = [Int](repeating: -1, count: nodeCount)
        forwardReachable[bos] = true

        for endPos in 1...length {
            for rightID in endNodes[endPos] where nodes[rightID].deleted != true {
                var bestScore: Float = 0
                var bestPredecessor = -1
                let nodeScore = nodes[rightID].score
                for leftID in prevNodes(of: rightID) where forwardReachable[leftID] {
                    let candidateScore = forwardScore[leftID] + nodeScore
                    if bestPredecessor < 0 || bestScore < candidateScore {
                        bestScore = candidateScore
                        bestPredecessor = leftID
                    }
                }
                if 0 <= bestPredecessor {
                    forwardReachable[rightID] = true
                    forwardScore[rightID] = bestScore
                    bestPrev[rightID] = bestPredecessor
                }
            }
        }

        var bestEOSScore: Float = 0
        var bestEOSPrev = -1
        for leftID in prevNodes(of: eos) where forwardReachable[leftID] {
            let candidateScore = forwardScore[leftID]
            if bestEOSPrev < 0 || bestEOSScore < candidateScore {
                bestEOSScore = candidateScore
                bestEOSPrev = leftID
            }
        }
        if bestEOSPrev < 0 {
            return []
        }

        var bestBoundaryScore = [Float](repeating: 0, count: length + 1)
        var hasReachableBoundary = [Bool](repeating: false, count: length + 1)
        for pos in 0...length {
            var maxScoreAtPos: Float = 0
            var foundAtPos = false
            for leftID in endNodes[pos] where forwardReachable[leftID] {
                let score = forwardScore[leftID]
                if foundAtPos != true || maxScoreAtPos < score {
                    maxScoreAtPos = score
                    foundAtPos = true
                }
            }
            bestBoundaryScore[pos] = maxScoreAtPos
            hasReachableBoundary[pos] = foundAtPos
        }

        func maxPredecessorScore(for rightID: Int) -> Float? {
            if isFullyConnectedLeft(rightID) {
                let beginPos = nodes[rightID].begin
                if hasReachableBoundary[beginPos] {
                    return bestBoundaryScore[beginPos]
                }
                return nil
            }
            var bestConstrained: Float = 0
            var foundConstrained = false
            for leftID in nodes[rightID].prevConstraints where forwardReachable[leftID] {
                let score = forwardScore[leftID]
                if foundConstrained != true || bestConstrained < score {
                    bestConstrained = score
                    foundConstrained = true
                }
            }
            if foundConstrained {
                return bestConstrained
            }
            return nil
        }

        var nodeReadings = [String](repeating: "", count: nodeCount)
        if 2 < nodeCount {
            for nodeID in 2..<nodeCount where forwardReachable[nodeID] {
                nodeReadings[nodeID] = nodes[nodeID].cleanReadingPiece()
            }
        }

        var heap = CandidateStateMaxHeap()
        var nextOrder = 0
        let emptySuffix = ReadingSuffixState(
            reading: "",
            firstNonEmptyHasSpace: false
        )

        for leftID in prevNodes(of: eos) where forwardReachable[leftID] {
            let isPrimary = leftID == bestEOSPrev
            if leftID == bos {
                heap.push(
                    CandidateSearchState(
                        currentNodeID: bos,
                        suffixScore: 0,
                        estimatedTotalScore: 0,
                        suffixReading: "",
                        firstNonEmptyHasSpace: false,
                        isPrimaryBestPath: isPrimary,
                        insertionOrder: nextOrder
                    )
                )
                nextOrder += 1
                continue
            }
            guard let bestPrefix = maxPredecessorScore(for: leftID) else {
                continue
            }
            let leftNode = nodes[leftID]
            let initialReading = ReadingSuffixState.prepend(
                piece: nodeReadings[leftID],
                hasSpace: leftNode.surfaceBegin != leftNode.begin,
                onto: emptySuffix
            )
            let suffixScore = leftNode.score
            heap.push(
                CandidateSearchState(
                    currentNodeID: leftID,
                    suffixScore: suffixScore,
                    estimatedTotalScore: bestPrefix + suffixScore,
                    suffixReading: initialReading.reading,
                    firstNonEmptyHasSpace: initialReading.firstNonEmptyHasSpace,
                    isPrimaryBestPath: isPrimary,
                    insertionOrder: nextOrder
                )
            )
            nextOrder += 1
        }

        var results: [MecariCandidate] = []
        results.reserveCapacity(maxCount)
        var seenReadings = Set<String>()
        var bestPoppedSuffixScore: [CandidateSuffixKey: Float] = [:]

        while let state = heap.popMax() {
            if state.currentNodeID == bos {
                if seenReadings.contains(state.suffixReading) != true {
                    seenReadings.insert(state.suffixReading)
                    results.append(
                        MecariCandidate(
                            reading: state.suffixReading,
                            score: state.suffixScore
                        )
                    )
                    if maxCount <= results.count {
                        break
                    }
                }
                continue
            }

            let currID = state.currentNodeID
            let connKey: Int = if isFullyConnectedLeft(currID) {
                nodes[currID].begin
            } else {
                -1 * (currID + 1)
            }
            let domKey = CandidateSuffixKey(
                connectionKey: connKey,
                firstNonEmptyHasSpace: state.firstNonEmptyHasSpace,
                suffixReading: state.suffixReading
            )
            if let previousBest = bestPoppedSuffixScore[domKey],
               state.suffixScore <= previousBest {
                continue
            }
            bestPoppedSuffixScore[domKey] = state.suffixScore

            let primaryPrev = bestPrev[currID]
            let currentSuffix = ReadingSuffixState(
                reading: state.suffixReading,
                firstNonEmptyHasSpace: state.firstNonEmptyHasSpace
            )

            for leftID in prevNodes(of: currID) where forwardReachable[leftID] {
                let nextIsPrimary = state.isPrimaryBestPath && (leftID == primaryPrev)
                if leftID == bos {
                    heap.push(
                        CandidateSearchState(
                            currentNodeID: bos,
                            suffixScore: state.suffixScore,
                            estimatedTotalScore: state.suffixScore,
                            suffixReading: state.suffixReading,
                            firstNonEmptyHasSpace: false,
                            isPrimaryBestPath: nextIsPrimary,
                            insertionOrder: nextOrder
                        )
                    )
                    nextOrder += 1
                    continue
                }
                guard let bestPrefix = maxPredecessorScore(for: leftID) else {
                    continue
                }
                let leftNode = nodes[leftID]
                let nextReading = ReadingSuffixState.prepend(
                    piece: nodeReadings[leftID],
                    hasSpace: leftNode.surfaceBegin != leftNode.begin,
                    onto: currentSuffix
                )
                let nextSuffixScore = leftNode.score + state.suffixScore
                heap.push(
                    CandidateSearchState(
                        currentNodeID: leftID,
                        suffixScore: nextSuffixScore,
                        estimatedTotalScore: bestPrefix + nextSuffixScore,
                        suffixReading: nextReading.reading,
                        firstNonEmptyHasSpace: nextReading.firstNonEmptyHasSpace,
                        isPrimaryBestPath: nextIsPrimary,
                        insertionOrder: nextOrder
                    )
                )
                nextOrder += 1
            }
        }

        return results
    }
}
