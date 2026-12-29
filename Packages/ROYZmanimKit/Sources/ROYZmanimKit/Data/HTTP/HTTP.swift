import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An HTTP answer: status, headers (names lower-cased) and body.
public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
    }
    public var ok: Bool { (200..<300).contains(status) }
    public func header(_ name: String) -> String? { headers[name.lowercased()] }
    public var text: String { String(decoding: body, as: UTF8.self) }
    public func json() throws -> JSONValue { try JSONValue.parse(body) }
}

/// What does the GETs. The app uses URLSessionTransport; tests inject a session whose protocol replays recordings.
public protocol HTTPTransport: Sendable {
    /// GET `url`. Throws on a network failure or timeout (like `fetch`); any HTTP status is an answer.
    func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse
}

public enum DataError: Error, LocalizedError, Equatable {
    case badURL(String)
    case offline
    case message(String)
    public var errorDescription: String? {
        switch self {
        case .badURL(let u): return "bad URL \(u)"
        case .offline: return "offline"
        case .message(let m): return m
        }
    }
}

/// `e.message` as the site's notes show it.
func messageOf(_ e: Error) -> String {
    if let d = e as? LocalizedError, let s = d.errorDescription { return s }
    return "\(e)"
}

/// URLSession-backed transport (Foundation only; FoundationNetworking on Linux).
public struct URLSessionTransport: HTTPTransport {
    public let session: URLSession
    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }

    public func get(_ url: String, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse {
        guard let u = URL(string: url) else { throw DataError.badURL(url) }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.dataCompat(for: req)
        let http = response as? HTTPURLResponse
        var h: [String: String] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] { if let k = k as? String, let v = v as? String { h[k.lowercased()] = v } }
        return HTTPResponse(status: http?.statusCode ?? 0, headers: h, body: data)
    }
}

extension URLSession {
    /// `data(for:)` where it exists (iOS 15+), else the completion-handler form (Linux's FoundationNetworking).
    func dataCompat(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { cont in
            let task = self.dataTask(with: request) { data, response, error in
                if let error = error { cont.resume(throwing: error); return }
                guard let response = response else { cont.resume(throwing: DataError.message("no response")); return }
                cont.resume(returning: (data ?? Data(), response))
            }
            task.resume()
        }
    }
}

/// Everything the data layer reads from outside: the network, the clock and the waits. One per app (the state in it,
/// Open-Meteo's quota and the memo of model runs, is the site's per-page module state).
public final class DataEnvironment: @unchecked Sendable {
    /// Root of the refraction server (Zemaneh-Shamayim); its API lives under `\(defaultServer)/v1/...`.
    public static let defaultServer = "https://hanetz.royzmanim.com/selfhost"

    public let transport: HTTPTransport
    /// Now, epoch milliseconds.
    public let now: @Sendable () -> Double
    /// Wait this many seconds (retries; tests pass one that returns at once).
    public let sleep: @Sendable (Double) async throws -> Void
    /// The refraction server's root; its API lives under `\(serverURL)/v1/...`.
    public let serverURL: String
    /// Our own copy of Open-Meteo ("": the hosted service only). See OpenMeteoServer.
    public let openMeteoServerURL: String
    /// Sent to the National Weather Service, which asks every client to identify itself, and to our own servers, which answer the
    /// website and the apps only. Generic, like the site's tools.
    public let userAgent: String
    /// Whether the device has a connection (`navigator.onLine`): false fails Open-Meteo retries at once.
    public let isOnline: @Sendable () -> Bool

    let quota = OpenMeteoQuota()
    let modelRuns = ModelRunRecords()
    let memo = RequestMemo()
    let openMeteoServer = OpenMeteoServerState()
    let groundHeights = GroundHeights()

    /// The host of our own servers: requests to it carry the app's name.
    static let ownHost = "https://hanetz.royzmanim.com/"
    public static let defaultOpenMeteoServer = "https://hanetz.royzmanim.com/open-meteo"

    /// The device clock in epoch ms: the one place the kit reads it (CI checks that nothing else does).
    public static let systemClock: @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 } // clock-read-ok

    public init(transport: HTTPTransport = URLSessionTransport(),
                serverURL: String = DataEnvironment.defaultServer,
                openMeteoServerURL: String = DataEnvironment.defaultOpenMeteoServer,
                userAgent: String = "ROYZmanimKit (Zemaneh Yosef iOS)",
                now: @escaping @Sendable () -> Double = DataEnvironment.systemClock,
                sleep: @escaping @Sendable (Double) async throws -> Void = { s in
                    if s > 0 { try await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) } },
                isOnline: @escaping @Sendable () -> Bool = { true }) {
        self.transport = transport
        self.serverURL = serverURL.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        self.openMeteoServerURL = openMeteoServerURL.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        self.userAgent = userAgent
        self.now = now
        self.sleep = sleep
        self.isOnline = isOnline
    }

    /// GET with a timeout in seconds (the site's `AbortSignal.timeout`).
    func get(_ url: String, headers: [String: String] = [:], timeout: TimeInterval = 60) async throws -> HTTPResponse {
        var headers = headers
        if url.hasPrefix(Self.ownHost) || url.hasPrefix(serverURL) { headers["User-Agent"] = userAgent }
        return try await transport.get(url, headers: headers, timeout: timeout)
    }
}

/// Requests under way, shared by URL: one however many ask at the same time. An answer is not kept once it is in (the site keeps
/// it for the page's life): it is stored, and a city's horizon as JSON held about 57 MB for as long as the app ran.
actor RequestMemo {
    private var tasks: [String: any Sendable] = [:]
    func value<T: Sendable>(_ key: String, _ make: @escaping @Sendable () async throws -> T) async throws -> T {
        if let t = tasks[key] as? Task<T, Error> { return try await t.value }
        let t = Task { try await make() }
        tasks[key] = t
        defer { tasks[key] = nil }
        return try await t.value
    }
}
