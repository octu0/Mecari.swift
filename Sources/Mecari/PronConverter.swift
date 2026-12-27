// Ported from google/mecari (Apache License 2.0).

/// Annotated furigana span indicating whether the pronunciation is trivial (kana-identical) or requires ruby annotation.
public struct FuriganaSpan: Equatable, Sendable {
    public let surface: String
    public let pronunciation: String
    public let isTrivial: Bool

    public init(surface: String, pronunciation: String, isTrivial: Bool) {
        self.surface = surface
        self.pronunciation = pronunciation
        self.isTrivial = isTrivial
    }
}

/// Reading-to-pronunciation, Tenji-reading, particle `は->わ`, Romaji-boundary, and furigana span converters.
public enum PronConverter {
    private enum ConversionMode {
        case hyojungoTts
        case tenji
    }

    private enum TrivialSpanType: Equatable {
        case nonTrivial
        case trivialHiragana
        case trivialKatakana
        case trivialChoonpu
    }

    private struct ExceptionTrieNode: Sendable {
        var prons: [String]
        var children: [(UInt8, Int)]
    }

    private struct ExceptionRuleTrie: Sendable {
        let nodes: [ExceptionTrieNode]

        init(rules: [(String, [String])]) {
            var built: [ExceptionTrieNode] = [ExceptionTrieNode(prons: [], children: [])]
            for (surface, prons) in rules {
                var current = 0
                for byte in surface.utf8 {
                    if let existing = built[current].children.first(where: { $0.0 == byte }) {
                        current = existing.1
                    } else {
                        let nextId = built.count
                        built.append(ExceptionTrieNode(prons: [], children: []))
                        built[current].children.append((byte, nextId))
                        current = nextId
                    }
                }
                built[current].prons = prons
            }
            self.nodes = built
        }

        func prefixMatches(in utf8: [UInt8], from start: Int) -> [(byteLength: Int, prons: [String])] {
            var out: [(byteLength: Int, prons: [String])] = []
            var current = 0
            var cursor = start
            while cursor < utf8.count {
                let byte = utf8[cursor]
                guard let next = nodes[current].children.first(where: { $0.0 == byte }) else {
                    break
                }
                current = next.1
                cursor += 1
                if nodes[current].prons.isEmpty != true {
                    out.append((byteLength: cursor - start, prons: nodes[current].prons))
                }
            }
            return out
        }
    }

