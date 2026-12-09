import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl
import GlanceScreens

/// One printer in the `printers` list of Glance's configuration file:
///
///     { "name": "X1C", "kind": "bambu", "host": "192.0.2.50",
///       "serial": "01S00A000000000",
///       "accessCode": "${file:~/.config/glance/printers/x1c.code}",
///       "pin": "sha256:…" }
///
/// The access code is a secret: it lives in its own file readable only by
/// the user and the configuration only points at it. `glancectl printer
/// add` writes both.
public struct PrinterSettings: Equatable, Sendable {
    /// Shown on the page; also how commands name the printer.
    public var name: String
    /// The make. Only `bambu` exists.
    public var kind = "bambu"
    /// Address on the local network.
    public var host: String
    public var port = 8883
    /// The serial number: part of the topic names.
    public var serial: String
    /// Where the access code is: `${file:path}` or `${env:NAME}`.
    public var accessCode: String
    /// The fingerprint of the printer's certificate, remembered at setup.
    public var pin: String?
    /// Fields this version does not know, kept so saving does not drop them.
    public var extra: [String: JSONValue] = [:]

    public init(name: String, host: String, serial: String, accessCode: String, pin: String? = nil) {
        self.name = name
        self.host = host
        self.serial = serial
        self.accessCode = accessCode
        self.pin = pin
    }

    /// Stable id for pages and commands: the name in lowercase, with
    /// anything but letters and digits as dashes.
    public var id: String { PrinterSettings.slug(name) }

    public static func slug(_ name: String) -> String {
        var out = ""
        for ch in name.lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber { out.append(ch) } else if out.last != "-" { out.append("-") }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "printer" : trimmed
    }

    /// The access code itself, read now. Empty when its file is missing.
    public func resolveAccessCode() -> String {
        DeckSecrets.expand(accessCode).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the code is kept out of the configuration, as it should be.
    public var keepsCodeOutOfConfig: Bool { accessCode.hasPrefix("${") }

    // MARK: JSON

    public init?(json: JSONValue) {
        guard var o = json.object else { return nil }
        func take(_ key: String) -> JSONValue? { o.removeValue(forKey: key) }
        guard let host = take("host")?.string, !host.isEmpty, let serial = take("serial")?.string, !serial.isEmpty else { return nil }
        self.host = host
        self.serial = serial
        name = take("name")?.string ?? ""
        if name.isEmpty { name = serial }
        if let k = take("kind")?.string, !k.isEmpty { kind = k.lowercased() }
        if let p = take("port")?.int, p > 0, p < 65536 { port = p }
        accessCode = take("accessCode")?.string ?? ""
        if let p = take("pin")?.string, !p.isEmpty { pin = p }
        extra = o
    }

    public var json: JSONValue {
        var o = extra
        o["name"] = .string(name)
        o["kind"] = .string(kind)
        o["host"] = .string(host)
        if port != 8883 { o["port"] = JSONValue(port) }
        o["serial"] = .string(serial)
        o["accessCode"] = .string(accessCode)
        if let pin { o["pin"] = .string(pin) }
        return .object(o)
    }

    /// The `printers` list of a configuration document; entries that are
    /// not printers are skipped.
    public static func list(from value: JSONValue?) -> [PrinterSettings] {
        var seen = Set<String>()
        return (value?.array ?? []).compactMap { PrinterSettings(json: $0) }.filter { seen.insert($0.id).inserted }
    }
}

/// Reading and changing the `printers` list in Glance's configuration file
/// when no engine is running to ask, and keeping access codes in their own
/// files.
public enum PrinterFiles {
    /// `$GLANCE_CONFIG`, else `$XDG_CONFIG_HOME/glance/config.json`, else
    /// `~/.config/glance/config.json`: the engine's own rule.
    public static var configURL: URL {
        let env = ProcessInfo.processInfo.environment
        if let p = env["GLANCE_CONFIG"], !p.isEmpty { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        #if os(Windows)
        return WindowsFolders.config(env).appendingPathComponent("config.json")
        #else
        if let x = env["XDG_CONFIG_HOME"], !x.isEmpty { return URL(fileURLWithPath: x).appendingPathComponent("glance/config.json") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/glance/config.json")
        #endif
    }

    public static func load(from url: URL) throws -> [PrinterSettings] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [] }
        return PrinterSettings.list(from: try JSONValue.parse(data)["printers"])
    }

    /// Replaces the `printers` list and leaves every other setting as it is.
    public static func save(_ printers: [PrinterSettings], to url: URL) throws {
        var document: [String: JSONValue] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            if !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
                guard let o = try JSONValue.parse(data).object else { throw CocoaError(.fileReadCorruptFile) }
                document = o
            }
        }
        document["printers"] = .array(printers.map(\.json))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let any = try JSONSerialization.jsonObject(with: Data(JSONValue.object(document).serialized().utf8))
        var text = try JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        text.append(0x0A)
        try text.write(to: url, options: .atomic)
    }

    /// Where a printer's access code is kept: `printers/<id>.code` next to
    /// the configuration file.
    public static func codeURL(for id: String, config: URL) -> URL {
        config.deletingLastPathComponent().appendingPathComponent("printers").appendingPathComponent(id + ".code")
    }

    /// Writes the access code to its own file, readable by the user only,
    /// and returns the `${file:…}` reference that goes in the configuration.
    @discardableResult
    public static func storeCode(_ code: String, at url: URL) throws -> String {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Created empty with the right mode first, so the code is never on
        // disk under a wider one.
        _ = FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((code + "\n").utf8))
        return "${file:" + abbreviate(url.path) + "}"
    }

    /// `/home/me/x` as `~/x`, so a configuration can move between machines.
    /// Only when reading it back gives the same file: where `$HOME` and the
    /// account's home folder differ, the two ends disagree about `~`.
    public static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path.hasPrefix(home + "/") else { return path }
        let short = "~" + path.dropFirst(home.count)
        return (short as NSString).expandingTildeInPath == path ? short : path
    }
}
