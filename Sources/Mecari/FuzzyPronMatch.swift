// Ported from google/mecari (Apache License 2.0).

/// Phonological equivalence matcher across readings and pronunciations (`FuzzyPronMatch` / `FuzzyPronStartsWith`).
public enum FuzzyPronMatch {
    private static let maxPrefixMatchesPerSide = 24

    private struct FlatPrefixMatch {
        var length: Int32
        var ruleOffset: UInt32
        var ruleCount: UInt16
    }

    private struct BuilderNode {
        var ruleIDs: [UInt16]
        var childBytes: [UInt8]
        var childTargets: [UInt32]
    }

    private struct MatcherTable: Sendable {
        let childOffsets: [UInt32]
        let childCounts: [UInt16]
        let edgeBytes: [UInt8]
        let edgeTargets: [UInt32]
        let ruleOffsets: [UInt32]
        let ruleCounts: [UInt16]
        let flatRuleIDs: [UInt16]

        init(rules: [[String]]) {
            var built: [BuilderNode] = [
                BuilderNode(ruleIDs: [], childBytes: [], childTargets: [])
            ]
            for (ruleIndex, group) in rules.enumerated() {
                let ruleID = UInt16(ruleIndex)
                for pattern in group {
                    var current = 0
                    for byte in pattern.utf8 {
                        var foundTarget = -1
                        let existingBytes = built[current].childBytes
                        for edgeIdx in 0..<existingBytes.count {
                            if existingBytes[edgeIdx] == byte {
                                foundTarget = Int(built[current].childTargets[edgeIdx])
                                break
                            }
                        }
                        if 0 <= foundTarget {
                            current = foundTarget
                        } else {
                            let nextID = built.count
                            built.append(
                                BuilderNode(ruleIDs: [], childBytes: [], childTargets: [])
                            )
                            built[current].childBytes.append(byte)
                            built[current].childTargets.append(UInt32(nextID))
                            current = nextID
                        }
                    }
                    if built[current].ruleIDs.contains(ruleID) != true {
                        built[current].ruleIDs.append(ruleID)
                    }
                }
            }

            let nodeCount = built.count
            var totalEdges = 0
            var totalRules = 0
            for idx in 0..<nodeCount {
                totalEdges += built[idx].childBytes.count
                totalRules += built[idx].ruleIDs.count
            }

            var cOffsets: [UInt32] = []
            var cCounts: [UInt16] = []
            var eBytes: [UInt8] = []
            var eTargets: [UInt32] = []
            var rOffsets: [UInt32] = []
            var rCounts: [UInt16] = []
            var rFlat: [UInt16] = []

            cOffsets.reserveCapacity(nodeCount)
            cCounts.reserveCapacity(nodeCount)
            eBytes.reserveCapacity(totalEdges)
            eTargets.reserveCapacity(totalEdges)
            rOffsets.reserveCapacity(nodeCount)
            rCounts.reserveCapacity(nodeCount)
            rFlat.reserveCapacity(totalRules)

            for idx in 0..<nodeCount {
                let node = built[idx]
                cOffsets.append(UInt32(eBytes.count))
                cCounts.append(UInt16(node.childBytes.count))
                eBytes.append(contentsOf: node.childBytes)
                eTargets.append(contentsOf: node.childTargets)

                rOffsets.append(UInt32(rFlat.count))
                rCounts.append(UInt16(node.ruleIDs.count))
                rFlat.append(contentsOf: node.ruleIDs)
            }

            self.childOffsets = cOffsets
            self.childCounts = cCounts
            self.edgeBytes = eBytes
            self.edgeTargets = eTargets
            self.ruleOffsets = rOffsets
            self.ruleCounts = rCounts
            self.flatRuleIDs = rFlat
        }

