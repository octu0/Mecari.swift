import Testing
@testable import MecariCLI

@Suite
struct CLIArgumentsTests {
    // Verifies default download arguments (tag `models-20261226`, all 7 supported models, `Models` directory), `--phase1`, and explicit flag overrides.
    @Test
    func parsesDownloadSubcommandDefaultsAndSelections() throws {
        let defaults = try CLIArguments.parse(["download"])
        #expect(
            defaults == .download(
                tag: "models-20261226",
                kinds: MecariModelKind.allCases,
                outputPath: "Models"
            )
        )

        let phase1 = try CLIArguments.parse(["download", "--phase1"])
        #expect(
            phase1 == .download(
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

        let alignCmd = try CLIArguments.parse([
            "align-pron",
            "--model", "Models/mecari_pron_aligner.bin",
            "--robust",
            "東京\tとうきょう"
        ])
        #expect(
            alignCmd == .alignPron(
                modelPath: "Models/mecari_pron_aligner.bin",
                mode: .robust,
                inputs: ["東京\tとうきょう"]
            )
        )

        let convertCmd = try CLIArguments.parse([
            "convert-pron",
            "--model", "Models/mecari_pron_aligner.bin",
            "--mode", "tenji",
            "平成\tへいせい"
        ])
        #expect(
            convertCmd == .convertPron(
                modelPath: "Models/mecari_pron_aligner.bin",
                mode: .tenji,
                inputs: ["平成\tへいせい"]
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

    // Verifies `candidates` subcommand default `maxCount`, explicit `-n` / `--max-count` overrides, and invalid count rejection.
    @Test
    func parsesCandidatesSubcommandAndValidatesMaxCount() throws {
        let defaultCandidates = try CLIArguments.parse([
            "candidates",
            "--model", "Models/mecari_readings.bin",
            "抱いて"
        ])
        #expect(
            defaultCandidates == .candidates(
                modelPath: "Models/mecari_readings.bin",
                maxCount: 5,
                inputs: ["抱いて"]
            )
        )

        let customCandidates = try CLIArguments.parse([
            "candidates",
            "-m", "Models/mecari_prons.bin",
            "-n", "3",
            "--",
            "-抱いて"
        ])
        #expect(
            customCandidates == .candidates(
                modelPath: "Models/mecari_prons.bin",
                maxCount: 3,
                inputs: ["-抱いて"]
            )
        )

        #expect(try CLIArguments.parse(["candidates", "--help"]) == .help)

        #expect(throws: CLIArgumentError.missingRequiredOption("--model")) {
            try CLIArguments.parse(["candidates", "抱いて"])
        }
        #expect(throws: CLIArgumentError.invalidMaxCount("0")) {
            try CLIArguments.parse(["candidates", "--model", "a.bin", "--max-count", "0", "抱いて"])
        }
        #expect(throws: CLIArgumentError.invalidMaxCount("-2")) {
            try CLIArguments.parse(["candidates", "--model", "a.bin", "-n", "-2", "抱いて"])
        }
        #expect(throws: CLIArgumentError.invalidMaxCount("abc")) {
            try CLIArguments.parse(["candidates", "--model", "a.bin", "--max-count", "abc", "抱いて"])
        }
    }
}
