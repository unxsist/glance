import Foundation
import GlanceControl
import GlanceCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Setting up Home Assistant keys from the command line (`glancectl home`):
/// checking a token, listing entities, keeping the token in its own file
/// and writing keys into deck.json. The token is handed in by the caller,
/// goes into a request header and into the token file, and nowhere else:
/// not into deck.json, an error text or a log.
public enum HomeSetup {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// One entity of the instance.
    public struct Entity: Equatable, Sendable {
        public var id: String
        public var state: String
        public var name: String?
        public var unit: String?
    }

    // MARK: Asking the instance

    /// One GET with the bearer token; the caller waits for it.
    static func get(_ address: String, token: String, timeout: TimeInterval) -> (status: Int?, body: Data, error: String?) {
        guard let url = URL(string: address) else { return (nil, Data(), "not an address") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(HomeAssistant.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        #if os(Windows)
        // There a request is timed by its session's limit (60 s by default),
        // and a refused connection is only noticed when that runs out.
        configuration.timeoutIntervalForRequest = timeout
        #endif
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        session.dataTask(with: request) { data, response, error in
            if let error {
                let ns = error as NSError
                box.set((nil, Data(), ns.code == NSURLErrorTimedOut ? "no answer within \(Int(timeout)) seconds" : ns.localizedDescription))
            } else {
                box.set(((response as? HTTPURLResponse)?.statusCode, data ?? Data(), nil))
            }
            done.signal()
        }.resume()
        done.wait()
        return box.value
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: (status: Int?, body: Data, error: String?) = (nil, Data(), "no answer")
        func set(_ v: (status: Int?, body: Data, error: String?)) { lock.lock(); stored = v; lock.unlock() }
        var value: (status: Int?, body: Data, error: String?) { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private static func failure(_ r: (status: Int?, body: Data, error: String?), url: String) -> Failure? {
        if let error = r.error { return Failure("cannot reach \(url): \(error)") }
        guard let status = r.status else { return Failure("cannot reach \(url)") }
        switch status {
        case 200..<300: return nil
        case 401, 403: return Failure("Home Assistant at \(url) refused the token. Make a long-lived access token under your profile, Security, and try again.")
        case 404: return Failure("\(url) answers, but not as Home Assistant's API (404). Is that the address you open Home Assistant at, with its port?")
        default: return Failure("\(url) answered HTTP \(status)")
        }
    }

    /// Asks `GET /api/` whether the token is one of the instance's. Returns
    /// the instance's message (`API running.`).
    @discardableResult
    public static func check(url: String, token: String, timeout: TimeInterval = 8) throws -> String {
        let r = get(url + "/api/", token: token, timeout: timeout)
        if let failed = failure(r, url: url) { throw failed }
        guard let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any], let message = o["message"] as? String else {
            throw Failure("\(url) answers, but not as Home Assistant's API. Is that the address you open Home Assistant at, with its port?")
        }
        return message
    }

    /// Every entity (`GET /api/states`), by id.
    public static func entities(url: String, token: String, timeout: TimeInterval = 15) throws -> [Entity] {
        let r = get(url + "/api/states", token: token, timeout: timeout)
        if let failed = failure(r, url: url) { throw failed }
        guard let list = (try? JSONSerialization.jsonObject(with: r.body)) as? [[String: Any]] else {
            throw Failure("\(url) did not answer with a list of entities")
        }
        return list.compactMap(entity).sorted { $0.id < $1.id }
    }

    /// One entity (`GET /api/states/<id>`); nil when the instance has none of that id.
    public static func entity(_ id: String, url: String, token: String, timeout: TimeInterval = 8) throws -> Entity? {
        let r = get(url + "/api/states/" + id, token: token, timeout: timeout)
        if r.status == 404 { return nil }
        if let failed = failure(r, url: url) { throw failed }
        guard let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any], let found = entity(o) else {
            throw Failure("\(url) did not answer with an entity for \(id)")
        }
        return found
    }

    static func entity(_ o: [String: Any]) -> Entity? {
        guard let id = o["entity_id"] as? String, let state = o["state"] as? String else { return nil }
        let attributes = o["attributes"] as? [String: Any]
        return Entity(id: id, state: state, name: attributes?["friendly_name"] as? String, unit: attributes?["unit_of_measurement"] as? String)
    }

    /// Entities whose id or name contains `filter` (any case); all of them without one.
    public static func matching(_ entities: [Entity], _ filter: String?) -> [Entity] {
        guard let filter = filter?.lowercased(), !filter.isEmpty else { return entities }
        return entities.filter { $0.id.contains(filter) || ($0.name?.lowercased().contains(filter) ?? false) }
    }

    /// What a key for this entity does on a tap, in a few words, for the list.
    public static func tapWords(_ id: String) -> String {
        let kind = HomeKind(entity: id)
        if let service = kind.tapService(id) { return String(service.drop { $0 != "." }.dropFirst()).replacingOccurrences(of: "_", with: " ") }
        return kind.servicesByState.isEmpty ? "shows its state" : "hold: " + kind.servicesByState.map { String($0.drop { $0 != "." }.dropFirst()) }.joined(separator: " / ").replacingOccurrences(of: "alarm_", with: "").replacingOccurrences(of: "_", with: " ")
    }

    // MARK: The token file

    /// Writes the token to its own file, readable by the user only, and
    /// returns the `${file:…}` reference that goes into deck.json.
    public static func storeToken(_ token: String, at url: URL) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Made empty with the right mode first, so the token is never on
        // disk under a wider one.
        #if os(Windows)
        // There the access list does it: this user, SYSTEM and Administrators.
        if !fm.fileExists(atPath: url.path) {
            if let problem = Win32.createPrivateFile(url.path, Data()) { throw Failure("cannot write \(url.path): \(problem)") }
        } else if let problem = Win32.makePrivate(url.path) {
            throw Failure("cannot make \(url.path) private: \(problem)")
        }
        #else
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Failure("cannot write \(url.path)") }
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((token + "\n").utf8))
        return "${file:" + abbreviated(url.path) + "}"
    }

    /// `/home/me/x` as `~/x`, when reading that back gives the same file.
    static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path.hasPrefix(home + "/") else { return path }
        let short = "~" + path.dropFirst(home.count)
        return (short as NSString).expandingTildeInPath == path ? short : path
    }

    // MARK: deck.json

    /// The deck file's text as an editor; the built-in deck when there is
    /// no file yet (`created` is then true).
    static func editor(_ deck: URL, platform: String) throws -> (editor: DeckFileEditor, created: Bool) {
        guard FileManager.default.fileExists(atPath: deck.path) else { return (DeckFileEditor.starting(platform: platform), true) }
        guard let text = try? String(contentsOf: deck, encoding: .utf8) else { throw Failure("cannot read \(deck.path)") }
        do {
            return (try DeckFileEditor(text: text), false)
        } catch {
            throw Failure("\(deck.path) is not valid JSON (\(error)); fix it first, nothing was changed")
        }
    }

    /// The instance deck.json names, with the token read from where it is kept.
    public static func connection(deck: URL) throws -> (url: String, token: String, reference: String)? {
        guard FileManager.default.fileExists(atPath: deck.path) else { return nil }
        guard let home = try editor(deck, platform: "linux").editor.home, let url = HomeServer.normalized(home.url) else { return nil }
        return (url, DeckSecrets.expand(home.token), home.token)
    }

    /// Writes the `homeAssistant` object into deck.json. Returns whether the
    /// file was started here (from the built-in deck).
    @discardableResult
    public static func connect(deck: URL, url: String, tokenReference: String, platform: String) throws -> Bool {
        var (editor, created) = try self.editor(deck, platform: platform)
        editor.setHome(url: url, token: tokenReference)
        try DeckFileEditor.write(editor.text, to: deck)
        DeckScreen.fileChanged()
        return created
    }

    /// The entity ids that have a key in deck.json.
    public static func keys(deck: URL) -> [String] {
        (try? editor(deck, platform: "linux"))?.editor.entities ?? []
    }

    /// Adds keys for `ids` to the deck page `page`. Returns the ids added;
    /// the others already had a key.
    @discardableResult
    public static func add(_ ids: [String], deck: URL, page: String = "Home", platform: String) throws -> [String] {
        for id in ids where !HomeKind.isEntityID(id) { throw Failure("\(id) is not an entity id (they look like light.desk_lamp)") }
        var (editor, _) = try self.editor(deck, platform: platform)
        guard editor.home != nil else { throw Failure("no Home Assistant yet: glancectl home connect URL") }
        let added = editor.addEntities(ids, page: page)
        if !added.isEmpty {
            try DeckFileEditor.write(editor.text, to: deck)
            DeckScreen.fileChanged()
        }
        return added
    }
}
