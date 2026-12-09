import Foundation

// TEMPORARY: the pure-Swift cryptography and link code that Glance used up to
// 0.7.0, renamed, kept only so LegacyCrossTests can prove that the
// library-backed GlanceCrypto and SecureChannel interoperate with it byte for
// byte. Removed again in the next commit, with the cross tests.

/// Namespace, so the names cannot clash with CryptoKit's in the Mac app.
enum LegacyGlanceCrypto {}

extension LegacyGlanceCrypto {
    /// SHA-256 (FIPS 180-4).
    struct SHA256 {
        private var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        private var block = [UInt8](repeating: 0, count: 64)
        private var fill = 0
        private var total: UInt64 = 0

        private static let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]

        init() {}

        static func hash<D: Sequence>(_ data: D) -> [UInt8] where D.Element == UInt8 {
            var s = SHA256()
            s.update(Array(data))
            return s.finalize()
        }

        mutating func update(_ data: [UInt8]) {
            total &+= UInt64(data.count)
            var i = 0
            while i < data.count {
                if fill == 0, data.count - i >= 64 {
                    data.withUnsafeBufferPointer { compress($0.baseAddress! + i) }
                    i += 64
                    continue
                }
                let n = min(64 - fill, data.count - i)
                for j in 0..<n { block[fill + j] = data[i + j] }
                fill += n
                i += n
                if fill == 64 {
                    let b = block
                    b.withUnsafeBufferPointer { compress($0.baseAddress!) }
                    fill = 0
                }
            }
        }

