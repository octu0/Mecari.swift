// Ported from google/mecari (Apache License 2.0).

/// Classification of code points belonging to URL, IP, MAC, port, or path spans.
enum URLSpanType: UInt8, Equatable, Sendable {
    case none = 0
    case urlScheme = 1
    case urlUser = 2
    case urlDomain = 3
    case urlIP = 4
    case urlMAC = 5
    case urlPort = 6
    case urlPathQueryFragment = 7

    func featureName() -> String {
        switch self {
        case .none:
            return "NONE"
        case .urlScheme:
            return "URL_SCHEME"
        case .urlUser:
            return "URL_USER"
        case .urlDomain:
            return "URL_DOMAIN"
        case .urlIP:
            return "URL_IP"
        case .urlMAC:
            return "URL_MAC"
        case .urlPort:
            return "URL_PORT"
        case .urlPathQueryFragment:
            return "URL_PATH_QUERY_FRAGMENT"
        }
    }
}

/// Half-open code-point range tagged with a URL component type.
struct URLSpan: Equatable, Sendable {
    var type: URLSpanType
    var begin: Int
    var end: Int

    func debugString(in text: MecariText) -> String {
        "\(type.featureName())(\(text.string(from: begin, to: end)))"
    }
}

/// Deterministic matcher for URLs with or without scheme, IPv4/IPv6, MAC addresses, ports, and RFC 3986 tails.
enum URLMatcher {
    private static let urlAllowedASCII: [UInt8] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 1, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1,
        0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 0
    ]

    private static let confidentPackedTLDs: [UInt64] = {
        let lowerTLDs: [StaticString] = [
            "aero", "asia", "biz", "cat", "com", "coop", "edu", "foo", "google", "gov",
            "info", "int", "jobs", "mil", "mobi", "museum", "name", "net", "ninja", "org",
            "pro", "tel", "travel", "xxx", "xyz",
            "ac", "ad", "ae", "af", "ag", "ai", "al", "am", "an", "ao", "aq", "ar", "as",
            "at", "au", "aw", "ax", "az", "ba", "bb", "bd", "be", "bf", "bg", "bh", "bi",
            "bj", "bm", "bn", "bo", "br", "bs", "bt", "bv", "bw", "by", "bz", "ca", "cc",
            "cd", "cf", "cg", "ch", "ci", "ck", "cl", "cm", "cn", "co", "cr", "cs", "cu",
            "cv", "cx", "cy", "cz", "dd", "de", "dj", "dk", "dm", "do", "dz", "ec", "ee",
            "eg", "eh", "er", "es", "et", "eu", "fi", "fj", "fk", "fm", "fo", "fr", "ga",
            "gb", "gd", "ge", "gf", "gg", "gh", "gi", "gl", "gm", "gn", "gp", "gq", "gr",
            "gs", "gt", "gu", "gw", "gy", "hk", "hm", "hn", "hr", "ht", "hu", "id", "ie",
            "il", "im", "in", "io", "iq", "ir", "is", "it", "je", "jm", "jo", "jp", "ke",
            "kg", "kh", "ki", "km", "kn", "kp", "kr", "kw", "ky", "kz", "la", "lb", "lc",
            "li", "lk", "lr", "ls", "lt", "lu", "lv", "ly", "ma", "mc", "md", "me", "mg",
            "mh", "mk", "ml", "mm", "mn", "mo", "mp", "mq", "mr", "ms", "mt", "mu", "mv",
            "mw", "mx", "my", "mz", "na", "nc", "ne", "nf", "ng", "ni", "nl", "no", "np",
            "nr", "nu", "nz", "om", "pa", "pe", "pf", "pg", "ph", "pk", "pl", "pm", "pn",
            "pr", "ps", "pt", "pw", "py", "qa", "re", "ro", "rs", "ru", "rw", "sa", "sb",
            "sc", "sd", "se", "sg", "sh", "si", "sj", "sk", "sl", "sm", "sn", "so", "sr",
            "ss", "st", "su", "sv", "sy", "sz", "tc", "td", "tf", "tg", "th", "tj", "tk",
            "tl", "tm", "tn", "to", "tp", "tr", "tt", "tv", "tw", "tz", "ua", "ug", "uk",
            "us", "uy", "uz", "va", "vc", "ve", "vg", "vi", "vn", "vu", "wf", "ws", "ye",
            "yt", "yu", "za", "zm", "zw"
        ]
        var packed: [UInt64] = []
        packed.reserveCapacity(lowerTLDs.count)
        for tld in lowerTLDs {
            var value: UInt64 = 0
            tld.withUTF8Buffer { buffer in
                for byte in buffer {
                    value = (value << 8) | UInt64(byte)
                }
            }
            packed.append(value)
        }
        packed.sort()
        return packed
    }()

    private struct MatchOutcome {
        var matched: Bool
        var pos: Int
    }

    private struct CaptureResult {
        var matches: [URLSpan]
        var nextPos: Int
    }

    @inline(__always)
    private static func isASCIIAlpha(_ cp: UInt32) -> Bool {
        (0x41 <= cp && cp <= 0x5A) || (0x61 <= cp && cp <= 0x7A)
    }

    @inline(__always)
    private static func isASCIIDigit(_ cp: UInt32) -> Bool {
        0x30 <= cp && cp <= 0x39
    }

    @inline(__always)
    private static func isASCIIAlnum(_ cp: UInt32) -> Bool {
        isASCIIAlpha(cp) || isASCIIDigit(cp)
    }

    @inline(__always)
    private static func isASCIIHexDigit(_ cp: UInt32) -> Bool {
        isASCIIDigit(cp) || (0x41 <= cp && cp <= 0x46) || (0x61 <= cp && cp <= 0x66)
    }

    @inline(__always)
    private static func isURLChar(_ cp: UInt32) -> Bool {
        if 0x7F < cp {
            return false
        }
        return urlAllowedASCII[Int(cp)] != 0
    }

    @inline(__always)
    private static func containsPackedConfidentTLD(_ target: UInt64) -> Bool {
        let table = confidentPackedTLDs
        var low = 0
        var high = table.count
        while low < high {
            let mid = (low + high) >> 1
            let midValue = table[mid]
            if midValue < target {
                low = mid + 1
            } else {
                if target < midValue {
                    high = mid
                } else {
                    return true
                }
            }
        }
        return false
    }

    /// Every valid URL, IPv4, IPv6, or MAC span contains at least one `.`, `:`, or `-` delimiter byte.
    @inline(__always)
    static func hasPotentialURLTrigger(_ utf8: [UInt8]) -> Bool {
        let count = utf8.count
        if count == 0 {
            return false
        }
        return utf8.withUnsafeBytes { rawBuffer in
            guard let rawBase = rawBuffer.baseAddress else {
                return false
            }
            let dotVec = SIMD16<UInt8>(repeating: 0x2E)
            let colonVec = SIMD16<UInt8>(repeating: 0x3A)
            let dashVec = SIMD16<UInt8>(repeating: 0x2D)
            let simdLimit = count - (count & 15)
            var offset = 0
            while offset < simdLimit {
                let chunk = rawBase.loadUnaligned(
                    fromByteOffset: offset,
                    as: SIMD16<UInt8>.self
                )
                let hits = (chunk .== dotVec) .| (chunk .== colonVec) .| (chunk .== dashVec)
                if any(hits) {
                    return true
                }
                offset += 16
            }
            while offset < count {
                let byte = rawBuffer[offset]
                if byte == 0x2E || byte == 0x3A || byte == 0x2D {
                    return true
                }
                offset += 1
            }
            return false
        }
    }

    @inline(__always)
    static func isConfidentTLDScalars(_ scalars: [UInt32], from begin: Int, to end: Int) -> Bool {
        let length = end - begin
        if length < 2 || 8 < length {
            return false
        }
        let first = scalars[begin]
        var packed: UInt64 = 0
        if 0x61 <= first && first <= 0x7A {
            packed = UInt64(first)
            for index in (begin + 1)..<end {
                let cp = scalars[index]
                if cp < 0x61 || 0x7A < cp {
                    return false
                }
                packed = (packed << 8) | UInt64(cp)
            }
        } else {
            if first < 0x41 || 0x5A < first {
                return false
            }
            packed = UInt64(first + 0x20)
            for index in (begin + 1)..<end {
                let cp = scalars[index]
                if cp < 0x41 || 0x5A < cp {
                    return false
                }
                packed = (packed << 8) | UInt64(cp + 0x20)
            }
        }
        return containsPackedConfidentTLD(packed)
    }

    static func isConfidentTLD(_ tld: String) -> Bool {
        var copy = tld
        return copy.withUTF8 { utf8 in
            let count = utf8.count
            if count < 2 || 8 < count {
                return false
            }
            let first = utf8[0]
            var packed: UInt64 = 0
            if 0x61 <= first && first <= 0x7A {
                packed = UInt64(first)
                for index in 1..<count {
                    let byte = utf8[index]
                    if byte < 0x61 || 0x7A < byte {
                        return false
                    }
                    packed = (packed << 8) | UInt64(byte)
                }
            } else {
                if first < 0x41 || 0x5A < first {
                    return false
                }
                packed = UInt64(first + 0x20)
                for index in 1..<count {
                    let byte = utf8[index]
                    if byte < 0x41 || 0x5A < byte {
                        return false
                    }
                    packed = (packed << 8) | UInt64(byte + 0x20)
                }
            }
            return containsPackedConfidentTLD(packed)
        }
    }

    /// Scans `scalars` left-to-right and returns all matched URL component spans.
    static func findURLs(
        scalars: [UInt32],
        properties: [CodePointProperties]
    ) -> [URLSpan] {
        var result: [URLSpan] = []
        let length = scalars.count
        var pos = 0
        while pos < length {
            let cp = scalars[pos]
            if isASCIIAlnum(cp) != true && cp != 0x3A {
                pos += 1
                continue
            }
            let match = matchURL(
                scalars: scalars,
                properties: properties,
                begin: pos
            )
            if match.matches.isEmpty != true {
                result.append(contentsOf: match.matches)
            }
            if pos < match.nextPos {
                pos = match.nextPos
            } else {
                repeat {
                    pos += 1
                } while pos < length && isASCIIAlnum(scalars[pos])
            }
        }
        return result
    }

    /// Expands matched URL spans into a per-code-point lookup table, or returns an empty array when no URLs exist.
    static func buildCodePointURLTypes(
        scalars: [UInt32],
        properties: [CodePointProperties]
    ) -> [URLSpanType] {
        let spans = findURLs(
            scalars: scalars,
            properties: properties
        )
        if spans.isEmpty {
            return []
        }
        var types = [URLSpanType](repeating: .none, count: scalars.count)
        for span in spans {
            for index in span.begin..<span.end {
                types[index] = span.type
            }
        }
        return types
    }

    private static func matchScheme(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        var cursor = begin
        while cursor < length && isASCIIAlpha(scalars[cursor]) {
            cursor += 1
        }
        let alphaCount = cursor - begin
        if alphaCount == 0 || 12 < alphaCount || length < (cursor + 3) {
            return MatchOutcome(matched: false, pos: 0)
        }
        if scalars[cursor + 0] != 0x3A || scalars[cursor + 1] != 0x2F || scalars[cursor + 2] != 0x2F {
            return MatchOutcome(matched: false, pos: 0)
        }
        return MatchOutcome(matched: true, pos: cursor + 3)
    }

    private static func matchUser(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        var atPos = -1
        for index in begin..<length {
            if scalars[index] == 0x40 {
                atPos = index
                break
            }
        }
        if atPos <= begin {
            return MatchOutcome(matched: false, pos: 0)
        }
        if isASCIIAlnum(scalars[begin]) != true {
            return MatchOutcome(matched: false, pos: 0)
        }
        let userLen = atPos - begin
        if 2 < userLen {
            for index in (begin + 1)..<(atPos - 1) {
                let cp = scalars[index]
                let allowed = isASCIIAlnum(cp)
                    || cp == 0x5F
                    || cp == 0x2D
                    || cp == 0x2E
                    || cp == 0x2B
                    || cp == 0x7E
                if allowed != true {
                    return MatchOutcome(matched: false, pos: 0)
                }
            }
        }
        if 1 < userLen {
            let tail = scalars[atPos - 1]
            if isASCIIAlnum(tail) != true && tail != 0x5F && tail != 0x2D {
                return MatchOutcome(matched: false, pos: 0)
            }
        }
        return MatchOutcome(matched: true, pos: atPos + 1)
    }

    private static func matchDomain(
        scalars: [UInt32],
        properties: [CodePointProperties],
        begin: Int
    ) -> MatchOutcome {
        let length = scalars.count
        var cursor = begin
        var lastMatch = MatchOutcome(matched: false, pos: 0)
        while cursor < length {
            var partEnd = cursor
            while partEnd < length {
                let cp = scalars[partEnd]
                if properties[partEnd].isCaseSensitive() || cp == 0x5F || cp == 0x2D {
                    partEnd += 1
                } else {
                    break
                }
            }
            if partEnd == cursor {
                break
            }
            lastMatch = MatchOutcome(matched: true, pos: partEnd)
            if partEnd == length || scalars[partEnd] != 0x2E {
                break
            }
            cursor = partEnd + 1
        }
        return lastMatch
    }

    private static func matchIPv4Segment(scalars: [UInt32], from pos: Int) -> MatchOutcome {
        let length = scalars.count
        if length <= pos || isASCIIDigit(scalars[pos]) != true {
            return MatchOutcome(matched: false, pos: pos)
        }
        if scalars[pos] == 0x31 && (pos + 1) < length && isASCIIDigit(scalars[pos + 1]) {
            if (pos + 2) < length && isASCIIDigit(scalars[pos + 2]) {
                return MatchOutcome(matched: true, pos: pos + 3)
            }
            return MatchOutcome(matched: true, pos: pos + 2)
        }
        if scalars[pos] == 0x32 && (pos + 2) < length {
            let second = scalars[pos + 1]
            let third = scalars[pos + 2]
            if 0x30 <= second && second <= 0x34 && isASCIIDigit(third) {
                return MatchOutcome(matched: true, pos: pos + 3)
            }
            if second == 0x35 && 0x30 <= third && third <= 0x34 {
                return MatchOutcome(matched: true, pos: pos + 3)
            }
        }
        if (pos + 1) < length && isASCIIDigit(scalars[pos + 1]) {
            return MatchOutcome(matched: true, pos: pos + 2)
        }
        return MatchOutcome(matched: true, pos: pos + 1)
    }

    private static func matchIPv4(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        var cursor = begin
        for _ in 0..<3 {
            let seg = matchIPv4Segment(scalars: scalars, from: cursor)
            if seg.matched != true {
                return MatchOutcome(matched: false, pos: seg.pos)
            }
            if length <= seg.pos || scalars[seg.pos] != 0x2E {
                return MatchOutcome(matched: false, pos: seg.pos)
            }
            cursor = seg.pos + 1
        }
        let fourth = matchIPv4Segment(scalars: scalars, from: cursor)
        if fourth.matched != true {
            return MatchOutcome(matched: false, pos: fourth.pos)
        }
        let endPos = fourth.pos
        if endPos < length {
            if isASCIIDigit(scalars[endPos]) {
                return MatchOutcome(matched: false, pos: endPos)
            }
            if scalars[endPos] == 0x2E && (endPos + 1) < length && isASCIIDigit(scalars[endPos + 1]) {
                return MatchOutcome(matched: false, pos: endPos + 1)
            }
        }
        return MatchOutcome(matched: true, pos: endPos)
    }

    private static func matchIPv6Segment(scalars: [UInt32], from pos: Int) -> MatchOutcome {
        let length = scalars.count
        var cursor = pos
        let limit = min(length, pos + 4)
        while cursor < limit && isASCIIHexDigit(scalars[cursor]) {
            cursor += 1
        }
        if cursor == pos {
            return MatchOutcome(matched: false, pos: pos)
        }
        return MatchOutcome(matched: true, pos: cursor)
    }

    private static func hasValidIPv6RightContext(scalars: [UInt32], at pos: Int) -> Bool {
        let length = scalars.count
        if (pos + 1) < length && scalars[pos] == 0x3A {
            let next = scalars[pos + 1]
            if isASCIIHexDigit(next) || next == 0x3A {
                return false
            }
        }
        return true
    }

    private static func matchIPv6SegmentChain(
        scalars: [UInt32],
        from pos: Int,
        maxLeadingColonSegments: Int
    ) -> MatchOutcome {
        let first = matchIPv6Segment(scalars: scalars, from: pos)
        if first.matched != true {
            return first
        }
        let length = scalars.count
        var cursor = first.pos
        var extraCount = 0
        while extraCount < maxLeadingColonSegments && cursor < length && scalars[cursor] == 0x3A {
            let nextSeg = matchIPv6Segment(scalars: scalars, from: cursor + 1)
            if nextSeg.matched != true {
                break
            }
            cursor = nextSeg.pos
            extraCount += 1
        }
        return MatchOutcome(matched: true, pos: cursor)
    }

    private static func matchIPv6Full(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        var cursor = begin
        for _ in 0..<7 {
            let seg = matchIPv6Segment(scalars: scalars, from: cursor)
            if seg.matched != true {
                return MatchOutcome(matched: false, pos: seg.pos)
            }
            if length <= seg.pos || scalars[seg.pos] != 0x3A {
                return MatchOutcome(matched: false, pos: seg.pos)
            }
            cursor = seg.pos + 1
        }
        let eighth = matchIPv6Segment(scalars: scalars, from: cursor)
        if eighth.matched != true {
            return MatchOutcome(matched: false, pos: eighth.pos)
        }
        if hasValidIPv6RightContext(scalars: scalars, at: eighth.pos) != true {
            return MatchOutcome(matched: false, pos: eighth.pos)
        }
        return MatchOutcome(matched: true, pos: eighth.pos)
    }

    private static func matchIPAddr(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let v4 = matchIPv4(scalars: scalars, begin: begin)
        if v4.matched {
            return v4
        }
        let v6Full = matchIPv6Full(scalars: scalars, begin: begin)
        if v6Full.matched {
            return v6Full
        }
        var maxNext = max(v4.pos, v6Full.pos)
        let length = scalars.count

        // Shorthand IPv6 starting with `::`.
        if (begin + 2) <= length && scalars[begin + 0] == 0x3A && scalars[begin + 1] == 0x3A {
            let afterDoubleColon = begin + 2
            let chain = matchIPv6SegmentChain(
                scalars: scalars,
                from: afterDoubleColon,
                maxLeadingColonSegments: 7
            )
            let candidateEnd = if chain.matched { chain.pos } else { afterDoubleColon }
            if hasValidIPv6RightContext(scalars: scalars, at: candidateEnd) {
                return MatchOutcome(matched: true, pos: candidateEnd)
            }
        }

        // Non-leading `::` requires 2..7 segments before `::`.
        var cursor = begin
        var leftSegments = 0
        var foundDoubleColon = false
        while leftSegments < 7 {
            let seg = matchIPv6Segment(scalars: scalars, from: cursor)
            if seg.matched != true {
                maxNext = max(maxNext, seg.pos)
                break
            }
            if (seg.pos + 2) <= length
                && scalars[seg.pos + 0] == 0x3A
                && scalars[seg.pos + 1] == 0x3A {
                if 1 <= leftSegments {
                    cursor = seg.pos + 2
                    foundDoubleColon = true
                } else {
                    maxNext = max(maxNext, seg.pos + 1)
                }
                break
            }
            if seg.pos < length && scalars[seg.pos] == 0x3A && leftSegments < 6 {
                cursor = seg.pos + 1
                leftSegments += 1
                continue
            }
            maxNext = max(maxNext, seg.pos)
            break
        }

        if foundDoubleColon != true {
            return MatchOutcome(matched: false, pos: maxNext)
        }

        var numColons = 0
        for index in begin..<cursor where scalars[index] == 0x3A {
            numColons += 1
        }
        let maxExtra = if numColons < 7 { 7 - numColons } else { 0 }
        let rightChain = matchIPv6SegmentChain(
            scalars: scalars,
            from: cursor,
            maxLeadingColonSegments: maxExtra
        )
        let rightEnd = if rightChain.matched { rightChain.pos } else { cursor }
        if hasValidIPv6RightContext(scalars: scalars, at: rightEnd) {
            return MatchOutcome(matched: true, pos: rightEnd)
        }
        return MatchOutcome(matched: false, pos: max(maxNext, rightEnd))
    }

    private static func matchMACAddr(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        var cursor = begin
        for _ in 0..<5 {
            if length <= (cursor + 2)
                || isASCIIHexDigit(scalars[cursor + 0]) != true
                || isASCIIHexDigit(scalars[cursor + 1]) != true {
                return MatchOutcome(matched: false, pos: cursor)
            }
            let sep = scalars[cursor + 2]
            if sep != 0x2D && sep != 0x3A {
                return MatchOutcome(matched: false, pos: cursor + 2)
            }
            cursor += 3
        }
        if length <= (cursor + 1)
            || isASCIIHexDigit(scalars[cursor + 0]) != true
            || isASCIIHexDigit(scalars[cursor + 1]) != true {
            return MatchOutcome(matched: false, pos: cursor)
        }
        return MatchOutcome(matched: true, pos: cursor + 2)
    }

    private static func matchPort(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        if length <= (begin + 1) || scalars[begin] != 0x3A || isASCIIDigit(scalars[begin + 1]) != true {
            return MatchOutcome(matched: false, pos: 0)
        }
        var cursor = begin + 2
        let limit = min(length, begin + 6)
        while cursor < limit && isASCIIDigit(scalars[cursor]) {
            cursor += 1
        }
        if cursor < length && isASCIIDigit(scalars[cursor]) {
            return MatchOutcome(matched: false, pos: 0)
        }
        return MatchOutcome(matched: true, pos: cursor)
    }

    private static func matchPathQueryFragment(scalars: [UInt32], begin: Int) -> MatchOutcome {
        let length = scalars.count
        if length <= begin {
            return MatchOutcome(matched: false, pos: 0)
        }
        let head = scalars[begin]
        if head != 0x2F && head != 0x3F && head != 0x23 {
            return MatchOutcome(matched: false, pos: 0)
        }
        var cursor = begin + 1
        while cursor < length {
            let cp = scalars[cursor]
            if isURLChar(cp) != true {
                break
            }
            if cp == 0x2E && ((cursor + 1) == length || isURLChar(scalars[cursor + 1]) != true) {
                break
            }
            cursor += 1
        }
        return MatchOutcome(matched: true, pos: cursor)
    }

    private static func tryCapture(
        _ outcome: MatchOutcome,
        type: URLSpanType,
        cursor: inout Int,
        result: inout CaptureResult
    ) -> Bool {
        if outcome.matched != true {
            return false
        }
        result.matches.append(URLSpan(type: type, begin: cursor, end: outcome.pos))
        result.nextPos = outcome.pos
        cursor = outcome.pos
        return true
    }

    private static func requireCapture(
        _ outcome: MatchOutcome,
        type: URLSpanType,
        cursor: inout Int,
        result: inout CaptureResult
    ) -> Bool {
        if outcome.matched != true {
            result.nextPos = outcome.pos
            return false
        }
        result.matches.append(URLSpan(type: type, begin: cursor, end: outcome.pos))
        result.nextPos = outcome.pos
        cursor = outcome.pos
        return true
    }

    private static func matchURLWithScheme(
        scalars: [UInt32],
        properties: [CodePointProperties],
        begin: Int
    ) -> CaptureResult {
        var cursor = begin
        var result = CaptureResult(matches: [], nextPos: 0)
        if requireCapture(
            matchScheme(scalars: scalars, begin: cursor),
            type: .urlScheme,
            cursor: &cursor,
            result: &result
        ) != true {
            return result
        }
        let userOutcome = matchUser(scalars: scalars, begin: cursor)
        if userOutcome.matched {
            result.matches.append(URLSpan(type: .urlUser, begin: cursor, end: userOutcome.pos))
            result.nextPos = userOutcome.pos
            cursor = userOutcome.pos
        }

        var maxNext = cursor
        var hostMatched = false
        let domainOutcome = matchDomain(scalars: scalars, properties: properties, begin: cursor)
        if requireCapture(domainOutcome, type: .urlDomain, cursor: &cursor, result: &result) {
            hostMatched = true
        } else {
            maxNext = max(maxNext, result.nextPos)
            let ipOutcome = matchIPAddr(scalars: scalars, begin: cursor)
            if requireCapture(ipOutcome, type: .urlIP, cursor: &cursor, result: &result) {
                hostMatched = true
            } else {
                maxNext = max(maxNext, result.nextPos)
                let macOutcome = matchMACAddr(scalars: scalars, begin: cursor)
                if requireCapture(macOutcome, type: .urlMAC, cursor: &cursor, result: &result) {
                    hostMatched = true
                } else {
                    maxNext = max(maxNext, result.nextPos)
                    result.nextPos = maxNext
                }
            }
        }
        if hostMatched != true {
            return result
        }

        let portOutcome = matchPort(scalars: scalars, begin: cursor)
        if portOutcome.matched {
            result.matches.append(URLSpan(type: .urlPort, begin: cursor, end: portOutcome.pos))
            result.nextPos = portOutcome.pos
            cursor = portOutcome.pos
        }
        let pathOutcome = matchPathQueryFragment(scalars: scalars, begin: cursor)
        if pathOutcome.matched {
            result.matches.append(URLSpan(type: .urlPathQueryFragment, begin: cursor, end: pathOutcome.pos))
            result.nextPos = pathOutcome.pos
            cursor = pathOutcome.pos
        }
        return result
    }

    private static func matchURLWithoutScheme(
        scalars: [UInt32],
        properties: [CodePointProperties],
        begin: Int
    ) -> CaptureResult {
        var cursor = begin
        var result = CaptureResult(matches: [], nextPos: 0)
        let userOutcome = matchUser(scalars: scalars, begin: cursor)
        if userOutcome.matched {
            result.matches.append(URLSpan(type: .urlUser, begin: cursor, end: userOutcome.pos))
            result.nextPos = userOutcome.pos
            cursor = userOutcome.pos
        }

        let domainOutcome = matchDomain(scalars: scalars, properties: properties, begin: cursor)
        if requireCapture(domainOutcome, type: .urlDomain, cursor: &cursor, result: &result) {
            let domainSpan = result.matches[result.matches.count - 1]
            var lastDot = -1
            for index in domainSpan.begin..<domainSpan.end where scalars[index] == 0x2E {
                lastDot = index
            }
            if lastDot < 0 {
                return CaptureResult(matches: [], nextPos: 0)
            }
            if isConfidentTLDScalars(scalars, from: lastDot + 1, to: domainSpan.end) != true {
                result.matches.removeAll()
                return result
            }
        } else {
            var maxNext = cursor
            let ipOutcome = matchIPAddr(scalars: scalars, begin: cursor)
            if requireCapture(ipOutcome, type: .urlIP, cursor: &cursor, result: &result) != true {
                maxNext = max(maxNext, result.nextPos)
                let macOutcome = matchMACAddr(scalars: scalars, begin: cursor)
                if requireCapture(macOutcome, type: .urlMAC, cursor: &cursor, result: &result) != true {
                    maxNext = max(maxNext, result.nextPos)
                    result.nextPos = maxNext
                    return result
                }
            }
        }

        let portOutcome = matchPort(scalars: scalars, begin: cursor)
        if portOutcome.matched {
            result.matches.append(URLSpan(type: .urlPort, begin: cursor, end: portOutcome.pos))
            result.nextPos = portOutcome.pos
            cursor = portOutcome.pos
        }
        let pathOutcome = matchPathQueryFragment(scalars: scalars, begin: cursor)
        if pathOutcome.matched {
            result.matches.append(URLSpan(type: .urlPathQueryFragment, begin: cursor, end: pathOutcome.pos))
            result.nextPos = pathOutcome.pos
            cursor = pathOutcome.pos
        }
        return result
    }

    private static func matchURL(
        scalars: [UInt32],
        properties: [CodePointProperties],
        begin: Int
    ) -> CaptureResult {
        var result = matchURLWithScheme(
            scalars: scalars,
            properties: properties,
            begin: begin
        )
        let firstNextPos = result.nextPos
        if result.matches.isEmpty {
            result = matchURLWithoutScheme(
                scalars: scalars,
                properties: properties,
                begin: begin
            )
            if result.matches.isEmpty {
                result.nextPos = max(firstNextPos, result.nextPos)
            }
        }
        if result.matches.isEmpty != true {
            result.nextPos = min(result.matches[result.matches.count - 1].end, result.nextPos)
        }
        return result
    }
}
