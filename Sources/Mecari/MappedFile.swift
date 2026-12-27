// Ported from google/mecari (Apache License 2.0).
import Foundation

/// Errors thrown while loading or validating Mecari model files.
public enum MecariError: Error, Equatable, Sendable {
    case cannotOpenFile(String)
    case invalidModelFormat(String)
}

/// Read-only memory-mapped model file so large FlatBuffers and tries remain zero-copy in virtual memory.
final class MappedFile: @unchecked Sendable {
    let bytes: UnsafeRawBufferPointer
    private let length: Int

    init(path: String) throws {
        let fd = open(path, O_RDONLY)
        guard 0 <= fd else {
            throw MecariError.cannotOpenFile(path)
        }
        defer {
            close(fd)
        }

        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
            throw MecariError.cannotOpenFile(path)
        }

        let byteLength = Int(fileStat.st_size)
        guard 0 < byteLength else {
            throw MecariError.cannotOpenFile(path)
        }

        guard let mappedPointer = mmap(nil, byteLength, PROT_READ, MAP_PRIVATE, fd, 0),
              mappedPointer != MAP_FAILED else {
            throw MecariError.cannotOpenFile(path)
        }

        self.length = byteLength
        self.bytes = UnsafeRawBufferPointer(
            start: UnsafeRawPointer(mappedPointer),
            count: byteLength
        )
    }

    deinit {
        if let baseAddress = bytes.baseAddress {
            munmap(UnsafeMutableRawPointer(mutating: baseAddress), length)
        }
    }
}
