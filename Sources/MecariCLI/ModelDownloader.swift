import CryptoKit
import Foundation

/// Errors raised while resolving, downloading, or verifying pre-trained Mecari release assets.
public enum MecariDownloadError: Error, Equatable, Sendable {
    case invalidURL(String)
    case httpError(statusCode: Int, urlString: String)
    case invalidChecksumLine(String)
    case missingChecksum(fileName: String)
    case checksumMismatch(fileName: String, expected: String, actual: String)
}

/// Pre-trained model binaries published in upstream `google/mecari` GitHub Releases.
public enum MecariModelKind: String, CaseIterable, Equatable, Sendable {
    case prons = "mecari_prons.bin"
    case readings = "mecari_readings.bin"
    case tenji = "mecari_tenji.bin"
    case pronsPitch = "mecari_prons_pitch.bin"
    case readingsPitch = "mecari_readings_pitch.bin"
    case foreignToKana = "mecari_foreign_to_kana.bin"
    case pronAligner = "mecari_pron_aligner.bin"

    /// Models directly supported by `MecariAnalyzer` and `ForeignToKanaModel` in Phase 1.
    public static let phase1Supported: [MecariModelKind] = [
        .prons,
        .readings,
        .tenji,
        .foreignToKana
    ]

    /// Resolves either a short CLI alias (`prons`, `foreign-to-kana`) or an exact asset filename (`mecari_prons.bin`).
    public static func parseOption(_ raw: String) -> MecariModelKind? {
        if let exact = MecariModelKind(rawValue: raw) {
            return exact
        }
        switch raw {
        case "prons", "pron":
            return .prons
        case "readings", "reading":
            return .readings
        case "tenji":
            return .tenji
        case "prons_pitch", "prons-pitch":
            return .pronsPitch
        case "readings_pitch", "readings-pitch":
            return .readingsPitch
        case "foreign_to_kana", "foreign-to-kana", "ftk":
            return .foreignToKana
        case "pron_aligner", "pron-aligner", "aligner":
            return .pronAligner
        default:
            return nil
        }
    }
}

/// Transport boundary allowing offline deterministic unit testing of release downloads and checksum verification.
protocol HTTPDataFetching: Sendable {
    func fetchData(from url: URL) async throws -> Data
    func downloadFile(from url: URL, to destination: URL) async throws
}

/// Production `URLSession` transport for fetching release assets over HTTPS.
struct URLSessionHTTPDataFetcher: HTTPDataFetching {
    private static func validateHTTPResponse(_ response: URLResponse, url: URL) throws {
        if let http = response as? HTTPURLResponse {
            if http.statusCode < 200 || 300 <= http.statusCode {
                throw MecariDownloadError.httpError(
                    statusCode: http.statusCode,
                    urlString: url.absoluteString
                )
            }
        }
    }

    func fetchData(from url: URL) async throws -> Data {
        let pair = try await URLSession.shared.data(from: url)
        try Self.validateHTTPResponse(pair.1, url: url)
        return pair.0
    }

    func downloadFile(from url: URL, to destination: URL) async throws {
        let pair = try await URLSession.shared.download(from: url)
        let temporaryURL = pair.0
        defer {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
        try Self.validateHTTPResponse(pair.1, url: url)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
    }
}

/// Downloads tag-pinned Mecari release assets and verifies them against `SHA256SUMS.txt`.
struct ModelDownloader: Sendable {
    static let defaultReleaseTag = "models-20261226"
    static let defaultBaseURLString = "https://github.com/google/mecari/releases/download"
    static let checksumFileName = "SHA256SUMS.txt"

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    let fetcher: any HTTPDataFetching
    let baseURLString: String

    func assetURL(tag: String, fileName: String) throws -> URL {
        var trimmedBase = baseURLString
        while trimmedBase.hasSuffix("/") {
            trimmedBase.removeLast()
        }
        if trimmedBase.isEmpty || tag.isEmpty || fileName.isEmpty || tag.contains("/") || fileName.contains("/") {
            throw MecariDownloadError.invalidURL("\(baseURLString)/\(tag)/\(fileName)")
        }
        let joined = "\(trimmedBase)/\(tag)/\(fileName)"
        guard let url = URL(string: joined), url.scheme != nil else {
            throw MecariDownloadError.invalidURL(joined)
        }
        return url
    }

