import Foundation
import XCTest

#if canImport(Security) && !os(Linux)
import Security
#endif

/// A self-signed certificate and its key, made when the tests run with the
/// system's `openssl` command: nothing a real printer or person owns, and
/// nothing kept in the repository.
final class TestCertificate: @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    let folder: URL
    let certificate: URL
    let key: URL
    /// `sha256:<hex>` as the `openssl` command prints it, so the fingerprint
    /// the client reports is checked against a second implementation.
    let fingerprint: String

    /// Made once per name and shared by every test (a key takes a moment).
    static func named(_ name: String) throws -> TestCertificate {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let made = cache[name] { return made }
        let new = try TestCertificate(commonName: name)
        cache[name] = new
        return new
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: TestCertificate] = [:]

    init(commonName: String) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glance-printer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        certificate = folder.appendingPathComponent("cert.pem")
        key = folder.appendingPathComponent("key.pem")
        _ = try TestCertificate.openssl([
            "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=\(commonName)",
            "-keyout", key.path, "-out", certificate.path,
        ])
        // "sha256 Fingerprint=AB:CD:…" (the label's case differs between versions).
        let line = try TestCertificate.openssl(["x509", "-in", certificate.path, "-noout", "-fingerprint", "-sha256"])
        guard let equals = line.firstIndex(of: "=") else { throw Failure(description: "openssl printed no fingerprint: \(line)") }
        let hex = line[line.index(after: equals)...].lowercased().filter { $0.isHexDigit }
        guard hex.count == 64 else { throw Failure(description: "openssl printed an odd fingerprint: \(line)") }
        fingerprint = "sha256:" + hex
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Runs the system's `openssl` and returns what it printed.
    static func openssl(_ arguments: [String]) throws -> String {
        let process = Process()
        #if os(Windows)
        // Windows has none of its own; Git for Windows brings one (its
        // native build, which takes `-subj /CN=…` as written).
        let candidates = [HostSearchPathForTests.find("openssl.exe"),
                          "C:\\Program Files\\Git\\mingw64\\bin\\openssl.exe", "C:\\Program Files\\Git\\usr\\bin\\openssl.exe"]
        guard let found = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw XCTSkip("the openssl command (Git for Windows has one) is needed to make a test certificate")
        }
        process.executableURL = URL(fileURLWithPath: found)
        process.arguments = arguments
        #else
        // The system's own first: on macOS that is the one whose PKCS#12
        // files the Security framework reads.
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl") {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["openssl"] + arguments
        }
        #endif
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw Failure(description: "the openssl command is needed to make a test certificate and could not be run: \(error)")
        }
        let printed = out.fileHandleForReading.readDataToEndOfFile()
        let complaint = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "openssl \(arguments.first ?? "") failed: " + String(decoding: complaint, as: UTF8.self))
        }
        return String(decoding: printed, as: UTF8.self)
    }

    #if canImport(Security) && !os(Linux)
    /// The certificate and key as the identity a Network.framework listener
    /// presents. Kept in memory: nothing is added to a keychain.
    func identity() throws -> SecIdentity {
        let bundle = folder.appendingPathComponent("identity.p12")
        let password = "glance-test"
        _ = try TestCertificate.openssl([
            "pkcs12", "-export", "-inkey", key.path, "-in", certificate.path, "-out", bundle.path, "-passout", "pass:" + password,
        ])
        let data = try Data(contentsOf: bundle)
        let options: [String: Any] = [kSecImportExportPassphrase as String: password, kSecImportToMemoryOnly as String: true]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first, let found = first[kSecImportItemIdentity as String] else {
            let words = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "status \(status)"
            throw Failure(description: "the test identity could not be read from its PKCS#12 file: \(words)")
        }
        // The dictionary's value is typed Any; the key promises an identity.
        return found as! SecIdentity
    }
    #endif
}