    private static let exceptionTrie = ExceptionRuleTrie(
        rules: [
            ("/m3", ["まいりっぽーめーとる"]),
            ("2", ["にー"]),
            ("5", ["ごー"]),
            ("9", ["きゅー"]),
            ("N/A2", ["にゅーとんまいあんぺあまいあんぺあ"]),
            ("NM3", ["のるまるりっぽーめーとる"]),
            ("N・m2/Wb2", ["にゅーとんへーほーめーとるまいうぇーばーまいうぇーばー"]),
            ("W/m2", ["わっとまいへーほーめーとる"]),
            ("Wb/m2", ["うぇーばーまいへーほーめーとる"]),
            ("cm2", ["へーほーせんちめーとる"]),
            ("cm3", ["りっぽーせんちめーとる"]),
            ("g/cm3", ["ぐらむまいりっぽーせんちめーとる"]),
            ("g/m3", ["ぐらむまいりっぽーめーとる"]),
            ("kW/m2", ["きろわっとまいへーほーめーとる"]),
            ("kg/m3", ["きろぐらむまいりっぽーめーとる"]),
            ("km2", ["へーほーきろめーとる"]),
            ("m/s2", ["めーとるまいびょーまいびょー"]),
            ("m2", ["へーほーめーとる"]),
            ("m3", ["りっぽーめーとる"]),
            ("mm2", ["へーほーみりめーとる"]),
            ("mm3", ["りっぽーみりめーとる"]),
            ("m・kg/s2", ["めーとるきろぐらむまいびょーまいびょー"]),
            ("H", ["えいち"]),
            ("h", ["えいち"]),
            ("ebay", ["いーべい"]),
            ("naver", ["ねいばー"]),
            ("20", ["はたち"]),
            ("20日", ["はつか"]),
            ("20歳", ["はたち"]),
            ("一日", ["ついたち"]),
            ("七夕", ["たなばた"]),
            ("上手", ["じょーず"]),
            ("下手", ["へた"]),
            ("乳母", ["うば"]),
            ("二十", ["はたち", "はつ"]),
            ("二十歳", ["はたち"]),
            ("五月雨", ["さみだれ"]),
            ("今日", ["きょー"]),
            ("今朝", ["けさ"]),
            ("仮名", ["かな"]),
            ("仲人", ["なこーど"]),
            ("伝馬", ["てんま"]),
            ("伯母", ["おば"]),
            ("伯父", ["おじ"]),
            ("八百長", ["やおちょー"]),
            ("凸凹", ["でこぼこ"]),
            ("十重二十重", ["とえはたえ"]),
            ("博士", ["はかせ"]),
            ("友達", ["ともだち"]),
            ("叔母", ["おば"]),
            ("叔父", ["おじ"]),
            ("名残", ["なごり"]),
            ("吹雪", ["ふぶき"]),
            ("固唾", ["かたず"]),
            ("土産", ["みやげ"]),
            ("大人", ["おとな"]),
            ("大和", ["やまと"]),
            ("太刀", ["たち"]),
            ("寄席", ["よせ"]),
            ("小豆", ["あずき"]),
            ("尻尾", ["しっぽ"]),
            ("居士", ["こじ"]),
            ("山車", ["だし"]),
            ("川原", ["かわら"]),
            ("師走", ["しわす"]),
            ("弥生", ["やよい"]),
            ("息吹", ["いぶき"]),
            ("意気地", ["いくじ"]),
            ("手伝", ["てつだい", "てつだ"]),
            ("投網", ["とあみ"]),
            ("数珠", ["じゅず"]),
            ("日和", ["ひより"]),
            ("早乙", ["さおと"]),
            ("早苗", ["さなえ"]),
            ("明日", ["あす"]),
            ("昨日", ["きのー"]),
            ("時雨", ["しぐれ"]),
            ("景色", ["けしき"]),
            ("最寄", ["もより", "もよ"]),
            ("木綿", ["もめん"]),
            ("梅雨", ["つゆ"]),
            ("河原", ["かわら"]),
            ("浴衣", ["ゆかた"]),
            ("海原", ["うなばら"]),
            ("海士", ["あま"]),
            ("海女", ["あま"]),
            ("為替", ["かわせ"]),
            ("煙草", ["たばこ"]),
            ("猛者", ["もさ"]),
            ("田舎", ["いなか"]),
            ("相撲", ["すもー", "ずもー"]),
            ("砂利", ["じゃり"]),
            ("硫黄", ["いおー"]),
            ("祝詞", ["のりと"]),
            ("神楽", ["かぐら"]),
            ("神酒", ["みき"]),
            ("稚児", ["ちご"]),
            ("竹刀", ["しない"]),
            ("笑顔", ["えがお"]),
            ("紅葉", ["もみじ"]),
            ("老舗", ["しにせ"]),
            ("芝生", ["しばふ"]),
            ("若人", ["わこーど"]),
            ("草履", ["ぞーり"]),
            ("行方", ["ゆくえ"]),
            ("読経", ["どきょー"]),
            ("足袋", ["たび"]),
            ("野良", ["のら"]),
            ("鍛冶", ["かじ"]),
            ("雑魚", ["ざこ"]),
            ("雪崩", ["なだれ"]),
            ("風邪", ["かぜ"])
        ]
    )

    private static let originalVowelsByGroup: [[String]] = [
        ["あ"],
        ["い"],
        ["う"],
        ["い", "え"],
        ["う", "お"]
    ]

