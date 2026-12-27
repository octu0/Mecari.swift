import CryptoKit
import Foundation
import Testing
@testable import MecariCLI

@Suite
struct ModelDownloaderTests {
    private actor StubHTTPDataFetcher: HTTPDataFetching {
        private let payloads: [String: Data]
        private var downloadedURLs: [String]

        init(payloads: [String: Data]) {
            self.payloads = payloads
            self.downloadedURLs = []
        }

        func recordedDownloads() -> [String] {
            downloadedURLs
        }

        func fetchData(from url: URL) async throws -> Data {
            guard let data = payloads[url.absoluteString] else {
                throw MecariDownloadError.httpError(statusCode: 404, urlString: url.absoluteString)
            }
            return data
        }

        func downloadFile(from url: URL, to destination: URL) async throws {
            downloadedURLs.append(url.absoluteString)
            guard let data = payloads[url.absoluteString] else {
                throw MecariDownloadError.httpError(statusCode: 404, urlString: url.absoluteString)
            }
            try data.write(to: destination)
        }
    }

    private static func sha256Hex(of bytes: [UInt8]) -> String {
        let digest = SHA256.hash(data: Data(bytes))
        return digest.map { byte in
            let hi = String(byte >> 4, radix: 16)
            let lo = String(byte & 0x0F, radix: 16)
            return hi + lo
        }.joined()
    }

    // Verifies `SHA256SUMS.txt` parsing across standard two-space, binary `*` prefix, and `./` prefix notations while rejecting malformed digests.
    @Test
    func parsesSHA256SumsAndRejectsMalformedEntries() throws {
        let hashA = String(repeating: "a", count: 64)
        let hashB = String(repeating: "0f", count: 32)
        let content = """
        \(hashA)  mecari_prons.bin
        \(hashB.uppercased()) *./mecari_tenji.bin
        """
        let parsed = try ModelDownloader.parseSHA256Sums(content)
        #expect(parsed["mecari_prons.bin"] == hashA)
        #expect(parsed["mecari_tenji.bin"] == hashB)

        #expect(throws: MecariDownloadError.self) {
            try ModelDownloader.parseSHA256Sums("not_a_64_char_digest  mecari_prons.bin")
        }
    }

    // Verifies verified download, cache hit skipping on matching SHA-256, and atomic rejection + temporary file cleanup on digest mismatch.
    @Test
    func downloadsVerifiesSkipsCachedAndRejectsTamperedPayloads() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mecari_downloader_test_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let baseURL = "https://example.invalid/mecari/releases/download"
        let tag = "models-20261226"
        let pronsBytes: [UInt8] = [0x4D, 0x4A, 0x4C, 0x30, 0x10, 0x20, 0x30, 0x40]
        let tamperedTenjiBytes: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        let pronsHash = Self.sha256Hex(of: pronsBytes)
        let wrongTenjiHash = String(repeating: "f", count: 64)

        let sumsText = """
        \(pronsHash)  mecari_prons.bin
        \(wrongTenjiHash)  mecari_tenji.bin
        """

        let stub = StubHTTPDataFetcher(payloads: [
            "\(baseURL)/\(tag)/SHA256SUMS.txt": Data(sumsText.utf8),
            "\(baseURL)/\(tag)/mecari_prons.bin": Data(pronsBytes),
            "\(baseURL)/\(tag)/mecari_tenji.bin": Data(tamperedTenjiBytes)
        ])
        let downloader = ModelDownloader(fetcher: stub, baseURLString: baseURL)

        // First download fetches and verifies `mecari_prons.bin`.
        let firstResult = try await downloader.downloadModels(
            tag: tag,
            kinds: [.prons],
            outputDirectory: tempDir
        )
        #expect(firstResult.count == 1)
        #expect(try Array(Data(contentsOf: firstResult[0])) == pronsBytes)
        #expect(await stub.recordedDownloads().count == 1)

        // Second download sees matching SHA-256 on disk and skips network download.
        let secondResult = try await downloader.downloadModels(
            tag: tag,
            kinds: [.prons],
            outputDirectory: tempDir
        )
        #expect(secondResult == firstResult)
        #expect(await stub.recordedDownloads().count == 1)

        // Tampered `mecari_tenji.bin` fails SHA-256 verification and leaves neither target nor `.part` files behind.
        await #expect(throws: MecariDownloadError.self) {
            try await downloader.downloadModels(
                tag: tag,
                kinds: [.tenji],
                outputDirectory: tempDir
            )
        }
        let tenjiDestination = tempDir.appendingPathComponent("mecari_tenji.bin")
        #expect(FileManager.default.fileExists(atPath: tenjiDestination.path) != true)
        let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        let leftoverPartFiles = remainingFiles.filter { $0.contains(".part.") }
        #expect(leftoverPartFiles.isEmpty)
    }
}