        @inline(__always)
        func prefixMatches(
            in utf8Base: UnsafePointer<UInt8>,
            count utf8Count: Int,
            from start: Int,
            into outMatches: UnsafeMutablePointer<FlatPrefixMatch>,
            capacity: Int
        ) -> Int {
            var matchCount = 0
            var current = 0
            var cursor = start
            while cursor < utf8Count && matchCount < capacity {
                let byte = utf8Base[cursor]
                let edgeStart = Int(childOffsets[current])
                let edgeEnd = edgeStart + Int(childCounts[current])
                var nextNode = -1
                for edgeIdx in edgeStart..<edgeEnd {
                    if edgeBytes[edgeIdx] == byte {
                        nextNode = Int(edgeTargets[edgeIdx])
                        break
                    }
                }
                if nextNode < 0 {
                    break
                }
                current = nextNode
                cursor += 1
                let rCount = ruleCounts[current]
                if 0 < rCount {
                    outMatches[matchCount] = FlatPrefixMatch(
                        length: Int32(cursor - start),
                        ruleOffset: ruleOffsets[current],
                        ruleCount: rCount
                    )
                    matchCount += 1
                }
            }
            return matchCount
        }
    }

    private static let table: MatcherTable = buildDefaultTable()

    private static func buildDefaultTable() -> MatcherTable {
        let rules: [[String]] = [
            ["ああ", "あぁ", "あー"],
            ["かあ", "かぁ", "かー"],
            ["さあ", "さぁ", "さー"],
            ["たあ", "たぁ", "たー"],
            ["なあ", "なぁ", "なー"],
            ["はあ", "はぁ", "はー"],
            ["まあ", "まぁ", "まー"],
            ["やあ", "やぁ", "やー"],
            ["らあ", "らぁ", "らー"],
            ["わあ", "わぁ", "わー"],
            ["があ", "がぁ", "がー"],
            ["ざあ", "ざぁ", "ざー"],
            ["だあ", "だぁ", "だー"],
            ["ばあ", "ばぁ", "ばー", "ゔぁあ", "ゔぁぁ", "ゔぁー"],
            ["ぱあ", "ぱぁ", "ぱー"],

            ["いい", "いぃ", "いー", "いひ"],
            ["きい", "きぃ", "きー"],
            ["しい", "しぃ", "しー"],
            ["ちい", "ちぃ", "ちー"],
            ["にい", "にぃ", "にー"],
            ["ひい", "ひぃ", "ひー"],
            ["みい", "みぃ", "みー"],
            ["りい", "りぃ", "りー"],
            ["ぎい", "ぎぃ", "ぎー"],
            ["じい", "じぃ", "じー", "ぢい", "ぢぃ", "ぢー"],
            ["びい", "びぃ", "びー", "ゔぃい", "ゔぃぃ", "ゔぃー"],
            ["ぴい", "ぴぃ", "ぴー"],

            ["うう", "うぅ", "うー", "うふ"],
            ["くう", "くぅ", "くー", "くふ"],
            ["すう", "すぅ", "すー", "すふ"],
            ["つう", "つぅ", "つー", "つふ"],
            ["ぬう", "ぬぅ", "ぬー", "ぬふ"],
            ["ふう", "ふぅ", "ふー"],
            ["むう", "むぅ", "むー", "むふ"],
            ["ゆう", "ゆぅ", "ゆー", "ゆふ"],
            ["るう", "るぅ", "るー", "るふ"],
            ["ゔう", "ゔぅ", "ゔー"],
            ["ぐう", "ぐぅ", "ぐー", "ぐふ"],
            ["ずう", "ずぅ", "ずー", "づう", "づぅ", "づー", "ずふ", "づふ"],
            ["ぶう", "ぶぅ", "ぶー", "ぶふ"],
            ["ぷう", "ぷぅ", "ぷー", "ぷふ"],
            ["ぅう", "ぅぅ", "ぅー"],
            ["ゅう", "ゅぅ", "ゅー"],

            ["えい", "えぃ", "ええ", "えぇ", "えー"],
            ["けい", "けぃ", "けえ", "けぇ", "けー"],
            ["せい", "せぃ", "せえ", "せぇ", "せー"],
            ["てい", "てぃ", "てえ", "てぇ", "てー"],
            ["ねい", "ねぃ", "ねえ", "ねぇ", "ねー"],
            ["へい", "へぃ", "へえ", "へぇ", "へー"],
            ["めい", "めぃ", "めえ", "めぇ", "めー"],
            ["れい", "れぃ", "れえ", "れぇ", "れー"],
            ["げい", "げぃ", "げえ", "げぇ", "げー"],
            ["ぜい", "ぜぃ", "ぜえ", "ぜぇ", "ぜー"],
            ["でい", "でぃ", "でえ", "でぇ", "でー"],
            ["べい", "べぃ", "べえ", "べぇ", "べー", "ゔぇい", "ゔぇぃ", "ゔぇー", "ゔぇえ", "ゔぇぇ"],
            ["ぺい", "ぺぃ", "ぺえ", "ぺぇ", "ぺー"],
            ["ぇい", "ぇぃ", "ぇえ", "ぇぇ", "ぇー"],

            ["おう", "おぅ", "おお", "おぉ", "おー", "あう", "あふ", "おふ", "わう", "わふ", "をう", "をふ", "をぅ", "をお", "をぉ", "はう"],
            ["こう", "こぅ", "こお", "こぉ", "こー", "かう", "かふ", "くわう", "こふ"],
            ["そう", "そぅ", "そお", "そぉ", "そー", "さう", "さふ", "そふ"],
            ["とう", "とぅ", "とお", "とぉ", "とー", "たう", "たふ", "とふ"],
            ["のう", "のぅ", "のお", "のぉ", "のー", "なう", "なふ", "のふ"],
            ["ほう", "ほぅ", "ほお", "ほぉ", "ほー", "はう", "はふ", "ほふ"],
            ["もう", "もぅ", "もお", "もぉ", "もー", "まう", "まふ", "もふ"],
            ["よう", "よぅ", "よお", "よぉ", "よー", "やう", "やふ", "よふ", "えう", "えふ"],
            ["ろう", "ろぅ", "ろお", "ろぉ", "ろー", "らう", "らふ", "ろふ"],
            ["ごう", "ごぅ", "ごお", "ごぉ", "ごー", "がう", "がふ", "ぐわう", "ごふ"],
            ["ぞう", "ぞぅ", "ぞお", "ぞぉ", "ぞー", "ざう", "ざふ", "ぞふ"],
            ["どう", "どぅ", "どお", "どぉ", "どー", "だう", "だふ", "どふ"],
            ["ぼう", "ぼぅ", "ぼお", "ぼぉ", "ぼー", "ばう", "ばふ", "ぼふ", "ゔぉう", "ゔぉぅ", "ゔぉー", "ゔぉお", "ゔぉぉ"],
            ["ぽう", "ぽぅ", "ぽお", "ぽぉ", "ぽー", "ぱう", "ぱふ", "ぽふ"],
            ["ぉう", "ぉぅ", "ぉお", "ぉぉ", "ぉー"],
            ["ょう", "ょぅ", "ょお", "ょぉ", "ょー"],

            ["ゔ", "ぶ"],
            ["ゔぁ", "ば"],
            ["ゔぃ", "び"],
            ["ゔぇ", "べ"],
            ["ゔぉ", "ぼ"],

            ["は", "わ"],
            ["ひ", "い"],
            ["ふ", "う"],
            ["へ", "え"],
            ["ほ", "お"],
            ["じ", "ぢ"],
            ["ず", "づ"],
            ["お", "を"],
            ["い", "ゐ"],
            ["え", "ゑ"],
            ["か", "くわ", "くゎ"],
            ["が", "ぐわ", "ぐゎ"],
            ["ん", "む"],
            ["うぁ", "わ"],

            ["きゃ", "きや"],
            ["ぎゃ", "ぎや"],
            ["しゃ", "しや"],
            ["じゃ", "じや", "ぢや", "ぢゃ"],
            ["ちゃ", "ちや"],
            ["にゃ", "にや"],
            ["ひゃ", "ひや"],
            ["びゃ", "びや"],
            ["ぴゃ", "ぴや"],
            ["みゃ", "みや"],
            ["りゃ", "りや"],

            ["きゃあ", "きゃー"],
            ["ぎゃあ", "ぎゃー"],
            ["しゃあ", "しゃー"],
            ["じゃあ", "じゃー", "ぢゃあ", "ぢゃー"],
            ["ちゃあ", "ちゃー"],
            ["にゃあ", "にゃー"],
            ["ひゃあ", "ひゃー"],
            ["びゃあ", "びゃー"],
            ["ぴゃあ", "ぴゃー"],
            ["みゃあ", "みゃー"],
            ["りゃあ", "りゃー"],

            ["きゅ", "きゆ"],
            ["ぎゅ", "ぎゆ"],
            ["しゅ", "しゆ"],
            ["じゅ", "じゆ", "ぢゆ", "ぢゅ"],
            ["ちゅ", "ちゆ"],
            ["にゅ", "にゆ"],
            ["ひゅ", "ひゆ"],
            ["びゅ", "びゆ"],
            ["ぴゅ", "ぴゆ"],
            ["みゅ", "みゆ"],
            ["りゅ", "りゆ"],

            ["きょ", "きよ"],
            ["ぎょ", "ぎよ"],
            ["しょ", "しよ"],
            ["じょ", "じよ", "ぢよ", "ぢょ"],
            ["ちょ", "ちよ"],
            ["にょ", "によ"],
            ["ひょ", "ひよ"],
            ["びょ", "びよ"],
            ["ぴょ", "ぴよ"],
            ["みょ", "みよ"],
            ["りょ", "りよ"],

            ["ぐぁ", "ぐあ", "ぐゎ"],

            ["きゅう", "きう", "きふ", "きゆう", "きゅー"],
            ["ぎゅう", "ぎう", "ぎふ", "ぎゆう", "ぎゅー"],
            ["しゅう", "しう", "しふ", "しゆう", "しゅー"],
            ["じゅう", "じう", "じふ", "じゆう", "ぢう", "ぢふ", "ぢゆう", "じゅー", "ぢゅー", "ぢゅう"],
            ["ちゅう", "ちう", "ちふ", "ちゆう", "ちゅー"],
            ["にゅう", "にう", "にふ", "にゆう", "にゅー"],
            ["ひゅう", "ひう", "ひふ", "ひゆう", "ひゅー"],
            ["びゅう", "びう", "びふ", "びゆう", "びゅー"],
            ["ぴゅう", "ぴう", "ぴふ", "ぴゆう", "ぴゅー"],
            ["みゅう", "みう", "みふ", "みゆう", "みゅー"],
            ["ゆう", "いう", "いふ", "ゆふ", "ゆー"],
            ["りゅう", "りう", "りふ", "りゆう", "りゅー"],

            ["きょう", "けう", "けふ", "きやう", "きよう", "きょー", "きよー", "きやふ", "きよふ"],
            ["ぎょう", "げう", "げふ", "ぎやう", "ぎよう", "ぎょー", "ぎよー", "ぎやふ", "ぎよふ"],
            ["しょう", "せう", "せふ", "しやう", "しよう", "しょー", "しよー", "しよふ", "しやふ"],
            ["じょう", "ぜう", "ぜふ", "じやう", "じよう", "ぢやう", "ぢよう", "でう", "でふ", "ぢょう", "じょー", "ぢょー", "じよふ", "じやふ", "ぢよふ", "ぢやふ", "じよー", "ぢよー"],
            ["ちょう", "てう", "てふ", "ちやう", "ちよう", "ちょー", "ちよー", "ちよふ", "ちやふ"],
            ["にょう", "ねう", "ねふ", "にやう", "によう", "にょー", "によー", "にやふ", "によふ"],
            ["ひょう", "へう", "へふ", "ひやう", "ひよう", "ひょー", "ひよー", "ひやふ", "ひよふ"],
            ["びょう", "べう", "べふ", "びやう", "びよう", "びょー", "びよー", "びやふ", "びよふ"],
            ["ぴょう", "ぺう", "ぺふ", "ぴやう", "ぴよう", "ぴょー", "ぴよー", "ぴやふ", "ぴよふ"],
            ["みょう", "めう", "めふ", "みやう", "みよう", "みょー", "みよー", "みやふ", "みよふ"],
            ["りょう", "れう", "れふ", "りやう", "りよう", "りょー", "りよー", "りやふ", "りよふ"]
        ]
        return MatcherTable(rules: rules)
    }

