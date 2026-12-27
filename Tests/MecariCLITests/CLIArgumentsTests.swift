import Testing
@testable import MecariCLI

@Suite
struct CLIArgumentsTests {
    // Verifies default download arguments (tag `models-20261226`, Phase 1 model subset, `Models` directory) and explicit flag overrides.
    @Test
    func parsesDownloadSubcommandDefaultsAndSelections() throws {
        let defaults = try CLIArguments.parse(["download"])
        #expect(
            defaults == .download(
                tag: "models-20261226",
                kinds: [.prons, .readings, .tenji, .foreignToKana],
                outputPath: "Models"
            )
        )

        let custom = try CLIArguments.parse([
            "download",
            "--tag", "models-20261226",
            "--model", "tenji",
            "--model", "foreign-to-kana",
            "--output", "/tmp/mecari-models"
        ])
        #expect(
            custom == .download(
                tag: "models-20261226",
                kinds: [.tenji, .foreignToKana],
                outputPath: "/tmp/mecari-models"
            )
        )

        let all = try CLIArguments.parse(["download", "--all"])
        #expect(
            all == .download(
                tag: "models-20261226",
                kinds: MecariModelKind.allCases,
                outputPath: "Models"
            )
        )
    }

    // Verifies `analyze`, `transliterate`, `dump-lattice`, and `--help` parsing as well as invalid option rejection.
    @Test
    func parsesInferenceSubcommandsAndRejectsInvalidFlags() throws {
        let analyzeCmd = try CLIArguments.parse([
            "analyze",
            "--model", "Models/mecari_readings.bin",
            "--format", "mcorpus",
            "東京都庁"
        ])
        #expect(
            analyzeCmd == .analyze(
                modelPath: "Models/mecari_readings.bin",
                format: .mcorpus,
                inputs: ["東京都庁"]
            )
        )

        let transliterateCmd = try CLIArguments.parse([
            "transliterate",
            "-m", "Models/mecari_foreign_to_kana.bin",
            "mecari"
        ])
        #expect(
            transliterateCmd == .transliterate(
                modelPath: "Models/mecari_foreign_to_kana.bin",
                words: ["mecari"]
            )
        )

        let dumpCmd = try CLIArguments.parse([
            "dump-lattice",
            "--model", "Models/mecari_prons.bin",
            "平成10年"
        ])
        #expect(
            dumpCmd == .dumpLattice(
                modelPath: "Models/mecari_prons.bin",
                inputs: ["平成10年"]
            )
        )

        #expect(try CLIArguments.parse(["--help"]) == .help)

        #expect(throws: CLIArgumentError.missingSubcommand) {
            try CLIArguments.parse([])
        }
        #expect(throws: CLIArgumentError.missingRequiredOption("--model")) {
            try CLIArguments.parse(["analyze", "東京"])
        }
        #expect(throws: CLIArgumentError.invalidModelKind("unknown_model")) {
            try CLIArguments.parse(["download", "--model", "unknown_model"])
        }
        #expect(throws: CLIArgumentError.invalidOutputFormat("xml")) {
            try CLIArguments.parse(["analyze", "--model", "a.bin", "--format", "xml"])
        }
    }
}
