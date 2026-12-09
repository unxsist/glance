import Foundation

#if canImport(CryptoKit)
import CryptoKit
#elseif os(Windows)
import WinSDK
#elseif canImport(COpenSSL)
import COpenSSL
#else
#error("The Wi-Fi link needs the system's crypto library: CryptoKit (macOS), OpenSSL's libcrypto (Linux) or CNG (Windows)")
#endif

/// The cryptography of the wireless link (docs/wireless.md): HMAC-SHA256,
/// HKDF-SHA256 (RFC 5869) and ChaCha20-Poly1305 (RFC 8439), computed by the
/// system's own crypto library. Nothing here implements a primitive:
///
/// - macOS: CryptoKit.
/// - Linux: OpenSSL's libcrypto (`COpenSSL`, which the printer page also
///   uses for TLS).
/// - Windows: CNG (bcrypt). Its ChaCha20-Poly1305 arrived with Windows build
///   20142 (Windows 11, Windows Server 2022); older Windows has no Wi-Fi
///   boards, and `unavailableReason` says so.
///
/// The board makes the same calls to Mbed TLS
/// (firmware/lib/glance_net/src/gn_crypto.c).
///
/// The functions do not throw: a library that fails here is out of memory
/// or missing an algorithm, which `unavailableReason` (checked before any
/// Wi-Fi starts) reports. They trap with the reason if called anyway.
public enum GlanceCrypto {
    /// The library doing the work, for logs and `glance-proto crypto-backend`.
    public static var backend: String { Backend.name }

    /// Nil when Wi-Fi crypto works here. Otherwise why not, in words for
    /// the person: an old Windows, or a library that failed its known-answer
    /// check (RFC 4231, RFC 5869 and RFC 8439 vectors, run once).
    public static let unavailableReason: String? = {
        if let missing = Backend.missing { return missing }
        let hmac = Backend.hmac(key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))
        let okm = Backend.hkdf(ikm: [UInt8](repeating: 0x0b, count: 22), salt: Array(0...12), info: Array(0xf0...0xf9), count: 42)
        let key = (0..<32).map { UInt8(0x80 + $0) }
        let nonce: [UInt8] = [7, 0, 0, 0, 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47]
        let aad: [UInt8] = [0x50, 0x51, 0x52, 0x53, 0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7]
        let text = Array("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".utf8)
        let sealed = Backend.seal(key: key, nonce: nonce, aad: aad, text)
        var opened: [UInt8]?
        if let s = sealed, case .plaintext(let p) = Backend.open(key: key, nonce: nonce, aad: aad, ciphertext: s.ciphertext, tag: s.tag) {
            opened = p
        }
        let good = hmac.map(hex) == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
            && okm.map(hex) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
            && sealed.map { hex(Array($0.ciphertext.prefix(16))) + hex($0.tag) }
                == "d31a8d34648e60db7b86afbc53ef7ec21ae10b594f09e26a7e902ecbd0600691"
            && opened == text
            && Backend.equal([1, 2, 3], [1, 2, 3]) && !Backend.equal([1, 2, 3], [1, 2, 4])
        return good ? nil : "the system's crypto library (\(Backend.name)) failed its known-answer check"
    }()

    /// HMAC-SHA256 (RFC 2104): 32 bytes.
    public static func hmacSHA256(key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        guard let mac = Backend.hmac(key: key, data) else { failed("HMAC-SHA256") }
        return mac
    }

    /// HKDF-SHA256 (RFC 5869), extract then expand. An empty salt means
    /// 32 zero bytes, as the RFC says. `ikm` not empty, `count` at most
    /// 255 * 32.
    public static func hkdfSHA256(ikm: [UInt8], salt: [UInt8], info: [UInt8], count: Int) -> [UInt8] {
        precondition(!ikm.isEmpty && count > 0 && count <= 255 * 32, "HKDF input key or output length")
        guard let okm = Backend.hkdf(ikm: ikm, salt: salt, info: info, count: count) else { failed("HKDF-SHA256") }
        return okm
    }

    /// AEAD_CHACHA20_POLY1305 (RFC 8439): the ciphertext (as long as the
    /// plaintext) and the 16-byte tag.
    public static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], _ plaintext: [UInt8]) -> (ciphertext: [UInt8], tag: [UInt8]) {
        precondition(key.count == 32 && nonce.count == 12, "ChaCha20-Poly1305 key or nonce size")
        guard let sealed = Backend.seal(key: key, nonce: nonce, aad: aad, plaintext) else { failed("ChaCha20-Poly1305") }
        return sealed
    }

    /// The plaintext if the tag verifies, else nil. The library compares
    /// the tag in constant time; no byte of a refused message comes back.
    public static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: [UInt8], tag: [UInt8]) -> [UInt8]? {
        precondition(key.count == 32 && nonce.count == 12, "ChaCha20-Poly1305 key or nonce size")
        guard tag.count == 16 else { return nil }
        switch Backend.open(key: key, nonce: nonce, aad: aad, ciphertext: ciphertext, tag: tag) {
        case .plaintext(let p): return p
        case .refused: return nil
        case .error: failed("ChaCha20-Poly1305")
        }
    }

    /// True when both hold the same bytes, in time that depends only on the
    /// length (the library's comparison: timingsafe_bcmp on macOS,
    /// CRYPTO_memcmp on Linux; CNG has none, so Windows ORs the XOR of
    /// every byte).
    public static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        return Backend.equal(a, b)
    }

    /// Bytes from the system's cryptographic random source
    /// (`SystemRandomNumberGenerator`: arc4random on macOS, getrandom on
    /// Linux, BCryptGenRandom on Windows).
    public static func secureRandomBytes(_ count: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        var out = [UInt8]()
        out.reserveCapacity(count + 7)
        while out.count < count {
            let v = g.next()
            for i in 0..<8 { out.append(UInt8(truncatingIfNeeded: v >> (8 * UInt64(i)))) }
        }
        return Array(out.prefix(count))
    }

    private static func failed(_ what: String) -> Never {
        fatalError("GlanceCrypto: \(Backend.name) could not compute \(what)\(unavailableReason.map { ": \($0)" } ?? "")")
    }

    private static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
}