    private static func isHexScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x30 <= v && v <= 0x39)
            || (0x41 <= v && v <= 0x46)
            || (0x61 <= v && v <= 0x66)
    }

    /// Parses standard `sha256sum` lines (`<64-hex>  <filename>` or `<64-hex> *<filename>`) into lowercase digests keyed by basename.
    static func parseSHA256Sums(_ content: String) throws -> [String: String] {
        var mapping: [String: String] = [:]
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }
            guard let spaceIndex = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                throw MecariDownloadError.invalidChecksumLine(trimmed)
            }
            let digestPart = String(trimmed[..<spaceIndex]).lowercased()
            if digestPart.unicodeScalars.count != 64
                || digestPart.unicodeScalars.allSatisfy(isHexScalar) != true {
                throw MecariDownloadError.invalidChecksumLine(trimmed)
            }

            var namePart = trimmed[spaceIndex...].trimmingCharacters(in: .whitespaces)
            if namePart.hasPrefix("*") {
                namePart.removeFirst()
            }
            if namePart.hasPrefix("./") {
                namePart.removeFirst(2)
            }
            if namePart.isEmpty {
                throw MecariDownloadError.invalidChecksumLine(trimmed)
            }
            mapping[namePart] = digestPart
        }
        return mapping
    }

    /// Streams `fileURL` in 1 MiB chunks to compute its lowercase SHA-256 hex digest without buffering the entire model in memory.
    static func computeSHA256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer {
            try? handle.close()
        }
        var hasher = SHA256()
        let chunkByteCount = 1 * 1024 * 1024
        while true {
            guard let chunk = try handle.read(upToCount: chunkByteCount),
                  chunk.isEmpty != true else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        var hexBytes: [UInt8] = []
        hexBytes.reserveCapacity(64)
        for byte in digest {
            hexBytes.append(hexDigits[Int(byte >> 4)])
            hexBytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: hexBytes, as: UTF8.self)
    }

    /// Downloads and verifies each requested `MecariModelKind` for `tag`, skipping files already present with a matching SHA-256 digest.
    func downloadModels(
        tag: String,
        kinds: [MecariModelKind],
        outputDirectory: URL
    ) async throws -> [URL] {
        try FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )

        let sumsURL = try assetURL(tag: tag, fileName: Self.checksumFileName)
        let sumsData = try await fetcher.fetchData(from: sumsURL)
        let sumsContent = String(decoding: sumsData, as: UTF8.self)
        let checksums = try Self.parseSHA256Sums(sumsContent)
        try sumsData.write(
            to: outputDirectory.appendingPathComponent(Self.checksumFileName),
            options: .atomic
        )

        var verifiedURLs: [URL] = []
        for kind in kinds {
            let fileName = kind.rawValue
            guard let expectedHash = checksums[fileName] else {
                throw MecariDownloadError.missingChecksum(fileName: fileName)
            }
            let destinationURL = outputDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                let existingHash = try Self.computeSHA256Hex(of: destinationURL)
                if existingHash == expectedHash {
                    verifiedURLs.append(destinationURL)
                    continue
                }
            }

            let tempURL = outputDirectory.appendingPathComponent("\(fileName).part.\(UUID().uuidString)")
            do {
                let modelURL = try assetURL(tag: tag, fileName: fileName)
                try await fetcher.downloadFile(from: modelURL, to: tempURL)
                let actualHash = try Self.computeSHA256Hex(of: tempURL)
                if actualHash != expectedHash {
                    try? FileManager.default.removeItem(at: tempURL)
                    throw MecariDownloadError.checksumMismatch(
                        fileName: fileName,
                        expected: expectedHash,
                        actual: actualHash
                    )
                }
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: destinationURL)
                verifiedURLs.append(destinationURL)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        }
        return verifiedURLs
    }
}
