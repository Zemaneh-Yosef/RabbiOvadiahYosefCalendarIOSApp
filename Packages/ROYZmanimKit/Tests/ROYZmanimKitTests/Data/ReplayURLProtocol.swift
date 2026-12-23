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

    /// The clock of the recordings' answers (`fromToday`).
    var now: () -> Double = { 0 }

    /// Answer a request for other points with the recording of the same request: the paths turn a little every day with the Sun.
    var anyPoints = false

    private static func withoutPoints(_ url: String) -> String {
        url.replacingOccurrences(of: "latitude=[^&]*&longitude=[^&]*", with: "", options: .regularExpression)
    }

    /// The website's URL for one of the app's: its path requests begin a day earlier.
    static func websiteURL(_ url: String) -> String { url.replacingOccurrences(of: "&past_days=0&", with: "&past_days=1&") }

    /// The website asks Open-Meteo's paths for yesterday too, the app only from today on: the website's recording without the hours
    /// before the UTC day it is now, as Open-Meteo would answer.
    private func fromToday(_ url: String) -> Recording? {
        let site = Self.websiteURL(url)
        guard let r = byURL[site] ?? (anyPoints ? byURL.first { Self.withoutPoints($0.key) == Self.withoutPoints(site) }?.value : nil), let body = r.body, let json = try? JSONSerialization.jsonObject(with: body) else { return nil }
        let from = (now() / 86_400_000).rounded(.down) * 86_400
        let places = (json as? [[String: Any]] ?? [json as? [String: Any] ?? [:]]).map { p -> [String: Any] in
            var p = p
            guard let hourly = p["hourly"] as? [String: [Any]], let times = hourly["time"] as? [NSNumber] else { return p }
            let drop = times.filter { $0.doubleValue < from }.count
            p["hourly"] = hourly.mapValues { Array($0.dropFirst(drop)) }
            return p
        }
        guard let trimmed = try? JSONSerialization.data(withJSONObject: json is [Any] ? places as Any : places[0] as Any) else { return nil }
        return Recording(status: r.status, headers: r.headers, body: trimmed, error: r.error)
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
        guard let r = byURL[url] ?? fromToday(url) else { unknown.append(url); return .failure(URLError(.resourceUnavailable)) }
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
