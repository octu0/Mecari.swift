// Ported from google/mecari (Apache License 2.0).

/// Phonological equivalence matcher across readings and pronunciations (`FuzzyPronMatch` / `FuzzyPronStartsWith`).
public enum FuzzyPronMatch {
    private struct TrieNode: Sendable {
        var ruleIDs: [Int]
        var children: [(UInt8, Int)]
    }

    private struct MatcherTable: Sendable {
        let nodes: [TrieNode]

        init(rules: [[String]]) {
            var builtNodes: [TrieNode] = [TrieNode(ruleIDs: [], children: [])]
            for (ruleID, group) in rules.enumerated() {
                for pattern in group {
                    var current = 0
                    for byte in pattern.utf8 {
                        if let existing = builtNodes[current].children.first(where: { $0.0 == byte }) {
                            current = existing.1
                        } else {
                            let nextID = builtNodes.count
                            builtNodes.append(TrieNode(ruleIDs: [], children: []))
                            builtNodes[current].children.append((byte, nextID))
                            current = nextID
                        }
                    }
                    if builtNodes[current].ruleIDs.contains(ruleID) != true {
                        builtNodes[current].ruleIDs.append(ruleID)
                    }
                }
            }
            self.nodes = builtNodes
        }

        func prefixMatches(in utf8: [UInt8], from start: Int) -> [(length: Int, ruleIDs: [Int])] {
            var results: [(length: Int, ruleIDs: [Int])] = []
            var current = 0
            var cursor = start
            while cursor < utf8.count {
                let byte = utf8[cursor]
                guard let next = nodes[current].children.first(where: { $0.0 == byte }) else {
                    break
                }
                current = next.1
                cursor += 1
                if nodes[current].ruleIDs.isEmpty != true {
                    results.append((length: cursor - start, ruleIDs: nodes[current].ruleIDs))
                }
            }
            return results
        }
    }