        mutating func finalize() -> [UInt8] {
            let bits = total &* 8
            var pad: [UInt8] = [0x80]
            let rest = (fill + 1) % 64
            pad += [UInt8](repeating: 0, count: rest <= 56 ? 56 - rest : 120 - rest)
            for i in 0..<8 { pad.append(UInt8(truncatingIfNeeded: bits >> (56 - 8 * UInt64(i)))) }
            let saved = total
            update(pad)
            total = saved
            var out = [UInt8]()
            out.reserveCapacity(32)
            for v in h { out += [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
            return out
        }

        @inline(__always) private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

        private mutating func compress(_ p: UnsafePointer<UInt8>) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                w[i] = UInt32(p[4 * i]) << 24 | UInt32(p[4 * i + 1]) << 16 | UInt32(p[4 * i + 2]) << 8 | UInt32(p[4 * i + 3])
            }
            for i in 16..<64 {
                let s0 = SHA256.rotr(w[i - 15], 7) ^ SHA256.rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = SHA256.rotr(w[i - 2], 17) ^ SHA256.rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = SHA256.rotr(e, 6) ^ SHA256.rotr(e, 11) ^ SHA256.rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ SHA256.k[i] &+ w[i]
                let s0 = SHA256.rotr(a, 2) ^ SHA256.rotr(a, 13) ^ SHA256.rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
    }

    /// HMAC-SHA256 (RFC 2104).
    struct HMACSHA256 {
        private var inner = SHA256()
        private var outer = SHA256()

        init(key: [UInt8]) {
            var k = key.count > 64 ? SHA256.hash(key) : key
            k += [UInt8](repeating: 0, count: 64 - k.count)
            inner.update(k.map { $0 ^ 0x36 })
            outer.update(k.map { $0 ^ 0x5c })
        }

        mutating func update(_ data: [UInt8]) { inner.update(data) }

        mutating func finalize() -> [UInt8] {
            outer.update(inner.finalize())
            return outer.finalize()
        }

        static func mac(key: [UInt8], _ data: [UInt8]) -> [UInt8] {
            var h = HMACSHA256(key: key)
            h.update(data)
            return h.finalize()
        }
    }

    /// HKDF-SHA256 (RFC 5869).
    enum HKDF {
        static func extract(salt: [UInt8], ikm: [UInt8]) -> [UInt8] {
            HMACSHA256.mac(key: salt.isEmpty ? [UInt8](repeating: 0, count: 32) : salt, ikm)
        }

        static func expand(prk: [UInt8], info: [UInt8], count: Int) -> [UInt8] {
            precondition(count <= 255 * 32)
            var out = [UInt8](), t = [UInt8]()
            var counter: UInt8 = 1
            while out.count < count {
                t = HMACSHA256.mac(key: prk, t + info + [counter])
                out += t
                counter &+= 1
            }
            return Array(out.prefix(count))
        }
    }

    /// ChaCha20 (RFC 8439, 96-bit nonce, 32-bit block counter).
    enum ChaCha20 {
        @inline(__always) private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }

        @inline(__always) private static func load(_ p: UnsafePointer<UInt8>, _ i: Int) -> UInt32 {
            UInt32(p[i]) | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2]) << 16 | UInt32(p[i + 3]) << 24
        }

        /// The 16 state words for one block.
        static func block(key: UnsafePointer<UInt8>, counter: UInt32, nonce: UnsafePointer<UInt8>, into out: UnsafeMutablePointer<UInt8>) {
            let s0: UInt32 = 0x61707865, s1: UInt32 = 0x3320646e, s2: UInt32 = 0x79622d32, s3: UInt32 = 0x6b206574
            let s4 = load(key, 0), s5 = load(key, 4), s6 = load(key, 8), s7 = load(key, 12)
            let s8 = load(key, 16), s9 = load(key, 20), s10 = load(key, 24), s11 = load(key, 28)
            let s12 = counter, s13 = load(nonce, 0), s14 = load(nonce, 4), s15 = load(nonce, 8)
            var x0 = s0, x1 = s1, x2 = s2, x3 = s3, x4 = s4, x5 = s5, x6 = s6, x7 = s7
            var x8 = s8, x9 = s9, x10 = s10, x11 = s11, x12 = s12, x13 = s13, x14 = s14, x15 = s15
            @inline(__always) func qr(_ a: inout UInt32, _ b: inout UInt32, _ c: inout UInt32, _ d: inout UInt32) {
                a = a &+ b; d ^= a; d = rotl(d, 16)
                c = c &+ d; b ^= c; b = rotl(b, 12)
                a = a &+ b; d ^= a; d = rotl(d, 8)
                c = c &+ d; b ^= c; b = rotl(b, 7)
            }
            for _ in 0..<10 {
                qr(&x0, &x4, &x8, &x12); qr(&x1, &x5, &x9, &x13); qr(&x2, &x6, &x10, &x14); qr(&x3, &x7, &x11, &x15)
                qr(&x0, &x5, &x10, &x15); qr(&x1, &x6, &x11, &x12); qr(&x2, &x7, &x8, &x13); qr(&x3, &x4, &x9, &x14)
            }
            let words = [x0 &+ s0, x1 &+ s1, x2 &+ s2, x3 &+ s3, x4 &+ s4, x5 &+ s5, x6 &+ s6, x7 &+ s7,
                         x8 &+ s8, x9 &+ s9, x10 &+ s10, x11 &+ s11, x12 &+ s12, x13 &+ s13, x14 &+ s14, x15 &+ s15]
            for i in 0..<16 {
                let v = words[i]
                out[4 * i] = UInt8(truncatingIfNeeded: v)
                out[4 * i + 1] = UInt8(truncatingIfNeeded: v >> 8)
                out[4 * i + 2] = UInt8(truncatingIfNeeded: v >> 16)
                out[4 * i + 3] = UInt8(truncatingIfNeeded: v >> 24)
            }
        }

        static func block(key: [UInt8], counter: UInt32, nonce: [UInt8]) -> [UInt8] {
            precondition(key.count == 32 && nonce.count == 12)
            var out = [UInt8](repeating: 0, count: 64)
            key.withUnsafeBufferPointer { k in
                nonce.withUnsafeBufferPointer { n in
                    out.withUnsafeMutableBufferPointer { block(key: k.baseAddress!, counter: counter, nonce: n.baseAddress!, into: $0.baseAddress!) }
                }
            }
            return out
        }

        /// XORs the keystream from block `counter` on into `data`.
        static func xor(key: [UInt8], counter: UInt32, nonce: [UInt8], _ data: inout [UInt8]) {
            precondition(key.count == 32 && nonce.count == 12)
            var ks = [UInt8](repeating: 0, count: 64)
            key.withUnsafeBufferPointer { k in
                nonce.withUnsafeBufferPointer { n in
                    ks.withUnsafeMutableBufferPointer { ksp in
                        data.withUnsafeMutableBufferPointer { d in
                            var ctr = counter
                            var i = 0
                            while i < d.count {
                                block(key: k.baseAddress!, counter: ctr, nonce: n.baseAddress!, into: ksp.baseAddress!)
                                ctr &+= 1
                                let m = min(64, d.count - i)
                                for j in 0..<m { d[i + j] ^= ksp[j] }
                                i += m
                            }
                        }
                    }
                }
            }
        }
    }

    /// Poly1305 (RFC 8439), 26-bit limbs as in poly1305-donna.
    struct Poly1305 {
        private var r0: UInt32, r1: UInt32, r2: UInt32, r3: UInt32, r4: UInt32
        private var h0: UInt32 = 0, h1: UInt32 = 0, h2: UInt32 = 0, h3: UInt32 = 0, h4: UInt32 = 0
        private let pad: (UInt32, UInt32, UInt32, UInt32)
        private var buffer = [UInt8](repeating: 0, count: 16)
        private var fill = 0

        @inline(__always) private static func load(_ p: UnsafePointer<UInt8>, _ i: Int) -> UInt32 {
            UInt32(p[i]) | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2]) << 16 | UInt32(p[i + 3]) << 24
        }

        init(key: [UInt8]) {
            precondition(key.count == 32)
            (r0, r1, r2, r3, r4, pad) = key.withUnsafeBufferPointer { kb in
                let k = kb.baseAddress!
                return (Poly1305.load(k, 0) & 0x3ffffff, (Poly1305.load(k, 3) >> 2) & 0x3ffff03,
                        (Poly1305.load(k, 6) >> 4) & 0x3ffc0ff, (Poly1305.load(k, 9) >> 6) & 0x3f03fff,
                        (Poly1305.load(k, 12) >> 8) & 0x00fffff,
                        (Poly1305.load(k, 16), Poly1305.load(k, 20), Poly1305.load(k, 24), Poly1305.load(k, 28)))
            }
        }

        private mutating func blocks(_ m: UnsafePointer<UInt8>, _ count: Int, hibit: UInt32) {
            let s1 = r1 &* 5, s2 = r2 &* 5, s3 = r3 &* 5, s4 = r4 &* 5
            let r0 = UInt64(self.r0), r1 = UInt64(self.r1), r2 = UInt64(self.r2), r3 = UInt64(self.r3), r4 = UInt64(self.r4)
            let S1 = UInt64(s1), S2 = UInt64(s2), S3 = UInt64(s3), S4 = UInt64(s4)
            var h0 = self.h0, h1 = self.h1, h2 = self.h2, h3 = self.h3, h4 = self.h4
            var off = 0
            while count - off >= 16 {
                let p = m + off
                h0 &+= Poly1305.load(p, 0) & 0x3ffffff
                h1 &+= (Poly1305.load(p, 3) >> 2) & 0x3ffffff
                h2 &+= (Poly1305.load(p, 6) >> 4) & 0x3ffffff
                h3 &+= (Poly1305.load(p, 9) >> 6) & 0x3ffffff
                h4 &+= (Poly1305.load(p, 12) >> 8) | hibit
                let a0 = UInt64(h0), a1 = UInt64(h1), a2 = UInt64(h2), a3 = UInt64(h3), a4 = UInt64(h4)
                let d0 = a0 &* r0 &+ a1 &* S4 &+ a2 &* S3 &+ a3 &* S2 &+ a4 &* S1
                var d1 = a0 &* r1 &+ a1 &* r0 &+ a2 &* S4 &+ a3 &* S3 &+ a4 &* S2
                var d2 = a0 &* r2 &+ a1 &* r1 &+ a2 &* r0 &+ a3 &* S4 &+ a4 &* S3
                var d3 = a0 &* r3 &+ a1 &* r2 &+ a2 &* r1 &+ a3 &* r0 &+ a4 &* S4
                var d4 = a0 &* r4 &+ a1 &* r3 &+ a2 &* r2 &+ a3 &* r1 &+ a4 &* r0
                var c = UInt32(truncatingIfNeeded: d0 >> 26); h0 = UInt32(truncatingIfNeeded: d0) & 0x3ffffff
                d1 &+= UInt64(c); c = UInt32(truncatingIfNeeded: d1 >> 26); h1 = UInt32(truncatingIfNeeded: d1) & 0x3ffffff
                d2 &+= UInt64(c); c = UInt32(truncatingIfNeeded: d2 >> 26); h2 = UInt32(truncatingIfNeeded: d2) & 0x3ffffff
                d3 &+= UInt64(c); c = UInt32(truncatingIfNeeded: d3 >> 26); h3 = UInt32(truncatingIfNeeded: d3) & 0x3ffffff
                d4 &+= UInt64(c); c = UInt32(truncatingIfNeeded: d4 >> 26); h4 = UInt32(truncatingIfNeeded: d4) & 0x3ffffff
                h0 &+= c &* 5; c = h0 >> 26; h0 &= 0x3ffffff
                h1 &+= c
                off += 16
            }
            self.h0 = h0; self.h1 = h1; self.h2 = h2; self.h3 = h3; self.h4 = h4
        }

        mutating func update(_ data: [UInt8]) {
            data.withUnsafeBufferPointer { update($0) }
        }

        mutating func update(_ data: UnsafeBufferPointer<UInt8>) {
            guard let base = data.baseAddress, data.count > 0 else { return }
            var i = 0
            if fill > 0 {
                let n = min(16 - fill, data.count)
                for j in 0..<n { buffer[fill + j] = base[j] }
                fill += n
                i = n
                guard fill == 16 else { return }
                let b = buffer
                b.withUnsafeBufferPointer { blocks($0.baseAddress!, 16, hibit: 1 << 24) }
                fill = 0
            }
            let whole = (data.count - i) & ~15
            if whole > 0 {
                blocks(base + i, whole, hibit: 1 << 24)
                i += whole
            }
            if i < data.count {
                for j in i..<data.count { buffer[j - i] = base[j] }
                fill = data.count - i
            }
        }

        mutating func finalize() -> [UInt8] {
            if fill > 0 {
                buffer[fill] = 1
                for j in (fill + 1)..<16 { buffer[j] = 0 }
                let b = buffer
                b.withUnsafeBufferPointer { blocks($0.baseAddress!, 16, hibit: 0) }
            }
            var h0 = self.h0, h1 = self.h1, h2 = self.h2, h3 = self.h3, h4 = self.h4
            var c = h1 >> 26; h1 &= 0x3ffffff
            h2 &+= c; c = h2 >> 26; h2 &= 0x3ffffff
            h3 &+= c; c = h3 >> 26; h3 &= 0x3ffffff
            h4 &+= c; c = h4 >> 26; h4 &= 0x3ffffff
            h0 &+= c &* 5; c = h0 >> 26; h0 &= 0x3ffffff
            h1 &+= c
            var g0 = h0 &+ 5; c = g0 >> 26; g0 &= 0x3ffffff
            var g1 = h1 &+ c; c = g1 >> 26; g1 &= 0x3ffffff
            var g2 = h2 &+ c; c = g2 >> 26; g2 &= 0x3ffffff
            var g3 = h3 &+ c; c = g3 >> 26; g3 &= 0x3ffffff
            var g4 = h4 &+ c &- (1 << 26)
            var mask = (g4 >> 31) &- 1
            g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask
            mask = ~mask
            h0 = (h0 & mask) | g0; h1 = (h1 & mask) | g1; h2 = (h2 & mask) | g2; h3 = (h3 & mask) | g3; h4 = (h4 & mask) | g4
            let w0 = h0 | (h1 << 26)
            let w1 = (h1 >> 6) | (h2 << 20)
            let w2 = (h2 >> 12) | (h3 << 14)
            let w3 = (h3 >> 18) | (h4 << 8)
            var f = UInt64(w0) &+ UInt64(pad.0)
            let o0 = UInt32(truncatingIfNeeded: f)
            f = UInt64(w1) &+ UInt64(pad.1) &+ (f >> 32)
            let o1 = UInt32(truncatingIfNeeded: f)
            f = UInt64(w2) &+ UInt64(pad.2) &+ (f >> 32)
            let o2 = UInt32(truncatingIfNeeded: f)
            f = UInt64(w3) &+ UInt64(pad.3) &+ (f >> 32)
            let o3 = UInt32(truncatingIfNeeded: f)
            var out = [UInt8]()
            out.reserveCapacity(16)
            for v in [o0, o1, o2, o3] {
                out += [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 24)]
            }
            return out
        }

        static func mac(key: [UInt8], _ data: [UInt8]) -> [UInt8] {
            var p = Poly1305(key: key)
            p.update(data)
            return p.finalize()
        }
    }

    /// AEAD_CHACHA20_POLY1305 (RFC 8439, section 2.8).
    enum ChaChaPoly {
        private static let zeros = [UInt8](repeating: 0, count: 16)

        static func tag(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: UnsafeBufferPointer<UInt8>) -> [UInt8] {
            let otk = Array(ChaCha20.block(key: key, counter: 0, nonce: nonce).prefix(32))
            var p = Poly1305(key: otk)
            p.update(aad)
            if aad.count % 16 != 0 { p.update(Array(zeros.prefix(16 - aad.count % 16))) }
            p.update(ciphertext)
            if ciphertext.count % 16 != 0 { p.update(Array(zeros.prefix(16 - ciphertext.count % 16))) }
            var lens = [UInt8](repeating: 0, count: 16)
            for i in 0..<8 {
                lens[i] = UInt8(truncatingIfNeeded: UInt64(aad.count) >> (8 * UInt64(i)))
                lens[8 + i] = UInt8(truncatingIfNeeded: UInt64(ciphertext.count) >> (8 * UInt64(i)))
            }
            p.update(lens)
            return p.finalize()
        }

        /// Encrypts `data` in place; returns the 16-byte tag.
        static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], _ data: inout [UInt8]) -> [UInt8] {
            ChaCha20.xor(key: key, counter: 1, nonce: nonce, &data)
            return data.withUnsafeBufferPointer { tag(key: key, nonce: nonce, aad: aad, ciphertext: $0) }
        }

        /// Checks the tag; only then decrypts `data` in place and returns true.
        static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], _ data: inout [UInt8], tag want: [UInt8]) -> Bool {
            let got = data.withUnsafeBufferPointer { tag(key: key, nonce: nonce, aad: aad, ciphertext: $0) }
            guard LegacyGlanceCrypto.constantTimeEqual(got, want) else { return false }
            ChaCha20.xor(key: key, counter: 1, nonce: nonce, &data)
            return true
        }
    }

    /// True when both have the same bytes, in time that depends only on the length.
    static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for i in 0..<a.count { d |= a[i] ^ b[i] }
        return d == 0
    }

    /// Bytes from the system's cryptographic random source (getrandom on
    /// Linux, arc4random on macOS, through `SystemRandomNumberGenerator`).
    static func secureRandomBytes(_ count: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &g) }
    }
}

