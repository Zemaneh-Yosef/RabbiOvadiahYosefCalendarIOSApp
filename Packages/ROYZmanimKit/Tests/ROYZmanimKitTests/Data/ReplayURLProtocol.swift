import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ROYZmanimKit

/// The recordings of a place (Fixtures/recorded/<place>/<sha1 of URL>.json, as the website's permutation harness and
/// Fixtures/generate/refraction/generate-data.mjs save them): served by URL; any URL not recorded fails and is listed, so a test
/// can assert the Swift loader asks for exactly the website's requests.
final class Replay: @unchecked Sendable {
    struct Recording { let status: Int; let headers: [String: String]; let body: Data?; let error: String? }

    private let lock = NSLock()
    private var byURL: [String: Recording] = [:]
    private(set) var asked: [String] = []
    private(set) var unknown: [String] = []
    /// Requests that fail like a dead connection (a scenario's `fail` patterns).
    var failing: [NSRegularExpression] = []
    /// Request headers seen, by URL (to check the NWS User-Agent).
    private(set) var headers: [String: [String: String]] = [:]

    init(directory: URL) throws {
        for f in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where f.pathExtension == "json" {
            let j = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any] ?? [:]
            guard let url = j["url"] as? String else { continue }
            byURL[url] = Recording(status: j["status"] as? Int ?? 0, headers: j["headers"] as? [String: String] ?? [:],
                                   body: (j["body"] as? String).map { Data($0.utf8) } ?? (j["bodyBase64"] as? String).flatMap { Data(base64Encoded: $0) },
                                   error: j["error"] as? String)
        }
    }

    func reset() { lock.lock(); asked = []; unknown = []; headers = [:]; lock.unlock() }

    func answer(_ url: String, requestHeaders: [String: String]) -> Result<(Int, [String: String], Data), Error> {
        lock.lock(); defer { lock.unlock() }
        asked.append(url)
        headers[url] = requestHeaders
        let ns = url as NSString
        if failing.contains(where: { $0.firstMatch(in: url, range: NSRange(location: 0, length: ns.length)) != nil }) {
            return .failure(URLError(.notConnectedToInternet))
        }
        guard let r = byURL[url] else { unknown.append(url); return .failure(URLError(.resourceUnavailable)) }
        if r.error != nil { return .failure(URLError(.cannotConnectToHost)) }
        return .success((r.status, r.headers, r.body ?? Data()))
    }
}

/// A URLProtocol that answers every request from the current Replay.
final class ReplayURLProtocol: URLProtocol {
    static var replay: Replay?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let replay = Self.replay else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown)); return
        }
        switch replay.answer(url.absoluteString, requestHeaders: request.allHTTPHeaderFields ?? [:]) {
        case .failure(let e):
            client?.urlProtocol(self, didFailWithError: e)
        case .success(let (status, headers, body)):
            let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [ReplayURLProtocol.self]
        return URLSession(configuration: c)
    }
}

/// A clock the test moves.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ms: Double
    init(_ ms: Double) { self.ms = ms }
    var now: Double { lock.lock(); defer { lock.unlock() }; return ms }
    func set(_ v: Double) { lock.lock(); ms = v; lock.unlock() }
}

enum RefractionFixtures {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    static var recorded: URL { root.appendingPathComponent("recorded") }
    static var golden: URL { root.appendingPathComponent("golden") }

    struct Place: Decodable {
        let slug: String, name: String, lat: Double, lon: Double, clock: Double
        let scenarios: [String: JSONValue]?
    }

    static func places() throws -> [Place] {
        try JSONDecoder().decode([Place].self, from: Data(contentsOf: root.appendingPathComponent("refraction-places.json")))
    }

    static func golden(_ slug: String, _ scenario: String) throws -> JSONValue {
        try JSONValue.parse(Data(contentsOf: golden.appendingPathComponent("\(slug).\(scenario).json")))
    }
}
