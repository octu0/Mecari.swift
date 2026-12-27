import Foundation
import PackagePlugin

struct PluginExecutionError: Error, Sendable {
    let status: Int32

    func message() -> String {
        "mecari-cli download exited with non-zero status \(status)"
    }
}

@main
struct DownloadMecariModelsPlugin: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let cliTool = try context.tool(named: "mecari-cli")
        let specifiesOutput = arguments.contains("--output") || arguments.contains("-o")
        let specifiesHelp = arguments.contains("--help") || arguments.contains("-h")
        var forwarded = ["download"] + arguments
        if specifiesOutput != true && specifiesHelp != true {
            let defaultModelsURL = context.package.directoryURL.appending(path: "Models")
            forwarded.append("--output")
            forwarded.append(defaultModelsURL.path(percentEncoded: false))
        }

        let process = Process()
        process.executableURL = cliTool.url
        process.arguments = forwarded
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let failure = PluginExecutionError(status: process.terminationStatus)
            Diagnostics.error(failure.message())
            throw failure
        }
    }
}