    /// Returns true when `first` and `second` match under long-vowel, particle (`は/わ`, `へ/え`, `を/お`), yotsugana, and historical/foreign kana variations.
    public static func isEquivalent(_ first: String, _ second: String) -> Bool {
        var firstCopy = first
        var secondCopy = second
        return firstCopy.withUTF8 { firstUTF8 in
            secondCopy.withUTF8 { secondUTF8 in
                guard 0 < firstUTF8.count,
                      0 < secondUTF8.count,
                      let firstBase = firstUTF8.baseAddress,
                      let secondBase = secondUTF8.baseAddress else {
                    return false
                }
                return isEquivalentUTF8(
                    firstBase,
                    firstUTF8.count,
                    secondBase,
                    secondUTF8.count
                )
            }
        }
    }

    /// Zero-copy UTF-8 equivalence entry point used internally by `PronConverter`.
    @inline(__always)
    static func isEquivalentUTF8(
        _ aBase: UnsafePointer<UInt8>,
        _ aCount: Int,
        _ bBase: UnsafePointer<UInt8>,
        _ bCount: Int
    ) -> Bool {
        if aCount == 0 || bCount == 0 {
            return false
        }
        if bytesEqual(aBase, 0, aCount, bBase, 0, bCount) {
            return true
        }
        let outcome = matchFullText(
            textBase: aBase,
            textCount: aCount,
            prefixBase: bBase,
            prefixCount: bCount
        )
        return 0 < outcome.score
    }

