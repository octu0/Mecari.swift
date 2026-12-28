/// Alignment mode for `MecariCLI align-pron`.
enum PronAlignMode: String, Equatable, Sendable {
    case exact
    case robust
}

/// Conversion mode for `MecariCLI convert-pron`.
enum PronConvertMode: String, Equatable, Sendable {
    case tts
    case tenji
    case haToWa = "ha-to-wa"
    case furigana
}

/// Argument parsing failures surfaced by `MecariCLI`.
enum CLIArgumentError: Error, Equatable, Sendable {
    case missingSubcommand
    case unknownSubcommand(String)
    case unknownOption(String)
    case missingOptionValue(String)
    case invalidModelKind(String)
    case invalidOutputFormat(String)
    case invalidConvertMode(String)
    case invalidMaxCount(String)
    case missingRequiredOption(String)
    case malformedTabSeparatedInput(String)
}

/// Parsed command invocation for `MecariCLI`.
enum CLICommand: Equatable, Sendable {
    case help
    case download(tag: String, kinds: [MecariModelKind], outputPath: String)
    case analyze(modelPath: String, format: AnalyzeOutputFormat, inputs: [String])
    case candidates(modelPath: String, maxCount: Int, inputs: [String])
    case transliterate(modelPath: String, words: [String])
    case alignPron(modelPath: String, mode: PronAlignMode, inputs: [String])
    case convertPron(modelPath: String, mode: PronConvertMode, inputs: [String])
    case dumpLattice(modelPath: String, inputs: [String])
}

