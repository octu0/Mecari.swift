// Ported from google/mecari (Apache License 2.0).

import Foundation

/// Value-type Japanese lattice populator implementing dictionary, semiotic, OOV, geminate edge pruning, and traversability repair.
struct Populator {
    static let asciiLetters: [String] = [
        "えー", "びー", "しー", "でぃー", "いー", "えふ", "じー", "えいち", "あい", "じぇー", "けー", "える", "えむ",
        "えぬ", "おー", "ぴー", "きゅー", "あーる", "えす", "てぃー", "ゆー", "ぶい", "だぶりゅー", "えっくす", "わい", "ぜっと"
    ]

    @inline(__always)
    private static func isInvalidFollowingHiragana(_ cp: UInt32) -> Bool {
        switch cp {
        case 0x3041, 0x3043, 0x3045, 0x3047, 0x3049,
             0x3083, 0x3085, 0x3087, 0x308E, 0x30FC:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    private static func isInvalidFollowingKatakana(_ cp: UInt32) -> Bool {
        switch cp {
        case 0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9,
             0x30E3, 0x30E5, 0x30E7, 0x30EE, 0x30FC:
            return true
        default:
            return false
        }
    }

    var lattice: Lattice
    let outputType: MecariOutputType
    let lexicon: Lexicon
    let suffixWords: SuffixWordVerbalizer?
    let money: MonetaryData?
    let timeZoneData: TimeZoneData?
    let foreignToKana: ForeignToKana?
    var validBoundaries: [Bool]
    var semioticSpans: [(Int, Int)]

    init(
        lattice: Lattice,
        outputType: MecariOutputType,
        lexicon: Lexicon,
        suffixWords: SuffixWordVerbalizer?,
        money: MonetaryData?,
        timeZoneData: TimeZoneData?,
        foreignToKana: ForeignToKana?
    ) {
        self.lattice = lattice
        self.outputType = outputType
        self.lexicon = lexicon
        self.suffixWords = suffixWords
        self.money = money
        self.timeZoneData = timeZoneData
        self.foreignToKana = foreignToKana
        self.validBoundaries = []
        self.semioticSpans = []
    }

    /// Executes `PopulateNodes()`, `PostProcess()`, and `MakeTraversable()` in `BaseJapaneseAnalyzer::PopulateNodes` order.
    mutating func populateAll() {
        populateNodes()
        postProcess()
        makeTraversable()
    }

    mutating func populateNodes() {
        populateValidBoundaries()
        populateDictionaryMatches()
        populateAfterDictionary()
        populateUnknownNodes()
        populateFallback()
        populateFinal()
    }

    mutating func populateAfterDictionary() {
        let numericSpans: [NumericSpan] = if outputType == .tenji {
            NumericSpans.findPureSubMyriadOnly(in: lattice.text)
        } else {
            NumericSpans.findAll(in: lattice.text)
        }
        populateNumbers(numericSpans)
        if outputType != .tenji {
            populateFractions(numericSpans)
            populateRatios(numericSpans)
            populateBasePrefixedDigits(numericSpans)
            populateTimes(timeZoneData, spans: numericSpans)
            populateDates(numericSpans)
            if let monetaryData = money {
                populateMoney(monetaryData, spans: numericSpans)
            }
        }
        populateIterationMark()
    }

    mutating func populateFinal() {
        finishSemiotics()
        if let verbalizer = suffixWords {
            applyNumberSuffix(verbalizer)
        }
    }

    mutating func postProcess() {
        removeInvalidGeminateEdges()
    }

    @inline(__always)
    func isValidNode(_ span: Span) -> Bool {
        validBoundaries[span.beginWS] && validBoundaries[span.end]
    }

    // MARK: Boundaries

    @inline(__always)
    static func isLowerThenUpper(_ left: UnicodeGeneralCategory, _ right: UnicodeGeneralCategory) -> Bool {
        left == .lowercaseLetter && (right == .uppercaseLetter || right == .titlecaseLetter)
    }

    @inline(__always)
    static func isLatticeBoundaryAllowed(
        cp1: UInt32,
        cp2: UInt32,
        props1: CodePointProperties,
        props2: CodePointProperties
    ) -> Bool {
        let cat1 = props1.generalCategory()
        let cat2 = props2.generalCategory()
        if cat1 == cat2 || (cat1.isLetter() && cat2.isLetter()) {
            if props1.scriptID() == props2.scriptID() {
                if cat1 == .decimalDigitNumber {
                    return false
                }
                if props1.isCommonOrInheritedScript() != true
                    && props1.isNonSpaceSegmentedScript() != true
                    && isLowerThenUpper(cat1, cat2) != true {
                    return false
                }
            }
        }
        if cp1 == 0x200D || cp2 == 0x200D {
            return false
        }
        if (0x20D0 <= cp2 && cp2 <= 0x20F0)
            || (0xFE00 <= cp2 && cp2 <= 0xFE0F)
            || (0x1F3FB <= cp2 && cp2 <= 0x1F3FF)
            || (0xE0020 <= cp2 && cp2 <= 0xE0040)
            || (0xE005B <= cp2 && cp2 <= 0xE007F) {
            return false
        }
        return true
    }

    @inline(__always)
    static func isKanaBoundaryAllowed(cp1: UInt32, cp2: UInt32) -> Bool {
        let isHiragana = (0x3041 <= cp1 && cp1 <= 0x3096) || cp1 == 0x30FC
        let isKatakana = (0x30A1 <= cp1 && cp1 <= 0x30FA) || cp1 == 0x30FC
        if isHiragana && isInvalidFollowingHiragana(cp2) {
            return false
        }
        if isKatakana && isInvalidFollowingKatakana(cp2) {
            return false
        }
        return true
    }

    mutating func populateValidBoundaries() {
        let text = lattice.text
        let count = text.count()
        if count == 0 {
            validBoundaries = [false]
            return
        }
        validBoundaries = text.scalars.withUnsafeBufferPointer { scalarBuf in
            text.properties.withUnsafeBufferPointer { propBuf in
                Array<Bool>(unsafeUninitializedCapacity: count + 1) { outBuf, initializedCount in
                    if let outBase = outBuf.baseAddress,
                       let scalarBase = scalarBuf.baseAddress,
                       let propBase = propBuf.baseAddress {
                        outBase[0] = true
                        if 1 < count {
                            var cp1 = scalarBase[0]
                            var props1 = propBase[0]
                            for index in 1..<count {
                                let cp2 = scalarBase[index]
                                let props2 = propBase[index]
                                outBase[index] = Self.isLatticeBoundaryAllowed(
                                    cp1: cp1,
                                    cp2: cp2,
                                    props1: props1,
                                    props2: props2
                                ) && Self.isKanaBoundaryAllowed(cp1: cp1, cp2: cp2)
                                cp1 = cp2
                                props1 = props2
                            }
                        }
                        outBase[count] = true
                    }
                    initializedCount = count + 1
                }
            }
        }
    }

    // MARK: Dictionary Matches

    private mutating func insertDictionaryEntry(_ entry: [PronPart], span: Span) {
        let id = lattice.insertSpan(span)
        if entry.isEmpty {
            lattice.nodes[id].parts = [PronPart.plain(SpecialPron.unknown)]
        } else {
            lattice.nodes[id].parts = entry
        }
    }

    mutating func populateDictionaryMatches() {
        let text = lattice.text
        let total = text.count()
        if total == 0 {
            return
        }
        text.utf8.withUnsafeBytes { rawBuffer in
            text.offsets.withUnsafeBufferPointer { offsetsBuf in
                guard let offsetsBase = offsetsBuf.baseAddress else {
                    return
                }
                var span = Span.notFound()
                while span.begin < total {
                    span.beginWS = span.begin
                    span.begin = text.skipWhitespaces(from: span.begin)
                    if span.begin == total {
                        break
                    }
                    if validBoundaries[span.beginWS] != true {
                        span.begin += 1
                        continue
                    }
                    let startByte = offsetsBase[span.begin]
                    let matches = lexicon.prefixSearch(
                        UnsafeRawBufferPointer(rebasing: rawBuffer[startByte...])
                    )
                    var endPos = span.begin + 1
                    for (byteLength, spellingID) in matches {
                        let targetByte = startByte + byteLength
                        if targetByte < offsetsBase[endPos] {
                            endPos = span.begin + 1
                        }
                        while offsetsBase[endPos] < targetByte {
                            endPos += 1
                        }
                        span.end = endPos
                        if validBoundaries[endPos] != true {
                            continue
                        }
                        for entry in lexicon.entries(for: spellingID) {
                            insertDictionaryEntry(entry, span: span)
                        }
                    }
                    span.begin += 1
                }
            }
        }
    }

    private mutating func populateDictionaryExactMatches(key: String, span: Span) -> Bool {
        guard let spellingID = lexicon.lookup(key) else {
            return false
        }
        var inserted = false
        for entry in lexicon.entries(for: spellingID) {
            insertDictionaryEntry(entry, span: span)
            inserted = true
        }
        return inserted
    }

    // MARK: Iteration Mark 々

    mutating func populateIterationMark() {
        let text = lattice.text
        let total = text.count()
        if total < 2 {
            return
        }
        for index in 1..<total where text.scalars[index] == 0x3005 {
            for prevID in lattice.endNodes[index] {
                let prevNode = lattice.nodes[prevID]
                if prevNode.begin != (index - 1)
                    || prevNode.parts.count != 1
                    || SpecialPron.isSpecial(prevNode.parts[0].pron) {
                    continue
                }
                let insertedID = lattice.insert(
                    begin: index,
                    surfaceBegin: index,
                    end: index + 1
                )
                lattice.nodes[insertedID].parts = [
                    PronPart(
                        pron: prevNode.parts[0].pron,
                        accents: prevNode.parts[0].accents,
                        spelling: "々"
                    )
                ]
                lattice.addConstraint(from: prevID, to: insertedID)
            }
        }
    }

    // MARK: Unknown Words & OOV

    func findUnknownNode(from startIndex: Int) -> Span {
        let text = lattice.text
        let matcher = UnknownMatcher(text: text)
        var cursor = startIndex
        while cursor < text.count() {
            if let endPos = matcher.match(from: cursor) {
                return Span(
                    beginWS: text.findLastPrecedingSpace(before: cursor),
                    begin: cursor,
                    end: endPos
                )
            }
            cursor += 1
        }
        return Span.notFound()
    }

    private func longestSemioticNode(beginningAt begin: Int) -> Int? {
        var bestID: Int? = nil
        for id in lattice.beginNodes[begin] where lattice.nodes[id].hasSemioticType() {
            if let existingID = bestID {
                if lattice.nodes[existingID].end < lattice.nodes[id].end {
                    bestID = id
                }
            } else {
                bestID = id
            }
        }
        return bestID
    }

    mutating func populateUnknownNodes() {
        let text = lattice.text
        var current = Span.notFound()
        while true {
            current = findUnknownNode(from: current.end)
            if current.isFound() != true {
                break
            }

            let longestID = lattice.longestBegin[current.beginWS]
            if 0 <= longestID {
                let longestEnd = lattice.nodes[longestID].end
                if current.end <= longestEnd {
                    current.end = longestEnd
                    continue
                }
                if (longestEnd + 2) == current.end {
                    let nextID = lattice.longestBegin[longestEnd]
                    if 0 <= nextID && lattice.surface(of: nextID) == "'s" {
                        current.end = lattice.nodes[nextID].end
                        continue
                    }
                }
            }

            if let semioticID = longestSemioticNode(beginningAt: current.beginWS) {
                if current.end < lattice.nodes[semioticID].end {
                    current.end = lattice.nodes[semioticID].end
                }
                continue
            }
            if lattice.endNodes[current.end].contains(where: { lattice.nodes[$0].hasSemioticType() }) {
                continue
            }

            var allowOOV = lattice.beginNodes[current.beginWS].isEmpty
            if allowOOV != true && text.properties[current.begin].isCaseSensitive() {
                let surfaceBytes = Array(text.bytes(from: current.begin, to: current.end))
                if let quotePos = surfaceBytes.firstIndex(of: UInt8(ascii: "'")) {
                    allowOOV = quotePos != (surfaceBytes.count - 1)
                }
            }

            // Avoid merging single-apostrophe possessive `'s` (such as Title-case `Obama's`) into one OOV token
            // when `'s` is already in the dictionary, allowing `populateFallback` to populate the stem separately.
            if allowOOV && 4 <= (current.end - current.begin) {
                let surfaceBytes = Array(text.bytes(from: current.begin, to: current.end))
                let endsWithPossessiveS = 2 <= surfaceBytes.count
                    && surfaceBytes[surfaceBytes.count - 2] == UInt8(ascii: "'")
                    && surfaceBytes[surfaceBytes.count - 1] == UInt8(ascii: "s")
                if endsWithPossessiveS
                    && surfaceBytes.firstIndex(of: UInt8(ascii: "'")) == (surfaceBytes.count - 2)
                    && lattice.hasNode(begin: current.end - 2, end: current.end) {
                    allowOOV = false
                }
            }

            if isValidNode(current) {
                if allowOOV {
                    populateUnknownAllowingOOV(current)
                } else {
                    populateUnknownDictionaryOnly(current)
                }
            }
        }
    }

    mutating func populateUnknownAllowingOOV(_ span: Span) {
        if tryPopulateTransformedDictionaryMatch(span) {
            return
        }
        let id = lattice.insertSpan(span)
        populateOOVPron(id)
        lattice.nodes[id].attributes.insert(.unknown)
    }

    mutating func populateUnknownDictionaryOnly(_ span: Span) {
        if tryPopulateTransformedDictionaryMatch(span) {
            return
        }
    }

    private mutating func tryPopulateTransformedDictionaryMatch(_ span: Span) -> Bool {
        let original = lattice.text.string(from: span.begin, to: span.end)
        let folded = original.folding(options: .caseInsensitive, locale: nil)
        if folded != original && isValidNode(span) {
            if populateDictionaryExactMatches(key: folded, span: span) {
                return true
            }
        }
        let nfkc = original.precomposedStringWithCompatibilityMapping
        if nfkc != original && isValidNode(span) {
            if populateDictionaryExactMatches(key: nfkc, span: span) {
                return true
            }
        }
        return false
    }

    mutating func populateOOVPron(_ id: Int) {
        let node = lattice.nodes[id]
        let text = lattice.text
        if JapaneseUtil.isKanaScalars(text.scalars[node.surfaceBegin..<node.end]) {
            let hiragana = JapaneseUtil.kanaToHiraganaReading(lattice.surface(of: id))
            lattice.nodes[id].parts = [PronPart.plain(hiragana)]
            return
        }
        let containsLetter = (node.begin..<node.end).contains { index in
            CharCategory.isLetter(text.categories[index])
        }
        if containsLetter != true {
            lattice.nodes[id].parts = [PronPart.plain(SpecialPron.unknown)]
            return
        }

        var transliterated = false
        if let ftk = foreignToKana,
           let prons = ftk.transliterate(lattice.surface(of: id)) {
            lattice.nodes[id].parts = prons.map { pron in
                let defaultAccent = JapaneseUtil.defaultForeignWordAccentType(pron)
                let accents: [UInt8] = if defaultAccent <= 31 {
                    [defaultAccent]
                } else {
                    []
                }
                return PronPart(
                    pron: pron,
                    accents: accents,
                    spelling: ""
                )
            }
            lattice.nodes[id].attributes.insert(.aswd)
            transliterated = true
        }
        let lseqPopulated = populateLSEQ(id)
        if lseqPopulated != true && transliterated != true {
            lattice.nodes[id].parts = [PronPart.plain(SpecialPron.unknown)]
        }
    }

    @inline(__always)
    static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A") <= byte && byte <= UInt8(ascii: "Z"))
            || (UInt8(ascii: "a") <= byte && byte <= UInt8(ascii: "z"))
    }

    @inline(__always)
    static func isASCIIVowel(_ byte: UInt8) -> Bool {
        let upper = byte & 0xDF
        return upper == UInt8(ascii: "A")
            || upper == UInt8(ascii: "E")
            || upper == UInt8(ascii: "I")
            || upper == UInt8(ascii: "O")
            || upper == UInt8(ascii: "U")
            || upper == UInt8(ascii: "Y")
    }

    static func isLSEQCandidate(_ surface: [UInt8]) -> Bool {
        if surface.allSatisfy(isASCIIAlpha) != true {
            return false
        }
        if surface.count <= 4 {
            return true
        }
        let vowelCount = surface.filter(isASCIIVowel).count
        if vowelCount == 0 || vowelCount == surface.count {
            return true
        }
        let upperCount = surface.filter { UInt8(ascii: "A") <= $0 && $0 <= UInt8(ascii: "Z") }.count
        return (surface.count - upperCount) <= 1
    }

    mutating func populateLSEQ(_ id: Int) -> Bool {
        let surfaceBytes = Array(lattice.surfaceBytes(of: id))
        if surfaceBytes.allSatisfy(Self.isASCIIAlpha) != true {
            return false
        }
        if Self.isLSEQCandidate(surfaceBytes) != true {
            let urlTypes = lattice.text.urlTypes
            let surfaceBegin = lattice.nodes[id].surfaceBegin
            if urlTypes.isEmpty || urlTypes[surfaceBegin] == .none {
                return false
            }
        }
        let existingParts = lattice.nodes[id].parts
        let targetID: Int
        if existingParts.isEmpty != true && (existingParts.count != 1 || existingParts[0].pron != SpecialPron.unknown) {
            let node = lattice.nodes[id]
            let cloned = lattice.insert(
                begin: node.begin,
                surfaceBegin: node.surfaceBegin,
                end: node.end
            )
            lattice.nodes[cloned].attributes.insert(.unknown)
            targetID = cloned
        } else {
            targetID = id
        }
        lattice.nodes[targetID].parts = surfaceBytes.map { byte in
            let letterPron = Self.asciiLetters[Int((byte & 0xDF) - UInt8(ascii: "A"))]
            return PronPart(
                pron: letterPron,
                accents: [1],
                spelling: String(UnicodeScalar(byte))
            )
        }
        lattice.nodes[targetID].attributes.insert(.lseq)
        return true
    }

    // MARK: Fallback

    mutating func populateFallback() {
        let text = lattice.text
        let latticeSize = lattice.size()
        while true {
            var inserted = false
            var pos = 0
            while pos < latticeSize {
                let hasRight = lattice.beginNodes[pos].isEmpty != true
                let hasLeft = lattice.endNodes[pos].isEmpty != true
                let begin = text.skipWhitespaces(from: pos)
                if hasLeft != true && hasRight {
                    var span = Span(beginWS: pos, begin: pos, end: pos)
                    while 0 < span.beginWS {
                        span.beginWS = text.findLastPrecedingSpace(before: span.beginWS - 1)
                        span.begin = text.skipWhitespaces(from: span.beginWS)
                        if 0 < span.size() && isValidNode(span) {
                            populateUnknownAllowingOOV(span)
                            inserted = true
                            break
                        }
                        if span.beginWS == pos {
                            break
                        }
                    }
                }
                if hasLeft && hasRight != true {
                    var span = Span(beginWS: pos, begin: begin, end: begin + 1)
                    while span.end <= latticeSize {
                        if 0 < span.size() && isValidNode(span) {
                            populateUnknownAllowingOOV(span)
                            inserted = true
                            break
                        }
                        span.end += 1
                    }
                }
                pos = begin + 1
            }
            if inserted != true {
                break
            }
        }
    }

    // MARK: Post-Processing & Traversability

    @inline(__always)
    private static func isGeminateCodePoint(_ codePoint: UInt32) -> Bool {
        codePoint == 0x3063 || codePoint == 0x30C3
    }

    @inline(__always)
    private static func hasSmallTsuUTF8Suffix(_ pron: String) -> Bool {
        var copy = pron
        return copy.withUTF8 { utf8 in
            let count = utf8.count
            return 3 <= count
                && utf8[count - 3] == 0xE3
                && utf8[count - 2] == 0x81
                && utf8[count - 1] == 0xA3
        }
    }

    @inline(__always)
    private static func isRemovableGeminateNode(_ node: LatticeNode) -> Bool {
        guard let lastPart = node.parts.last else {
            return false
        }
        if hasSmallTsuUTF8Suffix(lastPart.pron) != true {
            return false
        }
        return node.attributes.isDisjoint(with: [.annotationInserted, .annotationMatch, .passthrough])
    }

    /// Prunes impossible `..っ -> vowel/glide` edges and sentence-final geminates when an explicit `っ`/`ッ` is absent from the surface (`RemoveInvalidGeminateEdges`).
    mutating func removeInvalidGeminateEdges() {
        let length = lattice.size()
        if length == 0 {
            return
        }
        let text = lattice.text
        if 1 < length {
            for boundary in 1..<length {
                if Self.isGeminateCodePoint(text.scalars[boundary - 1]) {
                    continue
                }
                removeInvalidGeminateEdges(at: boundary)
            }
        }

        if Self.isGeminateCodePoint(text.scalars[length - 1]) != true {
            let finalNodes = lattice.endNodes[length]
            var geminateEndNodes: [Int] = []
            var validEndCount = 0
            var validGeminateEndCount = 0
            for id in finalNodes {
                let node = lattice.nodes[id]
                let isValid = node.attributes.contains(.invalid) != true
                if isValid {
                    validEndCount += 1
                }
                if Self.isRemovableGeminateNode(node) {
                    geminateEndNodes.append(id)
                    if isValid {
                        validGeminateEndCount += 1
                    }
                }
            }
            if geminateEndNodes.isEmpty != true
                && geminateEndNodes.count != finalNodes.count
                && (validEndCount == 0 || validGeminateEndCount < validEndCount) {
                lattice.deleteNodes(geminateEndNodes)
            }
        }
    }

    private mutating func removeInvalidGeminateEdges(at boundary: Int) {
        let leftNodes = lattice.endNodes[boundary]
        if leftNodes.count <= 1 {
            return
        }
        var geminateCount = 0
        var validLeftCount = 0
        var validGeminateLeftCount = 0
        for id in leftNodes {
            let node = lattice.nodes[id]
            let isValid = node.attributes.contains(.invalid) != true
            if isValid {
                validLeftCount += 1
            }
            if Self.isRemovableGeminateNode(node) {
                geminateCount += 1
                if isValid {
                    validGeminateLeftCount += 1
                }
            }
        }
        if geminateCount == 0 || geminateCount == leftNodes.count {
            return
        }
        if 0 < validLeftCount && validGeminateLeftCount == validLeftCount {
            return
        }

        var invalidRightIDs: [Int] = []
        for rightID in lattice.beginNodes[boundary] {
            let firstPron = lattice.nodes[rightID].parts.first?.pron ?? ""
            if firstPron != SpecialPron.empty && JapaneseUtil.startsWithGeminatableHiragana(firstPron) != true {
                invalidRightIDs.append(rightID)
            }
        }
        if invalidRightIDs.isEmpty {
            return
        }

        var geminateLeftIDs = Set<Int>(minimumCapacity: geminateCount)
        for id in leftNodes where Self.isRemovableGeminateNode(lattice.nodes[id]) {
            geminateLeftIDs.insert(id)
        }
        lattice.removeEdges(from: geminateLeftIDs, to: invalidRightIDs)
    }

    /// Ensures at least one valid BOS-to-EOS path exists by bridging unreachable gaps with valid-boundary OOV spans (`MakeTraversable`).
    mutating func makeTraversable() {
        let length = lattice.size()
        if length == 0 {
            return
        }
        let text = lattice.text
        var reachableEnd = [Bool](repeating: false, count: length + 1)
        reachableEnd[0] = true
        var prevMaxReachableEnd = 0
        var maxReachableEnd = 0

        while true {
            var pos = maxReachableEnd
            while pos < length && pos <= maxReachableEnd {
                if reachableEnd[pos] {
                    for nodeID in lattice.beginNodes[pos] {
                        let nodeEnd = lattice.nodes[nodeID].end
                        reachableEnd[nodeEnd] = true
                        if maxReachableEnd < nodeEnd {
                            maxReachableEnd = nodeEnd
                        }
                    }
                }
                pos += 1
            }
            if maxReachableEnd == length {
                break
            }

            var span = Span(
                beginWS: maxReachableEnd,
                begin: maxReachableEnd,
                end: maxReachableEnd + 1
            )
            span.begin = text.skipWhitespaces(from: span.beginWS)
            span.end = max(span.end, span.begin + 1)

            while (validBoundaries[span.beginWS] && reachableEnd[span.beginWS]) != true && 0 < span.beginWS {
                span.beginWS -= 1
            }
            span.begin = text.skipWhitespaces(from: span.beginWS)
            if span.beginWS != 0 {
                span.beginWS = text.findLastPrecedingSpace(before: span.beginWS)
            }
            span.end = max(span.end, span.begin + 1)

            while span.end < length && validBoundaries[span.end] != true {
                span.end += 1
            }
            if span.end != length {
                span.end = text.skipWhitespaces(from: span.end)
            }
            if isValidNode(span) != true {
                break
            }

            let insertedID = lattice.insertSpan(span)
            populateOOVPron(insertedID)
            lattice.nodes[insertedID].attributes.insert(.unknown)
            maxReachableEnd = span.end
            reachableEnd[maxReachableEnd] = true
            if maxReachableEnd == length || prevMaxReachableEnd == maxReachableEnd {
                break
            }
            prevMaxReachableEnd = maxReachableEnd
        }
    }
}

/// Non-backtracking OOV span matcher across numbers, Katakana, Latin, emoji, and foreign scripts.
struct UnknownMatcher {
    @inline(__always)
    private static func isInvalidKatakanaStarter(_ cp: UInt32) -> Bool {
        switch cp {
        case 0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9,
             0x30E3, 0x30E5, 0x30E7, 0x308E, 0x30FC:
            return true
        default:
            return false
        }
    }

