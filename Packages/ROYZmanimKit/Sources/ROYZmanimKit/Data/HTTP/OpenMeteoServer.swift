import Foundation

/// Our own copy of Open-Meteo (the same software and forecasts, kept on our machine), asked before the hosted service, whose limits are
/// per connection (open-meteo-server.js):
///
///   ours first     what it keeps on disk: the path forecasts (a named model) and ground heights (these from our terrain server
///                  before that)
///   hosted first   the rest (years of past weather, haze, single-temperature forecasts): ours is asked only when the hosted service
///                  can't answer
///   hosted only    sea temperatures, and path forecasts with humidity (our copy has none)
///
/// `<url>/runs.json` says when each model of the copy was last found up to date. A model that has fallen behind alone is asked of the
/// hosted service, at the places it covers.
struct OpenMeteoServerStatus: Codable, Sendable {
    struct Run: Codable, Sendable {
        var availableAt: Double
        var intervalMs: Double
        /// When the model was last found up to date (epoch ms).
        var checkedAt: Double?
    }
    /// The oldest of the checks.
    var refreshedAt: Double
    var runs: [String: Run]

    /// It looks for new runs every 5 minutes, and downloading them all from nothing took 32: past this, something is wrong.
    static let maxCopyAgeMs = 60.0 * 60 * 1000

    /// Whether the copy of these models is up to date.
    func isCurrent(_ domains: [String], now: Double) -> Bool {
        domains.allSatisfy { now - (runs[$0]?.checkedAt ?? refreshedAt) < Self.maxCopyAgeMs }
    }

    /// Whether any of the copy is.
    func isUsable(now: Double) -> Bool { isCurrent([""], now: now) || runs.keys.contains { isCurrent([$0], now: now) } }

    /// Whether the copy is up to date for all the places of a forecast request.
    func covers(_ url: String, now: Double) -> Bool {
        let q = OpenMeteoAddress(url)
        let lats = (q["latitude"] ?? "").split(separator: ",").map { Double($0) ?? .nan }, lons = (q["longitude"] ?? "").split(separator: ",").map { Double($0) ?? .nan }
        let model = q["models"] ?? ""
        return zip(lats, lons).allSatisfy { isCurrent(ModelRuns.modelDomains(model, $0, $1), now: now) }
    }
}

/// What the server last said of itself (the site's module-level `status`).
actor OpenMeteoServerState {
    /// The status is read again after this, also after a failure: how long a server in trouble is left alone.
    private static let reuseMs = 5.0 * 60 * 1000
    static let statusTimeoutS = 5.0

    private var entry: (at: Double, id: Int, task: Task<OpenMeteoServerStatus?, Never>, bad: Bool)?
    private var made = 0

    /// The status, or nil: out of reach, or its copy too old.
    func status(_ env: DataEnvironment) async -> OpenMeteoServerStatus? {
        let now = env.now()
        if let e = entry, now - e.at < Self.reuseMs { return await e.task.value }
        let task = Task<OpenMeteoServerStatus?, Never> {
            guard let r = try? await env.get("\(env.openMeteoServerURL)/runs.json", timeout: Self.statusTimeoutS), r.ok,
                  let s = try? JSONDecoder().decode(OpenMeteoServerStatus.self, from: r.body), s.isUsable(now: env.now()) else { return nil }
            return s
        }
        made += 1
        let id = made
        entry = (now, id, task, false)
        let s = await task.value
        if s == nil, entry?.id == id { entry!.bad = true }
        return s
    }

    /// The status, come with another answer of the server's (ServerAir).
    func note(_ s: OpenMeteoServerStatus, now: Double) { set(s.isUsable(now: now) ? s : nil, now) }

    /// Left alone for a while.
    func markDown(now: Double) { set(nil, now) }

    private func set(_ s: OpenMeteoServerStatus?, _ now: Double) {
        made += 1
        entry = (now, made, Task { s }, s == nil)
    }

    /// Whether it may answer: it isn't known to be in trouble.
    func isUp(now: Double) -> Bool { !(entry.map { $0.bad && now - $0.at < Self.reuseMs } ?? false) }
}

/// An Open-Meteo address taken apart (its values hold no escapes).
struct OpenMeteoAddress {
    let host: String, path: String, search: String
    private var values: [String: String] = [:]

