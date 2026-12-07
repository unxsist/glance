import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where to connect. Resolved again before every attempt, so a local server
/// that restarted on a new port or password is picked up.
public struct ServerEndpoint: Equatable, Sendable {
    public var url: URL
    public var password: String?

    public init(url: URL, password: String?) {
        self.url = url
        self.password = password
    }
}

/// Connection state of one event stream, as the UI shows it per host.
public enum StreamState: Equatable, Sendable {
    case connecting(attempt: Int)
    /// Subscribed; events are flowing.
    case live
    /// The server rejected the password or token. Retried slowly.
    case authFailed(String)
    /// Nothing answered, or the stream broke. Retried with backoff.
    case unreachable(String)
    case stopped
}

/// Live subscription to `GET /api/event` over `URLSession`.
///
/// FoundationNetworking on Linux has no async byte stream, so this uses a
/// data delegate and feeds chunks to `SSEParser`. It reconnects with capped
/// exponential backoff, treats silence longer than `stallTimeout` as a dead
/// connection (the server sends a heartbeat comment every 15 s), and calls
/// `onOpen` after every `server.connected` so the owner can resync over REST
/// (the stream has no replay).
public final class EventStream: @unchecked Sendable {
    public struct Options: @unchecked Sendable {
        public var stallTimeout: TimeInterval = 40
        public var backoff: [TimeInterval] = [0.5, 1, 2, 4, 8, 15]
        public var authRetryDelay: TimeInterval = 30
        /// URL protocols to install on the stream's session (tests).
        public var protocolClasses: [AnyClass]?
        public init() {}
    }

    public var onState: (@Sendable (StreamState) -> Void)?
    /// Called on every (re)connect, before the events that follow it.
    public var onOpen: (@Sendable () -> Void)?
    public var onEvent: (@Sendable (EventEnvelope) -> Void)?
    /// Every raw `data:` payload, for recording and debugging.
    public var onRaw: (@Sendable (String) -> Void)?

    private let resolve: @Sendable () -> ServerEndpoint?
    private let options: Options
    private let queue = DispatchQueue(label: "glance.eventstream")
    private var attempt: Attempt?
    private var failures = 0
    private var running = false
    private var retryWork: DispatchWorkItem?
    private var watchdog: DispatchSourceTimer?
    private(set) var state: StreamState = .stopped

    public init(options: Options = Options(), resolve: @escaping @Sendable () -> ServerEndpoint?) {
        self.options = options
        self.resolve = resolve
    }

    public convenience init(endpoint: ServerEndpoint, options: Options = Options()) {
        self.init(options: options, resolve: { endpoint })
    }

    deinit {
        attempt?.cancel()
        watchdog?.cancel()
    }

