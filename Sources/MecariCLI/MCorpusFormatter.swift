import Mecari

/// Output serialization style for `mecari-cli analyze`.
enum AnalyzeOutputFormat: String, Equatable, Sendable {
    case reading
    case katakana
    case mcorpus
    case ltsv
    case tsv
}

/// Formats `[MecariToken]` sequences into plain readings, Katakana, TSV, LTSV, or upstream `mcorpus` inline annotations.
enum MCorpusFormatter {
    private static let escapedScalars: Set<Unicode.Scalar> = Set("\\#{}()[]<>".unicodeScalars)

    static func format(_ tokens: [MecariToken], as style: AnalyzeOutputFormat) -> String {
        switch style {
        case .reading:
            return formatReading(tokens)
        case .katakana:
            return formatKatakana(tokens)
        case .mcorpus:
            return formatMCorpusLine(tokens)
        case .ltsv:
            return formatLTSV(tokens)
        case .tsv:
            return formatTSV(tokens)
        }
    }

    static func formatReading(_ tokens: [MecariToken]) -> String {
        var output = ""
        for token in tokens {
            let piece = token.reading()
            if piece.isEmpty {
                continue
            }
            if token.hasPrecedingSpace && output.isEmpty != true {
                output += " "
            }
            output += piece
        }
        return output
    }

    static func formatKatakana(_ tokens: [MecariToken]) -> String {
        JapaneseUtil.toKatakana(formatReading(tokens))
    }

    static func formatTSV(_ tokens: [MecariToken]) -> String {
        tokens.map { token in
            let subwords = token.subwords.map(formatMCorpusSubword).joined(separator: " ")
            return "\(token.surface)\t\(subwords)\t\(token.reading())"
        }.joined(separator: "\n")
    }

    static func formatLTSV(_ tokens: [MecariToken]) -> String {
        if tokens.isEmpty {
            return ""
        }
        let lines = tokens.map { token -> String in
            var row = "surface:\(token.surface)"
            if token.subwords.isEmpty != true {
                let pronValue = token.subwords.map(formatLTSVSubword).joined(separator: " ")
                row += "\tpron:\(pronValue)"
            }
            if token.hasPrecedingSpace {
                row += "\thas_preceding_space:true"
            }
            return row
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatPronWithDownPitch(_ pron: String, downPitchMora: UInt8) -> String {
        if downPitchMora == 0 {
            return pron
        }
        let moras = JapaneseMoras.split(pron, nonMora: .omitNonMora)
        let dropIndex = Int(downPitchMora)
        if moras.count < dropIndex {
            return pron
        }
        var output = ""
        for index in 0..<dropIndex {
            output += moras[index]
        }
        output += "!"
        for index in dropIndex..<moras.count {
            output += moras[index]
        }
        return output
    }

    private static func formatMCorpusSubword(_ subword: MecariSubword) -> String {
        guard let accent = subword.pitchAccent else {
            return subword.pronunciation
        }
        let prefix = if accent.phraseStart { "^" } else { "" }
        return prefix + formatPronWithDownPitch(
            subword.pronunciation,
            downPitchMora: accent.downPitchMora
        )
    }

    private static func formatLTSVSubword(_ subword: MecariSubword) -> String {
        guard let accent = subword.pitchAccent else {
            return subword.pronunciation
        }
        let prefix = if accent.phraseStart { "^" } else { ">" }
        return prefix + formatPronWithDownPitch(
            subword.pronunciation,
            downPitchMora: accent.downPitchMora
        )
    }

    private static func escapeMCorpus(_ text: String) -> String {
        var output = ""
        for scalar in text.unicodeScalars {
            if escapedScalars.contains(scalar) {
                output.append("\\")
            }
            output.unicodeScalars.append(scalar)
        }
        return output
    }

    /// Formats tokens into upstream `mcorpus` inline notation (`surface{pron}`, `surface(^pron)`, or `[surface]{pron}` after unannotated spans).
    static func formatMCorpusLine(_ tokens: [MecariToken]) -> String {
        enum Segment {
            case unannotated(String)
            case annotated(surface: String, pron: String, hasAccent: Bool, explicitSpan: Bool)
        }

        var segments: [Segment] = []
        for token in tokens {
            let prons = token.subwordPronunciations
            let isUnannotated = prons.isEmpty || (prons.count == 1 && prons[0] == "*")
            let prevWasUnannotated: Bool = if case .unannotated = segments.last {
                true
            } else {
                false
            }
            let explicitSpan = prevWasUnannotated || token.surface.isEmpty
            var surfaceText = token.surface

            if token.hasPrecedingSpace {
                if isUnannotated != true && explicitSpan {
                    if prevWasUnannotated, case .unannotated(let previousText) = segments.removeLast() {
                        segments.append(.unannotated(previousText + " "))
                    } else {
                        segments.append(.unannotated(" "))
                    }
                } else {
                    surfaceText = " " + token.surface
                }
            }

            if isUnannotated {
                segments.append(.unannotated(surfaceText))
            } else {
                let hasAccent = token.subwords.contains { $0.pitchAccent != nil }
                let joinedPron = token.subwords
                    .map(formatMCorpusSubword)
                    .joined(separator: " ")
                    .replacingOccurrences(of: "∅", with: "")
                segments.append(
                    .annotated(
                        surface: surfaceText,
                        pron: joinedPron,
                        hasAccent: hasAccent,
                        explicitSpan: explicitSpan
                    )
                )
            }
        }

        var output = ""
        for segment in segments {
            switch segment {
            case .unannotated(let rawText):
                output += escapeMCorpus(rawText)
            case .annotated(let surface, let pron, let hasAccent, let explicitSpan):
                let escapedSurface = escapeMCorpus(surface)
                let wrappedSurface = if explicitSpan {
                    "[" + escapedSurface + "]"
                } else {
                    escapedSurface
                }
                if hasAccent {
                    output += wrappedSurface + "(" + escapeMCorpus(pron) + ")"
                } else {
                    output += wrappedSurface + "{" + escapeMCorpus(pron) + "}"
                }
            }
        }
        return output
    }
}