/// What a backend's `open` found.
private enum Opened {
    case plaintext([UInt8])
    /// The tag did not verify.
    case refused
    /// The library failed.
    case error
}

#if canImport(CryptoKit)

private enum Backend {
    static let name = "CryptoKit"
    static let missing: String? = nil

    static func hmac(key: [UInt8], _ data: [UInt8]) -> [UInt8]? {
        Array(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    static func hkdf(ikm: [UInt8], salt: [UInt8], info: [UInt8], count: Int) -> [UInt8]? {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info, outputByteCount: count)
        return key.withUnsafeBytes { Array($0) }
    }

    static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], _ plaintext: [UInt8]) -> (ciphertext: [UInt8], tag: [UInt8])? {
        guard let n = try? ChaChaPoly.Nonce(data: nonce),
              let box = try? ChaChaPoly.seal(plaintext, using: SymmetricKey(data: key), nonce: n, authenticating: aad) else { return nil }
        return (Array(box.ciphertext), Array(box.tag))
    }

    static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: [UInt8], tag: [UInt8]) -> Opened {
        guard let n = try? ChaChaPoly.Nonce(data: nonce),
              let box = try? ChaChaPoly.SealedBox(nonce: n, ciphertext: ciphertext, tag: tag) else { return .error }
        do {
            return .plaintext(Array(try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: aad)))
        } catch CryptoKitError.authenticationFailure {
            return .refused
        } catch {
            return .error
        }
    }

    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.withUnsafeBytes { pa in b.withUnsafeBytes { pb in timingsafe_bcmp(pa.baseAddress, pb.baseAddress, pa.count) == 0 } }
    }
}

#elseif os(Windows)