    public func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.failures = 0
            self.startWatchdog()
            self.connect()
        }
    }

    public func stop() {
        queue.async {
            self.running = false
            self.retryWork?.cancel()
            self.retryWork = nil
            self.attempt?.cancel()
            self.attempt = nil
            self.watchdog?.cancel()
            self.watchdog = nil
            self.setState(.stopped)
        }
    }

    /// Drops the current connection and connects again right away.
    public func reconnect() {
        queue.async {
            guard self.running else { return }
            self.retryWork?.cancel()
            self.attempt?.cancel()
            self.attempt = nil
            self.failures = 0
            self.connect()
        }
    }

    // MARK: Internals (all on `queue`)

    private func setState(_ new: StreamState) {
        guard new != state else { return }
        state = new
        onState?(new)
    }

    private func connect() {
        guard running else { return }
        retryWork = nil
        setState(.connecting(attempt: failures + 1))
        guard let endpoint = resolve() else {
            fail(.unreachable("no server registered"))
            return
        }
        let client = OpenCodeClient(baseURL: endpoint.url, password: endpoint.password)
        guard var request = try? client.request("/api/event") else {
            fail(.unreachable("invalid URL \(endpoint.url.absoluteString)"))
            return
        }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        // URLSession's request timeout is an idle timeout; the watchdog is
        // the primary stall detector, this is a backstop.
        request.timeoutInterval = options.stallTimeout + 20
        let attempt = Attempt(owner: self, request: request, queue: queue, protocolClasses: options.protocolClasses)
        self.attempt = attempt
        attempt.start()
    }

    private func scheduleRetry(after delay: TimeInterval) {
        guard running else { return }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retryWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fail(_ newState: StreamState) {
        attempt?.cancel()
        attempt = nil
        setState(newState)
        let delay: TimeInterval
        if case .authFailed = newState {
            delay = options.authRetryDelay
        } else {
            delay = options.backoff[min(failures, options.backoff.count - 1)]
        }
        failures += 1
        scheduleRetry(after: delay)
    }

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = max(1, options.stallTimeout / 4)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self, let attempt = self.attempt else { return }
            if Date().timeIntervalSince(attempt.lastActivity) > self.options.stallTimeout {
                self.fail(.unreachable("no data for \(Int(self.options.stallTimeout)) s"))
            }
        }
        timer.resume()
        watchdog = timer
    }

    fileprivate func attemptReceived(_ attempt: Attempt, response: HTTPURLResponse) -> Bool {
        guard attempt === self.attempt else { return false }
        switch response.statusCode {
        case 200..<300: return true
        case 401, 403: fail(.authFailed("server rejected the password (HTTP \(response.statusCode))"))
        default: fail(.unreachable("HTTP \(response.statusCode)"))
        }
        return false
    }

    fileprivate func attemptReceived(_ attempt: Attempt, messages: [SSEMessage]) {
        guard attempt === self.attempt else { return }
        for message in messages {
            if message.event == "effect/http-api/stream/failure" {
                fail(.unreachable("server ended the stream: \(message.data.prefix(120))"))
                return
            }
            onRaw?(message.data)
            guard let envelope = EventDecoder.decode(message.data) else { continue }
            if case .connected = envelope.event {
                failures = 0
                setState(.live)
                onOpen?()
            }
            onEvent?(envelope)
        }
    }

    fileprivate func attemptFinished(_ attempt: Attempt, error: Error?) {
        guard attempt === self.attempt else { return }
        let reason = error.map { describe($0) } ?? "server closed the stream"
        fail(.unreachable(reason))
    }

    private func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCannotConnectToHost: return "connection refused"
            case NSURLErrorTimedOut: return "timed out"
            case NSURLErrorCannotFindHost: return "host not found"
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: return "network down"
            default: break
            }
        }
        return nsError.localizedDescription
    }
}

/// One connection attempt. Owns its URLSession (which retains its delegate)
/// and is invalidated when replaced, so stale callbacks are ignored.
private final class Attempt: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    weak var owner: EventStream?
    let request: URLRequest
    let queue: DispatchQueue
    var parser = SSEParser()
    var session: URLSession?
    var accepted = false
    var lastActivity = Date()

    let protocolClasses: [AnyClass]?

    init(owner: EventStream, request: URLRequest, queue: DispatchQueue, protocolClasses: [AnyClass]?) {
        self.owner = owner
        self.request = request
        self.queue = queue
        self.protocolClasses = protocolClasses
    }

    func start() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = 60 * 60 * 24 * 365
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        self.session = session
        lastActivity = Date()
        session.dataTask(with: request).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
        session = nil
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        queue.sync {
            lastActivity = Date()
            if let http = response as? HTTPURLResponse, let owner {
                accepted = owner.attemptReceived(self, response: http)
            }
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        queue.async {
            guard self.accepted, let owner = self.owner else { return }
            self.lastActivity = Date()
            let messages = self.parser.feed(data)
            if !messages.isEmpty { owner.attemptReceived(self, messages: messages) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async {
            guard self.accepted || error != nil else { return }
            self.owner?.attemptFinished(self, error: error)
        }
    }
}
