// Ported from google/mecari (Apache License 2.0).

/// Pure-Swift port of `farmhash::farmhashmk::Hash32`, matching feature key fingerprints stored in Mecari models.
enum FarmHash {
    private static let c1: UInt32 = 0xCC9E_2D51
    private static let c2: UInt32 = 0x1B87_3593
    private static let emptyHash32: UInt32 = 0xDC56_D17A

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
        guard 0 < count, let base = bytes.baseAddress else {
            return emptyHash32
        }
        return hash32Ptr(base, count: count)
    }

    @inline(__always)
    static func hash32Ptr(_ base: UnsafeRawPointer, count: Int) -> UInt32 {
        if count <= 4 {
            var b: UInt32 = 0
            var c: UInt32 = 9
            for index in 0..<count {
                // farmhashmk sign-extends each char byte when built without unsigned-char override inside farmhash.
                let rawByte = base.load(
                    fromByteOffset: index,
                    as: UInt8.self
                )
                let signedByte = UInt32(bitPattern: Int32(Int8(bitPattern: rawByte)))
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
            a &+= uncheckedLoadUInt32LE(base, at: 0)
            b &+= uncheckedLoadUInt32LE(base, at: count - 4)
            c &+= uncheckedLoadUInt32LE(base, at: (count >> 1) & 4)
            return fmix(mur(c, mur(b, mur(a, d))))
        }
        if count <= 24 {
            var a = uncheckedLoadUInt32LE(base, at: (count >> 1) - 4)
            let b = uncheckedLoadUInt32LE(base, at: 4)
            let c = uncheckedLoadUInt32LE(base, at: count - 8)
            let d = uncheckedLoadUInt32LE(base, at: count >> 1)
            let e = uncheckedLoadUInt32LE(base, at: 0)
            let f = uncheckedLoadUInt32LE(base, at: count - 4)
            var h = (d &* c1) &+ UInt32(count)
            a = rotateRight(a, by: 12) &+ f
            h = mur(c, h) &+ a
            a = rotateRight(a, by: 3) &+ c
            h = mur(e, h) &+ a
            a = rotateRight(a &+ f, by: 12) &+ d
            h = mur(b, h) &+ a
            return fmix(h)
        }
        return hash32Long(base, count: count)
    }

    @inline(never)
    private static func hash32Long(_ base: UnsafeRawPointer, count: Int) -> UInt32 {
        var h = UInt32(truncatingIfNeeded: count)
        var g = c1 &* UInt32(truncatingIfNeeded: count)
        var f = g

        let a0 = premix(uncheckedLoadUInt32LE(base, at: count - 4))
        let a1 = premix(uncheckedLoadUInt32LE(base, at: count - 8))
        let a2 = premix(uncheckedLoadUInt32LE(base, at: count - 16))
        let a3 = premix(uncheckedLoadUInt32LE(base, at: count - 12))
        let a4 = premix(uncheckedLoadUInt32LE(base, at: count - 20))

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
            let a = uncheckedLoadUInt32LE(base, at: offset + 0)
            let b = uncheckedLoadUInt32LE(base, at: offset + 4)
            let c = uncheckedLoadUInt32LE(base, at: offset + 8)
            let d = uncheckedLoadUInt32LE(base, at: offset + 12)
            let e = uncheckedLoadUInt32LE(base, at: offset + 16)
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
            let count = utf8Buffer.count
            guard 0 < count, let base = utf8Buffer.baseAddress else {
                return emptyHash32
            }
            return hash32Ptr(UnsafeRawPointer(base), count: count)
        }
    }

    // MARK: - 64-bit FarmHash (`farmhash::farmhashna::Hash64`)

    private static let k0: UInt64 = 0xC3A5_C85C_97CB_3127
    private static let k1: UInt64 = 0xB492_B66F_BE98_F273
    private static let k2: UInt64 = 0x9AE1_6A3B_2F90_404F

    @inline(__always)
    private static func rotateRight64(_ value: UInt64, by shift: UInt64) -> UInt64 {
        if shift == 0 {
            return value
        }
        return (value >> shift) | (value << (64 - shift))
    }

    @inline(__always)
    private static func shiftMix64(_ value: UInt64) -> UInt64 {
        value ^ (value >> 47)
    }

    @inline(__always)
    private static func hashLen16(_ u: UInt64, _ v: UInt64, mul: UInt64) -> UInt64 {
        var a = (u ^ v) &* mul
        a ^= (a >> 47)
        var b = (v ^ a) &* mul
        b ^= (b >> 47)
        b &*= mul
        return b
    }

    @inline(__always)
    private static func weakHashLen32WithSeeds(
        _ base: UnsafeRawPointer,
        at offset: Int,
        a aIn: UInt64,
        b bIn: UInt64
    ) -> (UInt64, UInt64) {
        let w = uncheckedLoadUInt64LE(base, at: offset + 0)
        let x = uncheckedLoadUInt64LE(base, at: offset + 8)
        let y = uncheckedLoadUInt64LE(base, at: offset + 16)
        let z = uncheckedLoadUInt64LE(base, at: offset + 24)
        var a = aIn &+ w
        var b = rotateRight64(bIn &+ a &+ z, by: 21)
        let c = a
        a &+= x
        a &+= y
        b &+= rotateRight64(a, by: 44)
        return (a &+ z, b &+ c)
    }

    @inline(__always)
    private static func hashLen0to16(_ base: UnsafeRawPointer, count: Int) -> UInt64 {
        if 8 <= count {
            let mul = k2 &+ (UInt64(count) &* 2)
            let a = uncheckedLoadUInt64LE(base, at: 0) &+ k2
            let b = uncheckedLoadUInt64LE(base, at: count - 8)
            let c = (rotateRight64(b, by: 37) &* mul) &+ a
            let d = (rotateRight64(a, by: 25) &+ b) &* mul
            return hashLen16(c, d, mul: mul)
        }
        if 4 <= count {
            let mul = k2 &+ (UInt64(count) &* 2)
            let a = UInt64(uncheckedLoadUInt32LE(base, at: 0))
            let b = UInt64(uncheckedLoadUInt32LE(base, at: count - 4))
            return hashLen16(UInt64(count) &+ (a << 3), b, mul: mul)
        }
        if 0 < count {
            let a = base.load(fromByteOffset: 0, as: UInt8.self)
            let b = base.load(fromByteOffset: count >> 1, as: UInt8.self)
            let c = base.load(fromByteOffset: count - 1, as: UInt8.self)
            let y = UInt32(a) &+ (UInt32(b) << 8)
            let z = UInt32(count) &+ (UInt32(c) << 2)
            return shiftMix64((UInt64(y) &* k2) ^ (UInt64(z) &* k0)) &* k2
        }
        return k2
    }

    @inline(__always)
    private static func hashLen17to32(_ base: UnsafeRawPointer, count: Int) -> UInt64 {
        let mul = k2 &+ (UInt64(count) &* 2)
        let a = uncheckedLoadUInt64LE(base, at: 0) &* k1
        let b = uncheckedLoadUInt64LE(base, at: 8)
        let c = uncheckedLoadUInt64LE(base, at: count - 8) &* mul
        let d = uncheckedLoadUInt64LE(base, at: count - 16) &* k2
        return hashLen16(
            rotateRight64(a &+ b, by: 43) &+ rotateRight64(c, by: 30) &+ d,
            a &+ rotateRight64(b &+ k2, by: 18) &+ c,
            mul: mul
        )
    }

    @inline(__always)
    private static func hashLen33to64(_ base: UnsafeRawPointer, count: Int) -> UInt64 {
        let mul = k2 &+ (UInt64(count) &* 2)
        let a = uncheckedLoadUInt64LE(base, at: 0) &* k2
        let b = uncheckedLoadUInt64LE(base, at: 8)
        let c = uncheckedLoadUInt64LE(base, at: count - 8) &* mul
        let d = uncheckedLoadUInt64LE(base, at: count - 16) &* k2
        let y = rotateRight64(a &+ b, by: 43) &+ rotateRight64(c, by: 30) &+ d
        let z = hashLen16(y, a &+ rotateRight64(b &+ k2, by: 18) &+ c, mul: mul)
        let e = uncheckedLoadUInt64LE(base, at: 16) &* mul
        let f = uncheckedLoadUInt64LE(base, at: 24)
        let g = (y &+ uncheckedLoadUInt64LE(base, at: count - 32)) &* mul
        let h = (z &+ uncheckedLoadUInt64LE(base, at: count - 24)) &* mul
        return hashLen16(
            rotateRight64(e &+ f, by: 43) &+ rotateRight64(g, by: 30) &+ h,
            e &+ rotateRight64(f &+ a, by: 18) &+ g,
            mul: mul
        )
    }

    @inline(__always)
    static func hash64(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        let count = bytes.count
        guard 0 < count, let base = bytes.baseAddress else {
            return k2
        }
        return hash64Ptr(base, count: count)
    }

    @inline(__always)
    static func hash64Ptr(_ base: UnsafeRawPointer, count: Int) -> UInt64 {
        if count <= 32 {
            if count <= 16 {
                return hashLen0to16(base, count: count)
            }
            return hashLen17to32(base, count: count)
        }
        if count <= 64 {
            return hashLen33to64(base, count: count)
        }
        return hash64Long(base, count: count)
    }

    @inline(never)
    private static func hash64Long(_ base: UnsafeRawPointer, count: Int) -> UInt64 {
        let seed: UInt64 = 81
        var x = seed
        var y = (seed &* k1) &+ 113
        var z = shiftMix64((y &* k2) &+ 113) &* k2
        var v: (UInt64, UInt64) = (0, 0)
        var w: (UInt64, UInt64) = (0, 0)
        x = (x &* k2) &+ uncheckedLoadUInt64LE(base, at: 0)

        let endOffset = ((count - 1) / 64) * 64
        let last64Offset = endOffset + ((count - 1) & 63) - 63
        var offset = 0
        repeat {
            x = rotateRight64(x &+ y &+ v.0 &+ uncheckedLoadUInt64LE(base, at: offset + 8), by: 37) &* k1
            y = rotateRight64(y &+ v.1 &+ uncheckedLoadUInt64LE(base, at: offset + 48), by: 42) &* k1
            x ^= w.1
            y &+= v.0 &+ uncheckedLoadUInt64LE(base, at: offset + 40)
            z = rotateRight64(z &+ w.0, by: 33) &* k1
            v = weakHashLen32WithSeeds(base, at: offset + 0, a: v.1 &* k1, b: x &+ w.0)
            w = weakHashLen32WithSeeds(
                base,
                at: offset + 32,
                a: z &+ w.1,
                b: y &+ uncheckedLoadUInt64LE(base, at: offset + 16)
            )
            swap(&z, &x)
            offset += 64
        } while offset != endOffset

        let mul = k1 &+ ((z & 0xFF) << 1)
        offset = last64Offset
        w.0 &+= UInt64((count - 1) & 63)
        v.0 &+= w.0
        w.0 &+= v.0
        x = rotateRight64(x &+ y &+ v.0 &+ uncheckedLoadUInt64LE(base, at: offset + 8), by: 37) &* mul
        y = rotateRight64(y &+ v.1 &+ uncheckedLoadUInt64LE(base, at: offset + 48), by: 42) &* mul
        x ^= (w.1 &* 9)
        y &+= (v.0 &* 9) &+ uncheckedLoadUInt64LE(base, at: offset + 40)
        z = rotateRight64(z &+ w.0, by: 33) &* mul
        v = weakHashLen32WithSeeds(base, at: offset + 0, a: v.1 &* mul, b: x &+ w.0)
        w = weakHashLen32WithSeeds(
            base,
            at: offset + 32,
            a: z &+ w.1,
            b: y &+ uncheckedLoadUInt64LE(base, at: offset + 16)
        )
        swap(&z, &x)
        return hashLen16(
            hashLen16(v.0, w.0, mul: mul) &+ (shiftMix64(y) &* k0) &+ z,
            hashLen16(v.1, w.1, mul: mul) &+ x,
            mul: mul
        )
    }

    @inline(__always)
    static func hash64Bytes(_ bytes: [UInt8]) -> UInt64 {
        bytes.withUnsafeBytes { rawBuffer in
            hash64(rawBuffer)
        }
    }

    @inline(__always)
    static func hash64String(_ text: String) -> UInt64 {
        var copy = text
        return copy.withUTF8 { utf8Buffer in
            let count = utf8Buffer.count
            guard 0 < count, let base = utf8Buffer.baseAddress else {
                return k2
            }
            return hash64Ptr(UnsafeRawPointer(base), count: count)
        }
    }
}