/// CNG through bcrypt.dll. Algorithm handles are opened once and shared:
/// CNG allows that across threads.
private enum Backend {
    static let name = "Windows CNG"

    private static let hmacAlgorithm = provider("SHA256", flags: 0x0000_0008) // BCRYPT_ALG_HANDLE_HMAC_FLAG
    private static let hkdfAlgorithm = provider("HKDF")
    private static let aeadAlgorithm = provider("CHACHA20_POLY1305")

    static var missing: String? {
        if hmacAlgorithm == nil { return "Windows CNG offers no HMAC-SHA256 here" }
        if hkdfAlgorithm == nil { return "Wi-Fi boards need Windows 10 version 1803 or later (HKDF in Windows CNG)" }
        if aeadAlgorithm == nil {
            return "Wi-Fi boards need Windows 11 or Windows Server 2022: ChaCha20-Poly1305 arrived in Windows CNG with build 20142"
        }
        return nil
    }

    private static func provider(_ id: String, flags: ULONG = 0) -> BCRYPT_ALG_HANDLE? {
        var handle: BCRYPT_ALG_HANDLE?
        let status = id.withCString(encodedAs: UTF16.self) { BCryptOpenAlgorithmProvider(&handle, $0, nil, flags) }
        return status >= 0 ? handle : nil
    }

    private static func symmetricKey(_ algorithm: BCRYPT_ALG_HANDLE, _ secret: [UInt8]) -> BCRYPT_KEY_HANDLE? {
        var key: BCRYPT_KEY_HANDLE?
        var s = secret
        let status = s.withUnsafeMutableBufferPointer {
            BCryptGenerateSymmetricKey(algorithm, &key, nil, 0, $0.baseAddress, ULONG($0.count), 0)
        }
        return status >= 0 ? key : nil
    }

    private static func setProperty(_ object: BCRYPT_HANDLE, _ name: String, _ value: [UInt8]) -> Bool {
        var v = value
        return name.withCString(encodedAs: UTF16.self) { property in
            v.withUnsafeMutableBufferPointer { BCryptSetProperty(object, property, $0.baseAddress, ULONG($0.count), 0) }
        } >= 0
    }

    static func hmac(key: [UInt8], _ data: [UInt8]) -> [UInt8]? {
        guard let algorithm = hmacAlgorithm else { return nil }
        // RFC 2104 pads a short key with zeros, so 64 zero bytes are the
        // empty key; CNG wants a key of at least one byte.
        var secret = key.isEmpty ? [UInt8](repeating: 0, count: 64) : key
        var hash: BCRYPT_HASH_HANDLE?
        let created = secret.withUnsafeMutableBufferPointer {
            BCryptCreateHash(algorithm, &hash, nil, 0, $0.baseAddress, ULONG($0.count), 0)
        }
        guard created >= 0, let hash else { return nil }
        defer { BCryptDestroyHash(hash) }
        var input = data
        if !input.isEmpty {
            let hashed = input.withUnsafeMutableBufferPointer { BCryptHashData(hash, $0.baseAddress, ULONG($0.count), 0) }
            guard hashed >= 0 else { return nil }
        }
        var out = [UInt8](repeating: 0, count: 32)
        guard out.withUnsafeMutableBufferPointer({ BCryptFinishHash(hash, $0.baseAddress, 32, 0) }) >= 0 else { return nil }
        return out
    }