    /// Heuristically converts a Hiragana/Katakana reading to standard spoken pronunciation (`おう->おー`, `えい->えー`, `を->お`, `ぢ/づ->じ/ず`).
    public static func heuristicToPronunciation(_ reading: String) -> String {
        heuristicConvert(reading, mode: .hyojungoTts)
    }

    /// Heuristically converts a Hiragana/Katakana reading to Tenji pronunciation (`おう->おー`, `うう->うー`, preserving `えい` and `を`).
    public static func heuristicToTenjiReading(_ reading: String) -> String {
        heuristicConvert(reading, mode: .tenji)
    }

    /// Converts `(surface, reading)` to canonical spoken pronunciation guided by `PronAlignerModel` and Jukujikun/unit exception rules.
    public static func toPronunciation(
        surface: String,
        reading: String,
        aligner: PronAlignerModel
    ) -> String {
        convertWithAligner(
            surface: surface,
            reading: reading,
            aligner: aligner,
            mode: .hyojungoTts
        )
    }

    /// Converts `(surface, reading)` to canonical Tenji reading guided by `PronAlignerModel`.
    public static func toTenjiReading(
        surface: String,
        reading: String,
        aligner: PronAlignerModel
    ) -> String {
        convertWithAligner(
            surface: surface,
            reading: reading,
            aligner: aligner,
            mode: .tenji
        )
    }

    /// Replaces particle/suffix `は` with `わ` where guided by `PronAlignerModel` (`HeuristicallyReplaceHaWithWa`).
    public static func heuristicallyReplaceHaWithWa(
        surface: String,
        reading: String,
        aligner: PronAlignerModel
    ) -> String {
        if reading.contains("は") != true {
            return reading
        }
        let knownPrefixes: [(String, String)] = [
            ("99", "ないんてぃないん"),
            ("007", "ぜろぜろせぶん"),
            ("007", "だぶるおーせぶん")
        ]

        var result = ""
        var remainingSurface = surface
        var remainingReading = reading
        var removedKnownPrefix = false
        for (surfPre, pronPre) in knownPrefixes {
            if remainingSurface.hasPrefix(surfPre) && remainingReading.hasPrefix(pronPre) {
                remainingSurface.removeFirst(surfPre.count)
                remainingReading.removeFirst(pronPre.count)
                result += pronPre
                removedKnownPrefix = true
                break
            }
        }

        let cleanedSurface = remainingSurface
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "・", with: "")
        let pairs = aligner.align(surface: cleanedSurface, pronunciation: remainingReading).pairs