    init(_ url: String) {
        let parts = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let base = parts[0].drop { $0 != ":" }.dropFirst(3)
        host = String(base.prefix { $0 != "/" })
        path = String(base.dropFirst(host.count))
        search = parts.count > 1 ? "?" + parts[1] : ""
        for p in search.dropFirst().split(separator: "&") {
            let kv = p.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            values[String(kv[0])] = kv.count > 1 ? String(kv[1]) : ""
        }
    }
    subscript(_ k: String) -> String? { values[k] }
}

extension DataEnvironment {
    /// What the server keeps up to date (its refresh script's models).
    private static let syncedModels = ["gfs_seamless", "icon_seamless", "gem_seamless"]
    private static let sharedHosts = ["api.open-meteo.com", "archive-api.open-meteo.com", "air-quality-api.open-meteo.com"]
    /// Requests of one address wait their turn there, 20 s at most, so past this it isn't coming.
    private static let answerTimeoutS = 30.0

    func openMeteoServerStatus() async -> OpenMeteoServerStatus? {
        openMeteoServerURL.isEmpty ? nil : await openMeteoServer.status(self)
    }

    func openMeteoServerUp() async -> Bool {
        if openMeteoServerURL.isEmpty { return false }
        return await openMeteoServer.isUp(now: now())
    }

    /// A 4xx (but not 429) from our server: its answer to this request, not a sign of trouble.
    struct ServerRefused: Error, LocalizedError {
        let status: Int
        var errorDescription: String? { "HTTP \(status)" }
    }

    /// An answer of our server's; throws what makes it unusable.
    func askServer(_ url: String) async throws -> HTTPResponse {
        let r = try await get(url, timeout: Self.answerTimeoutS)
        guard r.ok else {
            if r.status < 500 && r.status != 429 { throw ServerRefused(status: r.status) }
            throw DataError.message("HTTP \(r.status)")
        }
        return r
    }

    private func askServerJSON(_ url: String) async throws -> JSONValue {
        let j = try await askServer(url).json()
        if j["error"]?.truthy ?? false { throw ServerRefused(status: 200) }
        return j
    }

    /// A place outside what the server's copy covers is answered with nothing but nulls.
    static func hasHoles(_ j: JSONValue) -> Bool {
        (j.array ?? [j]).contains { one in one["hourly"]?["temperature_2m"]?.array.map { $0.allSatisfy { $0.number == nil } } ?? false }
    }

    /// One Open-Meteo request: from our server and the hosted service, in the order that suits it. `hosted` asks the hosted service.
    func fromServerOrHosted(_ url: String, timeout: TimeInterval, hosted: @escaping @Sendable (String) async throws -> JSONValue) async throws -> JSONValue {
        let u = OpenMeteoAddress(url)
        guard !openMeteoServerURL.isEmpty, Self.sharedHosts.contains(u.host) else { return try await hosted(url) }
        let synced = u.path == "/v1/forecast" && Self.syncedModels.contains(u["models"] ?? "")
        if synced, let h = u["hourly"], h.contains("dew_point") || h.contains("relative_humidity") { return try await hosted(url) }
        let heights = u.path == "/v1/elevation"
        let status = await openMeteoServerStatus()
        if synced || heights {
            let oursFirst: @Sendable (String) async throws -> JSONValue = { [self] address in
                let a = OpenMeteoAddress(address)
                if let status, await openMeteoServerUp(), a.path != "/v1/forecast" || status.covers(address, now: now()) {
                    do {
                        let j = try await askServerJSON(openMeteoServerURL + a.path + a.search)
                        if !Self.hasHoles(j) { return j }
                    } catch {
                        if !(error is ServerRefused) { await openMeteoServer.markDown(now: now()) }
                    }
                }
                return try await hosted(address)
            }
            return heights ? try await terrainHeights(url, rest: oursFirst) : try await oursFirst(url)
        }
        do { return try await hosted(url) } catch {
            // read from Open-Meteo's storage as asked: slow at times, so only the request's own time limit applies
            if status != nil, let r = try? await get(openMeteoServerURL + u.path + u.search, timeout: timeout), r.ok, let j = try? r.json(),
               !(j["error"]?.truthy ?? false), !Self.hasHoles(j) { return j }
            throw error // the hosted service's error says more
        }
    }

