// Ported from google/mecari (Apache License 2.0).

@inline(__always)
func uncheckedLoadUInt16LE(_ base: UnsafeRawPointer, at byteOffset: Int) -> UInt16 {
    let raw = base.loadUnaligned(
        fromByteOffset: byteOffset,
        as: UInt16.self
    )
    return UInt16(littleEndian: raw)
}

@inline(__always)
func uncheckedLoadUInt32LE(_ base: UnsafeRawPointer, at byteOffset: Int) -> UInt32 {
    let raw = base.loadUnaligned(
        fromByteOffset: byteOffset,
        as: UInt32.self
    )
    return UInt32(littleEndian: raw)
}

@inline(__always)
func uncheckedLoadUInt64LE(_ base: UnsafeRawPointer, at byteOffset: Int) -> UInt64 {
    let raw = base.loadUnaligned(
        fromByteOffset: byteOffset,
        as: UInt64.self
    )
    return UInt64(littleEndian: raw)
}

@inline(__always)
func readUInt16LE(_ buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
    let raw = buffer.loadUnaligned(
        fromByteOffset: offset,
        as: UInt16.self
    )
    return UInt16(littleEndian: raw)
}

@inline(__always)
func readUInt32LE(_ buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    let raw = buffer.loadUnaligned(
        fromByteOffset: offset,
        as: UInt32.self
    )
    return UInt32(littleEndian: raw)
}

@inline(__always)
func readUInt64LE(_ buffer: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    let raw = buffer.loadUnaligned(
        fromByteOffset: offset,
        as: UInt64.self
    )
    return UInt64(littleEndian: raw)
}

/// Zero-copy FlatBuffers table view over an immutable byte buffer.
struct FlatTable: @unchecked Sendable {
    let buffer: UnsafeRawBufferPointer
    let position: Int
    private let vtablePosition: Int
    private let vtableByteSize: Int

    @inline(__always)
    init(buffer: UnsafeRawBufferPointer, position: Int) {
        self.buffer = buffer
        self.position = position
        let signedVtableDelta = Int(Int32(bitPattern: readUInt32LE(buffer, at: position)))
        let resolvedVtable = position - signedVtableDelta
        self.vtablePosition = resolvedVtable
        self.vtableByteSize = Int(readUInt16LE(buffer, at: resolvedVtable))
    }

    @inline(__always)
    static func root(of buffer: UnsafeRawBufferPointer) -> FlatTable {
        let rootPosition = Int(readUInt32LE(buffer, at: 0))
        return FlatTable(
            buffer: buffer,
            position: rootPosition
        )
    }

    @inline(__always)
    static func identifier(of buffer: UnsafeRawBufferPointer) -> String {
        if buffer.count < 8 {
            return ""
        }
        return String(
            decoding: UnsafeRawBufferPointer(rebasing: buffer[4..<8]),
            as: UTF8.self
        )
    }

    @inline(__always)
    private func fieldOffset(_ id: Int) -> Int {
        let slotOffset = 4 + (2 * id)
        if vtableByteSize <= slotOffset {
            return 0
        }
        return Int(readUInt16LE(buffer, at: vtablePosition + slotOffset))
    }

    @inline(__always)
    func hasField(_ id: Int) -> Bool {
        fieldOffset(id) != 0
    }

    @inline(__always)
    func uint8(_ id: Int) -> UInt8 {
        let offset = fieldOffset(id)
        if offset == 0 {
            return 0
        }
        return buffer[position + offset]
    }

    @inline(__always)
    func uint8OrDefault(_ id: Int, defaultValue: UInt8) -> UInt8 {
        let offset = fieldOffset(id)
        if offset == 0 {
            return defaultValue
        }
        return buffer[position + offset]
    }

    @inline(__always)
    func uint16(_ id: Int) -> UInt16 {
        let offset = fieldOffset(id)
        if offset == 0 {
            return 0
        }
        return readUInt16LE(buffer, at: position + offset)
    }

    @inline(__always)
    func uint32(_ id: Int) -> UInt32 {
        let offset = fieldOffset(id)
        if offset == 0 {
            return 0
        }
        return readUInt32LE(buffer, at: position + offset)
    }

    @inline(__always)
    func uint32OrDefault(_ id: Int, defaultValue: UInt32) -> UInt32 {
        let offset = fieldOffset(id)
        if offset == 0 {
            return defaultValue
        }
        return readUInt32LE(buffer, at: position + offset)
    }

    @inline(__always)
    func structPosition(_ id: Int) -> Int? {
        let offset = fieldOffset(id)
        if offset == 0 {
            return nil
        }
        return position + offset
    }

    @inline(__always)
    private func indirectPosition(_ id: Int) -> Int? {
        let offset = fieldOffset(id)
        if offset == 0 {
            return nil
        }
        let fieldAddress = position + offset
        let relative = Int(readUInt32LE(buffer, at: fieldAddress))
        return fieldAddress + relative
    }

    @inline(__always)
    func table(_ id: Int) -> FlatTable? {
        guard let target = indirectPosition(id) else {
            return nil
        }
        return FlatTable(
            buffer: buffer,
            position: target
        )
    }

    @inline(__always)
    func vector(_ id: Int) -> (start: Int, count: Int)? {
        guard let vectorHeader = indirectPosition(id) else {
            return nil
        }
        let elementCount = Int(readUInt32LE(buffer, at: vectorHeader))
        return (start: vectorHeader + 4, count: elementCount)
    }

    @inline(__always)
    func bytes(_ id: Int) -> UnsafeRawBufferPointer? {
        guard let vec = vector(id) else {
            return nil
        }
        return UnsafeRawBufferPointer(rebasing: buffer[vec.start..<(vec.start + vec.count)])
    }

    @inline(__always)
    func nestedRoot(_ id: Int) -> FlatTable? {
        guard let nestedBytes = bytes(id) else {
            return nil
        }
        if nestedBytes.count < 4 {
            return nil
        }
        return FlatTable.root(of: nestedBytes)
    }

    @inline(__always)
    func string(_ id: Int) -> String? {
        guard let rawBytes = bytes(id) else {
            return nil
        }
        return String(
            decoding: rawBytes,
            as: UTF8.self
        )
    }

    func tables(_ id: Int) -> [FlatTable] {
        guard let vec = vector(id) else {
            return []
        }
        var result: [FlatTable] = []
        result.reserveCapacity(vec.count)
        for index in 0..<vec.count {
            let slot = vec.start + (4 * index)
            let target = slot + Int(readUInt32LE(buffer, at: slot))
            result.append(
                FlatTable(
                    buffer: buffer,
                    position: target
                )
            )
        }
        return result
    }

    func strings(_ id: Int) -> [String] {
        guard let vec = vector(id) else {
            return []
        }
        var result: [String] = []
        result.reserveCapacity(vec.count)
        for index in 0..<vec.count {
            let slot = vec.start + (4 * index)
            let stringHeader = slot + Int(readUInt32LE(buffer, at: slot))
            let byteLength = Int(readUInt32LE(buffer, at: stringHeader))
            let start = stringHeader + 4
            let slice = UnsafeRawBufferPointer(rebasing: buffer[start..<(start + byteLength)])
            result.append(
                String(
                    decoding: slice,
                    as: UTF8.self
                )
            )
        }
        return result
    }

    func floats(_ id: Int) -> [Float] {
        guard let vec = vector(id) else {
            return []
        }
        var result: [Float] = []
        result.reserveCapacity(vec.count)
        for index in 0..<vec.count {
            let bits = readUInt32LE(buffer, at: vec.start + (4 * index))
            result.append(Float(bitPattern: bits))
        }
        return result
    }
}
