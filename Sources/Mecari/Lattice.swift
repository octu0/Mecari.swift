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
        var builtScalars: [UInt32] = []
        var builtUTF8: [UInt8] = []
        var builtOffsets: [Int] = []
        var builtCategories: [UInt8] = []
        var builtProperties: [CodePointProperties] = []

        for scalar in text.unicodeScalars {
            builtOffsets.append(builtUTF8.count)
            builtScalars.append(scalar.value)
            UTF8.encode(scalar) { builtUTF8.append($0) }
            let prop = UnicodeTable.propertiesOfScalar(scalar)
            builtProperties.append(prop)
            builtCategories.append(prop.featureCategory())
        }
        builtOffsets.append(builtUTF8.count)
        builtCategories.append(CharCategory.other)

        self.scalars = builtScalars
        self.utf8 = builtUTF8
        self.offsets = builtOffsets
        self.categories = builtCategories
        self.properties = builtProperties
        self.urlTypes = URLMatcher.buildCodePointURLTypes(
            scalars: builtScalars,
            properties: builtProperties
        )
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