/// Hand-written deterministic parser for `MecariCLI` subcommands and flags.
enum CLIArguments {
    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let head = arguments.first else {
            throw CLIArgumentError.missingSubcommand
        }
        let tail = Array(arguments.dropFirst())
        switch head {
        case "help", "--help", "-h":
            return .help
        case "download":
            return try parseDownload(tail)
        case "analyze":
            return try parseAnalyze(tail)
        case "candidates":
            return try parseCandidates(tail)
        case "transliterate":
            return try parseTransliterate(tail)
        case "align-pron":
            return try parseAlignPron(tail)
        case "convert-pron":
            return try parseConvertPron(tail)
        case "dump-lattice":
            return try parseDumpLattice(tail)
        default:
            throw CLIArgumentError.unknownSubcommand(head)
        }
    }

    private static func nextValue(in args: [String], after index: inout Int, option: String) throws -> String {
        let valueIndex = index + 1
        guard valueIndex < args.count else {
            throw CLIArgumentError.missingOptionValue(option)
        }
        index = valueIndex
        return args[valueIndex]
    }

    private static func parseDownload(_ args: [String]) throws -> CLICommand {
        var tag = ModelDownloader.defaultReleaseTag
        var outputPath = "Models"
        var selectedKinds: [MecariModelKind] = []
        var selectAll = false
        var selectPhase1 = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--help", "-h":
                return .help
            case "--tag", "-t":
                tag = try nextValue(in: args, after: &index, option: arg)
            case "--output", "-o":
                outputPath = try nextValue(in: args, after: &index, option: arg)
            case "--all":
                selectAll = true
            case "--phase1":
                selectPhase1 = true
            case "--model", "-m":
                let rawModel = try nextValue(in: args, after: &index, option: arg)
                if rawModel == "all" {
                    selectAll = true
                } else {
                    guard let kind = MecariModelKind.parseOption(rawModel) else {
                        throw CLIArgumentError.invalidModelKind(rawModel)
                    }
                    if selectedKinds.contains(kind) != true {
                        selectedKinds.append(kind)
                    }
                }
            default:
                throw CLIArgumentError.unknownOption(arg)
            }
            index += 1
        }

        let resolvedKinds: [MecariModelKind] = switch true {
        case selectAll:
            MecariModelKind.allCases
        case selectedKinds.isEmpty != true:
            selectedKinds
        case selectPhase1:
            MecariModelKind.phase1Supported
        default:
            MecariModelKind.allCases
        }

        return .download(
            tag: tag,
            kinds: resolvedKinds,
            outputPath: outputPath
        )
    }

    private static func parseAnalyze(_ args: [String]) throws -> CLICommand {
        var modelPath: String? = nil
        var format: AnalyzeOutputFormat = .reading
        var inputs: [String] = []
        var parsingOptions = true

        var index = 0
        while index < args.count {
            let arg = args[index]
            if parsingOptions && arg == "--" {
                parsingOptions = false
                index += 1
                continue
            }
            if parsingOptions && arg.hasPrefix("-") {
                switch arg {
                case "--help", "-h":
                    return .help
                case "--model", "-m":
                    modelPath = try nextValue(in: args, after: &index, option: arg)
                case "--format", "-f":
                    let rawFormat = try nextValue(in: args, after: &index, option: arg)
                    guard let parsed = AnalyzeOutputFormat(rawValue: rawFormat) else {
                        throw CLIArgumentError.invalidOutputFormat(rawFormat)
                    }
                    format = parsed
                default:
                    throw CLIArgumentError.unknownOption(arg)
                }
            } else {
                inputs.append(arg)
            }
            index += 1
        }

        guard let resolvedModel = modelPath, resolvedModel.isEmpty != true else {
            throw CLIArgumentError.missingRequiredOption("--model")
        }
        return .analyze(
            modelPath: resolvedModel,
            format: format,
            inputs: inputs
        )
    }

    private static func parseCandidates(_ args: [String]) throws -> CLICommand {
        var modelPath: String? = nil
        var maxCount = 5
        var inputs: [String] = []
        var parsingOptions = true

        var index = 0
        while index < args.count {
            let arg = args[index]
            if parsingOptions && arg == "--" {
                parsingOptions = false
                index += 1
                continue
            }
            if parsingOptions && arg.hasPrefix("-") {
                switch arg {
                case "--help", "-h":
                    return .help
                case "--model", "-m":
                    modelPath = try nextValue(in: args, after: &index, option: arg)
                case "--max-count", "-n":
                    let rawCount = try nextValue(in: args, after: &index, option: arg)
                    guard let parsedCount = Int(rawCount), 1 <= parsedCount else {
                        throw CLIArgumentError.invalidMaxCount(rawCount)
                    }
                    maxCount = parsedCount
                default:
                    throw CLIArgumentError.unknownOption(arg)
                }
            } else {
                inputs.append(arg)
            }
            index += 1
        }

        guard let resolvedModel = modelPath, resolvedModel.isEmpty != true else {
            throw CLIArgumentError.missingRequiredOption("--model")
        }
        return .candidates(
            modelPath: resolvedModel,
            maxCount: maxCount,
            inputs: inputs
        )
    }

    private static func parseTransliterate(_ args: [String]) throws -> CLICommand {
        var modelPath: String? = nil
        var words: [String] = []
        var parsingOptions = true

        var index = 0
        while index < args.count {
            let arg = args[index]
            if parsingOptions && arg == "--" {
                parsingOptions = false
                index += 1
                continue
            }
            if parsingOptions && arg.hasPrefix("-") {
                switch arg {
                case "--help", "-h":
                    return .help
                case "--model", "-m":
                    modelPath = try nextValue(in: args, after: &index, option: arg)
                default:
                    throw CLIArgumentError.unknownOption(arg)
                }
            } else {
                words.append(arg)
            }
            index += 1
        }

        guard let resolvedModel = modelPath, resolvedModel.isEmpty != true else {
            throw CLIArgumentError.missingRequiredOption("--model")
        }
        return .transliterate(
            modelPath: resolvedModel,
            words: words
        )
    }

    private static func parseAlignPron(_ args: [String]) throws -> CLICommand {
        var modelPath: String? = nil
        var mode: PronAlignMode = .exact
        var inputs: [String] = []
        var parsingOptions = true

        var index = 0
        while index < args.count {
            let arg = args[index]
            if parsingOptions && arg == "--" {
                parsingOptions = false
                index += 1
                continue
            }
            if parsingOptions && arg.hasPrefix("-") {
                switch arg {
                case "--help", "-h":
                    return .help
                case "--model", "-m":
                    modelPath = try nextValue(in: args, after: &index, option: arg)
                case "--robust":
                    mode = .robust
                default:
                    throw CLIArgumentError.unknownOption(arg)
                }
            } else {
                inputs.append(arg)
            }
            index += 1
        }

        guard let resolvedModel = modelPath, resolvedModel.isEmpty != true else {
            throw CLIArgumentError.missingRequiredOption("--model")
        }
        return .alignPron(
            modelPath: resolvedModel,
            mode: mode,
            inputs: inputs
        )
    }

    private static func parseConvertPron(_ args: [String]) throws -> CLICommand {
        var modelPath: String? = nil
        var mode: PronConvertMode = .tts
        var inputs: [String] = []
        var parsingOptions = true

        var index = 0
        while index < args.count {
            let arg = args[index]
            if parsingOptions && arg == "--" {
                parsingOptions = false
                index += 1
                continue
            }
            if parsingOptions && arg.hasPrefix("-") {
                switch arg {
                case "--help", "-h":
                    return .help
                case "--model", "-m":
                    modelPath = try nextValue(in: args, after: &index, option: arg)
                case "--mode":
                    let rawMode = try nextValue(in: args, after: &index, option: arg)
                    guard let parsed = PronConvertMode(rawValue: rawMode) else {
                        throw CLIArgumentError.invalidConvertMode(rawMode)
                    }
                    mode = parsed
                default:
                    throw CLIArgumentError.unknownOption(arg)
                }
            } else {
                inputs.append(arg)
            }
            index += 1
        }

        guard let resolvedModel = modelPath, resolvedModel.isEmpty != true else {
            throw CLIArgumentError.missingRequiredOption("--model")
        }
        return .convertPron(
            modelPath: resolvedModel,
            mode: mode,
            inputs: inputs
        )
    }

    private static func parseDumpLattice(_ args: [String]) throws -> CLICommand {
        var modelPath: String? = nil
        var inputs: [String] = []
        var parsingOptions = true

        var index = 0
        while index < args.count {
            let arg = args[index]
            if parsingOptions && arg == "--" {
                parsingOptions = false
                index += 1
                continue
            }
            if parsingOptions && arg.hasPrefix("-") {
                switch arg {
                case "--help", "-h":
                    return .help
                case "--model", "-m":
                    modelPath = try nextValue(in: args, after: &index, option: arg)
                default:
                    throw CLIArgumentError.unknownOption(arg)
                }
            } else {
                inputs.append(arg)
            }
            index += 1
        }

        guard let resolvedModel = modelPath, resolvedModel.isEmpty != true else {
            throw CLIArgumentError.missingRequiredOption("--model")
        }
        return .dumpLattice(
            modelPath: resolvedModel,
            inputs: inputs
        )
    }

    static func usageText() -> String {
        """
        USAGE:
          MecariCLI download [--tag <tag>] [--model <prons|readings|tenji|prons-pitch|readings-pitch|foreign-to-kana|pron-aligner|all>] [--all] [--output <dir>]
          MecariCLI analyze --model <path/to/model.bin> [--format <reading|katakana|mcorpus|ltsv|tsv>] [text...]
          MecariCLI candidates --model <path/to/model.bin> [--max-count <n>] [text...]
          MecariCLI transliterate --model <path/to/mecari_foreign_to_kana.bin> [word...]
          MecariCLI align-pron --model <path/to/mecari_pron_aligner.bin> [--robust] [<surface>\\t<pron>...]
          MecariCLI convert-pron --model <path/to/mecari_pron_aligner.bin> [--mode <tts|tenji|ha-to-wa|furigana>] [<surface>\\t<reading>...]
          MecariCLI dump-lattice --model <path/to/model.bin> [text...]
        """
    }
}