    /// Heights from our terrain (what the horizons are made from), the points it doesn't have filled in from `rest`.
    private func terrainHeights(_ hosted: String, rest: @Sendable (String) async throws -> JSONValue) async throws -> JSONValue {
        let u = OpenMeteoAddress(hosted)
        guard let j = try? await askServerJSON("\(serverURL)/v1/elevation\(u.search)"), var got = j["elevation"]?.array else { return try await rest(hosted) }
        let missing = got.indices.filter { got[$0].number == nil }
        if !missing.isEmpty {
            func only(_ k: String) -> String {
                let all = (u[k] ?? "").split(separator: ",")
                return missing.map { $0 < all.count ? String(all[$0]) : "" }.joined(separator: "%2C")
            }
            let more = try await rest("https://\(u.host)\(u.path)?latitude=\(only("latitude"))&longitude=\(only("longitude"))")["elevation"]?.array ?? []
            for (n, i) in missing.enumerated() where n < more.count { got[i] = more[n] }
        }
        return .object(["elevation": .array(got)])
    }
}

/// Ground heights (m) by point, for the app's run: the terrain doesn't change.
actor GroundHeights {
    private var known: [String: Double] = [:]
    /// Most coordinates in one request (the elevation API's limit).
    static let maxCoords = 100

    static func key(_ p: (Double, Double)) -> String { "\(jsFixed(p.0, 4)),\(jsFixed(p.1, 4))" }

    /// The points not known yet, each once, in order.
    private func unknown(_ places: [(Double, Double)]) -> [(String, String)] {
        var seen = Set<String>()
        return places.compactMap { p in
            let k = Self.key(p)
            return known[k] == nil && seen.insert(k).inserted ? (jsFixed(p.0, 4), jsFixed(p.1, 4)) : nil
        }
    }

    private func put(_ list: [(String, String)], _ heights: [JSONValue]) {
        for (p, h) in zip(list, heights) { if let v = h.number, v.isFinite { known["\(p.0),\(p.1)"] = v } }
    }

    /// The ground's height at each place, nil where it isn't known.
    func at(_ places: [(Double, Double)], env: DataEnvironment, retries: Int, timeout: TimeInterval) async throws -> [Double?] {
        let parts = unknown(places).chunked(Self.maxCoords)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for list in parts {
                g.addTask {
                    let url = "https://api.open-meteo.com/v1/elevation?latitude=\(list.map { $0.0 }.joined(separator: ","))&longitude=\(list.map { $0.1 }.joined(separator: ","))"
                    let j = try await env.openMeteoJSON(url, retries: retries, timeout: timeout)
                    guard let e = j["elevation"]?.array, e.count == list.count else { throw DataError.message("Open-Meteo returned no ground heights") }
                    await self.put(list, e)
                }
            }
            try await g.waitForAll()
        }
        return places.map { known[Self.key($0)] }
    }
}

extension Array {
    /// In parts of at most `n`.
    func chunked(_ n: Int) -> [[Element]] { stride(from: 0, to: count, by: n).map { Array(self[$0..<Swift.min($0 + n, count)]) } }
}

/// JS's `toFixed`: of two equally near, the larger in size (`%.nf` takes the even one), and no "-0.0" for a negative zero.
func jsFixed(_ v: Double, _ digits: Int) -> String {
    if v < 0 { return "-" + jsFixed(-v, digits) }
    let scale = pow(10, Double(digits)), x = v * scale, f = x.rounded(.down)
    // exactly halfway (the product exact too): up
    if x - f == 0.5, (f + 0.5) / scale == v, v.isExactHalf(digits) { return String(format: "%.\(digits)f", (f + 1) / scale) }
    return String(format: "%.\(digits)f", v == 0 ? 0 : v)
}

private extension Double {
    /// Whether this number is, exactly, halfway between two decimals of so many digits.
    func isExactHalf(_ digits: Int) -> Bool {
        let s = String(format: "%.60f", self)
        guard let dot = s.firstIndex(of: ".") else { return false }
        let rest = s[s.index(after: dot)...].dropFirst(digits)
        return rest.first == "5" && rest.dropFirst().allSatisfy { $0 == "0" }
    }
}
