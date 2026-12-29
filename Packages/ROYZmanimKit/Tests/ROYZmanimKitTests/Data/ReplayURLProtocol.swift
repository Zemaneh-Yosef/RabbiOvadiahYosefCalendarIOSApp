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

    // ── requests for many points ──
    // Which of the place's and the visible sunrise's air asks for a point both need depends on which gets there first, so a request for
    // many points is answered, and compared, point by point.

    private var byPoint: [String: (response: Recording, answer: Any)]?

    /// "url without points @ lat,lon[,elevation]" of each point asked; the URL itself when it isn't a request for points.
    static func points(_ url: String) -> [String] {
        guard url.contains("/v1/elevation?") || url.contains("/v1/forecast?"), var c = URLComponents(string: url), let items = c.queryItems,
              let lat = items.first(where: { $0.name == "latitude" })?.value?.components(separatedBy: ","),
              let lon = items.first(where: { $0.name == "longitude" })?.value?.components(separatedBy: ","), lat.count == lon.count else { return [url] }
        let height = items.first { $0.name == "elevation" }?.value?.components(separatedBy: ",")
        c.queryItems = items.filter { !["latitude", "longitude", "elevation"].contains($0.name) }
        return lat.indices.map { i in
            "\(c.string ?? "") @ \(lat[i]),\(lon[i])\(height.map { "," + ($0.count == lat.count ? $0[i] : $0.joined(separator: ",")) } ?? "")"
        }
    }

    private func pointByPoint(_ url: String) -> Recording? {
        let asked = Self.points(url)
        guard asked != [url] else { return nil }
        if byPoint == nil {
            var all: [String: (response: Recording, answer: Any)] = [:]
            for (u, r) in byURL where r.status == 200 && r.error == nil {
                let ps = Self.points(u)
                guard ps != [u], let b = r.body, let j = try? JSONSerialization.jsonObject(with: b) else { continue }
                let answers = (j as? [String: Any])?["elevation"] as? [Any] ?? j as? [Any] ?? [j]
                guard answers.count == ps.count else { continue }
                for (p, a) in zip(ps, answers) { all[p] = (r, a) }
            }
            byPoint = all
        }
        let found = asked.compactMap { byPoint?[$0] }
        guard found.count == asked.count, let first = found.first else { return nil }
        let answers = found.map { $0.answer }
        let body: Any = url.contains("/v1/elevation?") ? ["elevation": answers] : answers.count == 1 ? answers[0] : answers
        return (try? JSONSerialization.data(withJSONObject: body)).map { Recording(status: 200, headers: first.response.headers, body: $0, error: nil) }
    }

    /// A base level asked with the terrain's version named, from the same request without it.
    private func anyBase(_ url: String) -> Recording? {
        url.contains("/v1/base?") ? url.range(of: "&v=").flatMap { byURL[String(url[..<$0.lowerBound])] } : nil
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
        guard let r = byURL[url] ?? pointByPoint(url) ?? anyBase(url) else { unknown.append(url); return .failure(URLError(.resourceUnavailable)) }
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
        let slug: String, name: String, lat: Double, lon: Double, clock: Double, elevation: Double, tz: String
        let scenarios: [String: JSONValue]?
    }

    static func places() throws -> [Place] {
        try JSONDecoder().decode([Place].self, from: Data(contentsOf: root.appendingPathComponent("refraction-places.json")))
    }

    static func golden(_ slug: String, _ scenario: String) throws -> JSONValue {
        try JSONValue.parse(Data(contentsOf: golden.appendingPathComponent("\(slug).\(scenario).json")))
    }
}