/// Constants and messages of the wireless link (docs/wireless.md). The
/// firmware's twin is firmware/lib/glance_net/src/gn_link.c.
enum LegacyWirelessWire {
    /// UDP discovery and the host's TCP listener.
    static let defaultPort: UInt16 = 47478
    static let version: UInt8 = 1
    static let keySize = 32
    static let tagSize = 16
    static let recordMax = 4096
    static let recordOverhead = 2 + tagSize
    static let querySize = 24
    static let offerSize = 38
    static let hello1Size = 32
    static let hello2Size = 38
    static let finishSize = 16
    static let discoveryMagic = Array("GLNC".utf8)
    static let linkMagic = Array("GLNK".utf8)

    /// HMAC(K, "glance key id"), first 4 bytes: a fingerprint of a
    /// pairing key, so a host can tell whether a board holds its key.
    static func keyID(_ key: [UInt8]) -> [UInt8] {
        Array(LegacyGlanceCrypto.HMACSHA256.mac(key: key, Array("glance key id".utf8)).prefix(4))
    }

    // MARK: Discovery

    /// A board looking for its host: magic, version, type 1, uid, nonce, key id.
    struct Query: Equatable, Sendable {
        var uid: [UInt8]
        var nonce: [UInt8]
        var keyID: [UInt8]

