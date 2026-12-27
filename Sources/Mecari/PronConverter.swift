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
    private static let maxExceptionPrefixMatches = 24
    private static let maxExceptionPronUTF8Bytes = 80

    private enum ConversionMode {
        case hyojungoTTS
        case tenji
    }

    private enum TrivialSpanType: Equatable {
        case nonTrivial
        case trivialHiragana
        case trivialKatakana
        case trivialChoonpu
    }

    private struct FlatExceptionMatch {
        var byteLength: Int32
        var pronOffset: UInt32
        var pronCount: UInt16
    }

    private struct ExceptionBuilderNode {
        var prons: [String]
        var childBytes: [UInt8]
        var childTargets: [UInt32]
    }

    private struct ExceptionRuleTrie: Sendable {
        let childOffsets: [UInt32]
        let childCounts: [UInt16]
        let edgeBytes: [UInt8]
        let edgeTargets: [UInt32]
        let pronOffsets: [UInt32]
        let pronCounts: [UInt16]
        let flatPronStarts: [UInt32]
        let flatPronLengths: [UInt16]
        let flatPronUTF8: [UInt8]

        init(rules: [(String, [String])]) {
            var built: [ExceptionBuilderNode] = [
                ExceptionBuilderNode(prons: [], childBytes: [], childTargets: [])
            ]
            for (surface, prons) in rules {
                var current = 0
                for byte in surface.utf8 {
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
                            ExceptionBuilderNode(prons: [], childBytes: [], childTargets: [])
                        )
                        built[current].childBytes.append(byte)
                        built[current].childTargets.append(UInt32(nextID))
                        current = nextID
                    }
                }
                built[current].prons = prons
            }

            let nodeCount = built.count
            var totalEdges = 0
            var totalProns = 0
            var totalPronBytes = 0
            for idx in 0..<nodeCount {
                totalEdges += built[idx].childBytes.count
                totalProns += built[idx].prons.count
                for pron in built[idx].prons {
                    totalPronBytes += pron.utf8.count
                }
            }

            var cOffsets: [UInt32] = []
            var cCounts: [UInt16] = []
            var eBytes: [UInt8] = []
            var eTargets: [UInt32] = []
            var pOffsets: [UInt32] = []
            var pCounts: [UInt16] = []
            var pStarts: [UInt32] = []
            var pLengths: [UInt16] = []
            var pUTF8: [UInt8] = []

            cOffsets.reserveCapacity(nodeCount)
            cCounts.reserveCapacity(nodeCount)
            eBytes.reserveCapacity(totalEdges)
            eTargets.reserveCapacity(totalEdges)
            pOffsets.reserveCapacity(nodeCount)
            pCounts.reserveCapacity(nodeCount)
            pStarts.reserveCapacity(totalProns)
            pLengths.reserveCapacity(totalProns)
            pUTF8.reserveCapacity(totalPronBytes)

            for idx in 0..<nodeCount {
                let node = built[idx]
                cOffsets.append(UInt32(eBytes.count))
                cCounts.append(UInt16(node.childBytes.count))
                eBytes.append(contentsOf: node.childBytes)
                eTargets.append(contentsOf: node.childTargets)

                pOffsets.append(UInt32(pStarts.count))
                pCounts.append(UInt16(node.prons.count))
                for pron in node.prons {
                    pStarts.append(UInt32(pUTF8.count))
                    pLengths.append(UInt16(pron.utf8.count))
                    pUTF8.append(contentsOf: pron.utf8)
                }
            }

            self.childOffsets = cOffsets
            self.childCounts = cCounts
            self.edgeBytes = eBytes
            self.edgeTargets = eTargets
            self.pronOffsets = pOffsets
            self.pronCounts = pCounts
            self.flatPronStarts = pStarts
            self.flatPronLengths = pLengths
            self.flatPronUTF8 = pUTF8
        }

        @inline(__always)
        func prefixMatches(
            in utf8Base: UnsafePointer<UInt8>,
            count utf8Count: Int,
            from start: Int,
            into outMatches: UnsafeMutablePointer<FlatExceptionMatch>,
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
                let pCount = pronCounts[current]
                if 0 < pCount {
                    outMatches[matchCount] = FlatExceptionMatch(
                        byteLength: Int32(cursor - start),
                        pronOffset: pronOffsets[current],
                        pronCount: pCount
                    )
                    matchCount += 1
                }
            }
            return matchCount
        }
    }

    private struct WorkingConversionSpan {
        var surfStart: Int32
        var surfEnd: Int32
        var pronStart: Int32
        var pronEnd: Int32
        var exceptionUTF8Start: Int32
        var exceptionUTF8Len: Int32
        var keepAsIs: Bool
    }

    private struct MergedFuriganaUTF8Span {
        var surfStart: Int32
        var surfEnd: Int32
        var pronStart: Int32
        var pronEnd: Int32
        var type: TrivialSpanType
    }

    private struct UTF8ByteSlice {
        let base: UnsafePointer<UInt8>
        let count: Int
    }

    private static let exceptionTrie: ExceptionRuleTrie = buildExceptionTrie()

    private static func buildExceptionTrie() -> ExceptionRuleTrie {
        let rules: [(String, [String])] = [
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
        return ExceptionRuleTrie(rules: rules)
    }

    /// Trailing UTF-8 byte (`0xE3, 0x81, <byte>`) of candidate original Hiragana vowels per long-vowel group.
    private static let vowelThirdBytesByGroup: ([UInt8], [UInt8], [UInt8], [UInt8], [UInt8]) = (
        [0x82],
        [0x84],
        [0x86],
        [0x84, 0x88],
        [0x86, 0x8A]
    )

    private static let tenjiGroup4VowelThirdBytes: [UInt8] = [0x86]

    /// Heuristically converts a Hiragana/Katakana reading to standard spoken pronunciation (`おう->おー`, `えい->えー`, `を->お`, `ぢ/づ->じ/ず`).
    public static func heuristicToPronunciation(_ reading: String) -> String {
        heuristicConvert(reading, mode: .hyojungoTTS)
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
            mode: .hyojungoTTS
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
        var surfCopy = surface
        var readCopy = reading
        return readCopy.withUTF8 { readUTF8 in
            let readCount = readUTF8.count
            guard 3 <= readCount, let readBase = readUTF8.baseAddress else {
                return reading
            }
            if containsHiraganaHaUTF8(readBase, count: readCount, fallback: reading) != true {
                return reading
            }

            return surfCopy.withUTF8 { surfUTF8 in
                let surfCount = surfUTF8.count
                var zeroByte: UInt8 = 0
                return withUnsafePointer(to: &zeroByte) { dummyPtr in
                    let surfBase = surfUTF8.baseAddress ?? dummyPtr

                    var surfOffset = 0
                    var readOffset = 0
                    let prefixState: PrefixRemovalState = if matchKnownHaPrefix(
                        surfBase: surfBase,
                        surfCount: surfCount,
                        readBase: readBase,
                        readCount: readCount,
                        surfOffsetOut: &surfOffset,
                        readOffsetOut: &readOffset
                    ) {
                        .removedKnownPrefix
                    } else {
                        .none
                    }

                    let remSurfBase = surfBase.advanced(by: surfOffset)
                    let remSurfLen = surfCount - surfOffset
                    let remReadBase = readBase.advanced(by: readOffset)
                    let remReadLen = readCount - readOffset

                    if containsSpaceOrNakaguroUTF8(remSurfBase, count: remSurfLen) != true {
                        return replaceHaWithWaCore(
                            cleanSurfBase: remSurfBase,
                            cleanSurfLen: remSurfLen,
                            fullReadBase: readBase,
                            fullReadCount: readCount,
                            readOffset: readOffset,
                            remReadBase: remReadBase,
                            remReadLen: remReadLen,
                            prefixState: prefixState,
                            originalReading: reading,
                            aligner: aligner
                        )
                    }

                    return withUnsafeTemporaryAllocation(
                        of: UInt8.self,
                        capacity: max(1, remSurfLen)
                    ) { cleanBuf in
                        guard let cleanPtr = cleanBuf.baseAddress else {
                            return reading
                        }
                        let cleanLen = stripSpaceAndNakaguroUTF8(
                            from: remSurfBase,
                            count: remSurfLen,
                            into: cleanPtr
                        )
                        return replaceHaWithWaCore(
                            cleanSurfBase: UnsafePointer(cleanPtr),
                            cleanSurfLen: cleanLen,
                            fullReadBase: readBase,
                            fullReadCount: readCount,
                            readOffset: readOffset,
                            remReadBase: remReadBase,
                            remReadLen: remReadLen,
                            prefixState: prefixState,
                            originalReading: reading,
                            aligner: aligner
                        )
                    }
                }
            }
        }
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
        var surfCopy = surface
        var pronCopy = pronunciation
        return surfCopy.withUTF8 { surfUTF8 in
            let surfCount = surfUTF8.count
            guard 3 <= surfCount, let surfBase = surfUTF8.baseAddress else {
                return pronunciation
            }
            if mayContainArchaicWiWeUTF8(surfBase, count: surfCount) != true {
                return pronunciation
            }
            let hasArchaic = surface.contains("ゐ")
                || surface.contains("ゑ")
                || surface.contains("ヰ")
                || surface.contains("ヱ")
            if hasArchaic != true {
                return pronunciation
            }

            return pronCopy.withUTF8 { pronUTF8 in
                let pronCount = pronUTF8.count
                var zeroByte: UInt8 = 0
                return withUnsafePointer(to: &zeroByte) { dummyPtr in
                    let pronBase = pronUTF8.baseAddress ?? dummyPtr
                    return aligner.withAlignedUTF8Spans(
                        surfaceBase: surfBase,
                        surfaceCount: surfCount,
                        pronBase: pronBase,
                        pronCount: pronCount,
                        mode: .exact
                    ) { spansPtr, spanCount, _ in
                        if spanCount == 0 {
                            return ""
                        }
                        return withUnsafeTemporaryAllocation(
                            of: WorkingConversionSpan.self,
                            capacity: spanCount
                        ) { workBuf in
                            guard let work = workBuf.baseAddress else {
                                return pronunciation
                            }
                            initializeWorkingSpans(
                                from: spansPtr,
                                count: spanCount,
                                into: work
                            )
                            rewriteWorkingSpansWithExceptions(
                                work: work,
                                spanCount: spanCount,
                                surfBase: surfBase,
                                surfCount: surfCount,
                                readBase: pronBase
                            )

                            let outCapacity = pronCount + (spanCount * maxExceptionPronUTF8Bytes) + 16
                            return withUnsafeTemporaryAllocation(
                                of: UInt8.self,
                                capacity: outCapacity
                            ) { outBuf in
                                guard let outPtr = outBuf.baseAddress else {
                                    return pronunciation
                                }
                                var outLen = 0
                                exceptionTrie.flatPronUTF8.withUnsafeBufferPointer { excUTF8 in
                                    let excBase = excUTF8.baseAddress
                                    for idx in 0..<spanCount {
                                        let span = work[idx]
                                        let sStart = Int(span.surfStart)
                                        let sLen = Int(span.surfEnd) - sStart
                                        let pSlice: UTF8ByteSlice = if 0 <= span.exceptionUTF8Start, let eBase = excBase {
                                            UTF8ByteSlice(
                                                base: eBase.advanced(by: Int(span.exceptionUTF8Start)),
                                                count: Int(span.exceptionUTF8Len)
                                            )
                                        } else {
                                            UTF8ByteSlice(
                                                base: pronBase.advanced(by: Int(span.pronStart)),
                                                count: Int(span.pronEnd - span.pronStart)
                                            )
                                        }
                                        let pBase = pSlice.base
                                        let pLen = pSlice.count

                                        if sLen == 3 && pLen == 3 && surfBase[sStart] == 0xE3 && pBase[0] == 0xE3 {
                                            let sCP = JapaneseMoras.decodeE3Scalar(surfBase, at: sStart)
                                            let pCP = JapaneseMoras.decodeE3Scalar(pBase, at: 0)
                                            if (sCP == 0x3090 || sCP == 0x30F0) && pCP == 0x3044 {
                                                outPtr[outLen + 0] = 0xE3
                                                outPtr[outLen + 1] = 0x82
                                                outPtr[outLen + 2] = 0x90
                                                outLen += 3
                                                continue
                                            }
                                            if (sCP == 0x3091 || sCP == 0x30F1) && pCP == 0x3048 {
                                                outPtr[outLen + 0] = 0xE3
                                                outPtr[outLen + 1] = 0x82
                                                outPtr[outLen + 2] = 0x91
                                                outLen += 3
                                                continue
                                            }
                                        }

                                        if 0 < pLen {
                                            outPtr.advanced(by: outLen).update(from: pBase, count: pLen)
                                            outLen += pLen
                                        }
                                    }
                                }
                                return String(
                                    decoding: UnsafeBufferPointer(start: outPtr, count: outLen),
                                    as: UTF8.self
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    /// Aligns `(surface, pronunciation)` and splits mixed kanji/kana words into minimal trivial and non-trivial furigana spans (`AlignPronunciationAndDetectTrivialSpans` with `vowel_eq_choonpu`, `ha_eq_wa`, `he_eq_e`, `wo_eq_o`).
    public static func alignFuriganaSpans(
        surface: String,
        pronunciation: String,
        aligner: PronAlignerModel
    ) -> [FuriganaSpan] {
        var surfCopy = surface
        var pronCopy = pronunciation
        return surfCopy.withUTF8 { surfUTF8 in
            pronCopy.withUTF8 { pronUTF8 in
                let surfCount = surfUTF8.count
                let pronCount = pronUTF8.count
                if surfCount == 0 && pronCount == 0 {
                    return []
                }
                var zeroByte: UInt8 = 0
                return withUnsafePointer(to: &zeroByte) { dummyPtr in
                    let surfBase = surfUTF8.baseAddress ?? dummyPtr
                    let pronBase = pronUTF8.baseAddress ?? dummyPtr
                    return aligner.withAlignedUTF8Spans(
                        surfaceBase: surfBase,
                        surfaceCount: surfCount,
                        pronBase: pronBase,
                        pronCount: pronCount,
                        mode: .exact
                    ) { spansPtr, spanCount, _ in
                        if spanCount == 0 {
                            return []
                        }
                        let hiraScratchCap = max(32, surfCount + 4)
                        return withUnsafeTemporaryAllocation(
                            of: MergedFuriganaUTF8Span.self,
                            capacity: spanCount
                        ) { mergedBuf in
                            guard let merged = mergedBuf.baseAddress else {
                                return []
                            }
                            return withUnsafeTemporaryAllocation(
                                of: UInt8.self,
                                capacity: hiraScratchCap
                            ) { hiraBuf in
                                guard let hiraPtr = hiraBuf.baseAddress else {
                                    return []
                                }
                                var mergedCount = 0
                                for idx in 0..<spanCount {
                                    let span = spansPtr[idx]
                                    let sStart = Int(span.surfStart)
                                    let sLen = Int(span.surfEnd) - sStart
                                    let pStart = Int(span.pronStart)
                                    let pLen = Int(span.pronEnd) - pStart

                                    let spanType = classifyFuriganaSpanUTF8(
                                        surfBase: surfBase.advanced(by: sStart),
                                        surfLen: sLen,
                                        pronBase: pronBase.advanced(by: pStart),
                                        pronLen: pLen,
                                        hiraScratch: hiraPtr
                                    )

                                    if spanType != .nonTrivial
                                        && 0 < mergedCount
                                        && canMergeTrivialTypes(merged[mergedCount - 1].type, spanType) {
                                        let lastIdx = mergedCount - 1
                                        merged[lastIdx].surfEnd = span.surfEnd
                                        merged[lastIdx].pronEnd = span.pronEnd
                                        if merged[lastIdx].type == .trivialChoonpu {
                                            merged[lastIdx].type = spanType
                                        }
                                    } else {
                                        merged[mergedCount] = MergedFuriganaUTF8Span(
                                            surfStart: span.surfStart,
                                            surfEnd: span.surfEnd,
                                            pronStart: span.pronStart,
                                            pronEnd: span.pronEnd,
                                            type: spanType
                                        )
                                        mergedCount += 1
                                    }
                                }

                                return Array<FuriganaSpan>(
                                    unsafeUninitializedCapacity: mergedCount
                                ) { dstBuf, initializedCount in
                                    if let dstBase = dstBuf.baseAddress {
                                        for idx in 0..<mergedCount {
                                            let item = merged[idx]
                                            let sStart = Int(item.surfStart)
                                            let sLen = Int(item.surfEnd) - sStart
                                            let pStart = Int(item.pronStart)
                                            let pLen = Int(item.pronEnd) - pStart
                                            let sText = String(
                                                decoding: UnsafeBufferPointer(
                                                    start: surfBase.advanced(by: sStart),
                                                    count: sLen
                                                ),
                                                as: UTF8.self
                                            )
                                            let pText = String(
                                                decoding: UnsafeBufferPointer(
                                                    start: pronBase.advanced(by: pStart),
                                                    count: pLen
                                                ),
                                                as: UTF8.self
                                            )
                                            dstBase.advanced(by: idx).initialize(
                                                to: FuriganaSpan(
                                                    surface: sText,
                                                    pronunciation: pText,
                                                    isTrivial: item.type != .nonTrivial
                                                )
                                            )
                                        }
                                    }
                                    initializedCount = mergedCount
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Single-Buffer UTF-8 Heuristic Conversion

    @inline(__always)
    private static func decodeUTF8Scalar(
        _ base: UnsafePointer<UInt8>,
        count: Int,
        at index: inout Int
    ) -> UInt32 {
        let b0 = base[index]
        if b0 == 0xE3 && (index + 3) <= count {
            let cp = JapaneseMoras.decodeE3Scalar(base, at: index)
            index += 3
            return cp
        }
        if b0 < 0x80 {
            index += 1
            return UInt32(b0)
        }
        if b0 < 0xE0 && (index + 2) <= count {
            let cp = (UInt32(b0 & 0x1F) << 6) | UInt32(base[index + 1] & 0x3F)
            index += 2
            return cp
        }
        if b0 < 0xF0 && (index + 3) <= count {
            let cp = (UInt32(b0 & 0x0F) << 12)
                | (UInt32(base[index + 1] & 0x3F) << 6)
                | UInt32(base[index + 2] & 0x3F)
            index += 3
            return cp
        }
        if (index + 4) <= count {
            let cp = (UInt32(b0 & 0x07) << 18)
                | (UInt32(base[index + 1] & 0x3F) << 12)
                | (UInt32(base[index + 2] & 0x3F) << 6)
                | UInt32(base[index + 3] & 0x3F)
            index += 4
            return cp
        }
        index += 1
        return UInt32(b0)
    }

    @inline(__always)
    private static func encodeUTF8Scalar(
        _ cp: UInt32,
        into dst: UnsafeMutablePointer<UInt8>,
        at offset: Int
    ) -> Int {
        if 0x3000 <= cp && cp <= 0x3FFF {
            dst[offset + 0] = 0xE3
            dst[offset + 1] = UInt8(0x80 | ((cp >> 6) & 0x3F))
            dst[offset + 2] = UInt8(0x80 | (cp & 0x3F))
            return offset + 3
        }
        if cp < 0x80 {
            dst[offset] = UInt8(cp)
            return offset + 1
        }
        if cp < 0x800 {
            dst[offset + 0] = UInt8(0xC0 | (cp >> 6))
            dst[offset + 1] = UInt8(0x80 | (cp & 0x3F))
            return offset + 2
        }
        if cp < 0x10000 {
            dst[offset + 0] = UInt8(0xE0 | (cp >> 12))
            dst[offset + 1] = UInt8(0x80 | ((cp >> 6) & 0x3F))
            dst[offset + 2] = UInt8(0x80 | (cp & 0x3F))
            return offset + 3
        }
        dst[offset + 0] = UInt8(0xF0 | (cp >> 18))
        dst[offset + 1] = UInt8(0x80 | ((cp >> 12) & 0x3F))
        dst[offset + 2] = UInt8(0x80 | ((cp >> 6) & 0x3F))
        dst[offset + 3] = UInt8(0x80 | (cp & 0x3F))
        return offset + 4
    }

    @inline(__always)
    private static func normalizeHeuristicScalar(_ raw: UInt32, mode: ConversionMode) -> UInt32 {
        let convertibleKatakana = (0x30A1 <= raw && raw <= 0x30F6) || raw == 0x30FD || raw == 0x30FE
        var v = if convertibleKatakana { raw - 0x60 } else { raw }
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
        case .hyojungoTTS:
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
        return v
    }

    @inline(__always)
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

    @inline(__always)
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

    @inline(__always)
    private static func rewriteLongVowelsInPlace(
        scalars: UnsafeMutablePointer<UInt32>,
        count: Int,
        mode: ConversionMode
    ) {
        if count <= 1 {
            return
        }
        for group in 0..<5 {
            if mode == .tenji && group != 2 && group != 4 {
                continue
            }
            var index = 0
            while (index + 1) < count {
                if isGroupHead(scalars[index], group: group)
                    && isGroupLongVowelTail(scalars[index + 1], group: group, mode: mode) {
                    scalars[index + 1] = 0x30FC
                    index += 2
                } else {
                    index += 1
                }
            }
        }
    }

    /// Converts `srcBase[0..<srcLen]` in-place via `scalarScratch`, appends UTF-8 bytes to `outDst` at `outOffset`, and returns `(newOutOffset, lastScalarOrZero)`.
    @inline(__always)
    private static func heuristicConvertUTF8ToBuffer(
        srcBase: UnsafePointer<UInt8>,
        srcLen: Int,
        mode: ConversionMode,
        scalarScratch: UnsafeMutablePointer<UInt32>,
        outDst: UnsafeMutablePointer<UInt8>,
        outOffset: Int
    ) -> (newOffset: Int, lastScalar: UInt32) {
        if srcLen == 0 {
            return (outOffset, 0)
        }
        var scalarCount = 0
        var byteCursor = 0
        while byteCursor < srcLen {
            let raw = decodeUTF8Scalar(srcBase, count: srcLen, at: &byteCursor)
            scalarScratch[scalarCount] = normalizeHeuristicScalar(raw, mode: mode)
            scalarCount += 1
        }
        rewriteLongVowelsInPlace(scalars: scalarScratch, count: scalarCount, mode: mode)
        var writePos = outOffset
        for idx in 0..<scalarCount {
            writePos = encodeUTF8Scalar(scalarScratch[idx], into: outDst, at: writePos)
        }
        let lastCP: UInt32 = if 0 < scalarCount { scalarScratch[scalarCount - 1] } else { 0 }
        return (writePos, lastCP)
    }

    private static func heuristicConvert(_ reading: String, mode: ConversionMode) -> String {
        if reading.isEmpty {
            return ""
        }
        var copy = reading
        return copy.withUTF8 { utf8 in
            let byteCount = utf8.count
            guard 0 < byteCount, let base = utf8.baseAddress else {
                return ""
            }
            return withUnsafeTemporaryAllocation(
                of: UInt32.self,
                capacity: byteCount
            ) { scalarBuf in
                guard let scalars = scalarBuf.baseAddress else {
                    return ""
                }
                return withUnsafeTemporaryAllocation(
                    of: UInt8.self,
                    capacity: byteCount * 4
                ) { outBuf in
                    guard let outPtr = outBuf.baseAddress else {
                        return ""
                    }
                    let converted = heuristicConvertUTF8ToBuffer(
                        srcBase: base,
                        srcLen: byteCount,
                        mode: mode,
                        scalarScratch: scalars,
                        outDst: outPtr,
                        outOffset: 0
                    )
                    return String(
                        decoding: UnsafeBufferPointer(start: outPtr, count: converted.newOffset),
                        as: UTF8.self
                    )
                }
            }
        }
    }

    // MARK: - Aligner-Guided Conversion (`toPronunciation` / `toTenjiReading`)

    @inline(__always)
    private static func isAllHiraganaRangeOrChoonpuUTF8(
        _ base: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        var idx = 0
        while idx < count {
            if (idx + 3) <= count && base[idx] == 0xE3 {
                let cp = JapaneseMoras.decodeE3Scalar(base, at: idx)
                if cp == 0x30FC || (0x3041 <= cp && cp <= 0x309F) {
                    idx += 3
                    continue
                }
            }
            return false
        }
        return true
    }

    @inline(__always)
    private static func initializeWorkingSpans(
        from spansPtr: UnsafePointer<AlignedUTF8Span>,
        count: Int,
        into work: UnsafeMutablePointer<WorkingConversionSpan>
    ) {
        for idx in 0..<count {
            let s = spansPtr[idx]
            work[idx] = WorkingConversionSpan(
                surfStart: s.surfStart,
                surfEnd: s.surfEnd,
                pronStart: s.pronStart,
                pronEnd: s.pronEnd,
                exceptionUTF8Start: -1,
                exceptionUTF8Len: 0,
                keepAsIs: false
            )
        }
    }

    private static func rewriteWorkingSpansWithExceptions(
        work: UnsafeMutablePointer<WorkingConversionSpan>,
        spanCount: Int,
        surfBase: UnsafePointer<UInt8>,
        surfCount: Int,
        readBase: UnsafePointer<UInt8>
    ) {
        if spanCount == 0 {
            return
        }
        withUnsafeTemporaryAllocation(
            of: FlatExceptionMatch.self,
            capacity: maxExceptionPrefixMatches
        ) { matchBuf in
            guard let matchesPtr = matchBuf.baseAddress else {
                return
            }
            exceptionTrie.flatPronUTF8.withUnsafeBufferPointer { excUTF8 in
                guard let excBase = excUTF8.baseAddress else {
                    return
                }
                var beginIndex = 0
                while beginIndex < spanCount {
                    let startByte = Int(work[beginIndex].surfStart)
                    let matchCount = exceptionTrie.prefixMatches(
                        in: surfBase,
                        count: surfCount,
                        from: startByte,
                        into: matchesPtr,
                        capacity: maxExceptionPrefixMatches
                    )
                    var bestEndIndex = -1
                    var bestExcStart: Int32 = -1
                    var bestExcLen: Int32 = 0

                    for mIdx in 0..<matchCount {
                        let match = matchesPtr[mIdx]
                        let targetEndByte = startByte + Int(match.byteLength)
                        var endIndex = -1
                        for idx in beginIndex..<spanCount {
                            let candidateEnd = Int(work[idx].surfEnd)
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
                        let pronSliceStart = Int(work[beginIndex].pronStart)
                        let pronSliceLen = Int(work[endIndex].pronEnd) - pronSliceStart
                        let pronSliceBase = readBase.advanced(by: pronSliceStart)

                        let pListStart = Int(match.pronOffset)
                        let pListEnd = pListStart + Int(match.pronCount)
                        for pIdx in pListStart..<pListEnd {
                            let rStart = Int(exceptionTrie.flatPronStarts[pIdx])
                            let rLen = Int(exceptionTrie.flatPronLengths[pIdx])
                            let rBase = excBase.advanced(by: rStart)
                            if FuzzyPronMatch.isEquivalentUTF8(
                                pronSliceBase,
                                pronSliceLen,
                                rBase,
                                rLen
                            ) && bestEndIndex < endIndex {
                                bestEndIndex = endIndex
                                bestExcStart = Int32(rStart)
                                bestExcLen = Int32(rLen)
                                break
                            }
                        }
                    }

                    if bestEndIndex < 0 {
                        beginIndex += 1
                    } else {
                        work[beginIndex].surfEnd = work[bestEndIndex].surfEnd
                        work[beginIndex].exceptionUTF8Start = bestExcStart
                        work[beginIndex].exceptionUTF8Len = bestExcLen
                        work[beginIndex].keepAsIs = true
                        if beginIndex < bestEndIndex {
                            for idx in (beginIndex + 1)...bestEndIndex {
                                work[idx].surfStart = work[idx].surfEnd
                                work[idx].pronStart = work[idx].pronEnd
                                work[idx].keepAsIs = true
                            }
                        }
                        beginIndex = bestEndIndex + 1
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func isKanjiOrSingleASCIIAlphaUTF8(
        _ base: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        if count == 0 {
            return false
        }
        if count == 1 {
            let b = base[0]
            return (0x41 <= b && b <= 0x5A) || (0x61 <= b && b <= 0x7A)
        }
        var cursor = 0
        while cursor < count {
            let cp = decodeUTF8Scalar(base, count: count, at: &cursor)
            if UnicodeTable.properties(of: cp).hasHan() != true {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func singlePureVowelHiraganaCP(
        _ base: UnsafePointer<UInt8>,
        count: Int
    ) -> UInt32 {
        if count != 3 || base[0] != 0xE3 {
            return 0
        }
        let cp = JapaneseMoras.decodeE3Scalar(base, at: 0)
        switch cp {
        case 0x3042, 0x3044, 0x3046, 0x3048, 0x304A:
            return cp
        case 0x30A2, 0x30A4, 0x30A6, 0x30A8, 0x30AA:
            return cp - 0x60
        default:
            return 0
        }
    }

    @inline(__always)
    private static func lastUTF8Scalar(_ base: UnsafePointer<UInt8>, count: Int) -> UInt32 {
        if count == 0 {
            return 0
        }
        var pos = count - 1
        while 0 < pos && (base[pos] & 0xC0) == 0x80 {
            pos -= 1
        }
        var cursor = pos
        return decodeUTF8Scalar(base, count: count, at: &cursor)
    }

    @inline(__always)
    private static func lastTwoScalarStartIfThreeOrMore(
        _ base: UnsafePointer<UInt8>,
        count: Int
    ) -> Int {
        if count < 3 {
            return -1
        }
        var s1 = count - 1
        while 0 < s1 && (base[s1] & 0xC0) == 0x80 {
            s1 -= 1
        }
        if s1 == 0 {
            return -1
        }
        var s0 = s1 - 1
        while 0 < s0 && (base[s0] & 0xC0) == 0x80 {
            s0 -= 1
        }
        if s0 == 0 {
            return -1
        }
        return s0
    }

    @inline(__always)
    private static func isHiraganaOrChoonpu(_ cp: UInt32) -> Bool {
        if cp == 0x30FC || (0x3041 <= cp && cp <= 0x3096) {
            return true
        }
        return UnicodeTable.properties(of: cp).hasHiragana()
    }

    @inline(__always)
    private static func candidateVowelThirdBytes(
        group: Int,
        mode: ConversionMode
    ) -> [UInt8] {
        switch group {
        case 0:
            return vowelThirdBytesByGroup.0
        case 1:
            return vowelThirdBytesByGroup.1
        case 2:
            return vowelThirdBytesByGroup.2
        case 3:
            return vowelThirdBytesByGroup.3
        case 4:
            if mode == .tenji {
                return tenjiGroup4VowelThirdBytes
            }
            return vowelThirdBytesByGroup.4
        default:
            return []
        }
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

        var surfCopy = surface
        var readCopy = reading
        return surfCopy.withUTF8 { surfUTF8 in
            readCopy.withUTF8 { readUTF8 in
                let surfCount = surfUTF8.count
                let readCount = readUTF8.count
                var zeroByte: UInt8 = 0
                return withUnsafePointer(to: &zeroByte) { dummyPtr in
                    let surfBase = surfUTF8.baseAddress ?? dummyPtr
                    let readBase = readUTF8.baseAddress ?? dummyPtr

                    return aligner.withAlignedUTF8Spans(
                        surfaceBase: surfBase,
                        surfaceCount: surfCount,
                        pronBase: readBase,
                        pronCount: readCount,
                        mode: .exact
                    ) { spansPtr, spanCount, _ in
                        if spanCount == 0 {
                            return ""
                        }
                        return withUnsafeTemporaryAllocation(
                            of: WorkingConversionSpan.self,
                            capacity: spanCount
                        ) { workBuf in
                            guard let work = workBuf.baseAddress else {
                                return ""
                            }
                            initializeWorkingSpans(
                                from: spansPtr,
                                count: spanCount,
                                into: work
                            )
                            rewriteWorkingSpansWithExceptions(
                                work: work,
                                spanCount: spanCount,
                                surfBase: surfBase,
                                surfCount: surfCount,
                                readBase: readBase
                            )

                            let outCapacity = readCount + (spanCount * maxExceptionPronUTF8Bytes) + 16
                            let keyAndReadScratchCap = surfCount + 1 + (readCount * 2) + 16
                            let scalarScratchCap = max(4, readCount + 4)

                            return withUnsafeTemporaryAllocation(
                                of: UInt8.self,
                                capacity: outCapacity + keyAndReadScratchCap
                            ) { byteBuf in
                                guard let outPtr = byteBuf.baseAddress else {
                                    return ""
                                }
                                let keyScratch = outPtr.advanced(by: outCapacity)
                                return withUnsafeTemporaryAllocation(
                                    of: UInt32.self,
                                    capacity: scalarScratchCap
                                ) { scalarBuf in
                                    guard let scalarScratch = scalarBuf.baseAddress else {
                                        return ""
                                    }
                                    var outLen = 0
                                    var prevLastScalar: UInt32 = 0

                                    exceptionTrie.flatPronUTF8.withUnsafeBufferPointer { excUTF8 in
                                        let excBase = excUTF8.baseAddress
                                        for index in 0..<spanCount {
                                            let span = work[index]
                                            if span.keepAsIs {
                                                if 0 <= span.exceptionUTF8Start, let eBase = excBase {
                                                    let ePtr = eBase.advanced(by: Int(span.exceptionUTF8Start))
                                                    let eLen = Int(span.exceptionUTF8Len)
                                                    if 0 < eLen {
                                                        outPtr.advanced(by: outLen).update(from: ePtr, count: eLen)
                                                        outLen += eLen
                                                    }
                                                    prevLastScalar = lastUTF8Scalar(ePtr, count: eLen)
                                                } else {
                                                    let rStart = Int(span.pronStart)
                                                    let rLen = Int(span.pronEnd) - rStart
                                                    let rPtr = readBase.advanced(by: rStart)
                                                    if 0 < rLen {
                                                        outPtr.advanced(by: outLen).update(from: rPtr, count: rLen)
                                                        outLen += rLen
                                                    }
                                                    prevLastScalar = lastUTF8Scalar(rPtr, count: rLen)
                                                }
                                                continue
                                            }

                                            let sStart = Int(span.surfStart)
                                            let sLen = Int(span.surfEnd) - sStart
                                            let sPtr = surfBase.advanced(by: sStart)
                                            let rStart = Int(span.pronStart)
                                            let rLen = Int(span.pronEnd) - rStart
                                            let rPtr = readBase.advanced(by: rStart)

                                            if isKanjiOrSingleASCIIAlphaUTF8(sPtr, count: sLen) != true {
                                                if rLen == 3
                                                    && rPtr[0] == 0xE3
                                                    && rPtr[1] == 0x83
                                                    && rPtr[2] == 0xBC {
                                                    let pureVowelCP = singlePureVowelHiraganaCP(sPtr, count: sLen)
                                                    if 0 < pureVowelCP {
                                                        outLen = encodeUTF8Scalar(
                                                            pureVowelCP,
                                                            into: outPtr,
                                                            at: outLen
                                                        )
                                                        prevLastScalar = pureVowelCP
                                                        continue
                                                    }
                                                }
                                                if 0 < rLen {
                                                    outPtr.advanced(by: outLen).update(from: rPtr, count: rLen)
                                                    outLen += rLen
                                                }
                                                prevLastScalar = lastUTF8Scalar(rPtr, count: rLen)
                                                continue
                                            }

                                            var replacedVowelThirdByte: UInt8 = 0
                                            if 0 < index
                                                && 0 < prevLastScalar
                                                && 3 <= rLen
                                                && rPtr[0] == 0xE3
                                                && rPtr[1] == 0x83
                                                && rPtr[2] == 0xBC {
                                                keyScratch.update(from: sPtr, count: sLen)
                                                keyScratch[sLen] = 0x09
                                                let pronKeyOffset = sLen + 1
                                                keyScratch[pronKeyOffset + 0] = 0xE3
                                                keyScratch[pronKeyOffset + 1] = 0x81
                                                let tailLen = rLen - 3
                                                if 0 < tailLen {
                                                    keyScratch.advanced(by: pronKeyOffset + 3).update(
                                                        from: rPtr.advanced(by: 3),
                                                        count: tailLen
                                                    )
                                                }
                                                let totalKeyLen = pronKeyOffset + rLen

                                                for group in 0..<5 {
                                                    if mode == .tenji && group != 2 && group != 4 {
                                                        continue
                                                    }
                                                    if isGroupHead(prevLastScalar, group: group) != true {
                                                        continue
                                                    }
                                                    let candidates = candidateVowelThirdBytes(
                                                        group: group,
                                                        mode: mode
                                                    )
                                                    var minCost = Int.max
                                                    var modified = false
                                                    for vByte in candidates {
                                                        keyScratch[pronKeyOffset + 2] = vByte
                                                        if let rawCost = aligner.pairCostUTF8(
                                                            UnsafeRawPointer(keyScratch),
                                                            count: totalKeyLen
                                                        ) {
                                                            let intCost = Int(rawCost)
                                                            if intCost < minCost {
                                                                minCost = intCost
                                                                replacedVowelThirdByte = vByte
                                                                modified = true
                                                            }
                                                        }
                                                    }
                                                    if modified {
                                                        break
                                                    }
                                                }
                                            }

                                            if 0 < replacedVowelThirdByte {
                                                let modPronPtr = keyScratch.advanced(by: sLen + 1)
                                                modPronPtr[2] = replacedVowelThirdByte
                                                let converted = heuristicConvertUTF8ToBuffer(
                                                    srcBase: UnsafePointer(modPronPtr),
                                                    srcLen: rLen,
                                                    mode: mode,
                                                    scalarScratch: scalarScratch,
                                                    outDst: outPtr,
                                                    outOffset: outLen
                                                )
                                                outLen = converted.newOffset
                                                prevLastScalar = converted.lastScalar
                                            } else {
                                                let converted = heuristicConvertUTF8ToBuffer(
                                                    srcBase: rPtr,
                                                    srcLen: rLen,
                                                    mode: mode,
                                                    scalarScratch: scalarScratch,
                                                    outDst: outPtr,
                                                    outOffset: outLen
                                                )
                                                outLen = converted.newOffset
                                                prevLastScalar = converted.lastScalar
                                            }
                                        }
                                    }

                                    let surfTailStart = lastTwoScalarStartIfThreeOrMore(
                                        surfBase,
                                        count: surfCount
                                    )
                                    let outTailStart = lastTwoScalarStartIfThreeOrMore(
                                        UnsafePointer(outPtr),
                                        count: outLen
                                    )
                                    if 0 <= surfTailStart && 0 <= outTailStart {
                                        let surfTailLen = surfCount - surfTailStart
                                        let outTailLen = outLen - outTailStart
                                        if surfTailLen == outTailLen
                                            && utf8SlicesEqual(
                                                surfBase.advanced(by: surfTailStart),
                                                UnsafePointer(outPtr.advanced(by: outTailStart)),
                                                count: surfTailLen
                                            ) {
                                            var tailCursor = surfTailStart
                                            let cp0 = decodeUTF8Scalar(
                                                surfBase,
                                                count: surfCount,
                                                at: &tailCursor
                                            )
                                            let cp1 = decodeUTF8Scalar(
                                                surfBase,
                                                count: surfCount,
                                                at: &tailCursor
                                            )
                                            if isHiraganaOrChoonpu(cp0) && isHiraganaOrChoonpu(cp1) {
                                                let v0 = normalizeHeuristicScalar(cp0, mode: mode)
                                                var v1 = normalizeHeuristicScalar(cp1, mode: mode)
                                                for group in 0..<5 {
                                                    if mode == .tenji && group != 2 && group != 4 {
                                                        continue
                                                    }
                                                    if isGroupHead(v0, group: group)
                                                        && isGroupLongVowelTail(v1, group: group, mode: mode) {
                                                        v1 = 0x30FC
                                                    }
                                                }
                                                if v0 != cp0 || v1 != cp1 {
                                                    var rewritePos = outTailStart
                                                    rewritePos = encodeUTF8Scalar(v0, into: outPtr, at: rewritePos)
                                                    rewritePos = encodeUTF8Scalar(v1, into: outPtr, at: rewritePos)
                                                    outLen = rewritePos
                                                }
                                            }
                                        }
                                    }

                                    return String(
                                        decoding: UnsafeBufferPointer(start: outPtr, count: outLen),
                                        as: UTF8.self
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func convertWithAligner(
        surface: String,
        reading: String,
        aligner: PronAlignerModel,
        mode: ConversionMode
    ) -> String {
        var readCopy = reading
        let allHiraganaOrChoonpu = readCopy.withUTF8 { utf8 in
            guard 0 < utf8.count, let base = utf8.baseAddress else {
                return true
            }
            return isAllHiraganaRangeOrChoonpuUTF8(base, count: utf8.count)
        }
        if allHiraganaOrChoonpu {
            return convertWithAlignerInternal(
                surface: surface,
                reading: reading,
                aligner: aligner,
                mode: mode
            )
        }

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

    // MARK: - `heuristicallyReplaceHaWithWa` Helpers

    @inline(__always)
    private static func utf8SlicesEqual(
        _ a: UnsafePointer<UInt8>,
        _ b: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        for idx in 0..<count {
            if a[idx] != b[idx] {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func containsHiraganaHaUTF8(
        _ base: UnsafePointer<UInt8>,
        count: Int,
        fallback: String
    ) -> Bool {
        var sawAmbiguousFollower = false
        var idx = 0
        while (idx + 3) <= count {
            if base[idx] == 0xE3 && base[idx + 1] == 0x81 && base[idx + 2] == 0xAF {
                let nextIdx = idx + 3
                if nextIdx == count {
                    return true
                }
                let nextByte = base[nextIdx]
                if nextByte < 0x80 {
                    return true
                }
                if nextByte == 0xE3 && (nextIdx + 3) <= count {
                    let n1 = base[nextIdx + 1]
                    let n2 = base[nextIdx + 2]
                    let isVoicingMark = n1 == 0x82 && (n2 == 0x99 || n2 == 0x9A)
                    let isToneMark = n1 == 0x80 && 0xAA <= n2 && n2 <= 0xAF
                    if isVoicingMark != true && isToneMark != true {
                        return true
                    }
                }
                sawAmbiguousFollower = true
            }
            idx += 1
        }
        if sawAmbiguousFollower {
            return fallback.contains("は")
        }
        return false
    }

    private static let haPrefix99Pron: [UInt8] = Array("ないんてぃないん".utf8)
    private static let haPrefix007ZeroPron: [UInt8] = Array("ぜろぜろせぶん".utf8)
    private static let haPrefix007DoublePron: [UInt8] = Array("だぶるおーせぶん".utf8)

    @inline(__always)
    private static func hasUTF8Prefix(
        _ base: UnsafePointer<UInt8>,
        count: Int,
        prefix: [UInt8]
    ) -> Bool {
        let pLen = prefix.count
        if count < pLen {
            return false
        }
        for idx in 0..<pLen {
            if base[idx] != prefix[idx] {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func matchKnownHaPrefix(
        surfBase: UnsafePointer<UInt8>,
        surfCount: Int,
        readBase: UnsafePointer<UInt8>,
        readCount: Int,
        surfOffsetOut: inout Int,
        readOffsetOut: inout Int
    ) -> Bool {
        if 2 <= surfCount
            && surfBase[0] == 0x39
            && surfBase[1] == 0x39
            && hasUTF8Prefix(readBase, count: readCount, prefix: haPrefix99Pron) {
            surfOffsetOut = 2
            readOffsetOut = haPrefix99Pron.count
            return true
        }
        if 3 <= surfCount
            && surfBase[0] == 0x30
            && surfBase[1] == 0x30
            && surfBase[2] == 0x37 {
            if hasUTF8Prefix(readBase, count: readCount, prefix: haPrefix007ZeroPron) {
                surfOffsetOut = 3
                readOffsetOut = haPrefix007ZeroPron.count
                return true
            }
            if hasUTF8Prefix(readBase, count: readCount, prefix: haPrefix007DoublePron) {
                surfOffsetOut = 3
                readOffsetOut = haPrefix007DoublePron.count
                return true
            }
        }
        return false
    }

    @inline(__always)
    private static func containsSpaceOrNakaguroUTF8(
        _ base: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        var idx = 0
        while idx < count {
            let b = base[idx]
            if b == 0x20 {
                return true
            }
            if b == 0xE3
                && (idx + 3) <= count
                && base[idx + 1] == 0x83
                && base[idx + 2] == 0xBB {
                return true
            }
            idx += 1
        }
        return false
    }

    @inline(__always)
    private static func stripSpaceAndNakaguroUTF8(
        from base: UnsafePointer<UInt8>,
        count: Int,
        into dst: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var outIdx = 0
        var idx = 0
        while idx < count {
            let b = base[idx]
            if b == 0x20 {
                idx += 1
                continue
            }
            if b == 0xE3
                && (idx + 3) <= count
                && base[idx + 1] == 0x83
                && base[idx + 2] == 0xBB {
                idx += 3
                continue
            }
            dst[outIdx] = b
            outIdx += 1
            idx += 1
        }
        return outIdx
    }

    private enum PrefixRemovalState {
        case none
        case removedKnownPrefix
    }

    private static func replaceHaWithWaCore(
        cleanSurfBase: UnsafePointer<UInt8>,
        cleanSurfLen: Int,
        fullReadBase: UnsafePointer<UInt8>,
        fullReadCount: Int,
        readOffset: Int,
        remReadBase: UnsafePointer<UInt8>,
        remReadLen: Int,
        prefixState: PrefixRemovalState,
        originalReading: String,
        aligner: PronAlignerModel
    ) -> String {
        aligner.withAlignedUTF8Spans(
            surfaceBase: cleanSurfBase,
            surfaceCount: cleanSurfLen,
            pronBase: remReadBase,
            pronCount: remReadLen,
            mode: .exact
        ) { spansPtr, spanCount, _ in
            if spanCount <= 1 {
                return originalReading
            }
            return withUnsafeTemporaryAllocation(
                of: Int.self,
                capacity: spanCount
            ) { replaceOffsetsBuf in
                guard let replaceOffsets = replaceOffsetsBuf.baseAddress else {
                    return originalReading
                }
                var replaceCount = 0
                let lastSpanIdx = spanCount - 1

                for index in 0..<lastSpanIdx {
                    if index == 0 && prefixState == .none {
                        continue
                    }
                    let span = spansPtr[index]
                    let sStart = Int(span.surfStart)
                    let sLen = Int(span.surfEnd) - sStart
                    if sLen != 3
                        || cleanSurfBase[sStart] != 0xE3
                        || cleanSurfBase[sStart + 1] != 0x81
                        || cleanSurfBase[sStart + 2] != 0xAF {
                        continue
                    }
                    let pStart = Int(span.pronStart)
                    let pLen = Int(span.pronEnd) - pStart
                    if pLen != 3
                        || remReadBase[pStart] != 0xE3
                        || remReadBase[pStart + 1] != 0x81
                        || remReadBase[pStart + 2] != 0xAF {
                        continue
                    }

                    let nextSpan = spansPtr[index + 1]
                    let nextSStart = Int(nextSpan.surfStart)
                    let nextSEnd = Int(nextSpan.surfEnd)
                    if nextSEnd <= nextSStart {
                        continue
                    }
                    var nextCursor = nextSStart
                    let firstNextCP = decodeUTF8Scalar(
                        cleanSurfBase,
                        count: nextSEnd,
                        at: &nextCursor
                    )
                    if UnicodeTable.properties(of: firstNextCP).hasHan() != true {
                        continue
                    }

                    let hasYonaSuffix = 6 <= sStart
                        && cleanSurfBase[sStart - 6] == 0xE3
                        && cleanSurfBase[sStart - 5] == 0x82
                        && cleanSurfBase[sStart - 4] == 0x88
                        && cleanSurfBase[sStart - 3] == 0xE3
                        && cleanSurfBase[sStart - 2] == 0x81
                        && cleanSurfBase[sStart - 1] == 0xAA
                    if hasYonaSuffix {
                        continue
                    }

                    replaceOffsets[replaceCount] = readOffset + pStart
                    replaceCount += 1
                }

                if replaceCount == 0 {
                    return originalReading
                }

                return withUnsafeTemporaryAllocation(
                    of: UInt8.self,
                    capacity: fullReadCount
                ) { outBuf in
                    guard let outPtr = outBuf.baseAddress else {
                        return originalReading
                    }
                    outPtr.update(from: fullReadBase, count: fullReadCount)
                    for idx in 0..<replaceCount {
                        let bytePos = replaceOffsets[idx]
                        outPtr[bytePos + 1] = 0x82
                        outPtr[bytePos + 2] = 0x8F
                    }
                    return String(
                        decoding: UnsafeBufferPointer(start: outPtr, count: fullReadCount),
                        as: UTF8.self
                    )
                }
            }
        }
    }

    // MARK: - Archaic, Romaji & Furigana Helpers

    @inline(__always)
    private static func mayContainArchaicWiWeUTF8(
        _ base: UnsafePointer<UInt8>,
        count: Int
    ) -> Bool {
        var idx = 0
        while (idx + 3) <= count {
            if base[idx] == 0xE3 {
                let b1 = base[idx + 1]
                let b2 = base[idx + 2]
                if b1 == 0x82 && (b2 == 0x90 || b2 == 0x91) {
                    return true
                }
                if b1 == 0x83 && (b2 == 0xB0 || b2 == 0xB1) {
                    return true
                }
            }
            idx += 1
        }
        return false
    }

    @inline(__always)
    private static func isKanaCodePointFast(_ cp: UInt32) -> Bool {
        if (0x3041 <= cp && cp <= 0x3096)
            || (0x30A1 <= cp && cp <= 0x30FA)
            || cp == 0x30FC {
            return true
        }
        if cp < 0x80 || (0x4E00 <= cp && cp <= 0x9FFF) {
            return false
        }
        return JapaneseUtil.isKanaCodePoint(cp)
    }

    @inline(__always)
    private static func classifyFuriganaSpanUTF8(
        surfBase: UnsafePointer<UInt8>,
        surfLen: Int,
        pronBase: UnsafePointer<UInt8>,
        pronLen: Int,
        hiraScratch: UnsafeMutablePointer<UInt8>
    ) -> TrivialSpanType {
        if surfLen == 0 {
            return .nonTrivial
        }
        var allChoonpu = true
        var allHiraOrChoon = true
        var hiraLen = 0
        var cursor = 0
        while cursor < surfLen {
            let cp = decodeUTF8Scalar(surfBase, count: surfLen, at: &cursor)
            if isKanaCodePointFast(cp) != true {
                return .nonTrivial
            }
            if cp != 0x30FC {
                allChoonpu = false
                if isHiraganaOrChoonpu(cp) != true {
                    allHiraOrChoon = false
                }
            }
            let convertible = (0x30A1 <= cp && cp <= 0x30F6) || cp == 0x30FD || cp == 0x30FE
            let hiraCP = if convertible { cp - 0x60 } else { cp }
            hiraLen = encodeUTF8Scalar(hiraCP, into: hiraScratch, at: hiraLen)
        }

        if kanaMatchesSpokenPronUTF8(
            hiraBase: UnsafePointer(hiraScratch),
            hiraLen: hiraLen,
            pronBase: pronBase,
            pronLen: pronLen
        ) != true {
            return .nonTrivial
        }
        if allChoonpu {
            return .trivialChoonpu
        }
        if allHiraOrChoon {
            return .trivialHiragana
        }
        return .trivialKatakana
    }

    @inline(__always)
    private static func kanaMatchesSpokenPronUTF8(
        hiraBase: UnsafePointer<UInt8>,
        hiraLen: Int,
        pronBase: UnsafePointer<UInt8>,
        pronLen: Int
    ) -> Bool {
        if hiraLen == 3 && pronLen == 3 && hiraBase[0] == 0xE3 && pronBase[0] == 0xE3 {
            let hCP = JapaneseMoras.decodeE3Scalar(hiraBase, at: 0)
            let pCP = JapaneseMoras.decodeE3Scalar(pronBase, at: 0)
            if pCP == 0x30FC {
                switch hCP {
                case 0x3042, 0x3044, 0x3046, 0x3048, 0x304A, 0x30FC:
                    return true
                default:
                    break
                }
            }
            if hCP == 0x306F && pCP == 0x308F {
                return true
            }
            if hCP == 0x3078 && pCP == 0x3048 {
                return true
            }
            if hCP == 0x3092 && pCP == 0x304A {
                return true
            }
            return hCP == pCP
        }
        if hiraLen != pronLen {
            return false
        }
        return utf8SlicesEqual(hiraBase, pronBase, count: hiraLen)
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
            let pCP = prefixScalars[pIdx].value
            let tCP = pronScalars[tIdx].value
            if pCP == tCP {
                pIdx += 1
                tIdx += 1
                continue
            }
            if pCP == 0x30FC {
                pIdx += 1
                continue
            }
            if tCP == 0x30FC {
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

    @inline(__always)
    private static func canMergeTrivialTypes(_ first: TrivialSpanType, _ second: TrivialSpanType) -> Bool {
        first == second || first == .trivialChoonpu || second == .trivialChoonpu
    }
}
