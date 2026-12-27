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
                let tokens = analyzer.analyze(line)
                print(MCorpusFormatter.format(tokens, as: format))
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
        case .dumpLattice(let modelPath, let inputs):
            let analyzer = try MecariAnalyzer(modelPath: modelPath)
            let lines = resolveLines(inputs)
            for line in lines {
                print(analyzer.dumpLattice(line), terminator: "")
            }
        }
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