        init(uid: [UInt8], nonce: [UInt8], keyID: [UInt8]) {
            self.uid = uid
            self.nonce = nonce
            self.keyID = keyID
        }

        var bytes: [UInt8] { discoveryMagic + [version, 1] + uid + nonce + keyID }

        init?(_ b: [UInt8]) {
            guard b.count >= querySize, Array(b[0..<4]) == discoveryMagic, b[4] == version, b[5] == 1 else { return nil }
            uid = Array(b[6..<12])
            nonce = Array(b[12..<20])
            keyID = Array(b[20..<24])
        }
    }

    /// The host's answer, sent to the query's source: the TCP port to dial,
    /// with a tag that only the pairing key makes.
    static func offer(key: [UInt8], uid: [UInt8], nonce: [UInt8], port: UInt16) -> [UInt8] {
        let head = discoveryMagic + [version, 2] + uid + nonce + [UInt8(port & 0xFF), UInt8(port >> 8)]
        return head + offerTag(key: key, head)
    }

    /// The board's check of an offer: returns the port, or nil.
    static func checkOffer(_ b: [UInt8], key: [UInt8], uid: [UInt8], nonce: [UInt8]) -> UInt16? {
        guard b.count == offerSize, Array(b[0..<4]) == discoveryMagic, b[4] == version, b[5] == 2,
              Array(b[6..<12]) == uid, Array(b[12..<20]) == nonce,
              LegacyGlanceCrypto.constantTimeEqual(offerTag(key: key, Array(b[0..<22])), Array(b[22..<38])) else { return nil }
        let port = UInt16(b[20]) | UInt16(b[21]) << 8
        return port == 0 ? nil : port
    }