    static func hkdf(ikm: [UInt8], salt: [UInt8], info: [UInt8], count: Int) -> [UInt8]? {
        guard let algorithm = hkdfAlgorithm, let key = symmetricKey(algorithm, ikm) else { return nil }
        defer { BCryptDestroyKey(key) }
        let sha256 = Array("SHA256".utf16) + [0] // BCRYPT_SHA256_ALGORITHM with its terminator
        let hashName = sha256.withUnsafeBytes { Array($0) }
        // RFC 5869: no salt is HashLen zeros.
        guard setProperty(key, "HkdfHashAlgorithm", hashName),
              setProperty(key, "HkdfSaltAndFinalize", salt.isEmpty ? [UInt8](repeating: 0, count: 32) : salt) else { return nil }
        var out = [UInt8](repeating: 0, count: count)
        var written: ULONG = 0
        var infoBytes = info.isEmpty ? [0] : info
        let status: NTSTATUS = infoBytes.withUnsafeMutableBytes { ip in
            var buffer = BCryptBuffer(cbBuffer: ULONG(info.count), BufferType: 0x14 /* KDF_HKDF_INFO */, pvBuffer: ip.baseAddress)
            return withUnsafeMutablePointer(to: &buffer) { bp in
                var list = BCryptBufferDesc(ulVersion: 0 /* BCRYPTBUFFER_VERSION */, cBuffers: 1, pBuffers: bp)
                return withUnsafeMutablePointer(to: &list) { lp in
                    out.withUnsafeMutableBufferPointer { op in
                        BCryptKeyDerivation(key, info.isEmpty ? nil : lp, op.baseAddress, ULONG(op.count), &written, 0)
                    }
                }
            }
        }
        guard status >= 0, Int(written) == count else { return nil }
        return out
    }

    /// Runs `body` with a BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO for these buffers.
    private static func withAuthInfo<R>(_ nonce: inout [UInt8], _ aad: inout [UInt8], _ tag: inout [UInt8],
                                        _ body: (UnsafeMutableRawPointer) -> R) -> R {
        nonce.withUnsafeMutableBufferPointer { np in
            aad.withUnsafeMutableBufferPointer { ap in
                tag.withUnsafeMutableBufferPointer { tp in
                    var info = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO()
                    info.cbSize = ULONG(MemoryLayout<BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO>.size)
                    info.dwInfoVersion = 1 // BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION
                    info.pbNonce = np.baseAddress
                    info.cbNonce = ULONG(np.count)
                    info.pbAuthData = ap.isEmpty ? nil : ap.baseAddress
                    info.cbAuthData = ULONG(ap.count)
                    info.pbTag = tp.baseAddress
                    info.cbTag = ULONG(tp.count)
                    return withUnsafeMutablePointer(to: &info) { body(UnsafeMutableRawPointer($0)) }
                }
            }
        }
    }

    static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], _ plaintext: [UInt8]) -> (ciphertext: [UInt8], tag: [UInt8])? {
        guard let algorithm = aeadAlgorithm, let k = symmetricKey(algorithm, key) else { return nil }
        defer { BCryptDestroyKey(k) }
        var n = nonce, a = aad, tag = [UInt8](repeating: 0, count: 16)
        var input = plaintext.isEmpty ? [0] : plaintext // a buffer even for no data
        var output = [UInt8](repeating: 0, count: input.count)
        var written: ULONG = 0
        let status: NTSTATUS = withAuthInfo(&n, &a, &tag) { info in
            input.withUnsafeMutableBufferPointer { ip in
                output.withUnsafeMutableBufferPointer { op in
                    BCryptEncrypt(k, ip.baseAddress, ULONG(plaintext.count), info, nil, 0, op.baseAddress, ULONG(plaintext.count), &written, 0)
                }
            }
        }
        guard status >= 0, Int(written) == plaintext.count else { return nil }
        return (Array(output.prefix(plaintext.count)), tag)
    }

    static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: [UInt8], tag: [UInt8]) -> Opened {
        guard let algorithm = aeadAlgorithm, let k = symmetricKey(algorithm, key) else { return .error }
        defer { BCryptDestroyKey(k) }
        var n = nonce, a = aad, t = tag
        var input = ciphertext.isEmpty ? [0] : ciphertext
        var output = [UInt8](repeating: 0, count: input.count)
        var written: ULONG = 0
        let status: NTSTATUS = withAuthInfo(&n, &a, &t) { info in
            input.withUnsafeMutableBufferPointer { ip in
                output.withUnsafeMutableBufferPointer { op in
                    BCryptDecrypt(k, ip.baseAddress, ULONG(ciphertext.count), info, nil, 0, op.baseAddress, ULONG(ciphertext.count), &written, 0)
                }
            }
        }
        if status == NTSTATUS(bitPattern: 0xC000_A002) { return .refused } // STATUS_AUTH_TAG_MISMATCH
        guard status >= 0, Int(written) == ciphertext.count else { return .error }
        return .plaintext(Array(output.prefix(ciphertext.count)))
    }

    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        // CNG has no comparison function: OR together the XOR of every
        // byte, so no branch depends on the data.
        var d: UInt8 = 0
        for i in 0..<a.count { d |= a[i] ^ b[i] }
        return d == 0
    }
}