    private static let equivalenceRules: [[String]] = [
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

    private static let table = MatcherTable(rules: equivalenceRules)

    /// Returns true when `first` and `second` match under long-vowel, particle (`は/わ`, `へ/え`, `を/お`), yotsugana, and historical/foreign kana variations.
    public static func isEquivalent(_ first: String, _ second: String) -> Bool {
        let outcome = matchFullText(
            textUTF8: Array(first.utf8),
            prefixUTF8: Array(second.utf8)
        )
        return 0 < outcome.score
    }

    /// Returns the number of UTF-8 bytes consumed from `text` if `prefix` fuzzy-matches a prefix of `text`, or `nil` when no match exists.
    static func startsWithConsumedBytes(text: String, prefix: String) -> Int? {
        let outcome = matchPrefixText(
            textUTF8: Array(text.utf8),
            prefixUTF8: Array(prefix.utf8)
        )
        if 0 < outcome.score {
            return outcome.consumed
        }
        return nil
    }

    @inline(__always)
    private static func sharesRule(_ left: [Int], _ right: [Int]) -> Bool {
        for a in left {
            for b in right where a == b {
                return true
            }
        }
        return false
    }

    @inline(__always)
    private static func utf8CharLength(at pos: Int, in utf8: [UInt8]) -> Int {
        let lead = utf8[pos]
        if lead < 0x80 {
            return 1
        }
        if lead < 0xE0 {
            return min(2, utf8.count - pos)
        }
        if lead < 0xF0 {
            return min(3, utf8.count - pos)
        }
        return min(4, utf8.count - pos)
    }

    private static func matchGreedyStep(
        textUTF8: [UInt8],
        textPos: inout Int,
        prefixUTF8: [UInt8],
        prefixPos: inout Int,
        hadAmbiguity: inout Bool
    ) -> Int {
        let prefixMatches = table.prefixMatches(in: prefixUTF8, from: prefixPos)
        let textMatches = if prefixMatches.isEmpty {
            [(length: Int, ruleIDs: [Int])]()
        } else {
            table.prefixMatches(in: textUTF8, from: textPos)
        }

        var bestTextLen = 0
        var bestPrefixLen = 0
        var maxMatchedLen = 0
        var fuzzyMatchCount = 0

        for pMatch in prefixMatches {
            let pSlice = prefixUTF8[prefixPos..<(prefixPos + pMatch.length)]
            for tMatch in textMatches {
                let tSlice = textUTF8[textPos..<(textPos + tMatch.length)]
                if pSlice.elementsEqual(tSlice) {
                    continue
                }
                let totalLen = pMatch.length + tMatch.length
                if hadAmbiguity && totalLen <= maxMatchedLen {
                    continue
                }
                if sharesRule(pMatch.ruleIDs, tMatch.ruleIDs) != true {
                    continue
                }
                fuzzyMatchCount += 1
                if maxMatchedLen < totalLen {
                    maxMatchedLen = totalLen
                    bestPrefixLen = pMatch.length
                    bestTextLen = tMatch.length
                }
            }
        }

        let tCharLen = utf8CharLength(at: textPos, in: textUTF8)
        let pCharLen = utf8CharLength(at: prefixPos, in: prefixUTF8)
        let exactCharEqual = textUTF8[textPos..<(textPos + tCharLen)]
            .elementsEqual(prefixUTF8[prefixPos..<(prefixPos + pCharLen)])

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
        textUTF8: [UInt8],
        prefixUTF8: [UInt8]
    ) -> (score: Int, consumed: Int) {
        if textUTF8.isEmpty || prefixUTF8.isEmpty {
            return (0, 0)
        }
        var textPos = 0
        var prefixPos = 0
        var totalScore = 0
        var hadAmbiguity = false
        while prefixPos < prefixUTF8.count && textPos < textUTF8.count {
            let stepScore = matchGreedyStep(
                textUTF8: textUTF8,
                textPos: &textPos,
                prefixUTF8: prefixUTF8,
                prefixPos: &prefixPos,
                hadAmbiguity: &hadAmbiguity
            )
            if stepScore == 0 {
                break
            }
            totalScore += stepScore
        }
        if prefixPos == prefixUTF8.count && textPos == textUTF8.count {
            return (totalScore, textPos)
        }
        if hadAmbiguity {
            let dpOutcome = matchDPFullText(textUTF8: textUTF8, prefixUTF8: prefixUTF8)
            if 0 < dpOutcome.score {
                return dpOutcome
            }
        }
        return (0, textPos)
    }

    private static func matchPrefixText(
        textUTF8: [UInt8],
        prefixUTF8: [UInt8]
    ) -> (score: Int, consumed: Int) {
        if textUTF8.isEmpty || prefixUTF8.isEmpty {
            return (0, 0)
        }
        var textPos = 0
        var prefixPos = 0
        var totalScore = 0
        var hadAmbiguity = false
        while prefixPos < prefixUTF8.count && textPos < textUTF8.count {
            let stepScore = matchGreedyStep(
                textUTF8: textUTF8,
                textPos: &textPos,
                prefixUTF8: prefixUTF8,
                prefixPos: &prefixPos,
                hadAmbiguity: &hadAmbiguity
            )
            if stepScore == 0 {
                break
            }
            totalScore += stepScore
        }
        if prefixPos == prefixUTF8.count {
            return (totalScore, textPos)
        }
        if hadAmbiguity {
            let dpOutcome = matchDPPrefixText(textUTF8: textUTF8, prefixUTF8: prefixUTF8)
            if 0 < dpOutcome.score {
                return dpOutcome
            }
        }
        return (0, textPos)
    }

    private static func buildDPTable(
        textUTF8: [UInt8],
        prefixUTF8: [UInt8]
    ) -> [[Int: Int]] {
        var dp = Array(repeating: [Int: Int](), count: prefixUTF8.count + 1)
        dp[0][0] = 0

        func relax(nextT: Int, nextP: Int, nextScore: Int) {
            if let existing = dp[nextP][nextT] {
                if existing < nextScore {
                    dp[nextP][nextT] = nextScore
                }
            } else {
                dp[nextP][nextT] = nextScore
            }
        }

        for pPos in 0..<prefixUTF8.count {
            let row = dp[pPos]
            if row.isEmpty {
                continue
            }
            let prefixMatches = table.prefixMatches(in: prefixUTF8, from: pPos)
            let pCharLen = utf8CharLength(at: pPos, in: prefixUTF8)
            let pCharSlice = prefixUTF8[pPos..<(pPos + pCharLen)]

            for (tPos, score) in row where tPos < textUTF8.count {
                let tCharLen = utf8CharLength(at: tPos, in: textUTF8)
                if textUTF8[tPos..<(tPos + tCharLen)].elementsEqual(pCharSlice) {
                    relax(nextT: tPos + tCharLen, nextP: pPos + pCharLen, nextScore: score + 2)
                }
                if prefixMatches.isEmpty != true {
                    let textMatches = table.prefixMatches(in: textUTF8, from: tPos)
                    for tMatch in textMatches {
                        let tSlice = textUTF8[tPos..<(tPos + tMatch.length)]
                        for pMatch in prefixMatches {
                            if prefixUTF8[pPos..<(pPos + pMatch.length)].elementsEqual(tSlice) {
                                continue
                            }
                            if sharesRule(pMatch.ruleIDs, tMatch.ruleIDs) != true {
                                continue
                            }
                            relax(
                                nextT: tPos + tMatch.length,
                                nextP: pPos + pMatch.length,
                                nextScore: score + 1
                            )
                        }
                    }
                }
            }
        }
        return dp
    }

    private static func matchDPFullText(
        textUTF8: [UInt8],
        prefixUTF8: [UInt8]
    ) -> (score: Int, consumed: Int) {
        let dp = buildDPTable(textUTF8: textUTF8, prefixUTF8: prefixUTF8)
        if let fullScore = dp[prefixUTF8.count][textUTF8.count] {
            return (fullScore, textUTF8.count)
        }
        return (0, 0)
    }

    private static func matchDPPrefixText(
        textUTF8: [UInt8],
        prefixUTF8: [UInt8]
    ) -> (score: Int, consumed: Int) {
        let dp = buildDPTable(textUTF8: textUTF8, prefixUTF8: prefixUTF8)
        let endStates = dp[prefixUTF8.count]
        var bestT = 0
        var bestScore = 0
        for (tPos, score) in endStates {
            if bestScore < score || (score == bestScore && bestT < tPos) {
                bestScore = score
                bestT = tPos
            }
        }
        return (bestScore, bestT)
    }
}
