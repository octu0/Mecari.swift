import Foundation
import Mecari

@main
enum MecariCLIMain {
    static func main() async {
        do {
            let command = try CLIArguments.parse(Array(CommandLine.arguments.dropFirst()))
            try await execute(command)
        } catch {
            writeStandardError("error: \(error)\n\(CLIArguments.usageText())\n")
            Foundation.exit(1)
        }
    }

    private static func execute(_ command: CLICommand) async throws {
        switch command {
        case .help:
            print(CLIArguments.usageText())
        case .download(let tag, let kinds, let outputPath):
            let downloader = ModelDownloader(
                fetcher: URLSessionHTTPDataFetcher(),
                baseURLString: ModelDownloader.defaultBaseURLString
            )
            let outputURL = URL(fileURLWithPath: outputPath, isDirectory: true)
            let downloaded = try await downloader.downloadModels(
                tag: tag,
                kinds: kinds,
                outputDirectory: outputURL
            )
            for fileURL in downloaded {
                print(fileURL.path)
            }
        case .analyze(let modelPath, let format, let inputs):
            let analyzer = try MecariAnalyzer(modelPath: modelPath)
            let lines = resolveLines(inputs)
            for line in lines {
                if format == .ltsv && line.isEmpty {
                    continue
                }
                let tokens = analyzer.analyze(line)
                print(MCorpusFormatter.format(tokens, as: format))
            }
        case .candidates(let modelPath, let maxCount, let inputs):
            let analyzer = try MecariAnalyzer(modelPath: modelPath)
            let lines = resolveLines(inputs)
            for (lineIndex, line) in lines.enumerated() {
                if 0 < lineIndex {
                    print("")
                }
                let candidates = analyzer.analyzeCandidates(
                    line,
                    maxCount: maxCount
                )
                for candidate in candidates {
                    print("\(candidate.reading)\t\(candidate.score)")
                }
            }
        case .transliterate(let modelPath, let words):
            let model = try ForeignToKanaModel(modelPath: modelPath)
            let items = resolveLines(words)
            for item in items {
                if let prons = model.transliterate(item) {
                    print(prons.joined(separator: " "))
                } else {
                    print("*")
                }
            }
        case .alignPron(let modelPath, let mode, let inputs):
            let model = try PronAlignerModel(modelPath: modelPath)
            let lines = resolveLines(inputs)
            for line in lines where line.isEmpty != true {
                let (surface, pron) = try splitTabPair(line)
                let result: PronAlignmentResult = switch mode {
                case .exact:
                    model.align(surface: surface, pronunciation: pron)
                case .robust:
                    model.alignRobust(surface: surface, pronunciation: pron)
                }
                let formattedPairs = result.pairs
                    .map { "\($0.surface)/\($0.pronunciation)" }
                    .joined(separator: " ")
                print("\(result.cost)\t\(formattedPairs)")
            }
        case .convertPron(let modelPath, let mode, let inputs):
            let model = try PronAlignerModel(modelPath: modelPath)
            let lines = resolveLines(inputs)
            for line in lines where line.isEmpty != true {
                let (surface, reading) = try splitTabPair(line)
                switch mode {
                case .tts:
                    print(PronConverter.toPronunciation(surface: surface, reading: reading, aligner: model))
                case .tenji:
                    print(PronConverter.toTenjiReading(surface: surface, reading: reading, aligner: model))
                case .haToWa:
                    print(PronConverter.heuristicallyReplaceHaWithWa(surface: surface, reading: reading, aligner: model))
                case .furigana:
                    let spans = PronConverter.alignFuriganaSpans(
                        surface: surface,
                        pronunciation: reading,
                        aligner: model
                    )
                    let formatted = spans.map { span -> String in
                        if span.isTrivial {
                            return span.surface
                        }
                        return "\(span.surface)[\(span.pronunciation)]"
                    }.joined(separator: "|")
                    print(formatted)
                }
            }
        case .dumpLattice(let modelPath, let inputs):
            let analyzer = try MecariAnalyzer(modelPath: modelPath)
            let lines = resolveLines(inputs)
            for line in lines {
                print(analyzer.dumpLattice(line), terminator: "")
            }
        }
    }

    private static func splitTabPair(_ line: String) throws -> (String, String) {
        guard let tabIndex = line.firstIndex(of: "\t") else {
            throw CLIArgumentError.malformedTabSeparatedInput(line)
        }
        let left = String(line[..<tabIndex])
        let right = String(line[line.index(after: tabIndex)...])
        return (left, right)
    }

    private static func resolveLines(_ explicitInputs: [String]) -> [String] {
        if explicitInputs.isEmpty != true {
            return explicitInputs
        }
        var collected: [String] = []
        while let line = readLine(strippingNewline: true) {
            collected.append(line)
        }
        return collected
    }

    private static func writeStandardError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
    }
}