    static func offerTag(key: [UInt8], _ head: [UInt8]) -> [UInt8] {
        var h = LegacyGlanceCrypto.HMACSHA256(key: key)
        h.update(Array("glance offer".utf8))
        h.update(head)
        return Array(h.finalize().prefix(tagSize))
    }
}

/// One end of the encrypted link: the handshake that proves both ends hold
/// the pairing key, then records (`len:u16 | ChaCha20-Poly1305 ciphertext |
/// tag`) carrying the ordinary Glance byte stream. Bytes in through `push`,
/// bytes out through the returned `Output`. Not thread-safe; one owner.
final class LegacySecureChannel {
    enum Role: Sendable { case board, host }

    enum State: Equatable, Sendable {
        /// Waiting for the peer's handshake message.
        case handshaking
        /// Records flow.
        case open
        case failed(Failure)
    }

    enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        /// A handshake message that is not one.
        case protocolError
        /// The host does not know this board (or holds another key for it).
        case unknownBoard
        /// The host refused the connection (busy, rate limited).
        case refused
        /// A tag did not verify: the other end lacks the key, or the bytes were changed.
        case authentication
        /// A record with a bad length or tag: tampering, replay, reordering or loss.
        case badRecord

        var description: String {
            switch self {
            case .protocolError: return "not a Glance wireless handshake"
            case .unknownBoard: return "the host does not know this board"
            case .refused: return "the host refused the connection"
            case .authentication: return "pairing key check failed"
            case .badRecord: return "a record failed its check (damaged, replayed or out of order)"
            }
        }
    }

    /// What one `push` produced.
    struct Output {
        /// Bytes for the peer (handshake replies).
        var send: [UInt8] = []
        /// Plaintext from verified records, in order.
        var delivered: [UInt8] = []
    }

    let role: Role
    private(set) var state: State = .handshaking
    /// The board's uid (the host learns it from HELLO1).
    private(set) var uid: [UInt8] = []
    private(set) var recordsIn = 0
    private(set) var recordsOut = 0

    private var key: [UInt8] = []
    private var confirmKey: [UInt8] = []
    private var sendKey: [UInt8] = []
    private var recvKey: [UInt8] = []
    private var sendSeq: UInt64 = 0
    private var recvSeq: UInt64 = 0
    private var hello1: [UInt8] = []
    private var hello2: [UInt8] = []
    private var hostNonce: [UInt8] = []
    private var awaitingFinish = false
    private var rx: [UInt8] = []
    /// Host role: the pairing key of a board, by uid.
    private var lookup: (([UInt8]) -> [UInt8]?)?

    private init(role: Role) { self.role = role }

    /// Board role: returns the channel and HELLO1 to send.
    static func board(key: [UInt8], uid: [UInt8], nonce: [UInt8] = LegacyGlanceCrypto.secureRandomBytes(16)) -> (LegacySecureChannel, [UInt8]) {
        precondition(key.count == 32 && uid.count == 6 && nonce.count == 16)
        let c = LegacySecureChannel(role: .board)
        c.key = key
        c.uid = uid
        c.hello1 = LegacyWirelessWire.linkMagic + [LegacyWirelessWire.version, 0] + uid + LegacyWirelessWire.keyID(key) + nonce
        return (c, c.hello1)
    }

    /// Host role: waits for HELLO1; `lookup` gives the key for a uid.
    static func host(nonce: [UInt8] = LegacyGlanceCrypto.secureRandomBytes(16), lookup: @escaping ([UInt8]) -> [UInt8]?) -> LegacySecureChannel {
        precondition(nonce.count == 16)
        let c = LegacySecureChannel(role: .host)
        c.hostNonce = nonce
        c.lookup = lookup
        return c
    }

    /// Feeds bytes from the peer. After a failure, does nothing more; close
    /// the connection.
    @discardableResult
    func push(_ bytes: [UInt8]) -> Output {
        var out = Output()
        var i = 0
        while i < bytes.count {
            if case .failed = state { break }
            let need = wanted()
            let n = min(need - rx.count, bytes.count - i)
            rx += bytes[i..<(i + n)]
            i += n
            guard rx.count == need else { continue }
            if state == .open, need == 2 {
                let body = Int(rx[0]) | Int(rx[1]) << 8
                if body == 0 || body > LegacyWirelessWire.recordMax { fail(.badRecord); break }
                continue
            }
            let message = rx
            rx.removeAll(keepingCapacity: true)
            switch state {
            case .handshaking:
                if role == .board { boardGotHello2(message, &out) }
                else if awaitingFinish { hostGotFinish(message) }
                else { hostGotHello1(message, &out) }
            case .open:
                openRecord(message, &out)
            case .failed:
                break
            }
        }
        return out
    }

    /// Seals plaintext into records of up to 4096 bytes. Only when open.
    func seal(_ plaintext: [UInt8]) -> [UInt8] {
        guard state == .open else { return [] }
        var out = [UInt8]()
        out.reserveCapacity(plaintext.count + (plaintext.count / LegacyWirelessWire.recordMax + 1) * LegacyWirelessWire.recordOverhead)
        var at = 0
        while at < plaintext.count {
            let n = min(LegacyWirelessWire.recordMax, plaintext.count - at)
            let header: [UInt8] = [UInt8(n & 0xFF), UInt8(n >> 8)]
            var body = Array(plaintext[at..<(at + n)])
            let tag = LegacyGlanceCrypto.ChaChaPoly.seal(key: sendKey, nonce: LegacySecureChannel.nonce(sendSeq), aad: header, &body)
            sendSeq += 1
            recordsOut += 1
            out += header
            out += body
            out += tag
            at += n
        }
        return out
    }

    /// The failure, if any.
    var failure: Failure? {
        if case .failed(let f) = state { return f }
        return nil
    }

    // MARK: - Internals

    private func wanted() -> Int {
        switch state {
        case .handshaking:
            if role == .board { return LegacyWirelessWire.hello2Size }
            return awaitingFinish ? LegacyWirelessWire.finishSize : LegacyWirelessWire.hello1Size
        case .open:
            if rx.count < 2 { return 2 }
            return 2 + (Int(rx[0]) | Int(rx[1]) << 8) + LegacyWirelessWire.tagSize
        case .failed:
            return 0
        }
    }

    private func fail(_ f: Failure) {
        state = .failed(f)
        key = []; confirmKey = []; sendKey = []; recvKey = []
        rx = []
    }

    static func nonce(_ seq: UInt64) -> [UInt8] {
        [0, 0, 0, 0] + (0..<8).map { UInt8(truncatingIfNeeded: seq >> (8 * UInt64($0))) }
    }

    private func derive(boardNonce: [UInt8], hostNonce: [UInt8]) {
        let prk = LegacyGlanceCrypto.HKDF.extract(salt: boardNonce + hostNonce, ikm: key)
        let okm = LegacyGlanceCrypto.HKDF.expand(prk: prk, info: Array("glance wifi v1".utf8) + uid, count: 96)
        confirmKey = Array(okm[0..<32])
        let b2h = Array(okm[32..<64]), h2b = Array(okm[64..<96])
        sendKey = role == .board ? b2h : h2b
        recvKey = role == .board ? h2b : b2h
        sendSeq = 0
        recvSeq = 0
    }

    private func confirmTag(host: Bool) -> [UInt8] {
        var h = LegacyGlanceCrypto.HMACSHA256(key: confirmKey)
        if host {
            h.update(Array("host".utf8))
            h.update(hello1)
            h.update(Array(hello2.prefix(LegacyWirelessWire.hello2Size - LegacyWirelessWire.tagSize)))
        } else {
            h.update(Array("board".utf8))
            h.update(hello1)
            h.update(hello2)
        }
        return Array(h.finalize().prefix(LegacyWirelessWire.tagSize))
    }

    private func boardGotHello2(_ m: [UInt8], _ out: inout Output) {
        guard Array(m[0..<4]) == LegacyWirelessWire.linkMagic, m[4] == LegacyWirelessWire.version else { return fail(.protocolError) }
        if m[5] == 1 { return fail(.unknownBoard) }
        guard m[5] == 0 else { return fail(.refused) }
        hello2 = m
        derive(boardNonce: Array(hello1[16..<32]), hostNonce: Array(m[6..<22]))
        guard LegacyGlanceCrypto.constantTimeEqual(confirmTag(host: true), Array(m[22..<38])) else { return fail(.authentication) }
        out.send += confirmTag(host: false)
        state = .open
    }

    private func hostGotHello1(_ m: [UInt8], _ out: inout Output) {
        guard Array(m[0..<4]) == LegacyWirelessWire.linkMagic, m[4] == LegacyWirelessWire.version else { return fail(.protocolError) }
        hello1 = m
        uid = Array(m[6..<12])
        var reply = LegacyWirelessWire.linkMagic + [LegacyWirelessWire.version, 0] + hostNonce
        guard let k = lookup?(uid), k.count == 32, LegacyGlanceCrypto.constantTimeEqual(LegacyWirelessWire.keyID(k), Array(m[12..<16])) else {
            reply[5] = 1
            out.send += reply + [UInt8](repeating: 0, count: LegacyWirelessWire.tagSize)
            return fail(.unknownBoard)
        }
        key = k
        hello2 = reply + [UInt8](repeating: 0, count: LegacyWirelessWire.tagSize)
        derive(boardNonce: Array(m[16..<32]), hostNonce: hostNonce)
        let tag = confirmTag(host: true)
        hello2 = reply + tag
        out.send += hello2
        awaitingFinish = true
    }

    private func hostGotFinish(_ m: [UInt8]) {
        guard LegacyGlanceCrypto.constantTimeEqual(confirmTag(host: false), m) else { return fail(.authentication) }
        awaitingFinish = false
        state = .open
    }

    private func openRecord(_ m: [UInt8], _ out: inout Output) {
        let n = m.count - 2 - LegacyWirelessWire.tagSize
        var body = Array(m[2..<(2 + n)])
        guard LegacyGlanceCrypto.ChaChaPoly.open(key: recvKey, nonce: LegacySecureChannel.nonce(recvSeq), aad: Array(m[0..<2]), &body,
                                           tag: Array(m[(2 + n)...])) else { return fail(.badRecord) }
        recvSeq += 1
        recordsIn += 1
        out.delivered += body
    }
}
