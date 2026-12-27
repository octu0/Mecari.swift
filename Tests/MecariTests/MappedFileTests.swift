import Foundation
import Testing
@testable import Mecari

@Suite
struct MappedFileTests {
    @Test
    func mapsExistingNonEmptyFileVerbatim() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent("mecari_mapped_test_\(UUID().uuidString).bin")
        let expected: [UInt8] = [0x4D, 0x4A, 0x4C, 0x30, 0x01, 0x02, 0xFE, 0xFF]
        try Data(expected).write(to: fileURL)
        defer {
            try? FileManager.default.removeItem(at: fileURL)
        }

        let mapped = try MappedFile(path: fileURL.path)
        #expect(Array(mapped.bytes) == expected)
    }

    @Test
    func rejectsMissingAndEmptyFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let missingPath = tempDir.appendingPathComponent("mecari_missing_\(UUID().uuidString).bin").path
        #expect(throws: MecariError.cannotOpenFile(missingPath)) {
            try MappedFile(path: missingPath)
        }

        let emptyURL = tempDir.appendingPathComponent("mecari_empty_\(UUID().uuidString).bin")
        try Data().write(to: emptyURL)
        defer {
            try? FileManager.default.removeItem(at: emptyURL)
        }
        #expect(throws: MecariError.cannotOpenFile(emptyURL.path)) {
            try MappedFile(path: emptyURL.path)
        }
    }
}
