import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends HTTP requests so that each one ends within its own
/// `timeoutInterval`, on every system.
///
/// On Windows, Foundation times a request by its session's limit (60 s by
/// default), not the request's, and a refused connection is only noticed
/// when that runs out: a client asking a stopped server would wait a
/// minute. There a request whose limit is shorter than its session's goes
/// through a session made like that one (same configuration, same stubs in
/// tests) with the request's limit. Those sessions are kept, one per source
/// session and limit, so connections are still reused. Elsewhere the
/// session is used as it is.
public enum TimedRequests {
    /// `session.data(for: request)`, ending within the request's limit.
    public static func data(for request: URLRequest, on session: URLSession) async throws -> (Data, URLResponse) {
        try await self.session(for: request, on: session).data(for: request)
    }

    /// The session to send `request` on.
    public static func session(for request: URLRequest, on session: URLSession) -> URLSession {
        #if os(Windows)
        let limit = request.timeoutInterval
        guard limit > 0, limit < session.configuration.timeoutIntervalForRequest else { return session }
        return cache.session(like: session, limit: limit)
        #else
        return session
        #endif
    }

    #if os(Windows)
    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private struct Entry {
            weak var source: URLSession?
            let limit: TimeInterval
            let session: URLSession
        }

        private let lock = NSLock()
        private var entries: [Entry] = []

        func session(like source: URLSession, limit: TimeInterval) -> URLSession {
            lock.lock()
            defer { lock.unlock() }
            entries.removeAll { $0.source == nil }
            if let hit = entries.first(where: { $0.source === source && $0.limit == limit }) { return hit.session }
            // A copy: on Windows `configuration` is the session's own object,
            // and changing it would change the source session too.
            guard let configuration = source.configuration.copy() as? URLSessionConfiguration else { return source }
            configuration.timeoutIntervalForRequest = limit
            let made = URLSession(configuration: configuration)
            entries.append(Entry(source: source, limit: limit, session: made))
            return made
        }
    }
    #endif
}
