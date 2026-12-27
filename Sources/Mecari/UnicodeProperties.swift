// Ported from google/mecari (Apache License 2.0).

/// ICU `UCharCategory` general category values used for boundary and character-class rules.
enum UnicodeGeneralCategory: Int, Sendable {
    case unassigned = 0
    case uppercaseLetter = 1
    case lowercaseLetter = 2
    case titlecaseLetter = 3
    case modifierLetter = 4
    case otherLetter = 5
    case nonSpacingMark = 6
    case enclosingMark = 7
    case combiningSpacingMark = 8
    case decimalDigitNumber = 9
    case letterNumber = 10
    case otherNumber = 11
    case spaceSeparator = 12
    case lineSeparator = 13
    case paragraphSeparator = 14
    case control = 15
    case format = 16
    case privateUse = 17
    case surrogate = 18
    case dashPunctuation = 19
    case startPunctuation = 20
    case endPunctuation = 21
    case connectorPunctuation = 22
    case otherPunctuation = 23
    case mathSymbol = 24
    case currencySymbol = 25
    case modifierSymbol = 26
    case otherSymbol = 27
    case initialPunctuation = 28
    case finalPunctuation = 29

    @inline(__always)
    func isLetter() -> Bool {
        1 <= rawValue && rawValue <= 5
    }

    @inline(__always)
    func isNumber() -> Bool {
        9 <= rawValue && rawValue <= 11
    }

    @inline(__always)
    func isMark() -> Bool {
        6 <= rawValue && rawValue <= 8
    }

    @inline(__always)
    func isPunctuation() -> Bool {
        (19 <= rawValue && rawValue <= 23) || rawValue == 28 || rawValue == 29
    }
}

/// ICU `UBlockCode` block identifiers referenced by Mecari normalization and OOV rules.
enum UnicodeBlockCode {
    static let combiningMarksForSymbols = 43
    static let letterlikeSymbols = 44
    static let enclosedAlphanumerics = 51
    static let hiragana = 62
    static let katakana = 63
    static let enclosedCJKLettersAndMonths = 68
    static let cjkCompatibility = 69
    static let alphabeticPresentationForms = 80
    static let halfwidthAndFullwidthForms = 87
    static let mathematicalAlphanumericSymbols = 93
    static let enclosedAlphanumericSupplement = 195
    static let enclosedIdeographicSupplement = 196
}

/// Packed ICU 78 character properties for a single Unicode scalar value.
struct CodePointProperties: Equatable, Sendable {
    static let zinhScriptID: UInt8 = 172
    static let zyyyScriptID: UInt8 = 173
    private static let thaiScriptID: UInt8 = 154
    private static let nativeJapaneseScriptMask0: UInt64 =
        (UInt64(1) << 50) | (UInt64(1) << 54) | (UInt64(1) << 62)
    private static let nonSpaceSegmentedScriptMask1: UInt64 =
        (UInt64(1) << (65 - 64)) | (UInt64(1) << (72 - 64)) | (UInt64(1) << (96 - 64))

    let packed: UInt64

    @inline(__always)
    func scriptID() -> UInt8 {
        UInt8(packed & 0xFF)
    }

    @inline(__always)
    func scriptName() -> String {
        UnicodeData.scriptNames[Int(packed & 0xFF)]
    }

    @inline(__always)
    func isCommonOrInheritedScript() -> Bool {
        let id = scriptID()
        return id == Self.zinhScriptID || id == Self.zyyyScriptID
    }

    @inline(__always)
    func isNativeJapaneseScript() -> Bool {
        let id = scriptID()
        if id < 64 {
            return ((Self.nativeJapaneseScriptMask0 >> UInt64(id)) & 1) == 1
        }
        return false
    }