    let text: MecariText

    func match(from startIndex: Int) -> Int? {
        if let end = matchNumbers(from: startIndex) {
            return end
        }
        if let end = matchKatakana(from: startIndex) {
            return end
        }
        if let end = matchLatin(from: startIndex) {
            return end
        }
        if let end = matchEmoji(from: startIndex) {
            return end
        }
        return matchForeignScript(from: startIndex)
    }

    private func matchNumbers(from startIndex: Int) -> Int? {
        let total = text.count()
        var cursor = startIndex
        while cursor < total && text.properties[cursor].generalCategory().isNumber() {
            cursor += 1
        }
        if cursor == startIndex {
            return nil
        }
        return cursor
    }

    @inline(__always)
    private func isKatakanaLetter(at index: Int) -> Bool {
        text.properties[index].blockCode() == UnicodeBlockCode.katakana && text.scalars[index] != 0x30FB
    }

    private func matchKatakana(from startIndex: Int) -> Int? {
        let total = text.count()
        if total <= startIndex || isKatakanaLetter(at: startIndex) != true {
            return nil
        }
        if Self.isInvalidKatakanaStarter(text.scalars[startIndex]) {
            return nil
        }
        var cursor = startIndex + 1
        while cursor < total && isKatakanaLetter(at: cursor) {
            cursor += 1
        }
        return cursor
    }