        var surfaceBefore = ""
        for (index, pair) in pairs.enumerated() {
            defer {
                surfaceBefore += pair.surface
            }
            let isHaPair = pair.surface == "は" && pair.pronunciation == "は"
            if isHaPair != true
                || (index == 0 && removedKnownPrefix != true)
                || index == (pairs.count - 1) {
                result += pair.pronunciation
                continue
            }
            let nextStartsWithHan: Bool = if let firstNext = pairs[index + 1].surface.unicodeScalars.first {
                UnicodeTable.propertiesOfScalar(firstNext).hasHan()
            } else {
                false
            }
            if nextStartsWithHan != true || surfaceBefore.hasSuffix("よな") {
                result += pair.pronunciation
            } else {
                result += "わ"
            }
        }
        return result
    }

    /// Converts a `(surface, reading)` pair for Latin/Romaji tokens while respecting word boundaries (`SEKAI NO OWARI`, `tohoku`).
    public static func romajiReadingToPronunciation(
        surface: String,
        reading: String
    ) -> String? {
        let separators: Set<Character> = [" ", "-", ".", ":", "·"]
        let words = surface.split(omittingEmptySubsequences: true) { separators.contains($0) }
        var result = ""
        var remaining = Substring(reading)
        var prevPartChoonpu = false

        for word in words {
            if remaining.isEmpty {
                return nil
            }
            guard let wordPron = RomajiToHiraganaPron.convert(String(word)) else {
                return nil
            }
            let elongatedWordPron = heuristicToPronunciation(wordPron)
            var remainingPron = heuristicToPronunciation(String(remaining))
            var matchedPrefix = matchPronPrefixIgnoringLongVowels(
                pronPrefix: elongatedWordPron,
                pron: remainingPron
            )
            if matchedPrefix == nil && prevPartChoonpu && remaining.hasPrefix("ー") {
                remaining.removeFirst()
                remainingPron = heuristicToPronunciation(String(remaining))
                matchedPrefix = matchPronPrefixIgnoringLongVowels(
                    pronPrefix: elongatedWordPron,
                    pron: remainingPron
                )
                result += "ー"
            }
            guard let prefixText = matchedPrefix else {
                return nil
            }
            result += prefixText
            let prefixUTF8Count = prefixText.utf8.count
            let remainingUTF8 = Array(remaining.utf8)
            if remainingUTF8.count < prefixUTF8Count {
                return nil
            }
            remaining = Substring(
                String(
                    decoding: remainingUTF8[prefixUTF8Count..<remainingUTF8.count],
                    as: UTF8.self
                )
            )
            let restUTF8 = Array(remainingPron.utf8.dropFirst(prefixUTF8Count))
            let restText = String(decoding: restUTF8, as: UTF8.self)
            if restText == "ー" && remaining.hasPrefix("ー") {
                result += "ー"
                remaining.removeFirst()
            }
            prevPartChoonpu = restText.hasPrefix("ー")
        }

        if remaining.isEmpty != true {
            return nil
        }
        return result
    }

    /// Reconciles a `(reading, pronunciation)` pair of equal scalar length into a Tenji reading (`ConvertToTenjiReading`).
    public static func convertReadingAndPronunciationToTenji(
        reading: String,
        pronunciation: String
    ) -> String {
        if reading.isEmpty {
            return pronunciation
        }
        if pronunciation.isEmpty {
            return reading
        }
        if reading.utf8.count != pronunciation.utf8.count {
            return reading
        }
        let rScalars = Array(reading.unicodeScalars)
        let pScalars = Array(pronunciation.unicodeScalars)
        if rScalars.count != pScalars.count {
            return reading
        }

        var output = String.UnicodeScalarView()
        var prevVowel: JapaneseUtil.HiraganaVowelType = .none
        for index in 0..<rScalars.count {
            let r = rScalars[index]
            let p = pScalars[index]
            let rUTF8Count = r.utf8.count
            let pUTF8Count = p.utf8.count
            if rUTF8Count != pUTF8Count {
                return reading
            }
            let usePron = (r.value == 0x3046 && p.value == 0x30FC && (prevVowel == .o || prevVowel == .u))
                || (r.value == 0x306F && p.value == 0x308F)
                || (r.value == 0x3078 && p.value == 0x3048)
            if usePron {
                output.append(p)
            } else {
                output.append(r)
            }
            prevVowel = JapaneseUtil.hiraganaVowelType(of: r.value)
        }
        return String(output)
    }

    /// Restores archaic `ゐ`/`ゑ` in `pronunciation` where explicitly present in `surface` (`PreserveArchaicWiWe`).
    public static func preserveArchaicWiWe(
        surface: String,
        pronunciation: String,
        aligner: PronAlignerModel
    ) -> String {
        let hasArchaic = surface.contains("ゐ")
            || surface.contains("ゑ")
            || surface.contains("ヰ")
            || surface.contains("ヱ")
        if hasArchaic != true {
            return pronunciation
        }
        var pairs = aligner.align(surface: surface, pronunciation: pronunciation).pairs
        var ignoredKeep: [Bool] = []
        rewriteAlignmentWithExceptions(&pairs, keepAsIs: &ignoredKeep)

        var output = ""
        for pair in pairs {
            if (pair.surface == "ゐ" || pair.surface == "ヰ") && pair.pronunciation == "い" {
                output += "ゐ"
                continue
            }
            if (pair.surface == "ゑ" || pair.surface == "ヱ") && pair.pronunciation == "え" {
                output += "ゑ"
                continue
            }
            output += pair.pronunciation
        }
        return output
    }

    /// Aligns `(surface, pronunciation)` and splits mixed kanji/kana words into minimal trivial and non-trivial furigana spans (`AlignPronunciationAndDetectTrivialSpans` with `vowel_eq_choonpu`, `ha_eq_wa`, `he_eq_e`, `wo_eq_o`).
    public static func alignFuriganaSpans(
        surface: String,
        pronunciation: String,
        aligner: PronAlignerModel
    ) -> [FuriganaSpan] {
        let aligned = aligner.align(surface: surface, pronunciation: pronunciation).pairs
        var spans: [(surface: String, pron: String, type: TrivialSpanType)] = []

        for pair in aligned {
            let pairScalars = Array(pair.surface.unicodeScalars.map(\.value))
            let isKana = JapaneseUtil.isKanaScalars(pairScalars[...])
            let hiraganaSurface = Self.toStrictHiragana(pair.surface)
            let isTrivialKana = isKana && Self.kanaMatchesSpokenPron(
                hiraganaText: hiraganaSurface,
                pronunciation: pair.pronunciation
            )

            let spanType: TrivialSpanType
            let shouldMerge: Bool
            if isTrivialKana {
                spanType = Self.trivialSurfaceType(of: pair.surface)
                shouldMerge = true
            } else {
                spanType = .nonTrivial
                shouldMerge = false
            }

            if shouldMerge,
               let last = spans.last,
               Self.canMergeTrivialTypes(last.type, spanType) {
                let lastIdx = spans.count - 1
                spans[lastIdx].surface += pair.surface
                spans[lastIdx].pron += pair.pronunciation
                if spans[lastIdx].type == .trivialChoonpu {
                    spans[lastIdx].type = spanType
                }
            } else {
                spans.append((surface: pair.surface, pron: pair.pronunciation, type: spanType))
            }
        }

        return spans.map { item in
            FuriganaSpan(
                surface: item.surface,
                pronunciation: item.pron,
                isTrivial: item.type != .nonTrivial
            )
        }
    }

    // MARK: - Internal Helpers

    private static func toStrictHiragana(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let convertible = (0x30A1 <= v && v <= 0x30F6) || v == 0x30FD || v == 0x30FE
            if convertible, let hira = Unicode.Scalar(v - 0x60) {
                out.append(hira)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    private static func isGroupHead(_ cp: UInt32, group: Int) -> Bool {
        let vType = JapaneseUtil.hiraganaVowelType(of: cp)
        switch group {
        case 0:
            return vType == .a
        case 1:
            return vType == .i
        case 2:
            return vType == .u
        case 3:
            return vType == .e
        case 4:
            return vType == .o
        default:
            return false
        }
    }

    private static func isGroupLongVowelTail(_ cp: UInt32, group: Int, mode: ConversionMode) -> Bool {
        switch group {
        case 0:
            return cp == 0x3042
        case 1:
            return cp == 0x3044
        case 2:
            return cp == 0x3046
        case 3:
            return cp == 0x3044 || cp == 0x3048
        case 4:
            if mode == .tenji {
                return cp == 0x3046
            }
            return cp == 0x3046 || cp == 0x304A
        default:
            return false
        }
    }

    private static func heuristicConvert(_ reading: String, mode: ConversionMode) -> String {
        let hira = toStrictHiragana(reading)
        var scalars: [UInt32] = []
        scalars.reserveCapacity(hira.unicodeScalars.count)
        for scalar in hira.unicodeScalars {
            var v = scalar.value
            switch v {
            case 0x30F7:
                v = 0x308F
            case 0x3090, 0x30F0, 0x30F8:
                v = 0x3044
            case 0x3091, 0x30F1, 0x30F9:
                v = 0x3048
            default:
                break
            }
            switch mode {
            case .hyojungoTts:
                switch v {
                case 0x3065:
                    v = 0x305A
                case 0x3062:
                    v = 0x3058
                case 0x30F2, 0x3092, 0x30FA:
                    v = 0x304A
                default:
                    break
                }
            case .tenji:
                if v == 0x30FA {
                    v = 0x3092
                }
            }
            scalars.append(v)
        }

        for group in 0..<5 {
            if mode == .tenji && group != 2 && group != 4 {
                continue
            }
            var rewritten: [UInt32] = []
            rewritten.reserveCapacity(scalars.count)
            var index = 0
            while index < scalars.count {
                if (index + 1) < scalars.count
                    && isGroupHead(scalars[index + 0], group: group)
                    && isGroupLongVowelTail(scalars[index + 1], group: group, mode: mode) {
                    rewritten.append(scalars[index + 0])
                    rewritten.append(0x30FC)
                    index += 2
                } else {
                    rewritten.append(scalars[index])
                    index += 1
                }
            }
            scalars = rewritten
        }

        var view = String.UnicodeScalarView()
        for cp in scalars {
            if let sc = Unicode.Scalar(cp) {
                view.append(sc)
            }
        }
        return String(view)
    }

    private static func rewriteAlignmentWithExceptions(
        _ pairs: inout [PronAlignmentPair],
        keepAsIs: inout [Bool]
    ) {
        keepAsIs = [Bool](repeating: false, count: pairs.count)
        if pairs.isEmpty {
            return
        }

        var surfaceByteStarts: [Int] = []
        var joinedUTF8: [UInt8] = []
        for pair in pairs {
            surfaceByteStarts.append(joinedUTF8.count)
            joinedUTF8.append(contentsOf: pair.surface.utf8)
        }
        surfaceByteStarts.append(joinedUTF8.count)

        var beginIndex = 0
        while beginIndex < pairs.count {
            let startByte = surfaceByteStarts[beginIndex]
            let matches = exceptionTrie.prefixMatches(in: joinedUTF8, from: startByte)
            var bestEndIndex = -1
            var bestPron = ""

            for match in matches {
                let targetEndByte = startByte + match.byteLength
                var endIndex = -1
                for idx in beginIndex..<pairs.count {
                    let candidateEnd = surfaceByteStarts[idx + 1]
                    if candidateEnd == targetEndByte {
                        endIndex = idx
                        break
                    }
                    if targetEndByte < candidateEnd {
                        break
                    }
                }
                if endIndex == -1 {
                    continue
                }
                var pronSlice = ""
                for idx in beginIndex...endIndex {
                    pronSlice += pairs[idx].pronunciation
                }
                for rulePron in match.prons {
                    if FuzzyPronMatch.isEquivalent(pronSlice, rulePron) && bestEndIndex < endIndex {
                        bestEndIndex = endIndex
                        bestPron = rulePron
                        break
                    }
                }
            }

            if bestPron.isEmpty {
                beginIndex += 1
            } else {
                var mergedSurface = ""
                for idx in beginIndex...bestEndIndex {
                    mergedSurface += pairs[idx].surface
                }
                pairs[beginIndex].surface = mergedSurface
                pairs[beginIndex].pronunciation = bestPron
                keepAsIs[beginIndex] = true
                if beginIndex < bestEndIndex {
                    for idx in (beginIndex + 1)...bestEndIndex {
                        keepAsIs[idx] = true
                        pairs[idx].surface = ""
                        pairs[idx].pronunciation = ""
                    }
                }
                beginIndex = bestEndIndex + 1
            }
        }
    }

    private static func isKanjiOrSingleAsciiAlpha(_ text: String) -> Bool {
        if text.isEmpty {
            return false
        }
        let scalars = Array(text.unicodeScalars)
        if scalars.count == 1 {
            let cp = scalars[0].value
            if (0x41 <= cp && cp <= 0x5A) || (0x61 <= cp && cp <= 0x7A) {
                return true
            }
        }
        return scalars.allSatisfy { UnicodeTable.propertiesOfScalar($0).hasHan() }
    }

    private static func isSinglePureVowelKana(_ text: String) -> Bool {
        switch text {
        case "あ", "い", "う", "え", "お", "ア", "イ", "ウ", "エ", "オ":
            return true
        default:
            return false
        }
    }

    private static func isHiraganaOrChoonpu(_ cp: UInt32) -> Bool {
        cp == 0x30FC || UnicodeTable.properties(of: cp).hasHiragana()
    }

    private static func convertWithAlignerInternal(
        surface: String,
        reading: String,
        aligner: PronAlignerModel,
        mode: ConversionMode
    ) -> String {
        if surface.isEmpty {
            return heuristicConvert(reading, mode: mode)
        }
        if (surface == "いう" || surface == "言う" || surface == "云う")
            && (reading == "ゆう" || reading == "ゆー") {
            return "いう"
        }
        if surface == "は" && reading == "は" {
            return "わ"
        }
        if surface == "を" && reading == "を" {
            return "お"
        }
        if surface == "へ" && reading == "へ" {
            return "え"
        }

        var pairs = aligner.align(surface: surface, pronunciation: reading).pairs
        var keepAsIs: [Bool] = []
        rewriteAlignmentWithExceptions(&pairs, keepAsIs: &keepAsIs)

        var output = ""
        var prev = ""
        for index in 0..<pairs.count {
            var currentReading = pairs[index].pronunciation
            let currentSurface = pairs[index].surface
            if keepAsIs[index] {
                output += currentReading
                prev = currentReading
                continue
            }
            if isKanjiOrSingleAsciiAlpha(currentSurface) != true {
                if currentReading == "ー" && isSinglePureVowelKana(currentSurface) {
                    currentReading = toStrictHiragana(currentSurface)
                }
                output += currentReading
                prev = currentReading
                continue
            }

            if 0 < index && currentReading.hasPrefix("ー") {
                if let prevLast = prev.unicodeScalars.last {
                    let tailAfterChoonpu = String(currentReading.dropFirst())
                    for group in 0..<5 {
                        if mode == .tenji && group != 2 && group != 4 {
                            continue
                        }
                        if isGroupHead(prevLast.value, group: group) != true {
                            continue
                        }
                        let candidates: [String] = if mode == .tenji && group == 4 {
                            ["う"]
                        } else {
                            originalVowelsByGroup[group]
                        }
                        var minCost = Int.max
                        var modified = false
                        for vowel in candidates {
                            let candidatePron = vowel + tailAfterChoonpu
                            if let rawCost = aligner.pairCost(surface: currentSurface, pronunciation: candidatePron) {
                                let intCost = Int(rawCost)
                                if intCost < minCost {
                                    minCost = intCost
                                    currentReading = candidatePron
                                    modified = true
                                }
                            }
                        }
                        if modified {
                            break
                        }
                    }
                }
            }
            currentReading = heuristicConvert(currentReading, mode: mode)
            output += currentReading
            prev = currentReading
        }

        let surfScalars = Array(surface.unicodeScalars)
        let outScalars = Array(output.unicodeScalars)
        if 3 <= surfScalars.count && 3 <= outScalars.count {
            let sTail0 = surfScalars[surfScalars.count - 2]
            let sTail1 = surfScalars[surfScalars.count - 1]
            let oTail0 = outScalars[outScalars.count - 2]
            let oTail1 = outScalars[outScalars.count - 1]
            if sTail0 == oTail0
                && sTail1 == oTail1
                && isHiraganaOrChoonpu(sTail0.value)
                && isHiraganaOrChoonpu(sTail1.value) {
                var tailView = String.UnicodeScalarView()
                tailView.append(sTail0)
                tailView.append(sTail1)
                let tailStr = String(tailView)
                let convertedTail = heuristicConvert(tailStr, mode: mode)
                if convertedTail != tailStr {
                    var prefixView = String.UnicodeScalarView()
                    for idx in 0..<(outScalars.count - 2) {
                        prefixView.append(outScalars[idx])
                    }
                    output = String(prefixView) + convertedTail
                }
            }
        }
        return output
    }

    private static func convertWithAligner(
        surface: String,
        reading: String,
        aligner: PronAlignerModel,
        mode: ConversionMode
    ) -> String {
        var normalized = String.UnicodeScalarView()
        var nonHiraganaSlots: [Unicode.Scalar?] = []
        for scalar in reading.unicodeScalars {
            let v = scalar.value
            if v == 0x30FC || (0x3041 <= v && v <= 0x309F) {
                normalized.append(scalar)
                nonHiraganaSlots.append(nil)
            } else {
                nonHiraganaSlots.append(scalar)
            }
        }

        let converted = convertWithAlignerInternal(
            surface: surface,
            reading: String(normalized),
            aligner: aligner,
            mode: mode
        )
        let pronScalars = Array(converted.unicodeScalars)
        var pronCursor = 0
        var restored = String.UnicodeScalarView()
        for slot in nonHiraganaSlots {
            if let nonHira = slot {
                restored.append(nonHira)
            } else {
                if pronCursor < pronScalars.count {
                    restored.append(pronScalars[pronCursor])
                    pronCursor += 1
                }
            }
        }
        while pronCursor < pronScalars.count {
            restored.append(pronScalars[pronCursor])
            pronCursor += 1
        }
        return String(restored)
    }

    private static func matchPronPrefixIgnoringLongVowels(
        pronPrefix: String,
        pron: String
    ) -> String? {
        if pron.hasPrefix(pronPrefix) {
            return pronPrefix
        }
        let prefixScalars = Array(pronPrefix.unicodeScalars)
        let pronScalars = Array(pron.unicodeScalars)
        var pIdx = 0
        var tIdx = 0
        while pIdx < prefixScalars.count {
            if tIdx == pronScalars.count {
                if (pIdx + 1) == prefixScalars.count && prefixScalars[pIdx].value == 0x30FC {
                    var view = String.UnicodeScalarView()
                    for idx in 0..<tIdx {
                        view.append(pronScalars[idx])
                    }
                    return String(view)
                }
                return nil
            }
            let pCp = prefixScalars[pIdx].value
            let tCp = pronScalars[tIdx].value
            if pCp == tCp {
                pIdx += 1
                tIdx += 1
                continue
            }
            if pCp == 0x30FC {
                pIdx += 1
                continue
            }
            if tCp == 0x30FC {
                tIdx += 1
                continue
            }
            return nil
        }
        var matched = String.UnicodeScalarView()
        for idx in 0..<tIdx {
            matched.append(pronScalars[idx])
        }
        return String(matched)
    }

    private static func kanaMatchesSpokenPron(hiraganaText: String, pronunciation: String) -> Bool {
        if pronunciation == "ー" {
            switch hiraganaText {
            case "あ", "い", "う", "え", "お", "ー":
                return true
            default:
                break
            }
        }
        if hiraganaText == "は" && pronunciation == "わ" {
            return true
        }
        if hiraganaText == "へ" && pronunciation == "え" {
            return true
        }
        if hiraganaText == "を" && pronunciation == "お" {
            return true
        }
        return hiraganaText == pronunciation
    }

    private static func trivialSurfaceType(of surface: String) -> TrivialSpanType {
        let scalars = Array(surface.unicodeScalars)
        if scalars.isEmpty != true && scalars.allSatisfy({ $0.value == 0x30FC }) {
            return .trivialChoonpu
        }
        let allHiraOrChoon = scalars.isEmpty != true && scalars.allSatisfy { isHiraganaOrChoonpu($0.value) }
        if allHiraOrChoon {
            return .trivialHiragana
        }
        return .trivialKatakana
    }

    private static func canMergeTrivialTypes(_ first: TrivialSpanType, _ second: TrivialSpanType) -> Bool {
        first == second || first == .trivialChoonpu || second == .trivialChoonpu
    }
}
