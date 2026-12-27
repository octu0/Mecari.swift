import Mecari

/// Output serialization style for `mecari-cli analyze`.
enum AnalyzeOutputFormat: String, Equatable, Sendable {
    case reading
    case katakana
    case mcorpus
    case tsv
}

/// Formats `[MecariToken]` sequences into plain readings, Katakana, TSV, or upstream `mcorpus` inline annotations.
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
            let subwords = token.subwordPronunciations.joined(separator: " ")
            return "\(token.surface)\t\(subwords)\t\(token.reading())"
        }.joined(separator: "\n")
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

    /// Formats tokens into upstream `mcorpus` inline notation (`surface{pron}` or `[surface]{pron}` after unannotated spans).
    static func formatMCorpusLine(_ tokens: [MecariToken]) -> String {
        enum Segment {
            case unannotated(String)
            case annotated(surface: String, pron: String, explicitSpan: Bool)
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
                let joinedPron = prons.joined(separator: " ").replacingOccurrences(of: "∅", with: "")
                segments.append(
                    .annotated(
                        surface: surfaceText,
                        pron: joinedPron,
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
            case .annotated(let surface, let pron, let explicitSpan):
                let escapedSurface = escapeMCorpus(surface)
                let wrappedSurface = if explicitSpan {
                    "[" + escapedSurface + "]"
                } else {
                    escapedSurface
                }
                output += wrappedSurface + "{" + escapeMCorpus(pron) + "}"
            }
        }
        return output
    }
}