    @inline(__always)
    func isNonSpaceSegmentedScript() -> Bool {
        let id = scriptID()
        if id < 64 {
            return ((Self.nativeJapaneseScriptMask0 >> UInt64(id)) & 1) == 1
        }
        if id < 128 {
            return ((Self.nonSpaceSegmentedScriptMask1 >> UInt64(id - 64)) & 1) == 1
        }
        return id == Self.thaiScriptID
    }

    @inline(__always)
    func hasLatin() -> Bool {
        ((packed >> 8) & 1) == 1
    }

    @inline(__always)
    func hasKatakana() -> Bool {
        ((packed >> 9) & 1) == 1
    }

    @inline(__always)
    func hasHan() -> Bool {
        ((packed >> 10) & 1) == 1
    }

    @inline(__always)
    func hasHiragana() -> Bool {
        ((packed >> 11) & 1) == 1
    }

    @inline(__always)
    func generalCategory() -> UnicodeGeneralCategory {
        let code = Int((packed >> 12) & 0x1F)
        return UnicodeGeneralCategory(rawValue: code) ?? .unassigned
    }

    @inline(__always)
    func isWhitespace() -> Bool {
        ((packed >> 17) & 1) == 1
    }

    @inline(__always)
    func isCaseSensitive() -> Bool {
        ((packed >> 18) & 1) == 1
    }

    @inline(__always)
    func isEmoji() -> Bool {
        ((packed >> 19) & 1) == 1
    }

    @inline(__always)
    func isEmojiModifier() -> Bool {
        ((packed >> 20) & 1) == 1
    }

    @inline(__always)
    func isRegionalIndicator() -> Bool {
        ((packed >> 21) & 1) == 1
    }

    @inline(__always)
    func isVariationSelector() -> Bool {
        ((packed >> 22) & 1) == 1
    }

    @inline(__always)
    func isDigit() -> Bool {
        ((packed >> 24) & 1) == 1
    }

    @inline(__always)
    func blockCode() -> Int {
        Int((packed >> 26) & 0x1FF)
    }

    /// Mecari feature character category byte (`'A' + CharacterCategory`).
    @inline(__always)
    func featureCategory() -> UInt8 {
        UInt8((packed >> 35) & 0x3F) + 65
    }
}

/// Fast Unicode property lookup with direct O(1) table indexing for BMP and binary search for supplementary planes.
enum UnicodeTable {
    private static let bmpTable: [UInt64] = {
        var table = [UInt64](repeating: 0, count: 0x10000)
        let starts = UnicodeData.rangeStarts
        let values = UnicodeData.rangePackedValues
        let count = starts.count
        for index in 0..<count {
            let rangeStart = Int(starts[index])
            if 0x10000 <= rangeStart {
                break
            }
            let nextStart = if (index + 1) < count { Int(starts[index + 1]) } else { 0x10000 }
            let rangeEnd = min(0x10000, nextStart)
            let packedValue = values[index]
            for codePoint in rangeStart..<rangeEnd {
                table[codePoint] = packedValue
            }
        }
        return table
    }()

    @inline(__always)
    static func properties(of codePoint: UInt32) -> CodePointProperties {
        if codePoint < 0x10000 {
            return CodePointProperties(packed: bmpTable[Int(codePoint)])
        }
        let starts = UnicodeData.rangeStarts
        var low = 0
        var high = starts.count
        while (low + 1) < high {
            let mid = (low + high) >> 1
            if starts[mid] <= codePoint {
                low = mid
            } else {
                high = mid
            }
        }
        return CodePointProperties(packed: UnicodeData.rangePackedValues[low])
    }

    @inline(__always)
    static func propertiesOfScalar(_ scalar: Unicode.Scalar) -> CodePointProperties {
        properties(of: scalar.value)
    }

    @inline(__always)
    static func withBMPTablePointer<Result>(_ body: (UnsafePointer<UInt64>) -> Result) -> Result {
        bmpTable.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                fatalError("BMP Unicode property table has no base address")
            }
            return body(base)
        }
    }
}