    private func matchLatin(from startIndex: Int) -> Int? {
        let total = text.count()
        if total <= startIndex || text.properties[startIndex].hasLatin() != true {
            return nil
        }
        var prevCategory = text.properties[startIndex].generalCategory()
        var cursor = startIndex + 1
        while cursor < total {
            var nextPos = cursor
            if text.scalars[nextPos] == 0x27 {
                nextPos += 1
            }
            if total <= nextPos || text.properties[nextPos].hasLatin() != true {
                break
            }
            let currentCategory = text.properties[nextPos].generalCategory()
            if Populator.isLowerThenUpper(prevCategory, currentCategory) {
                break
            }
            prevCategory = currentCategory
            cursor = nextPos + 1
        }
        return cursor
    }

    private func matchEmoji(from startIndex: Int) -> Int? {
        let total = text.count()
        if total <= startIndex {
            return nil
        }
        let props = text.properties
        if (startIndex + 1) < total
            && props[startIndex + 0].isRegionalIndicator()
            && props[startIndex + 1].isRegionalIndicator() {
            return startIndex + 2
        }
        if props[startIndex].isEmoji() != true {
            return nil
        }

        var cursor = startIndex + 1
        do {
            var tagCursor = cursor
            if tagCursor < total && props[tagCursor].isEmojiModifier() {
                tagCursor += 1
            }
            var tagCount = 0
            while tagCursor < total {
                let cp = text.scalars[tagCursor]
                let isTag = (0xE0020 <= cp && cp <= 0xE0040) || (0xE005B <= cp && cp <= 0xE007E)
                if isTag != true {
                    break
                }
                tagCursor += 1
                tagCount += 1
            }
            if 0 < tagCount && tagCursor < total && text.scalars[tagCursor] == 0xE007F {
                return tagCursor + 1
            }
        }

        do {
            var markCursor = cursor
            if markCursor < total && props[markCursor].isVariationSelector() {
                markCursor += 1
            }
            if markCursor < total && props[markCursor].blockCode() == UnicodeBlockCode.combiningMarksForSymbols {
                return markCursor + 1
            }
        }

        if cursor < total && props[cursor].isVariationSelector() {
            cursor += 1
        }
        if cursor < total && props[cursor].isEmojiModifier() {
            cursor += 1
        }
        while (cursor + 1) < total && text.scalars[cursor + 0] == 0x200D && props[cursor + 1].isEmoji() {
            cursor += 2
            if cursor < total && props[cursor].isVariationSelector() {
                cursor += 1
            }
            if cursor < total && props[cursor].isEmojiModifier() {
                cursor += 1
            }
        }
        return cursor
    }

    private func matchForeignScript(from startIndex: Int) -> Int? {
        let total = text.count()
        if total <= startIndex {
            return nil
        }
        let headProps = text.properties[startIndex]
        if headProps.isCommonOrInheritedScript() || headProps.isNativeJapaneseScript() {
            return nil
        }
        let headScriptID = headProps.scriptID()
        var prevCategory = headProps.generalCategory()
        var cursor = startIndex + 1
        while cursor < total {
            let cursorProps = text.properties[cursor]
            let scriptID = cursorProps.scriptID()
            if scriptID != CodePointProperties.zinhScriptID && scriptID != headScriptID {
                break
            }
            let category = cursorProps.generalCategory()
            if Populator.isLowerThenUpper(prevCategory, category) {
                break
            }
            prevCategory = category
            cursor += 1
        }
        if cursor == (startIndex + 1) {
            return nil
        }
        return cursor
    }
}