    /// Returns the number of UTF-8 bytes consumed from `text` if `prefix` fuzzy-matches a prefix of `text`, or `nil` when no match exists.
    static func startsWithConsumedBytes(text: String, prefix: String) -> Int? {
        var textCopy = text
        var prefixCopy = prefix
        return textCopy.withUTF8 { textUTF8 in
            prefixCopy.withUTF8 { prefixUTF8 in
                guard 0 < textUTF8.count,
                      0 < prefixUTF8.count,
                      let textBase = textUTF8.baseAddress,
                      let prefixBase = prefixUTF8.baseAddress else {
                    return nil
                }
                let outcome = matchPrefixText(
                    textBase: textBase,
                    textCount: textUTF8.count,
                    prefixBase: prefixBase,
                    prefixCount: prefixUTF8.count
                )
                if 0 < outcome.score {
                    return outcome.consumed
                }
                return nil
            }
        }
    }

    @inline(__always)
    private static func bytesEqual(
        _ aBase: UnsafePointer<UInt8>,
        _ aStart: Int,
        _ aLen: Int,
        _ bBase: UnsafePointer<UInt8>,
        _ bStart: Int,
        _ bLen: Int
    ) -> Bool {
        if aLen != bLen {
            return false
        }
        for offset in 0..<aLen {
            if aBase[aStart + offset] != bBase[bStart + offset] {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func sharesRule(
        _ left: FlatPrefixMatch,
        _ right: FlatPrefixMatch,
        flatRuleIDs: [UInt16]
    ) -> Bool {
        let leftStart = Int(left.ruleOffset)
        let leftEnd = leftStart + Int(left.ruleCount)
        let rightStart = Int(right.ruleOffset)
        let rightEnd = rightStart + Int(right.ruleCount)
        for lIdx in leftStart..<leftEnd {
            let a = flatRuleIDs[lIdx]
            for rIdx in rightStart..<rightEnd {
                if a == flatRuleIDs[rIdx] {
                    return true
                }
            }
        }
        return false
    }

    @inline(__always)
    private static func utf8CharLength(
        at pos: Int,
        base: UnsafePointer<UInt8>,
        count: Int
    ) -> Int {
        let lead = base[pos]
        if lead < 0x80 {
            return 1
        }
        if lead < 0xE0 {
            return min(2, count - pos)
        }
        if lead < 0xF0 {
            return min(3, count - pos)
        }
        return min(4, count - pos)
    }

    private static func matchGreedyStep(
        textBase: UnsafePointer<UInt8>,
        textCount: Int,
        textPos: inout Int,
        prefixBase: UnsafePointer<UInt8>,
        prefixCount: Int,
        prefixPos: inout Int,
        hadAmbiguity: inout Bool,
        pMatches: UnsafeMutablePointer<FlatPrefixMatch>,
        tMatches: UnsafeMutablePointer<FlatPrefixMatch>
    ) -> Int {
        let pCount = table.prefixMatches(
            in: prefixBase,
            count: prefixCount,
            from: prefixPos,
            into: pMatches,
            capacity: maxPrefixMatchesPerSide
        )
        let tCount: Int = if pCount == 0 {
            0
        } else {
            table.prefixMatches(
                in: textBase,
                count: textCount,
                from: textPos,
                into: tMatches,
                capacity: maxPrefixMatchesPerSide
            )
        }

        var bestTextLen = 0
        var bestPrefixLen = 0
        var maxMatchedLen = 0
        var fuzzyMatchCount = 0

        for pIdx in 0..<pCount {
            let pMatch = pMatches[pIdx]
            let pLen = Int(pMatch.length)
            for tIdx in 0..<tCount {
                let tMatch = tMatches[tIdx]
                let tLen = Int(tMatch.length)
                if bytesEqual(prefixBase, prefixPos, pLen, textBase, textPos, tLen) {
                    continue
                }
                let totalLen = pLen + tLen
                if hadAmbiguity && totalLen <= maxMatchedLen {
                    continue
                }
                if sharesRule(pMatch, tMatch, flatRuleIDs: table.flatRuleIDs) != true {
                    continue
                }
                fuzzyMatchCount += 1
                if maxMatchedLen < totalLen {
                    maxMatchedLen = totalLen
                    bestPrefixLen = pLen
                    bestTextLen = tLen
                }
            }
        }

        let tCharLen = utf8CharLength(at: textPos, base: textBase, count: textCount)
        let pCharLen = utf8CharLength(at: prefixPos, base: prefixBase, count: prefixCount)
        let exactCharEqual = bytesEqual(
            textBase,
            textPos,
            tCharLen,
            prefixBase,
            prefixPos,
            pCharLen
        )

        if 0 < maxMatchedLen {
            if 1 < fuzzyMatchCount {
                hadAmbiguity = true
            } else {
                if hadAmbiguity != true && exactCharEqual {
                    hadAmbiguity = true
                }
            }
            textPos += bestTextLen
            prefixPos += bestPrefixLen
            return 1
        }

        if exactCharEqual {
            textPos += tCharLen
            prefixPos += pCharLen
            return 2
        }
        return 0
    }

    private static func matchFullText(
        textBase: UnsafePointer<UInt8>,
        textCount: Int,
        prefixBase: UnsafePointer<UInt8>,
        prefixCount: Int
    ) -> (score: Int, consumed: Int) {
        if textCount == 0 || prefixCount == 0 {
            return (0, 0)
        }
        return withUnsafeTemporaryAllocation(
            of: FlatPrefixMatch.self,
            capacity: maxPrefixMatchesPerSide * 2
        ) { matchBuf in
            guard let pMatches = matchBuf.baseAddress else {
                return (0, 0)
            }
            let tMatches = pMatches.advanced(by: maxPrefixMatchesPerSide)
            var textPos = 0
            var prefixPos = 0
            var totalScore = 0
            var hadAmbiguity = false
            while prefixPos < prefixCount && textPos < textCount {
                let stepScore = matchGreedyStep(
                    textBase: textBase,
                    textCount: textCount,
                    textPos: &textPos,
                    prefixBase: prefixBase,
                    prefixCount: prefixCount,
                    prefixPos: &prefixPos,
                    hadAmbiguity: &hadAmbiguity,
                    pMatches: pMatches,
                    tMatches: tMatches
                )
                if stepScore == 0 {
                    break
                }
                totalScore += stepScore
            }
            if prefixPos == prefixCount && textPos == textCount {
                return (totalScore, textPos)
            }
            if hadAmbiguity {
                let dpOutcome = matchDPFullText(
                    textBase: textBase,
                    textCount: textCount,
                    prefixBase: prefixBase,
                    prefixCount: prefixCount,
                    pMatches: pMatches,
                    tMatches: tMatches
                )
                if 0 < dpOutcome.score {
                    return dpOutcome
                }
            }
            return (0, textPos)
        }
    }

    private static func matchPrefixText(
        textBase: UnsafePointer<UInt8>,
        textCount: Int,
        prefixBase: UnsafePointer<UInt8>,
        prefixCount: Int
    ) -> (score: Int, consumed: Int) {
        if textCount == 0 || prefixCount == 0 {
            return (0, 0)
        }
        return withUnsafeTemporaryAllocation(
            of: FlatPrefixMatch.self,
            capacity: maxPrefixMatchesPerSide * 2
        ) { matchBuf in
            guard let pMatches = matchBuf.baseAddress else {
                return (0, 0)
            }
            let tMatches = pMatches.advanced(by: maxPrefixMatchesPerSide)
            var textPos = 0
            var prefixPos = 0
            var totalScore = 0
            var hadAmbiguity = false
            while prefixPos < prefixCount && textPos < textCount {
                let stepScore = matchGreedyStep(
                    textBase: textBase,
                    textCount: textCount,
                    textPos: &textPos,
                    prefixBase: prefixBase,
                    prefixCount: prefixCount,
                    prefixPos: &prefixPos,
                    hadAmbiguity: &hadAmbiguity,
                    pMatches: pMatches,
                    tMatches: tMatches
                )
                if stepScore == 0 {
                    break
                }
                totalScore += stepScore
            }
            if prefixPos == prefixCount {
                return (totalScore, textPos)
            }
            if hadAmbiguity {
                let dpOutcome = matchDPPrefixText(
                    textBase: textBase,
                    textCount: textCount,
                    prefixBase: prefixBase,
                    prefixCount: prefixCount,
                    pMatches: pMatches,
                    tMatches: tMatches
                )
                if 0 < dpOutcome.score {
                    return dpOutcome
                }
            }
            return (0, textPos)
        }
    }

    private static func populateDPMatrix(
        dpBase: UnsafeMutablePointer<Int32>,
        stride: Int,
        textBase: UnsafePointer<UInt8>,
        textCount: Int,
        prefixBase: UnsafePointer<UInt8>,
        prefixCount: Int,
        pMatches: UnsafeMutablePointer<FlatPrefixMatch>,
        tMatches: UnsafeMutablePointer<FlatPrefixMatch>
    ) {
        let cellCount = (prefixCount + 1) * stride
        dpBase.initialize(repeating: -1, count: cellCount)
        dpBase[0] = 0

        for pPos in 0..<prefixCount {
            let rowOffset = pPos * stride
            var computedPrefixMatches = false
            var pCount = 0
            let pCharLen = utf8CharLength(at: pPos, base: prefixBase, count: prefixCount)

            for tPos in 0..<textCount {
                let score = dpBase[rowOffset + tPos]
                if score < 0 {
                    continue
                }
                let tCharLen = utf8CharLength(at: tPos, base: textBase, count: textCount)
                if bytesEqual(textBase, tPos, tCharLen, prefixBase, pPos, pCharLen) {
                    let nextIdx = ((pPos + pCharLen) * stride) + (tPos + tCharLen)
                    let nextScore = score + 2
                    if dpBase[nextIdx] < nextScore {
                        dpBase[nextIdx] = nextScore
                    }
                }
                if computedPrefixMatches != true {
                    pCount = table.prefixMatches(
                        in: prefixBase,
                        count: prefixCount,
                        from: pPos,
                        into: pMatches,
                        capacity: maxPrefixMatchesPerSide
                    )
                    computedPrefixMatches = true
                }
                if 0 < pCount {
                    let tCount = table.prefixMatches(
                        in: textBase,
                        count: textCount,
                        from: tPos,
                        into: tMatches,
                        capacity: maxPrefixMatchesPerSide
                    )
                    for tIdx in 0..<tCount {
                        let tMatch = tMatches[tIdx]
                        let tLen = Int(tMatch.length)
                        for pIdx in 0..<pCount {
                            let pMatch = pMatches[pIdx]
                            let pLen = Int(pMatch.length)
                            if bytesEqual(prefixBase, pPos, pLen, textBase, tPos, tLen) {
                                continue
                            }
                            if sharesRule(pMatch, tMatch, flatRuleIDs: table.flatRuleIDs) != true {
                                continue
                            }
                            let nextIdx = ((pPos + pLen) * stride) + (tPos + tLen)
                            let nextScore = score + 1
                            if dpBase[nextIdx] < nextScore {
                                dpBase[nextIdx] = nextScore
                            }
                        }
                    }
                }
            }
        }
    }

    private static func matchDPFullText(
        textBase: UnsafePointer<UInt8>,
        textCount: Int,
        prefixBase: UnsafePointer<UInt8>,
        prefixCount: Int,
        pMatches: UnsafeMutablePointer<FlatPrefixMatch>,
        tMatches: UnsafeMutablePointer<FlatPrefixMatch>
    ) -> (score: Int, consumed: Int) {
        let stride = textCount + 1
        let cellCount = (prefixCount + 1) * stride
        return withUnsafeTemporaryAllocation(
            of: Int32.self,
            capacity: cellCount
        ) { dpBuf in
            guard let dpBase = dpBuf.baseAddress else {
                return (0, 0)
            }
            populateDPMatrix(
                dpBase: dpBase,
                stride: stride,
                textBase: textBase,
                textCount: textCount,
                prefixBase: prefixBase,
                prefixCount: prefixCount,
                pMatches: pMatches,
                tMatches: tMatches
            )
            let fullScore = dpBase[(prefixCount * stride) + textCount]
            if 0 <= fullScore {
                return (Int(fullScore), textCount)
            }
            return (0, 0)
        }
    }

    private static func matchDPPrefixText(
        textBase: UnsafePointer<UInt8>,
        textCount: Int,
        prefixBase: UnsafePointer<UInt8>,
        prefixCount: Int,
        pMatches: UnsafeMutablePointer<FlatPrefixMatch>,
        tMatches: UnsafeMutablePointer<FlatPrefixMatch>
    ) -> (score: Int, consumed: Int) {
        let stride = textCount + 1
        let cellCount = (prefixCount + 1) * stride
        return withUnsafeTemporaryAllocation(
            of: Int32.self,
            capacity: cellCount
        ) { dpBuf in
            guard let dpBase = dpBuf.baseAddress else {
                return (0, 0)
            }
            populateDPMatrix(
                dpBase: dpBase,
                stride: stride,
                textBase: textBase,
                textCount: textCount,
                prefixBase: prefixBase,
                prefixCount: prefixCount,
                pMatches: pMatches,
                tMatches: tMatches
            )
            let lastRowOffset = prefixCount * stride
            var bestT = 0
            var bestScore: Int32 = 0
            for tPos in 0...textCount {
                let score = dpBase[lastRowOffset + tPos]
                if 0 <= score && (bestScore < score || (score == bestScore && bestT < tPos)) {
                    bestScore = score
                    bestT = tPos
                }
            }
            return (Int(bestScore), bestT)
        }
    }
}
