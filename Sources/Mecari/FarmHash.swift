// Ported from google/mecari (Apache License 2.0).

/// Pure-Swift port of `farmhash::farmhashmk::Hash32`, matching feature key fingerprints stored in Mecari models.
enum FarmHash {
    private static let c1: UInt32 = 0xCC9E_2D51
    private static let c2: UInt32 = 0x1B87_3593

    @inline(__always)
    private static func rotateRight(_ value: UInt32, by shift: UInt32) -> UInt32 {
        if shift == 0 {
            return value
        }
        return (value >> shift) | (value << (32 - shift))
    }

    @inline(__always)
    private static func fmix(_ initial: UInt32) -> UInt32 {
        var h = initial
        h ^= (h >> 16)
        h &*= 0x85EB_CA6B
        h ^= (h >> 13)
        h &*= 0xC2B2_AE35
        h ^= (h >> 16)
        return h
    }

    @inline(__always)
    private static func mur(_ value: UInt32, _ hash: UInt32) -> UInt32 {
        var mixed = value &* c1
        mixed = rotateRight(mixed, by: 17)
        mixed &*= c2
        let combined = rotateRight(hash ^ mixed, by: 19)
        return (combined &* 5) &+ 0xE654_6B64
    }

    @inline(__always)
    private static func premix(_ value: UInt32) -> UInt32 {
        rotateRight(value &* c1, by: 17) &* c2
    }

    @inline(__always)
    static func hash32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        let count = bytes.count
        if count <= 4 {
            var b: UInt32 = 0
            var c: UInt32 = 9
            for index in 0..<count {
                // farmhashmk sign-extends each char byte when built without unsigned-char override inside farmhash.
                let signedByte = UInt32(bitPattern: Int32(Int8(bitPattern: bytes[index])))
                b = (b &* c1) &+ signedByte
                c ^= b
            }
            return fmix(mur(b, mur(UInt32(count), c)))
        }
        if count <= 12 {
            var a = UInt32(count)
            var b = UInt32(count) &* 5
            var c: UInt32 = 9
            let d = b
            a &+= readUInt32LE(bytes, at: 0)
            b &+= readUInt32LE(bytes, at: count - 4)
            c &+= readUInt32LE(bytes, at: (count >> 1) & 4)
            return fmix(mur(c, mur(b, mur(a, d))))
        }
        if count <= 24 {
            var a = readUInt32LE(bytes, at: (count >> 1) - 4)
            let b = readUInt32LE(bytes, at: 4)
            let c = readUInt32LE(bytes, at: count - 8)
            let d = readUInt32LE(bytes, at: count >> 1)
            let e = readUInt32LE(bytes, at: 0)
            let f = readUInt32LE(bytes, at: count - 4)
            var h = (d &* c1) &+ UInt32(count)
            a = rotateRight(a, by: 12) &+ f
            h = mur(c, h) &+ a
            a = rotateRight(a, by: 3) &+ c
            h = mur(e, h) &+ a
            a = rotateRight(a &+ f, by: 12) &+ d
            h = mur(b, h) &+ a
            return fmix(h)
        }
        return hash32Long(bytes)
    }

    @inline(never)
    private static func hash32Long(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        let count = bytes.count
        var h = UInt32(truncatingIfNeeded: count)
        var g = c1 &* UInt32(truncatingIfNeeded: count)
        var f = g

        let a0 = premix(readUInt32LE(bytes, at: count - 4))
        let a1 = premix(readUInt32LE(bytes, at: count - 8))
        let a2 = premix(readUInt32LE(bytes, at: count - 16))
        let a3 = premix(readUInt32LE(bytes, at: count - 12))
        let a4 = premix(readUInt32LE(bytes, at: count - 20))

        h ^= a0
        h = rotateRight(h, by: 19)
        h = (h &* 5) &+ 0xE654_6B64
        h ^= a2
        h = rotateRight(h, by: 19)
        h = (h &* 5) &+ 0xE654_6B64

        g ^= a1
        g = rotateRight(g, by: 19)
        g = (g &* 5) &+ 0xE654_6B64
        g ^= a3
        g = rotateRight(g, by: 19)
        g = (g &* 5) &+ 0xE654_6B64

        f &+= a4
        f = rotateRight(f, by: 19) &+ 113

        var remainingBlocks = (count - 1) / 20
        var offset = 0
        while 0 < remainingBlocks {
            let a = readUInt32LE(bytes, at: offset + 0)
            let b = readUInt32LE(bytes, at: offset + 4)
            let c = readUInt32LE(bytes, at: offset + 8)
            let d = readUInt32LE(bytes, at: offset + 12)
            let e = readUInt32LE(bytes, at: offset + 16)
            h &+= a
            g &+= b
            f &+= c
            h = mur(d, h) &+ e
            g = mur(c, g) &+ a
            f = mur(b &+ (e &* c1), f) &+ d
            f &+= g
            g &+= f
            offset += 20
            remainingBlocks -= 1
        }

        g = rotateRight(g, by: 11) &* c1
        g = rotateRight(g, by: 17) &* c1
        f = rotateRight(f, by: 11) &* c1
        f = rotateRight(f, by: 17) &* c1
        h = rotateRight(h &+ g, by: 19)
        h = (h &* 5) &+ 0xE654_6B64
        h = rotateRight(h, by: 17) &* c1
        h = rotateRight(h &+ f, by: 19)
        h = (h &* 5) &+ 0xE654_6B64
        h = rotateRight(h, by: 17) &* c1
        return h
    }

    @inline(__always)
    static func hash32Bytes(_ bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBytes { rawBuffer in
            hash32(rawBuffer)
        }
    }

    @inline(__always)
    static func hash32Slice(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        bytes.withUnsafeBytes { rawBuffer in
            hash32(rawBuffer)
        }
    }

    @inline(__always)
    static func hash32String(_ text: String) -> UInt32 {
        var copy = text
        return copy.withUTF8 { utf8Buffer in
            hash32(UnsafeRawBufferPointer(utf8Buffer))
        }
    }
}