#else

/// OpenSSL's libcrypto, through the C glue in COpenSSL/shim.h.
private enum Backend {
    /// "OpenSSL 3.x.y", without the release date.
    static let name = String(cString: OpenSSL_version(OPENSSL_VERSION)).split(separator: " ").prefix(2).joined(separator: " ")
    /// An OpenSSL without ChaCha20-Poly1305 (FIPS mode) fails the
    /// known-answer check instead.
    static let missing: String? = nil

    static func hmac(key: [UInt8], _ data: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: 32)
        let ok = key.withUnsafeBufferPointer { k in
            data.withUnsafeBufferPointer { d in
                out.withUnsafeMutableBufferPointer { glance_hmac_sha256(k.baseAddress, k.count, d.baseAddress, d.count, $0.baseAddress) }
            }
        }
        return ok == 1 ? out : nil
    }

    static func hkdf(ikm: [UInt8], salt: [UInt8], info: [UInt8], count: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count)
        let ok = ikm.withUnsafeBufferPointer { i in
            salt.withUnsafeBufferPointer { s in
                info.withUnsafeBufferPointer { f in
                    out.withUnsafeMutableBufferPointer {
                        glance_hkdf_sha256(i.baseAddress, i.count, s.baseAddress, s.count, f.baseAddress, f.count, $0.baseAddress, $0.count)
                    }
                }
            }
        }
        return ok == 1 ? out : nil
    }

    static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], _ plaintext: [UInt8]) -> (ciphertext: [UInt8], tag: [UInt8])? {
        var out = [UInt8](repeating: 0, count: plaintext.count), tag = [UInt8](repeating: 0, count: 16)
        let ok = key.withUnsafeBufferPointer { k in
            nonce.withUnsafeBufferPointer { n in
                aad.withUnsafeBufferPointer { a in
                    plaintext.withUnsafeBufferPointer { p in
                        out.withUnsafeMutableBufferPointer { o in
                            tag.withUnsafeMutableBufferPointer { t in
                                glance_chachapoly_seal(k.baseAddress, n.baseAddress, a.baseAddress, a.count, p.baseAddress, p.count,
                                                       o.baseAddress, t.baseAddress)
                            }
                        }
                    }
                }
            }
        }
        return ok == 1 ? (out, tag) : nil
    }

    static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: [UInt8], tag: [UInt8]) -> Opened {
        var out = [UInt8](repeating: 0, count: ciphertext.count)
        let result = key.withUnsafeBufferPointer { k in
            nonce.withUnsafeBufferPointer { n in
                aad.withUnsafeBufferPointer { a in
                    ciphertext.withUnsafeBufferPointer { c in
                        tag.withUnsafeBufferPointer { t in
                            out.withUnsafeMutableBufferPointer { o in
                                glance_chachapoly_open(k.baseAddress, n.baseAddress, a.baseAddress, a.count, c.baseAddress, c.count,
                                                       t.baseAddress, o.baseAddress)
                            }
                        }
                    }
                }
            }
        }
        switch result {
        case 1: return .plaintext(out)
        case 0: return .refused
        default: return .error
        }
    }

    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.withUnsafeBytes { pa in b.withUnsafeBytes { pb in CRYPTO_memcmp(pa.baseAddress, pb.baseAddress, pa.count) == 0 } }
    }
}

#endif
