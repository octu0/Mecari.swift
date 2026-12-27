// Ported from google/mecari (Apache License 2.0).

/// Policy for characters outside Hiragana, Katakana, and prolonged-sound-mark ranges when splitting moras.
public enum NonMoraHandling: Sendable {
    case omitNonMora
    case individualCodePoints
    case contiguousSpans
}

/// Half-open UTF-8 byte offset range representing a single segmented mora.
struct MoraUTF8Range: Equatable, Sendable {
    let start: Int
    let end: Int
}

/// Japanese mora segmentation and mora counting.
public enum JapaneseMoras {
    @inline(__always)
    public static func isKana(_ codePoint: UInt32) -> Bool {
        (0x3041 <= codePoint && codePoint <= 0x3096)
            || (0x30A1 <= codePoint && codePoint <= 0x30FA)
            || codePoint == 0x30FC
    }

    @inline(__always)
    public static func isYoon(_ codePoint: UInt32) -> Bool {
        switch codePoint {
        case 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x308E, 0x3083, 0x3085, 0x3087,
             0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30EE, 0x30E3, 0x30E5, 0x30E7:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    public static func isNoYoonAfter(_ codePoint: UInt32) -> Bool {
        isYoon(codePoint)
            || codePoint == 0x30FC
            || codePoint == 0x30C3
            || codePoint == 0x30F3
            || codePoint == 0x3063
            || codePoint == 0x3093
    }

    @inline(__always)
    static func utf8LeadLength(_ leadByte: UInt8) -> Int {
        if leadByte < 0xC0 {
            return 1
        }
        if leadByte < 0xE0 {
            return 2
        }
        if leadByte < 0xF0 {
            return 3
        }
        return 4
    }

    /// Decodes a 3-byte UTF-8 scalar whose leading byte is `0xE3` (`U+3000..U+3FFF`).
    @inline(__always)
    static func decodeE3Scalar(_ base: UnsafePointer<UInt8>, at offset: Int) -> UInt32 {
        let high = UInt32(base[offset + 1] & 0x3F) << 6
        let low = UInt32(base[offset + 2] & 0x3F)
        return UInt32(0x3000) | high | low
    }

    /// Returns whether the UTF-8 mora slice `base[start..<end]` can bear a pitch accent drop (`っ`, `ん`, and `ー` cannot).
    @inline(__always)
    static func isPossibleDownPitchMoraUTF8(
        _ base: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        if (end - start) != 3 {
            return true
        }
        if base[start + 0] != 0xE3 {
            return true
        }
        let b1 = base[start + 1]
        let b2 = base[start + 2]
        if b1 == 0x81 && b2 == 0xA3 {
            return false
        }
        if b1 == 0x82 && b2 == 0x93 {
            return false
        }
        if b1 == 0x83 && b2 == 0xBC {
            return false
        }
        return true
    }

    /// Counts moras directly over UTF-8 bytes without materializing scalar arrays.
    @inline(__always)
    static func countMorasPointer(_ base: UnsafePointer<UInt8>, count: Int) -> Int {
        var moraCount = 0
        var index = 0
        while index < count {
            let b0 = base[index]
            if b0 == 0xE3 && (index + 3) <= count {
                let codePoint = decodeE3Scalar(base, at: index)
                if isKana(codePoint) {
                    moraCount += 1
                    if isNoYoonAfter(codePoint) != true
                        && (index + 6) <= count
                        && base[index + 3] == 0xE3
                        && isYoon(decodeE3Scalar(base, at: index + 3)) {
                        index += 6
                    } else {
                        index += 3
                    }
                    continue
                }
                index += 3
                continue
            }
            let step = utf8LeadLength(b0)
            let nextIndex = index + step
            index = if nextIndex < count { nextIndex } else { count }
        }
        return moraCount
    }

    /// Writes half-open UTF-8 byte ranges of moras (up to `capacity`) into `output` and returns the mora count.
    @inline(__always)
    static func splitOmitNonMoraUTF8Pointer(
        _ base: UnsafePointer<UInt8>,
        count: Int,
        into output: UnsafeMutablePointer<MoraUTF8Range>,
        capacity: Int
    ) -> Int {
        var written = 0
        var index = 0
        while index < count && written < capacity {
            let b0 = base[index]
            if b0 == 0xE3 && (index + 3) <= count {
                let codePoint = decodeE3Scalar(base, at: index)
                if isKana(codePoint) {
                    let endOffset: Int = if isNoYoonAfter(codePoint) != true
                        && (index + 6) <= count
                        && base[index + 3] == 0xE3
                        && isYoon(decodeE3Scalar(base, at: index + 3)) {
                        index + 6
                    } else {
                        index + 3
                    }
                    output[written] = MoraUTF8Range(
                        start: index,
                        end: endOffset
                    )
                    written += 1
                    index = endOffset
                    continue
                }
                index += 3
                continue
            }
            let step = utf8LeadLength(b0)
            let nextIndex = index + step
            index = if nextIndex < count { nextIndex } else { count }
        }
        return written
    }

    /// Appends half-open UTF-8 byte ranges of moras into a caller-reused array while omitting non-kana characters.
    @inline(__always)
    static func splitOmitNonMoraUTF8Offsets(
        _ utf8: UnsafeBufferPointer<UInt8>,
        into ranges: inout [(start: Int, end: Int)]
    ) {
        ranges.removeAll(keepingCapacity: true)
        let count = utf8.count
        guard 0 < count, let base = utf8.baseAddress else {
            return
        }
        var index = 0
        while index < count {
            let b0 = base[index]
            if b0 == 0xE3 && (index + 3) <= count {
                let codePoint = decodeE3Scalar(base, at: index)
                if isKana(codePoint) {
                    let endOffset: Int = if isNoYoonAfter(codePoint) != true
                        && (index + 6) <= count
                        && base[index + 3] == 0xE3
                        && isYoon(decodeE3Scalar(base, at: index + 3)) {
                        index + 6
                    } else {
                        index + 3
                    }
                    ranges.append((start: index, end: endOffset))
                    index = endOffset
                    continue
                }
                index += 3
                continue
            }
            let step = utf8LeadLength(b0)
            let nextIndex = index + step
            index = if nextIndex < count { nextIndex } else { count }
        }
    }

    /// Splits `text` into moras, merging a full-size kana followed immediately by a small yoon kana into one mora.
    public static func split(_ text: String, nonMora: NonMoraHandling) -> [String] {
        if text.isEmpty {
            return []
        }
        var copy = text
        return copy.withUTF8 { utf8 in
            let count = utf8.count
            guard 0 < count, let base = utf8.baseAddress else {
                return []
            }
            var result: [String] = []
            result.reserveCapacity((count + 2) / 3)
            var index = 0
            while index < count {
                let b0 = base[index]
                if b0 == 0xE3 && (index + 3) <= count {
                    let codePoint = decodeE3Scalar(base, at: index)
                    if isKana(codePoint) {
                        let endOffset: Int = if isNoYoonAfter(codePoint) != true
                            && (index + 6) <= count
                            && base[index + 3] == 0xE3
                            && isYoon(decodeE3Scalar(base, at: index + 3)) {
                            index + 6
                        } else {
                            index + 3
                        }
                        let slice = UnsafeBufferPointer(
                            start: base + index,
                            count: endOffset - index
                        )
                        result.append(
                            String(
                                decoding: slice,
                                as: UTF8.self
                            )
                        )
                        index = endOffset
                        continue
                    }
                }

                let rawStep = utf8LeadLength(b0)
                let firstEnd = if (index + rawStep) < count { index + rawStep } else { count }
                switch nonMora {
                case .omitNonMora:
                    index = firstEnd
                case .individualCodePoints:
                    let slice = UnsafeBufferPointer(
                        start: base + index,
                        count: firstEnd - index
                    )
                    result.append(
                        String(
                            decoding: slice,
                            as: UTF8.self
                        )
                    )
                    index = firstEnd
                case .contiguousSpans:
                    var end = firstEnd
                    while end < count {
                        let eb0 = base[end]
                        if eb0 == 0xE3
                            && (end + 3) <= count
                            && isKana(decodeE3Scalar(base, at: end)) {
                            break
                        }
                        let step = utf8LeadLength(eb0)
                        end = if (end + step) < count { end + step } else { count }
                    }
                    let slice = UnsafeBufferPointer(
                        start: base + index,
                        count: end - index
                    )
                    result.append(
                        String(
                            decoding: slice,
                            as: UTF8.self
                        )
                    )
                    index = end
                }
            }
            return result
        }
    }

    /// Counts moras in `text` while omitting non-kana code points.
    public static func countMoras(_ text: String) -> Int {
        if text.isEmpty {
            return 0
        }
        var copy = text
        return copy.withUTF8 { utf8 in
            let count = utf8.count
            guard 0 < count, let base = utf8.baseAddress else {
                return 0
            }
            return countMorasPointer(base, count: count)
        }
    }
}
