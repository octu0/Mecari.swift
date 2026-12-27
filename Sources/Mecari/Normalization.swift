// Ported from google/mecari (Apache License 2.0).
import Foundation

/// Input prose normalization: selective NFKC/NFC, symbol replacements, whitespace collapsing, and context rewrites.
enum InputNormalization {
    static func normalize(_ text: String) -> String {
        let formNormalized = applyNormalizationForms(text)
        let replaced = replaceCodePoints(formNormalized)
        let collapsed = collapseWhitespace(replaced)
        return rewriteContextualPunctuation(Array(collapsed.unicodeScalars))
    }

    private static func isCompatibilityNormalizable(_ codePoint: UInt32) -> Bool {
        if codePoint == 0x309F {
            return true
        }
        let props = UnicodeTable.properties(of: codePoint)
        switch props.blockCode() {
        case UnicodeBlockCode.letterlikeSymbols:
            return codePoint == 0x212F || (props.generalCategory().isLetter() && codePoint != 0x2133)
        case UnicodeBlockCode.cjkCompatibility:
            return isCJKCompatibilityWithSuperscript(codePoint) != true
        case UnicodeBlockCode.mathematicalAlphanumericSymbols,
             UnicodeBlockCode.halfwidthAndFullwidthForms,
             UnicodeBlockCode.enclosedAlphanumerics,
             UnicodeBlockCode.enclosedAlphanumericSupplement,
             UnicodeBlockCode.enclosedCJKLettersAndMonths,
             UnicodeBlockCode.enclosedIdeographicSupplement,
             UnicodeBlockCode.alphabeticPresentationForms:
            return true
        default:
            return false
        }
    }

    private static func isCJKCompatibilityWithSuperscript(_ codePoint: UInt32) -> Bool {
        switch codePoint {
        case 0x3378, 0x3379, 0x339F, 0x33A0, 0x33A1, 0x33A2, 0x33A3, 0x33A4, 0x33A5, 0x33A6, 0x33A8, 0x33AF:
            return true
        default:
            return false
        }
    }

    private static func applyNormalizationForms(_ text: String) -> String {
        var output = ""
        var currentRun = String.UnicodeScalarView()
        var runUsesCompatibility = false

        func flushRun() {
            if currentRun.isEmpty {
                return
            }
            let segment = String(currentRun)
            if runUsesCompatibility {
                output += segment.precomposedStringWithCompatibilityMapping
            } else {
                output += segment.precomposedStringWithCanonicalMapping
            }
            currentRun = String.UnicodeScalarView()
        }

        for scalar in text.unicodeScalars {
            let needsCompatibility = isCompatibilityNormalizable(scalar.value)
            if currentRun.isEmpty != true && needsCompatibility != runUsesCompatibility {
                flushRun()
            }
            runUsesCompatibility = needsCompatibility
            currentRun.append(scalar)
        }
        flushRun()
        return output
    }

    private static let codePointReplacements: [UInt32: String] = {
        var map: [UInt32: String] = [
            0x3378: "dm²",
            0x3379: "dm³",
            0x339F: "mm²",
            0x33A0: "cm²",
            0x33A1: "m²",
            0x33A2: "km²",
            0x33A3: "mm³",
            0x33A4: "cm³",
            0x33A5: "m³",
            0x33A6: "km³",
            0x33A8: "m/s²",
            0x33AF: "rad/s²",
            0x00AD: "",
            0x2060: "",
            0xFA11: "崎"
        ]
        for bidiControl: UInt32 in [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069] {
            map[bidiControl] = ""
        }
        for apostropheVariant: UInt32 in [0x00B4, 0x2018, 0x2019, 0x201A, 0x201B] {
            map[apostropheVariant] = "'"
        }
        for dashVariant: UInt32 in [0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015, 0x2212, 0x2E3A, 0x2E3B, 0xFE63, 0xFF0D] {
            map[dashVariant] = "-"
        }
        return map
    }()

    private static func replaceCodePoints(_ text: String) -> String {
        var output = ""
        for scalar in text.unicodeScalars {
            if let replacement = codePointReplacements[scalar.value] {
                output += replacement
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        var inWhitespace = false
        var newlineCount = 0

        for scalar in text.unicodeScalars {
            if UnicodeTable.propertiesOfScalar(scalar).isWhitespace() {
                inWhitespace = true
                if scalar.value == 0x0A {
                    newlineCount += 1
                }
                continue
            }
            if inWhitespace && output.isEmpty != true {
                switch true {
                case newlineCount == 0:
                    output.append(" ")
                case newlineCount == 1:
                    output.append("\n")
                default:
                    output.append(contentsOf: "\n\n".unicodeScalars)
                }
            }
            inWhitespace = false
            newlineCount = 0
            output.append(scalar)
        }
        return String(output)
    }

    private static func rewriteContextualPunctuation(_ input: [Unicode.Scalar]) -> String {
        var scalars = input

        func isASCIIDigit(at index: Int) -> Bool {
            0 <= index && index < scalars.count && 0x30 <= scalars[index].value && scalars[index].value <= 0x39
        }

        func isKatakanaScript(at index: Int) -> Bool {
            0 <= index && index < scalars.count && UnicodeTable.propertiesOfScalar(scalars[index]).scriptName() == "Kana"
        }

        for index in 0..<scalars.count {
            if scalars[index].value == 0x30FC && isASCIIDigit(at: index - 1) && isASCIIDigit(at: index + 1) {
                scalars[index] = "-"
            }
        }

        let afterDash = scalars
        for index in 0..<scalars.count {
            let precededByKatakanaOrChoon = isKatakanaScript(at: index - 1)
                || (0 < index && afterDash[index - 1].value == 0x30FC)
            if afterDash[index] == "=" && precededByKatakanaOrChoon && isKatakanaScript(at: index + 1) {
                scalars[index] = "・"
            }
        }

        var output = String.UnicodeScalarView()
        output.append(contentsOf: scalars)
        return String(output)
    }
}
